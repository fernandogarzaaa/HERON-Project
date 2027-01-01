import AVFoundation
import Foundation
import HeronCore

@MainActor
protocol LivePracticeAudio: AnyObject {
    var interruptionCount: Int { get }
    func requestPermission() async throws
    func open(interrupted: @escaping @MainActor @Sendable () -> Void) throws
    func read() throws -> Data
    func play(_ pcm: Data) throws
    func close()
}

enum LiveAudioError: Error {
    case microphone, lidShut, unavailable, format, overflow, stalled
}

final class RehearsalBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var converter: AVAudioConverter?
    private var bytes = Data()
    private var stopped = false
    private var failed = false
    private var quietFrames = 0

    var suppressOutput: Bool {
        lock.withLock { stopped || failed || quietFrames > 0 }
    }

    func close() {
        lock.withLock {
            stopped = true
            bytes.removeAll(keepingCapacity: false)
            converter = nil
        }
    }

    func read() throws -> Data {
        try lock.withLock {
            guard !stopped, !failed else { throw LiveAudioError.unavailable }
            defer { bytes = Data() }
            return bytes
        }
    }

    func capture(_ sound: AVAudioPCMBuffer) -> Bool {
        lock.withLock {
            guard !stopped, !failed, sound.frameLength > 0 else { return false }
            guard let input = OneChannel.of(sound) else {
                failed = true
                return false
            }
            guard input.format.sampleRate.isFinite, input.format.sampleRate >= 8000,
                  input.frameLength <= 24_000 else {
                failed = true
                return false
            }
            let target = SharedAudioEngine.playbackFormat
            if input.format == target, let samples = input.floatChannelData?[0] {
                return appendLocked(UnsafeBufferPointer(start: samples, count: Int(input.frameLength)))
            }
            if converter == nil { converter = AVAudioConverter(from: input.format, to: target) }
            let capacity = AVAudioFrameCount(Double(input.frameLength) * target.sampleRate / input.format.sampleRate) + 128
            guard let converter, converter.inputFormat == input.format,
                  let converted = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else {
                failed = true
                return false
            }
            var supplied = false
            var error: NSError?
            let status = converter.convert(to: converted, error: &error) { _, result in
                if supplied {
                    result.pointee = .noDataNow
                    return nil
                }
                supplied = true
                result.pointee = .haveData
                return input
            }
            guard status != .error, let data = converted.floatChannelData?[0] else {
                failed = true
                return false
            }
            return appendLocked(UnsafeBufferPointer(start: data, count: Int(converted.frameLength)))
        }
    }

    private func appendLocked(_ samples: UnsafeBufferPointer<Float>) -> Bool {
        guard !samples.isEmpty else { return false }
        guard bytes.count + samples.count * 2 <= 24_000 else {
            failed = true
            bytes.removeAll()
            return false
        }
        var power: Float = 0
        for sample in samples {
            guard sample.isFinite else {
                failed = true
                bytes.removeAll()
                return false
            }
            let bounded = min(1, max(-1, sample))
            let pcm = UInt16(bitPattern: Int16((bounded * 32_767).rounded()))
            bytes.append(UInt8(truncatingIfNeeded: pcm))
            bytes.append(UInt8(truncatingIfNeeded: pcm >> 8))
            power += bounded * bounded
        }
        let startedSpeaking = quietFrames == 0
        if power > Float(samples.count) * (0.035 * 0.035) {
            quietFrames = 4320
            return startedSpeaking
        }
        quietFrames = max(0, quietFrames - samples.count)
        return false
    }

    static func playback(_ data: Data) throws -> [Float] {
        guard data.count <= 48_000, data.count.isMultiple(of: 2) else { throw LiveAudioError.format }
        return data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) -> [Float] in
            stride(from: 0, to: bytes.count, by: 2).map { offset in
                Float(Int16(littleEndian: bytes.loadUnaligned(fromByteOffset: offset, as: Int16.self))) / 32_768
            }
        }
    }
}

@MainActor
final class SystemLivePracticeAudio: LivePracticeAudio {
    private let input = RehearsalBuffer()
    private var engine: AVAudioEngine?
    private var observer: NSObjectProtocol?
    private var player: AVAudioPlayerNode?
    private var queued = 0
    private var generation = 0
    private(set) var interruptionCount = 0

    func requestPermission() async throws {
        guard ProcessInfo.processInfo.environment["HERON_TEST_ISOLATION"] == nil else {
            throw LiveAudioError.unavailable
        }
        try SystemSideEffects.refuse("the live rehearsal microphone")
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: break
        case .notDetermined:
            guard await AVCaptureDevice.requestAccess(for: .audio) else { throw LiveAudioError.microphone }
        default: throw LiveAudioError.microphone
        }
        // Before the paid part begins: the partner would hear only silence.
        if SoundDevices.setup().choice(for: .conversation) == .lidShut { throw LiveAudioError.lidShut }
    }

    func open(interrupted: @escaping @MainActor @Sendable () -> Void) throws {
        try SystemSideEffects.refuse("the live rehearsal audio engine")
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized, engine == nil else {
            throw LiveAudioError.microphone
        }
        let engine = AVAudioEngine()
        let node = engine.inputNode
        try node.setVoiceProcessingEnabled(true)
        guard node.isVoiceProcessingEnabled else { throw LiveAudioError.unavailable }
        let format = try MicrophoneFormat.of(node)
        let speaker = AVAudioPlayerNode()
        engine.attach(speaker)
        engine.connect(speaker, to: engine.mainMixerNode, format: SharedAudioEngine.playbackFormat)
        let cut: @MainActor @Sendable () -> Void = { [weak self] in self?.cutPlayback() }
        node.installTap(onBus: 0, bufferSize: 1024, format: format) { [input] buffer, _ in
            if input.capture(buffer) { Task { @MainActor in cut() } }
        }
        self.engine = engine
        self.player = speaker
        observer = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange,
                                                            object: engine, queue: .main) { _ in
            Task { @MainActor in interrupted() }
        }
        do {
            engine.prepare()
            try engine.start()
            speaker.play()
        } catch {
            close()
            throw error
        }
    }

    func read() throws -> Data {
        guard engine?.isRunning == true, engine?.inputNode.isVoiceProcessingEnabled == true,
              AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
            throw LiveAudioError.unavailable
        }
        return try input.read()
    }

    private func cutPlayback() {
        guard queued > 0 else { return }
        interruptionCount += 1
        queued = 0
        generation += 1
        player?.stop()
    }

    func play(_ pcm: Data) throws {
        guard !pcm.isEmpty, !input.suppressOutput else { return }
        let samples = try RehearsalBuffer.playback(pcm)
        guard let player, engine?.isRunning == true, queued + samples.count <= 24_000,
              let buffer = AVAudioPCMBuffer(pcmFormat: SharedAudioEngine.playbackFormat,
                                            frameCapacity: AVAudioFrameCount(samples.count)),
              let channel = buffer.floatChannelData?[0] else { throw LiveAudioError.overflow }
        buffer.frameLength = buffer.frameCapacity
        samples.withUnsafeBufferPointer { source in
            if let base = source.baseAddress { channel.update(from: base, count: samples.count) }
        }
        let epoch = generation
        let frames = samples.count
        queued += frames
        player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.generation == epoch else { return }
                self.queued -= frames
            }
        }
        if !player.isPlaying { player.play() }
    }

    func close() {
        input.close()
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        generation += 1
        queued = 0
        player?.stop()
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        player = nil
        engine = nil
    }
}
