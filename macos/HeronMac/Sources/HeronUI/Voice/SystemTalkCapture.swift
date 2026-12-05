import AVFoundation
import Foundation
import Speech

/// The Mac's microphone and on-device speech recognition.
/// Buffers live in the recognition request. Nothing is written to a file.
public final class SystemTalkCapture: TalkCapture, @unchecked Sendable {
    private let lock = NSLock()
    private var engine: AVAudioEngine?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?

    public init() {}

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
        let engine = AVAudioEngine()
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        // The buffer is appended to the in-memory request and then dropped. There is no file.
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
            request.append(buffer)
        }
        engine.prepare()
        try engine.start()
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
