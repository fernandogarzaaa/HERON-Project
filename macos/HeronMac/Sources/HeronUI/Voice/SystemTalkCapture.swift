import AVFoundation
import Foundation
import HeronCore
import HeronPractice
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
        try start(onUtterance: onUtterance, onProblem: { _ in })
    }

    public func start(onUtterance: @escaping @Sendable (HeardPhrase) -> Void, onProblem: @escaping @Sendable (String) -> Void) throws {
        try startCall(practice: nil, onWords: { _ in }, onUtterance: onUtterance, onProblem: onProblem)
    }

    public func startCall(practice: PracticeListening?, onWords: @escaping @Sendable (String) -> Void, onUtterance: @escaping @Sendable (HeardPhrase) -> Void,
                          onProblem: @escaping @Sendable (String) -> Void) throws {
        guard let recognizer = SFSpeechRecognizer(), recognizer.supportsOnDeviceRecognition else {
            throw VoiceSessionError.unavailable
        }
        // One listener at a time: whatever was open closes first.
        if lock.withLock({ self.ears }) != nil { stop() }
        let ears = CallEars(recognizer: recognizer, practice: practice, onWords: onWords, onUtterance: onUtterance, onProblem: onProblem)
        let engine = try openMicrophone(onProblem: onProblem) { ears.hear($0) }
        ears.open()
        lock.withLock {
            self.engine = engine
            self.ears = ears
        }
    }

    public var level: Float { lock.withLock { ears }?.level ?? 0 }

    public func setMuted(_ on: Bool) { lock.withLock { ears }?.setMuted(on) }

    /// The microphone, on the engine Heron speaks on when there is one. Returns the engine that was opened just for it.
    private func openMicrophone(onProblem: @escaping @Sendable (String) -> Void,
                                _ deliver: @escaping @Sendable (AVAudioPCMBuffer) -> Void) throws -> AVAudioEngine? {
        if let shared {
            try shared.startCapture(session: .init(handler: deliver, onProblem: onProblem))
            return nil
        }
        try SystemSideEffects.refuse("the microphone")
        let own = AVAudioEngine()
        let input = own.inputNode
        input.installTap(onBus: 0, bufferSize: 1024, format: try MicrophoneFormat.of(input)) { buffer, _ in deliver(buffer) }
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
