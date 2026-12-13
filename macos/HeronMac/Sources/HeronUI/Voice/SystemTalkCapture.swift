import AVFoundation
import Foundation
import Speech

/// The Mac's microphone and on-device speech recognition.
/// Buffers live in the recognition request. Nothing is written to a file.
///
/// With a `SharedAudioEngine` the microphone is read on the engine Heron speaks on, with voice processing on, so
/// Heron's own voice is taken out of what Talk hears. Without one it has an engine of its own.
public final class SystemTalkCapture: TalkCapture, @unchecked Sendable {
    private let lock = NSLock()
    private let shared: SharedAudioEngine?
    private var engine: AVAudioEngine?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?

    public init(shared: SharedAudioEngine? = nil) { self.shared = shared }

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

    public func start(onUtterance: @escaping @Sendable (String) -> Void) throws {
        guard let recognizer = SFSpeechRecognizer(), recognizer.supportsOnDeviceRecognition else {
            throw VoiceSessionError.unavailable
        }
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = true
        // The buffer is appended to the in-memory request and then dropped. There is no file.
        var engine: AVAudioEngine?
        if let shared {
            try shared.startCapture { buffer in request.append(buffer) }
        } else {
            let own = AVAudioEngine()
            let input = own.inputNode
            let format = input.outputFormat(forBus: 0)
            input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
                request.append(buffer)
            }
            own.prepare()
            try own.start()
            engine = own
        }
        let task = recognizer.recognitionTask(with: request) { result, _ in
            guard let result, result.isFinal else { return }
            onUtterance(result.bestTranscription.formattedString)
        }
        lock.lock()
        self.engine = engine
        self.request = request
        self.task = task
        lock.unlock()
    }

    public func stop() {
        lock.lock()
        let engine = self.engine
        let request = self.request
        let task = self.task
        self.engine = nil
        self.request = nil
        self.task = nil
        lock.unlock()
        shared?.stopCapture()
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        request?.endAudio()
        task?.cancel()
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
