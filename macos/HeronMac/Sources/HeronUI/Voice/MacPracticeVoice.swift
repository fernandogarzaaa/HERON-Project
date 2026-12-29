import Foundation
import HeronCore
import HeronPractice
import QuartzCore

@MainActor
final class MacPracticeVoice: PracticeVoice {
    private let voice: VoiceStore
    private let audio: AudioOut
    private var receive: (@MainActor (PracticeVoiceEvent) -> Void)?
    private var name = ""
    private var hearing = PracticeHearing.listening

    init(voice: VoiceStore, audio: AudioOut) {
        self.voice = voice
        self.audio = audio
    }

    func open(for person: PracticePerson, listening: PracticeListening = .init(), receive: @escaping @MainActor (PracticeVoiceEvent) -> Void) async throws {
        guard voice.canRehearse else { throw CoreError.failed("End Talk or your call before using the microphone here.") }
        self.receive = receive
        name = person.name
        hearing = .listening
        audio.beginPractice()
        guard await voice.openPractice(self, listening: listening) else {
            throw CoreError.failed(voice.block?.message ?? "The microphone didn’t open. You can practice in text.")
        }
    }

    var mouthLevel: Float {
        audio.mouth(at: CACurrentMediaTime())?.open ?? 0
    }

    func setMuted(_ on: Bool) {
        hearing = .listening
        voice.setMuted(on)
    }

    func speak(_ text: String, as person: PracticePerson) async throws {
        try await audio.rehearse(text, with: AgentVoice(engine: person.voiceEngine, voiceID: person.voiceID))
    }

    func stopSpeaking() { audio.stop() }

    func close() {
        guard receive != nil else { return }
        receive = nil
        audio.endPractice()
        voice.closePractice(self)
    }

    func lost(_ reason: String) {
        receive?(.lost(reason))
    }

    func hears(_ words: String) {
        guard !voice.isMuted, words.isEmpty || accepts(words) else { return }
        receive?(.partial(words))
    }

    func takes(_ phrase: HeardPhrase) {
        guard !voice.isMuted else { return }
        defer { hearing = .listening }
        guard accepts(phrase.words, startMs: phrase.startMs) else {
            receive?(.partial(""))
            return
        }
        if CallWords.hangsUp(phrase.words, agent: name) {
            receive?(.goodbye(phrase.words, cutIn: hearing == .interrupted, marks: phrase.marks))
        } else {
            receive?(.phrase(phrase.words, cutIn: hearing == .interrupted, marks: phrase.marks))
        }
    }

    private func accepts(_ words: String, startMs: Int64? = nil) -> Bool {
        let now = HostClock.nowMs()
        let playback: PracticeHearing.Playback
        if audio.isSpeaking || (startMs.map { $0 <= (audio.lastPlaybackEndMs ?? .min) } ?? false) {
            playback = .speaking
        } else {
            playback = audio.heronSpeaking(from: startMs ?? now, to: now) ? .justFinished : .quiet
        }
        switch hearing.consider(words, agent: name, playback: playback, over: audio.recentlySaid, echoCancelled: voice.echoProblem == nil) {
        case .ignore: return false
        case .interrupt: audio.stop()
        case .hear: break
        }
        return true
    }
}
