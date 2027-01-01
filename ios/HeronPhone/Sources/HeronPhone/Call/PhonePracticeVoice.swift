#if os(iOS)
import Foundation
import HeronAvatar
import HeronPractice
import QuartzCore

enum PracticeInput: Sendable {
    case words(String)
    case phrase(HeardPhrase)
    case lost(String)
}

@MainActor
protocol PhonePracticeAudio: AnyObject {
    var playing: Bool { get }
    var mouthLevel: Float { get }
    var cancelsEcho: Bool { get }
    func open(listening: PracticeListening, check: @MainActor () throws -> Void, authorize: @MainActor () async throws -> Void,
              receive: @escaping @MainActor (PracticeInput) -> Void) async throws
    func play(_ samples: [Float]) async throws
    func setMuted(_ on: Bool)
    func stop()
    func close()
}

@MainActor
final class PhonePracticeVoice: PracticeVoice {
    private let check: @MainActor () throws -> Void
    private let authorize: @MainActor () async throws -> Void
    private let render: @MainActor (String, PracticePerson) async throws -> Data?
    private let local: @MainActor (String) async throws -> [Float]
    private let fallback: @MainActor (Bool) -> Void
    private var usingPhoneVoice = false
    private let makeAudio: @MainActor () -> any PhonePracticeAudio
    private var audio: (any PhonePracticeAudio)?
    private var recentlySaid: [String] = []
    private var playedUntil: Int64?
    private var hearing = PracticeHearing.listening
    private var turn = 0

    init(check: @escaping @MainActor () throws -> Void,
         authorize: @escaping @MainActor () async throws -> Void,
         render: @escaping @MainActor (String, PracticePerson) async throws -> Data?,
         local: @escaping @MainActor (String) async throws -> [Float] = { try await PhoneVoice.render($0) },
         fallback: @escaping @MainActor (Bool) -> Void = { _ in },
         makeAudio: @escaping @MainActor () -> any PhonePracticeAudio = { PracticeMicrophone() }) {
        self.check = check
        self.authorize = authorize
        self.render = render
        self.local = local
        self.fallback = fallback
        self.makeAudio = makeAudio
    }

    var mouthLevel: Float { audio?.mouthLevel ?? 0 }

    func open(for person: PracticePerson, listening: PracticeListening = .init(), receive: @escaping @MainActor (PracticeVoiceEvent) -> Void) async throws {
        close()
        try check()
        let source = makeAudio()
        audio = source
        // Permission and recognition callbacks may arrive after a different practice opens.
        let current: @MainActor () throws -> Void = { [weak self, weak source] in
            guard let self, let source, self.audio === source else { throw CancellationError() }
            try Task.checkCancellation()
            try self.check()
        }
        do {
            try await source.open(listening: listening, check: current, authorize: authorize) { [weak self, weak source] input in
                guard let self, let source, self.audio === source else { return }
                if case .lost(let reason) = input {
                    self.close()
                    return receive(.lost(reason))
                }
                guard self.hearing != .muted else { return }
                if let event = self.event(input, name: person.name, source: source) {
                    receive(event)
                } else if case .phrase = input {
                    // A delayed timestamp can identify an earlier partial as speaker echo.
                    receive(.partial(""))
                }
            }
            try current()
        } catch {
            if audio === source { close() } else { source.close() }
            throw error
        }
    }

    private func event(_ input: PracticeInput, name: String, source: any PhonePracticeAudio) -> PracticeVoiceEvent? {
        let words: String, final: Bool
        let playback: PracticeHearing.Playback
        var overlaps = source.playing
        switch input {
        case .words(let text):
            (words, final) = (text, false)
        case .phrase(let phrase):
            (words, final) = (phrase.words, true)
            if let start = phrase.startMs, let playedUntil, start <= playedUntil { overlaps = true }
        case .lost: return nil
        }
        defer { if final { hearing = .listening } }
        if overlaps { playback = .speaking }
        else if let playedUntil, HostClock.nowMs() - playedUntil <= PhraseEnd.pauseMs { playback = .justFinished }
        else { playback = .quiet }
        switch hearing.consider(words, agent: name, playback: playback, over: recentlySaid, echoCancelled: source.cancelsEcho) {
        case .ignore: return nil
        case .interrupt: stopSpeaking()
        case .hear: break
        }
        if case .phrase(let phrase) = input {
            if CallWords.hangsUp(words, agent: name) {
                return .goodbye(words, cutIn: hearing == .interrupted, marks: phrase.marks)
            }
            return .phrase(words, cutIn: hearing == .interrupted, marks: phrase.marks)
        }
        return .partial(words)
    }

    func setMuted(_ on: Bool) {
        hearing = on ? .muted : .listening
        audio?.setMuted(on)
    }

    func speak(_ text: String, as person: PracticePerson) async throws {
        guard let audio else { throw CancellationError() }
        let mine = turn
        for sentence in SentenceSplitter.split(SpokenText.plain(text)) {
            guard mine == turn, !Task.isCancelled else { return }
            var samples: [Float] = []
            if !usingPhoneVoice {
                let data = try await render(sentence, person)
                guard mine == turn, !Task.isCancelled else { return }
                if let data, data.count.isMultiple(of: 2) { samples = Spoken.samples(data) }
            }
            if samples.isEmpty {
                if !usingPhoneVoice {
                    usingPhoneVoice = true
                    fallback(true)
                }
                samples = try await local(sentence)
                guard mine == turn, !Task.isCancelled else { return }
                guard !samples.isEmpty else { throw LinkError.refused("This phone could not speak the reply. Read it on screen.") }
            }
            recentlySaid = recentlySaid.suffix(2) + [sentence]
            try await audio.play(samples)
            if mine == turn { playedUntil = HostClock.nowMs() }
        }
    }

    func stopSpeaking() {
        turn += 1
        audio?.stop()
    }

    func close() {
        turn += 1
        let old = audio
        audio = nil
        old?.close()
        if usingPhoneVoice {
            usingPhoneVoice = false
            fallback(false)
        }
        (recentlySaid, playedUntil, hearing) = ([], nil, .listening)
    }
}

@MainActor
final class PracticeMicrophone: PhonePracticeAudio {
    private let sound = CallSound()
    private var ears: CallEars?
    private var heard: (motion: SpeechMotion, from: CFTimeInterval)?
    private var turn = 0

    var playing: Bool { heard != nil }
    var mouthLevel: Float { heard.map { $0.motion.mouth(at: CACurrentMediaTime() - $0.from).open } ?? 0 }
    var cancelsEcho: Bool { sound.cancelsEcho }

    func open(listening: PracticeListening, check: @MainActor () throws -> Void, authorize: @MainActor () async throws -> Void,
              receive: @escaping @MainActor (PracticeInput) -> Void) async throws {
        guard AppSound.isFree else { throw LinkError.refused("Finish using audio, then try voice practice again.") }
        let recognizer = try await PhoneCall.recognizer()
        try check()
        try await authorize()
        try check()
        let ears = CallEars(recognizer: recognizer, practice: listening,
                            onWords: { text in Task { @MainActor in receive(.words(text)) } },
                            onUtterance: { phrase in Task { @MainActor in receive(.phrase(phrase)) } },
                            onProblem: { _ in Task { @MainActor in receive(.lost("Speech recognition stopped. Try text practice.")) } })
        try await sound.open(onlyIfFree: true, hear: { ears.hear($0) }) {
            Task { @MainActor in receive(.lost("The microphone closed because something else needed the sound.")) }
        }
        try check()
        self.ears = ears
        ears.open()
    }

    func play(_ samples: [Float]) async throws {
        let mine = turn
        let spoken = await Spoken.make(samples)
        guard mine == turn, !Task.isCancelled else { return }
        heard = (spoken.motion, CACurrentMediaTime() + sound.delay)
        await sound.play(spoken.samples)
        if mine == turn { heard = nil }
    }

    func setMuted(_ on: Bool) { ears?.setMuted(on) }

    func stop() {
        turn += 1
        heard = nil
        sound.silence()
    }

    func close() {
        stop()
        ears?.close()
        ears = nil
        sound.close()
    }
}
#endif
