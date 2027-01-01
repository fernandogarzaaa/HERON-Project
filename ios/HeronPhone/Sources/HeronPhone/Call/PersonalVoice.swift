#if os(iOS)
import AVFoundation

/// The owner's Personal Voice, which they make in the iPhone's Settings. iOS speaks with it here, and no app can record it.
/// So nothing of it goes to the computer, and a character's mouth can't follow it.
@MainActor
final class PersonalVoice: NSObject, AVSpeechSynthesizerDelegate {
    enum Access { case allowed, refused, unsupported }

    private let synthesizer = AVSpeechSynthesizer()
    private var done: CheckedContinuation<Void, Never>?

    override init() {
        super.init()
        synthesizer.delegate = self
        // On the call's own session, so its echo canceller hears it too.
        synthesizer.usesApplicationAudioSession = true
    }

    /// Asks the first time.
    static func access() async -> Access {
        let answer = await withCheckedContinuation { (done: CheckedContinuation<AVSpeechSynthesizer.PersonalVoiceAuthorizationStatus, Never>) in
            AVSpeechSynthesizer.requestPersonalVoiceAuthorization { done.resume(returning: $0) }
        }
        return answer == .authorized ? .allowed : answer == .unsupported ? .unsupported : .refused
    }

    /// Empty until the owner allowed it.
    static var all: [Voice] {
        AVSpeechSynthesisVoice.speechVoices().filter { $0.voiceTraits.contains(.isPersonalVoice) }.map { Voice(engine: Voice.personal, id: $0.identifier, name: $0.name, installed: true) }
    }

    static func isHere(_ id: String) -> Bool { all.contains { $0.id == id } }

    /// Returns when it was heard or was stopped.
    func say(_ text: String, _ id: String) async {
        stop()
        guard let voice = AVSpeechSynthesisVoice(identifier: id) else { return }
        let words = AVSpeechUtterance(string: text)
        words.voice = voice
        await withCheckedContinuation {
            done = $0
            synthesizer.speak(words)
        }
    }

    func stop() {
        if synthesizer.isSpeaking { synthesizer.stopSpeaking(at: .immediate) }
        finish()
    }

    private func finish() {
        done?.resume()
        done = nil
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) { Task { @MainActor in self.finish() } }
}
#endif
