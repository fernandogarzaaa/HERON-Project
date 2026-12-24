import AVFoundation
import Foundation
import HeronCore
import Speech

/// The Mac's microphone and on-device speech recognition.
/// Buffers live in the recognition request (`CallEars`). Nothing is written to a file.
///
/// With a `SharedAudioEngine` the microphone is read on the engine Heron speaks on, with voice processing on, so
/// Heron's own voice is taken out of what Talk hears. Without one it has an engine of its own.
public final class SystemTalkCapture: TalkCapture, @unchecked Sendable {
    private let lock = NSLock()
    private let shared: SharedAudioEngine?
    private var engine: AVAudioEngine?
    private var ears: CallEars?

    public init(shared: SharedAudioEngine? = nil) { self.shared = shared }

    public var echoCancellationProblem: String? { shared?.voiceProcessingProblem }

    public func prepare() async -> TalkReadiness {
        switch await Self.microphone() {
        case .denied: return .microphoneDenied
        case .granted: break
        }
        switch await Self.speech() {
        case .denied: return .speechDenied
        case .granted: break
        }
        guard SFSpeechRecognizer()?.supportsOnDeviceRecognition == true else { return .speechUnavailable }
        return .ready
    }

    public func start(onUtterance: @escaping @Sendable (HeardPhrase) -> Void) throws {
        try startCall(onWords: { _ in }, onUtterance: onUtterance, onProblem: { _ in })
    }

    public func startCall(onWords: @escaping @Sendable (String) -> Void, onUtterance: @escaping @Sendable (HeardPhrase) -> Void,
                          onProblem: @escaping @Sendable (String) -> Void) throws {
        guard let recognizer = SFSpeechRecognizer(), recognizer.supportsOnDeviceRecognition else {
            throw VoiceSessionError.unavailable
        }
        let ears = CallEars(recognizer: recognizer, onWords: onWords, onUtterance: onUtterance, onProblem: onProblem)
        let engine = try openMicrophone { ears.hear($0) }
        ears.open()
        lock.withLock {
            self.engine = engine
            self.ears = ears
        }
    }

    public var level: Float { lock.withLock { ears }?.level ?? 0 }

    public func setMuted(_ on: Bool) { lock.withLock { ears }?.setMuted(on) }

    /// The microphone, on the engine Heron speaks on when there is one. Returns the engine that was opened just for it.
    private func openMicrophone(_ deliver: @escaping @Sendable (AVAudioPCMBuffer) -> Void) throws -> AVAudioEngine? {
        if let shared {
            try shared.startCapture(deliver)
            return nil
        }
        try SystemSideEffects.refuse("the microphone")
        let own = AVAudioEngine()
        let input = own.inputNode
        input.installTap(onBus: 0, bufferSize: 1024, format: input.outputFormat(forBus: 0)) { buffer, _ in deliver(buffer) }
        own.prepare()
        try own.start()
        return own
    }

    public func stop() {
        let (engine, ears) = lock.withLock { () -> (AVAudioEngine?, CallEars?) in
            defer {
                self.engine = nil
                self.ears = nil
            }
            return (self.engine, self.ears)
        }
        shared?.stopCapture()
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        ears?.close()
    }

    private enum Answer { case granted, denied }

    private static func microphone() async -> Answer {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return .granted
        case .denied, .restricted: return .denied
        case .notDetermined:
            let ok = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
                AVCaptureDevice.requestAccess(for: .audio) { continuation.resume(returning: $0) }
            }
            return ok ? .granted : .denied
        @unknown default: return .denied
        }
    }

    private static func speech() async -> Answer {
        let status = await withCheckedContinuation { (continuation: CheckedContinuation<SFSpeechRecognizerAuthorizationStatus, Never>) in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
        }
        switch status {
        case .authorized: return .granted
        case .denied, .restricted, .notDetermined: return .denied
        @unknown default: return .denied
        }
    }
}

/// When the recognizer's audio began on the host clock. Segment timestamps count from the request's first buffer.
final class AudioStart: @unchecked Sendable {
    private let lock = NSLock()
    private var startMs: Int64?

    /// The first buffer arrives once it has been recorded, so its length is taken off.
    func mark(_ buffer: AVAudioPCMBuffer) {
        lock.withLock {
            guard startMs == nil else { return }
            let lengthMs = Int64(Double(buffer.frameLength) / max(buffer.format.sampleRate, 1) * 1_000)
            startMs = HostClock.nowMs() - lengthMs
        }
    }

    func hostMs(after offset: TimeInterval?) -> Int64? {
        guard let offset else { return nil }
        return lock.withLock { startMs.map { $0 + Int64(offset * 1_000) } }
    }
}
