import AVFoundation
import Foundation
import HeronCore
import os

/// The app's one `AVAudioEngine`: Heron's voice plays on it, and Talk listens on it (agent-link.md §4).
///
/// While something listens, the input node runs Apple's voice processing, the echo canceller that knows what the
/// output is playing, so Heron's own voice is largely taken out of what the microphone hears. Voice processing
/// turns the microphone on, so it is enabled only while a capture is open: speaking alone (a voice preview, a reply
/// read aloud) never lights the microphone indicator.
///
/// Changing voice processing changes the engine's formats, so each change builds a fresh engine. Audio that was
/// playing is dropped then: starting or ending a capture is a Talk press, which stops Heron anyway.
public final class SharedAudioEngine: @unchecked Sendable {
    /// What the player plays: mono, 24 kHz, the core's rate.
    static let playbackFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 24_000, channels: 1, interleaved: false)!
    private static let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "app.heron.desktop", category: "audio")

    /// Held for a whole start, stop or rebuild, nodes included. The player's completion handlers never take it, so
    /// stopping a player under it cannot wait on a handler that waits on it.
    private let lifecycle = NSLock()
    private var engine: AVAudioEngine?
    private var player: AVAudioPlayerNode?
    private var tapped = false
    private var capture: (@Sendable (AVAudioPCMBuffer) -> Void)?
    /// What the microphone heard, kept for scoring the owner's voice (U10). Memory only.
    public let heard = VoiceRing()
    private var voiceProcessingError: String?
    /// Watches for the sound device changing under an open capture, such as headphones connecting during a call.
    private var deviceWatch: (any NSObjectProtocol)?
    /// When the engine was last rebuilt for that, on the host clock.
    private var rebuiltAtMs: [Int64] = []
    /// Held only to touch `pending` and `lastTicket`, never while a node is stopped.
    private let lock = NSLock()
    private var pending: [UInt64: @Sendable (Bool) -> Void] = [:]
    private var lastTicket: UInt64 = 0

    public init() {}

    /// Why the echo canceller is off for the open capture, or nil while it is on (or nothing listens). Without it,
    /// Heron's voice reaches Talk at full strength and only the playback spans and the echo drop keep it out.
    public var voiceProcessingProblem: String? { lifecycle.withLock { voiceProcessingError } }

    // MARK: Playback

    public func startPlayback() throws {
        try lifecycle.withLock { try ensureRunningLocked() }
    }

    public func schedule(_ samples: [Float], finished: @escaping @Sendable (Bool) -> Void) {
        lifecycle.lock()
        guard let player, !samples.isEmpty,
              let buffer = AVAudioPCMBuffer(pcmFormat: Self.playbackFormat, frameCapacity: AVAudioFrameCount(samples.count)),
              let channel = buffer.floatChannelData?[0] else {
            lifecycle.unlock()
            finished(false)
            return
        }
        defer { lifecycle.unlock() }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { source in
            if let base = source.baseAddress { channel.update(from: base, count: samples.count) }
        }
        let ticket = lock.withLock { () -> UInt64 in
            lastTicket += 1
            pending[lastTicket] = finished
            return lastTicket
        }
        player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            self?.complete(ticket, played: true)
        }
    }

    /// Drops what is queued and answers every unfinished `schedule` with false.
    public func stopPlayback() {
        let dropped = lifecycle.withLock { () -> [@Sendable (Bool) -> Void] in
            let dropped = takePending()
            player?.stop()
            return dropped
        }
        dropped.forEach { $0(false) }
    }

    /// Nothing more to play. With no capture open, the engine lets go of the speaker.
    public func idle() {
        let dropped = lifecycle.withLock { capture == nil ? tearDownLocked() : [] }
        dropped.forEach { $0(false) }
    }

    /// How long the open output takes to be heard.
    public var outputDelay: TimeInterval { lifecycle.withLock { engine?.outputNode.presentationLatency ?? 0 } }

    // MARK: Capture

    /// Opens the microphone on this engine with voice processing on. `handler` gets each buffer, on an audio thread.
    public func startCapture(_ handler: @escaping @Sendable (AVAudioPCMBuffer) -> Void) throws {
        lifecycle.lock()
        var dropped = tearDownLocked()
        capture = handler
        do {
            try ensureRunningLocked()
        } catch {
            capture = nil
            dropped += tearDownLocked()
            lifecycle.unlock()
            dropped.forEach { $0(false) }
            throw error
        }
        lifecycle.unlock()
        dropped.forEach { $0(false) }
    }

    public func stopCapture() {
        let dropped = lifecycle.withLock { () -> [@Sendable (Bool) -> Void] in
            capture = nil
            return tearDownLocked()
        }
        dropped.forEach { $0(false) }
    }

    // MARK: Engine (call with `lifecycle` held)

    private func ensureRunningLocked() throws {
        try SystemSideEffects.refuse("the shared audio engine")
        if engine == nil { buildLocked() }
        guard let engine, let player else { return }
        if !engine.isRunning {
            engine.prepare()
            try engine.start()
        }
        if !player.isPlaying { player.play() }
    }

    private func buildLocked() {
        let engine = AVAudioEngine()
        voiceProcessingError = nil
        if let handler = capture {
            // Voice processing first: it decides the input and output formats the rest is connected with.
            do {
                try engine.inputNode.setVoiceProcessingEnabled(true)
            } catch {
                voiceProcessingError = error.localizedDescription
                Self.logger.error("Voice processing did not turn on, so Talk hears Heron without echo cancelling: \(error.localizedDescription, privacy: .public)")
            }
            let input = engine.inputNode
            let heard = self.heard
            input.installTap(onBus: 0, bufferSize: 1024, format: input.outputFormat(forBus: 0)) { buffer, _ in
                handler(buffer)
                if let channel = buffer.floatChannelData?[0], buffer.frameLength > 0 {
                    heard.append(Array(UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength))),
                                 sampleRate: buffer.format.sampleRate, atMs: HostClock.nowMs())
                }
            }
            tapped = true
        }
        let player = AVAudioPlayerNode()
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: Self.playbackFormat)
        self.engine = engine
        self.player = player
        guard capture != nil else { return }
        // Posted on a thread of AVFoundation's, which must not be the one that rebuilds the engine.
        let id = ObjectIdentifier(engine)
        deviceWatch = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil) { [weak self] _ in
            DispatchQueue.global(qos: .userInitiated).async { self?.deviceChanged(under: id) }
        }
    }

    /// A new input or output device stops the engine. Without a fresh one a call would go deaf and mute.
    private func deviceChanged(under old: ObjectIdentifier) {
        let dropped = lifecycle.withLock { () -> [@Sendable (Bool) -> Void] in
            guard capture != nil, let engine, ObjectIdentifier(engine) == old, !engine.isRunning else { return [] }
            let now = HostClock.nowMs()
            rebuiltAtMs = rebuiltAtMs.filter { now - $0 < 10_000 }
            guard rebuiltAtMs.count < 3 else {
                Self.logger.error("The sound device keeps changing, so the microphone stays closed until listening starts again")
                return []
            }
            rebuiltAtMs.append(now)
            let dropped = tearDownLocked()
            do {
                try ensureRunningLocked()
            } catch {
                Self.logger.error("The microphone did not reopen after the sound device changed: \(error.localizedDescription, privacy: .public)")
            }
            return dropped
        }
        dropped.forEach { $0(false) }
    }

    /// Stops and forgets the engine. Returns what was waiting on it, to be answered false once `lifecycle` is let go.
    /// `pending` is emptied before the player stops, so the handlers its stop fires find nothing to answer.
    private func tearDownLocked() -> [@Sendable (Bool) -> Void] {
        let dropped = takePending()
        if let deviceWatch { NotificationCenter.default.removeObserver(deviceWatch) }
        deviceWatch = nil
        if let engine {
            if tapped { engine.inputNode.removeTap(onBus: 0) }
            player?.stop()
            engine.stop()
        }
        engine = nil
        player = nil
        tapped = false
        voiceProcessingError = nil
        return dropped
    }

    private func takePending() -> [@Sendable (Bool) -> Void] {
        lock.withLock {
            defer { pending.removeAll() }
            return Array(pending.values)
        }
    }

    private func complete(_ ticket: UInt64, played: Bool) {
        let finished = lock.withLock { pending.removeValue(forKey: ticket) }
        finished?(played)
    }
}

/// `PlaybackEngine` on the shared engine.
public final class SystemPlaybackEngine: PlaybackEngine, @unchecked Sendable {
    private let shared: SharedAudioEngine

    public init(shared: SharedAudioEngine) { self.shared = shared }

    public func start() throws { try shared.startPlayback() }
    public func schedule(_ samples: [Float], finished: @escaping @Sendable (Bool) -> Void) { shared.schedule(samples, finished: finished) }
    public func stop() { shared.stopPlayback() }
    public func idle() { shared.idle() }
    public var delay: TimeInterval { shared.outputDelay }
}

/// The Mac's voice, rendered with `AVSpeechSynthesizer.write` into samples at 24 kHz. They are played by the shared
/// engine, so the echo canceller and the playback spans cover the Mac's voice as they do Kokoro's.
public final class SystemVoiceRenderer: SystemVoiceRendering, @unchecked Sendable {
    public init() {}

    public func render(_ text: String) async throws -> [Float] {
        try SystemSideEffects.refuse("the Mac's voice")
        let collector = SpeechCollector()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<[Float], Error>) in
                collector.begin(continuation)
                DispatchQueue.main.async { collector.speak(text) }
            }
        } onCancel: {
            collector.cancel()
        }
    }
}

/// Collects the buffers one `AVSpeechSynthesizer.write` call produces, as 24 kHz mono samples. The utterance is done
/// when the delegate hears it finish: on recent macOS the last buffer holds one frame, not the empty one documented.
private final class SpeechCollector: NSObject, AVSpeechSynthesizerDelegate, @unchecked Sendable {
    private static let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 24_000, channels: 1, interleaved: false)!
    /// A voice that never says it is done must not hold up everything queued behind it.
    private static let patience: TimeInterval = 120

    private let lock = NSLock()
    private var continuation: CheckedContinuation<[Float], Error>?
    private var samples: [Float] = []
    private var finished = false
    private var cancelled = false
    private var synthesizer: AVSpeechSynthesizer?
    private var converter: AVAudioConverter?

    func begin(_ next: CheckedContinuation<[Float], Error>) {
        lock.lock()
        let already = cancelled
        if !already { continuation = next }
        lock.unlock()
        if already { next.resume(throwing: CancellationError()) }
    }

    /// On the main thread, where the synthesizer is at home.
    func speak(_ text: String) {
        lock.lock()
        let skip = cancelled || finished
        lock.unlock()
        if skip { return }
        let synthesizer = AVSpeechSynthesizer()
        synthesizer.delegate = self
        lock.lock()
        self.synthesizer = synthesizer
        lock.unlock()
        synthesizer.write(AVSpeechUtterance(string: text)) { [self] buffer in
            self.add(buffer)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.patience) { [self] in
            self.finish(error: nil)
        }
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        finish(error: nil)
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        finish(error: CancellationError())
    }

    func cancel() {
        lock.lock()
        cancelled = true
        let synthesizer = self.synthesizer
        lock.unlock()
        DispatchQueue.main.async { synthesizer?.stopSpeaking(at: .immediate) }
        finish(error: CancellationError())
    }

    private func add(_ buffer: AVAudioBuffer) {
        guard let pcm = buffer as? AVAudioPCMBuffer else { return }
        if pcm.frameLength == 0 {
            finish(error: nil)
            return
        }
        lock.lock()
        samples.append(contentsOf: convert(pcm))
        lock.unlock()
    }

    private func finish(error: Error?) {
        lock.lock()
        guard !finished, let next = continuation else {
            lock.unlock()
            return
        }
        finished = true
        continuation = nil
        let result = samples
        synthesizer = nil
        lock.unlock()
        if let error { next.resume(throwing: error) } else { next.resume(returning: result) }
    }

    /// With the lock held.
    private func convert(_ input: AVAudioPCMBuffer) -> [Float] {
        if converter == nil || converter?.inputFormat != input.format {
            converter = AVAudioConverter(from: input.format, to: Self.target)
        }
        guard let converter else { return [] }
        let ratio = Self.target.sampleRate / input.format.sampleRate
        let capacity = AVAudioFrameCount(Double(input.frameLength) * ratio) + 64
        guard let output = AVAudioPCMBuffer(pcmFormat: Self.target, frameCapacity: capacity) else { return [] }
        var supplied = false
        var failure: NSError?
        let status = converter.convert(to: output, error: &failure) { _, inputStatus in
            if supplied {
                inputStatus.pointee = .noDataNow
                return nil
            }
            supplied = true
            inputStatus.pointee = .haveData
            return input
        }
        guard status != .error, let channel = output.floatChannelData?[0] else { return [] }
        return Array(UnsafeBufferPointer(start: channel, count: Int(output.frameLength)))
    }
}
