#if os(iOS)
import AVFoundation
import Speech

/// One text read aloud: its sound, and the words this phone hears in it. Neither is written to a file. The echo canceller of
/// a call is not used, because it changes how a voice sounds.
final class VoiceRecorder: @unchecked Sendable {
    /// `sound` is 16-bit little-endian samples, mono, 24,000 a second.
    struct Take: Sendable { let sound: Data; let heard: String }

    private static let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 24_000, channels: 1, interleaved: true)!
    /// The computer takes thirty seconds.
    private static let most = 24_000 * 2 * 30

    /// Guards everything the audio thread and the recognizer touch.
    private let lock = NSLock()
    private var sound = Data()
    private var converter: AVAudioConverter?
    private var loudness: Float = 0
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var words = (before: "", now: "")
    /// The recognizer has said its last word.
    private var isOver = true
    /// The microphone is on.
    private var isOpen = false
    private var turn = 0

    /// Touched only on the main thread.
    private var engine: AVAudioEngine?
    private var recognizer: SFSpeechRecognizer?
    private var task: SFSpeechRecognitionTask?

    /// How loud the last moment was, 0 to 1.
    var level: Float { lock.withLock { loudness } }
    var isFull: Bool { lock.withLock { sound.count >= Self.most } }

    @MainActor
    func start(_ recognizer: SFSpeechRecognizer) throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.record, mode: .default)
        try session.setActive(true)
        lock.withLock {
            (sound, converter, words, isOver, isOpen) = (Data(), nil, ("", ""), false, true)
        }
        self.recognizer = recognizer
        listen()
        let engine = AVAudioEngine(), format = engine.inputNode.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            stop()
            throw CocoaError(.featureUnsupported)
        }
        engine.inputNode.installTap(onBus: 0, bufferSize: 2048, format: format) { [weak self] buffer, _ in self?.hear(buffer) }
        self.engine = engine
        engine.prepare()
        do { try engine.start() } catch {
            stop()
            throw error
        }
    }

    /// Stops, and waits a moment for the last words.
    @MainActor
    func finish() async -> Take {
        closeMicrophone()
        lock.withLock { request }?.endAudio()
        for _ in 0..<30 where !lock.withLock({ isOver }) { try? await Task.sleep(for: .milliseconds(100)) }
        let take = lock.withLock { Take(sound: sound, heard: words.before + words.now) }
        stop()
        return take
    }

    /// Stops and forgets.
    @MainActor
    func stop() {
        closeMicrophone()
        lock.withLock {
            turn += 1
            (sound, request, isOver) = (Data(), nil, true)
        }
        task?.cancel()
        (task, recognizer) = (nil, nil)
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func closeMicrophone() {
        lock.withLock { isOpen = false }
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        engine = nil
    }

    private func listen() {
        let next = SFSpeechAudioBufferRecognitionRequest()
        next.requiresOnDeviceRecognition = true
        next.shouldReportPartialResults = true
        next.taskHint = .dictation
        let current = lock.withLock { () -> Int in
            turn += 1
            request = next
            return turn
        }
        task = recognizer?.recognitionTask(with: next) { [weak self] result, error in
            self?.heard(result?.bestTranscription.formattedString, isOver: result?.isFinal == true || error != nil, turn: current)
        }
    }

    private func heard(_ text: String?, isOver ends: Bool, turn heardIn: Int) {
        let goesOn = lock.withLock { () -> Bool in
            guard turn == heardIn else { return false }
            if let text, !text.isEmpty {
                // After a pause the recognizer may begin anew, and leave out what it said before.
                if text.count * 2 < words.now.count { words.before += words.now + " " }
                words.now = text
            }
            guard ends else { return false }
            words = (words.before + words.now + " ", "")
            isOver = !isOpen
            return isOpen
        }
        // It ended by itself, such as after a long pause, and the reading goes on.
        if goesOn { DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in self?.listenOn(after: heardIn) } }
    }

    private func listenOn(after old: Int) {
        if lock.withLock({ turn == old && isOpen }) { listen() }
    }

    private func hear(_ buffer: AVAudioPCMBuffer) {
        lock.withLock {
            request?.append(buffer)
            guard sound.count < Self.most, let out = convert(buffer), let samples = out.int16ChannelData?[0], out.frameLength > 0 else { return }
            var sum: Float = 0
            for i in 0..<Int(out.frameLength) {
                let value = UInt16(bitPattern: samples[i]), part = Float(samples[i]) / 32_768
                sound.append(UInt8(value & 0xff))
                sound.append(UInt8(value >> 8))
                sum += part * part
            }
            loudness = max(0, min(1, (10 * log10(sum / Float(out.frameLength) + 1e-9) + 50) / 35))
        }
    }

    private func convert(_ input: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        if converter?.inputFormat != input.format { converter = AVAudioConverter(from: input.format, to: Self.format) }
        let room = AVAudioFrameCount(Double(input.frameLength) * Self.format.sampleRate / input.format.sampleRate) + 64
        guard let converter, let output = AVAudioPCMBuffer(pcmFormat: Self.format, frameCapacity: room) else { return nil }
        var given = false
        var failure: NSError?
        let status = converter.convert(to: output, error: &failure) { _, state in
            state.pointee = given ? .noDataNow : .haveData
            defer { given = true }
            return given ? nil : input
        }
        return status == .error ? nil : output
    }
}
#endif
