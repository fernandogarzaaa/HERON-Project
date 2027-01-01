#if os(iOS)
import AVFoundation
import HeronAvatar

/// A sentence as sound, and what a mouth does while it is said.
struct Spoken: Sendable {
    let samples: [Float]
    let motion: SpeechMotion

    /// The computer's sound: signed 16-bit little-endian, mono, 24,000 a second.
    static func samples(_ data: Data) -> [Float] {
        let bytes = [UInt8](data)
        return stride(from: 0, to: bytes.count - 1, by: 2).map { Float(Int16(bitPattern: UInt16(bytes[$0]) | UInt16(bytes[$0 + 1]) << 8)) / 32_768 }
    }

    /// Worked out away from the main thread, before the sentence plays.
    static func make(_ samples: [Float]) async -> Spoken {
        await Task.detached(priority: .userInitiated) { Spoken(samples: samples, motion: SpeechMotion(samples: samples, rate: 24_000)) }.value
    }
}

/// The phone's microphone and speaker on a call, on one engine, so the echo canceller takes the agent's voice out of what is
/// heard. Nothing is written to a file.
final class CallSound: @unchecked Sendable {
    private static let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 24_000, channels: 1, interleaved: false)!

    /// Everything below is touched only on this queue.
    private let queue: DispatchQueue
    private var engine: AVAudioEngine?
    private var player: AVAudioPlayerNode?
    private var hear: (@Sendable (AVAudioPCMBuffer) -> Void)?
    private var lost: (@Sendable () -> Void)?
    private var watches: [any NSObjectProtocol] = []
    private var rebuilds = 0
    private var cancels = false

    /// Whether the agent's own voice is taken out of what the microphone hears.
    init(queue: DispatchQueue = DispatchQueue(label: "app.heron.call.sound")) {
        self.queue = queue
    }

    var cancelsEcho: Bool { queue.sync { cancels } }
    /// From playing a sound to hearing it. Wireless headphones take a noticeable moment.
    var delay: TimeInterval { queue.sync { engine?.outputNode.presentationLatency ?? 0 } }

    /// Opens speaker and microphone. `hear` gets each buffer on an audio thread. `lost` is called when the call can't go on,
    /// such as when the phone rings or something else in the app takes the sound.
    @MainActor
    func open(onlyIfFree: Bool = false, hear: (@Sendable (AVAudioPCMBuffer) -> Void)?, lost: @escaping @Sendable () -> Void) async throws {
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
            queue.async { [self] in
                do {
                    let session = AVAudioSession.sharedInstance()
                    try AppSound.take(self, lost: lost, onlyIfFree: onlyIfFree) {
                        if hear == nil {
                            try session.setCategory(.playback, mode: .spokenAudio)
                        } else {
                            try session.setCategory(.playAndRecord, mode: .voiceChat, options: [.defaultToSpeaker, .allowBluetoothHFP])
                        }
                        try session.setActive(true)
                    }
                    (self.hear, self.lost, rebuilds) = (hear, lost, 0)
                    try build()
                    watch(AVAudioSession.interruptionNotification, session) { note in
                        let kind = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt).flatMap(AVAudioSession.InterruptionType.init)
                        if kind == .began { lost() }
                    }
                    done.resume()
                } catch {
                    tearDown()
                    AppSound.release(self)
                    done.resume(throwing: error)
                }
            }
        }
    }

    func close() {
        queue.async { [self] in
            tearDown()
            (hear, lost) = (nil, nil)
            AppSound.release(self)
        }
    }

    /// Plays, and returns when it was heard or was stopped.
    func play(_ samples: [Float]) async {
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            queue.async { [self] in
                guard let player, engine?.isRunning == true, !samples.isEmpty,
                      let buffer = AVAudioPCMBuffer(pcmFormat: Self.format, frameCapacity: AVAudioFrameCount(samples.count)), let channel = buffer.floatChannelData?[0] else { return done.resume() }
                buffer.frameLength = AVAudioFrameCount(samples.count)
                samples.withUnsafeBufferPointer { if let from = $0.baseAddress { channel.update(from: from, count: samples.count) } }
                // Stopping the player answers this too.
                player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { _ in done.resume() }
                if !player.isPlaying { player.play() }
            }
        }
    }

    func silence() { queue.async { [self] in player?.stop() } }

    // MARK: On the queue

    private func watch(_ name: Notification.Name, _ from: AnyObject, _ then: @escaping @Sendable (Notification) -> Void) {
        watches.append(NotificationCenter.default.addObserver(forName: name, object: from, queue: nil, using: then))
    }

    private func build() throws {
        let engine = AVAudioEngine(), player = AVAudioPlayerNode()
        if let hear {
            // First, because it decides the formats that the rest is connected with.
            cancels = (try? engine.inputNode.setVoiceProcessingEnabled(true)) != nil
            // There is no microphone for a moment while headphones leave, and a tap on nothing would end the app.
            let format = engine.inputNode.outputFormat(forBus: 0)
            guard format.sampleRate > 0, format.channelCount > 0 else { throw CocoaError(.featureUnsupported) }
            engine.inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in hear(buffer) }
        }
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: Self.format)
        (self.engine, self.player) = (engine, player)
        engine.prepare()
        try engine.start()
        let id = ObjectIdentifier(engine)
        watch(.AVAudioEngineConfigurationChange, engine) { [weak self] _ in self?.queue.async { self?.changed(id) } }
    }

    /// Headphones came or went, which stops the engine. Without a new one the call would go deaf and mute.
    private func changed(_ old: ObjectIdentifier) {
        guard let engine, ObjectIdentifier(engine) == old, !engine.isRunning else { return }
        let tell = lost
        rebuilds += 1
        stopEngine()
        guard rebuilds < 12, (try? build()) != nil else {
            tell?()
            return
        }
    }

    private func stopEngine() {
        player?.stop()
        if hear != nil { engine?.inputNode.removeTap(onBus: 0) }
        engine?.stop()
        (engine, player, cancels) = (nil, nil, false)
    }

    private func tearDown() {
        for one in watches { NotificationCenter.default.removeObserver(one) }
        watches = []
        stopEngine()
    }
}

/// The phone's own voice as samples, for when the computer can't speak.
enum PhoneVoice {
    /// The best voice on this phone for its language. The one iOS picks by itself is the smallest, and sounds like a machine.
    private static var best: AVSpeechSynthesisVoice? {
        let code = AVSpeechSynthesisVoice.currentLanguageCode()
        let usual = AVSpeechSynthesisVoice(language: code)
        let better = AVSpeechSynthesisVoice.speechVoices().filter { $0.language == code && $0.quality.rawValue > usual?.quality.rawValue ?? 0 && $0.voiceTraits.isEmpty }
        return better.max { $0.quality.rawValue < $1.quality.rawValue } ?? usual
    }

    static func render(_ text: String) async throws -> [Float] {
        let collector = SpeechCollector()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { done in
                collector.begin(done)
                DispatchQueue.main.async { collector.speak(text, with: AVSpeechSynthesizer(), voice: best) }
            }
        } onCancel: { collector.cancel() }
    }
}
#endif
