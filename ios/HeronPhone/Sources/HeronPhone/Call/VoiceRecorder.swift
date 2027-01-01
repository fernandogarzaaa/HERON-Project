import Foundation

/// The sound that is kept of one text read aloud: 24,000 samples a second, two bytes each, the low one first.
enum VoiceSamples {
    /// The computer takes thirty seconds and not a byte more.
    static let most = 24_000 * 2 * 30

    /// Adds what still fits, and says how loud that was. Nil when nothing did.
    static func add(_ samples: UnsafeBufferPointer<Int16>, to sound: inout Data) -> Float? {
        let fits = samples.prefix(max(0, most - sound.count) / 2)
        guard !fits.isEmpty else { return nil }
        var sum: Float = 0
        for sample in fits {
            let value = UInt16(bitPattern: sample), part = Float(sample) / 32_768
            sound.append(UInt8(value & 0xff))
            sound.append(UInt8(value >> 8))
            sum += part * part
        }
        return max(0, min(1, (10 * log10(sum / Float(fits.count) + 1e-9) + 50) / 35))
    }
}

#if os(iOS)
import AVFoundation

/// The sound of one text read aloud. It is not written to a file. The computer hears the words in it. The echo canceller of a
/// call is not used, because it changes how a voice sounds.
final class VoiceRecorder: @unchecked Sendable {
    enum End { case full, interrupted }

    private static let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 24_000, channels: 1, interleaved: true)!

    /// Guards everything the audio thread touches.
    private let lock = NSLock()
    private var sound = Data()
    private var converter: AVAudioConverter?
    private var loudness: Float = 0

    /// Touched only on the main thread.
    private var engine: AVAudioEngine?
    private var ended: (@MainActor (End) -> Void)?
    private var turn = 0
    private var watch: (any NSObjectProtocol)?

    /// How loud the last moment was, 0 to 1.
    var level: Float { lock.withLock { loudness } }

    /// `ended` is called once when the recording ends by itself: thirty seconds are full, or something else needs the sound.
    @MainActor private(set) var access: Task<Void, Never>?

    @MainActor
    func requestAccess(using ask: @escaping @MainActor () async throws -> Void = { try await PhoneCall.microphone() },
                       completion: @escaping @MainActor (Result<Void, Error>) -> Void) {
        access?.cancel()
        access = Task {
            guard !Task.isCancelled else { return }
            let result: Result<Void, Error>
            do { try await ask(); result = .success(()) } catch { result = .failure(error) }
            guard !Task.isCancelled else { return }
            access = nil
            completion(result)
        }
    }

    @MainActor
    func start(ended: @escaping @MainActor (End) -> Void) throws {
        stop()
        turn += 1
        self.ended = ended
        let current = turn, session = AVAudioSession.sharedInstance()
        let interrupted: @Sendable () -> Void = { [weak self] in DispatchQueue.main.async { self?.end(.interrupted, current) } }
        do {
            try AppSound.take(self, lost: interrupted, onlyIfFree: true) {
                try session.setCategory(.record, mode: .default)
                try session.setActive(true)
            }
            watch = NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification, object: session, queue: nil) { note in
                let kind = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt).flatMap(AVAudioSession.InterruptionType.init)
                if kind == .began { interrupted() }
            }
            let engine = AVAudioEngine(), format = engine.inputNode.outputFormat(forBus: 0)
            guard format.sampleRate > 0, format.channelCount > 0 else { throw CocoaError(.featureUnsupported) }
            engine.inputNode.installTap(onBus: 0, bufferSize: 2048, format: format) { [weak self] buffer, _ in
                guard let self, hear(buffer) else { return }
                DispatchQueue.main.async { self.end(.full, current) }
            }
            self.engine = engine
            engine.prepare()
            try engine.start()
        } catch {
            stop()
            throw error
        }
    }

    /// Stops, and gives what was recorded.
    @MainActor
    func finish() -> Data {
        closeMicrophone()
        let taken = lock.withLock { sound }
        stop()
        return taken
    }

    /// Stops and forgets.
    @MainActor
    func stop() {
        access?.cancel()
        access = nil
        ended = nil
        closeMicrophone()
        lock.withLock { (sound, converter, loudness) = (Data(), nil, 0) }
        AppSound.release(self)
    }

    @MainActor
    private func end(_ how: End, _ of: Int) {
        guard turn == of, let ended else { return }
        self.ended = nil
        ended(how)
    }

    private func closeMicrophone() {
        if let watch { NotificationCenter.default.removeObserver(watch) }
        watch = nil
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        engine = nil
    }

    /// Whether the recording is full now.
    private func hear(_ buffer: AVAudioPCMBuffer) -> Bool {
        lock.withLock {
            guard sound.count < VoiceSamples.most, let out = convert(buffer), let samples = out.int16ChannelData?[0],
                  let loud = VoiceSamples.add(UnsafeBufferPointer(start: samples, count: Int(out.frameLength)), to: &sound) else { return false }
            loudness = loud
            return sound.count >= VoiceSamples.most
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
