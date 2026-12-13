import AVFoundation
import Foundation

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

    private let lock = NSLock()
    private var engine: AVAudioEngine?
    private var player: AVAudioPlayerNode?
    private var tapped = false
    private var capture: (@Sendable (AVAudioPCMBuffer) -> Void)?
    private var pending: [UInt64: @Sendable (Bool) -> Void] = [:]
    private var lastTicket: UInt64 = 0

    public init() {}

    // MARK: Playback

    public func startPlayback() throws {
        lock.lock()
        defer { lock.unlock() }
        try ensureRunningLocked()
    }

    public func schedule(_ samples: [Float], finished: @escaping @Sendable (Bool) -> Void) {
        lock.lock()
        guard let player, !samples.isEmpty,
              let buffer = AVAudioPCMBuffer(pcmFormat: Self.playbackFormat, frameCapacity: AVAudioFrameCount(samples.count)),
              let channel = buffer.floatChannelData?[0] else {
            lock.unlock()
            finished(false)
            return
        }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { source in
            if let base = source.baseAddress { channel.update(from: base, count: samples.count) }
        }
        lastTicket += 1
        let ticket = lastTicket
        pending[ticket] = finished
        lock.unlock()
        player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            self?.complete(ticket, played: true)
        }
    }

    /// Drops what is queued and answers every unfinished `schedule` with false.
    public func stopPlayback() {
        lock.lock()
        let player = self.player
        let dropped = Array(pending.values)
        pending.removeAll()
        lock.unlock()
        player?.stop()
        dropped.forEach { $0(false) }
    }

    /// Nothing more to play. With no capture open, the engine lets go of the speaker.
    public func idle() {
        lock.lock()
        let dropped = capture == nil ? tearDownLocked() : []
        lock.unlock()
        dropped.forEach { $0(false) }
    }

    // MARK: Capture

    /// Opens the microphone on this engine with voice processing on. `handler` gets each buffer, on an audio thread.
    public func startCapture(_ handler: @escaping @Sendable (AVAudioPCMBuffer) -> Void) throws {
        lock.lock()
        let dropped = tearDownLocked()
        capture = handler
        do {
            try ensureRunningLocked()
        } catch {
            capture = nil
            _ = tearDownLocked()
            lock.unlock()
            dropped.forEach { $0(false) }
            throw error
        }
        lock.unlock()
        dropped.forEach { $0(false) }
    }

    public func stopCapture() {
        lock.lock()
        capture = nil
        let dropped = tearDownLocked()
        lock.unlock()
        dropped.forEach { $0(false) }
    }

    // MARK: Engine (call with the lock held)

    private func ensureRunningLocked() throws {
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
        if let handler = capture {
            // Voice processing first: it decides the input and output formats the rest is connected with.
            try? engine.inputNode.setVoiceProcessingEnabled(true)
            let input = engine.inputNode
            input.installTap(onBus: 0, bufferSize: 1024, format: input.outputFormat(forBus: 0)) { buffer, _ in handler(buffer) }
            tapped = true
        }
        let player = AVAudioPlayerNode()
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: Self.playbackFormat)
        self.engine = engine
        self.player = player
    }

    /// Stops and forgets the engine. Returns what was waiting on it, to be answered false outside the lock.
    private func tearDownLocked() -> [@Sendable (Bool) -> Void] {
        if let engine {
            if tapped { engine.inputNode.removeTap(onBus: 0) }
            player?.stop()
            engine.stop()
        }
        engine = nil
        player = nil
        tapped = false
        let dropped = Array(pending.values)
        pending.removeAll()
        return dropped
    }

    private func complete(_ ticket: UInt64, played: Bool) {
        lock.lock()
        let finished = pending.removeValue(forKey: ticket)
        lock.unlock()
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
}

/// The Mac's voice, rendered with `AVSpeechSynthesizer.write` into samples at 24 kHz. They are played by the shared
/// engine, so the echo canceller and the playback spans cover the Mac's voice as they do Kokoro's.
public final class SystemVoiceRenderer: SystemVoiceRendering, @unchecked Sendable {
    public init() {}

    public func render(_ text: String) async throws -> [Float] {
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

/// Collects the buffers one `AVSpeechSynthesizer.write` call produces, as 24 kHz mono samples. The last buffer it
/// delivers is empty.
private final class SpeechCollector: @unchecked Sendable {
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
