import AVFoundation
import Foundation
import HeronCore
import os

/// The format a microphone delivers. With no input device it has no rate and no channels, and AVFoundation ends the app
/// when it is asked to listen to that.
enum MicrophoneFormat {
    static func of(_ input: AVAudioInputNode) throws -> AVAudioFormat {
        let format = input.outputFormat(forBus: 0)
        guard isUsable(sampleRate: format.sampleRate, channels: format.channelCount) else { throw VoiceSessionError.noMicrophone }
        return format
    }

    static func isUsable(sampleRate: Double, channels: AVAudioChannelCount) -> Bool { sampleRate > 0 && channels > 0 }
}

/// The app's one `AVAudioEngine`: Heron's voice plays on it, and Talk listens on it (agent-link.md §4).
///
/// In a conversation the input node runs Apple's voice processing, the echo canceller that knows what the output is
/// playing, so Heron's own voice is largely taken out of what the microphone hears. Voice processing also lowers other
/// apps' sound and turns the microphone on, so it is enabled only while a conversation is open: speaking alone (a voice
/// preview, a reply read aloud) never lights the microphone indicator, and hands-free listening reads the microphone
/// beside this engine, without it (`SoundSetup.choice`).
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
    /// The microphone when it is read beside the engine, what it was opened for, and who gets its sound.
    private var direct: (microphone: DirectMicrophone, use: MicrophoneUse, handler: @Sendable (AVAudioPCMBuffer) -> Void)?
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
    public var voiceProcessingProblem: String? {
        lifecycle.withLock { direct?.use == .conversation ? Self.headsetSpared : voiceProcessingError }
    }

    /// The reason while a conversation listens through the Mac's own microphone, to leave a headset at music quality.
    public static let headsetSpared = "your headset keeps its sound quality"

    // MARK: Playback

    public func startPlayback() throws {
        var dropped: [@Sendable (Bool) -> Void] = []
        defer { dropped.forEach { $0(false) } }
        try lifecycle.withLock {
            if headsetIsGone { dropped = takeOverFromDirectLocked() }
            try ensureRunningLocked()
        }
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

    /// Opens the microphone the way that suits `use` and disturbs other apps least. `handler` gets each buffer, on an audio
    /// thread. Throws `DeskCaptureError` when hands-free listening has no microphone it can open without disturbing them.
    public func startCapture(for use: MicrophoneUse = .conversation, _ handler: @escaping @Sendable (AVAudioPCMBuffer) -> Void) throws {
        try SystemSideEffects.refuse("the microphone")
        let choice = SoundDevices.setup().choice(for: use)
        lifecycle.lock()
        closeDirectLocked()
        var dropped = capture == nil ? [] : tearDownLocked()
        capture = nil
        do {
            switch choice {
            case .echoCancelled: break
            case .unavailable: throw DeskCaptureError("Only a wireless microphone is available, and using it would lower the sound quality of your other apps.")
            case .direct(let device):
                let heard = self.heard
                let microphone = try DirectMicrophone(device: device) { buffer in
                    handler(buffer)
                    Self.keep(buffer, in: heard)
                }
                direct = (microphone, use, handler)
                lifecycle.unlock()
                dropped.forEach { $0(false) }
                return
            }
        } catch {
            // A conversation the owner asked for still opens, on the engine.
            if use == .desk {
                lifecycle.unlock()
                dropped.forEach { $0(false) }
                throw error
            }
        }
        dropped += tearDownLocked()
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
            closeDirectLocked()
            // Read beside the engine, the microphone leaves what the engine is playing alone.
            guard capture != nil else { return [] }
            capture = nil
            return tearDownLocked()
        }
        dropped.forEach { $0(false) }
    }

    /// The Mac's sound devices changed so that the open hands-free microphone is no longer the one to use.
    public var deskMicrophoneIsStale: Bool {
        guard let direct = lifecycle.withLock({ direct }), direct.use == .desk else { return false }
        return !direct.microphone.isUnchanged || SoundDevices.setup().choice(for: .desk) != .direct(direct.microphone.device)
    }

    /// A conversation reads the Mac's own microphone to spare a headset that is no longer there. Heron would now come out of
    /// the speakers, right beside that microphone, so the echo canceller is needed.
    private var headsetIsGone: Bool {
        direct?.use == .conversation && !SoundDevices.setup().chosenDisturbs
    }

    /// Moves an open conversation from the microphone beside the engine onto the engine, which the caller starts.
    private func takeOverFromDirectLocked() -> [@Sendable (Bool) -> Void] {
        guard let handler = direct?.handler else { return [] }
        closeDirectLocked()
        let dropped = tearDownLocked()
        capture = handler
        return dropped
    }

    private func closeDirectLocked() {
        direct?.microphone.close()
        direct = nil
    }

    private static func keep(_ buffer: AVAudioPCMBuffer, in heard: VoiceRing) {
        guard let channel = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return }
        heard.append(Array(UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength))),
                     sampleRate: buffer.format.sampleRate, atMs: HostClock.nowMs())
    }

    // MARK: Engine (call with `lifecycle` held)

    private func ensureRunningLocked() throws {
        try SystemSideEffects.refuse("the shared audio engine")
        if engine == nil { try buildLocked() }
        guard let engine, let player else { return }
        if !engine.isRunning {
            engine.prepare()
            try engine.start()
        }
        if !player.isPlaying { player.play() }
    }

    private func buildLocked() throws {
        let engine = AVAudioEngine()
        voiceProcessingError = nil
        if let handler = capture {
            // Voice processing first: it decides the input and output formats the rest is connected with.
            do {
                try engine.inputNode.setVoiceProcessingEnabled(true)
                // By default macOS turns other apps far down. This is the least it can be told to.
                engine.inputNode.voiceProcessingOtherAudioDuckingConfiguration =
                    AVAudioVoiceProcessingOtherAudioDuckingConfiguration(enableAdvancedDucking: false, duckingLevel: .min)
            } catch {
                voiceProcessingError = error.localizedDescription
                Self.logger.error("Voice processing did not turn on, so Talk hears Heron without echo cancelling: \(error.localizedDescription, privacy: .public)")
            }
            let input = engine.inputNode
            let heard = self.heard
            let format = try MicrophoneFormat.of(input)
            input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
                handler(buffer)
                Self.keep(buffer, in: heard)
            }
            tapped = true
        }
        let player = AVAudioPlayerNode()
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: Self.playbackFormat)
        self.engine = engine
        self.player = player
        guard capture != nil || direct?.use == .conversation else { return }
        // Posted on a thread of AVFoundation's, which must not be the one that rebuilds the engine.
        let id = ObjectIdentifier(engine)
        deviceWatch = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil) { [weak self] _ in
            DispatchQueue.global(qos: .userInitiated).async { self?.deviceChanged(under: id) }
        }
    }

    /// A new input or output device stops the engine. Without a fresh one a call would go deaf and mute.
    private func deviceChanged(under old: ObjectIdentifier) {
        let dropped = lifecycle.withLock { () -> [@Sendable (Bool) -> Void] in
            guard capture != nil || direct?.use == .conversation, let engine, ObjectIdentifier(engine) == old, !engine.isRunning else { return [] }
            let now = HostClock.nowMs()
            rebuiltAtMs = rebuiltAtMs.filter { now - $0 < 10_000 }
            guard rebuiltAtMs.count < 3 else {
                Self.logger.error("The sound device keeps changing, so the microphone stays closed until listening starts again")
                return []
            }
            rebuiltAtMs.append(now)
            let dropped = headsetIsGone ? takeOverFromDirectLocked() : tearDownLocked()
            do {
                try ensureRunningLocked()
            } catch {
                // Without a microphone there is nothing to listen with, and Heron can still speak.
                if error as? VoiceSessionError == .noMicrophone { capture = nil }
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
                DispatchQueue.main.async { collector.speak(text, with: AVSpeechSynthesizer()) }
            }
        } onCancel: {
            collector.cancel()
        }
    }
}
