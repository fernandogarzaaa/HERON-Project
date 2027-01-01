#if os(iOS)
import AVFoundation
import HeronAvatar
import Observation
import QuartzCore
import Speech

/// A voice call with one agent. The microphone stays open from the first word to the last: the owner speaks, the agent answers
/// out loud, and speaking over it stops it. Words are recognized on this phone, and only the words go to the computer, which
/// treats them as it treats Talk: nothing said here approves anything.
@MainActor
@Observable
final class PhoneCall: AvatarVoice {
    enum Phase: Equatable { case connecting, listening, hearing, thinking, speaking, muted }

    struct Line: Identifiable, Equatable {
        let id: Int
        let mine: Bool
        var text: String
    }

    private(set) var isOn = false
    private(set) var isConnecting = false
    /// The call goes on in the corner while the owner looks at something else.
    var isSmall = false
    /// Nobody looks at the app, so what matters is said.
    @ObservationIgnored var isOutOfSight = false
    private(set) var agent = "heron"
    private(set) var startedAt = Date.now
    /// The phrase the owner is saying now.
    private(set) var hearing = ""
    private(set) var lines: [Line] = []
    private(set) var isMuted = false
    /// The computer takes what is said here as the owner's words.
    private(set) var knowsOwner = false
    /// What the agent shows now. The conversation keeps it.
    var card: CallCard?
    /// The app is on a car's screen, so the owner is taken to be driving: nothing asks them to look at the phone.
    var isInCar = false { didSet { if isInCar { forgetOwner() } } }
    /// Why the call doesn't go as it should, or why it ended by itself.
    var note: String?
    /// The agent waits for a yes, which only the screen can give.
    var onAsk: ((String) -> Void)?

    /// A call nobody speaks on for this many minutes hangs up. A car's microphone is for talking only.
    private var quiet: Int { isInCar ? 1 : 5 }

    /// `personal` is spoken by iOS itself: no app gets the sound of a Personal Voice.
    private struct Piece { let text: String; let personal: String?; let sound: Task<Spoken?, Never> }
    struct Off: LocalizedError { var errorDescription: String? }

    @ObservationIgnored private let model: PhoneModel
    @ObservationIgnored private let sound = CallSound()
    @ObservationIgnored private let personal = PersonalVoice()
    @ObservationIgnored private var ears: CallEars?
    @ObservationIgnored private var session: String?
    /// Goes with each phrase while the call can show that its owner holds it.
    @ObservationIgnored private var pass: (word: String, line: any HeronLink)?
    @ObservationIgnored private var nextLine = 0
    /// Bumped when what is being said is cut off.
    @ObservationIgnored private var turn = 0
    @ObservationIgnored private var queue: [Piece] = []
    @ObservationIgnored private var speaking: Task<Void, Never>?
    private var isSpeaking = false
    private var isAsking = false
    @ObservationIgnored private var asking: Task<Void, Never>?
    /// The sentence being heard, and when its sound began.
    @ObservationIgnored private var heard: (motion: SpeechMotion, from: CFTimeInterval)?
    /// iOS is saying a sentence in the owner's Personal Voice, whose sound the app never gets.
    @ObservationIgnored private var isSpeakingUnheard = false
    @ObservationIgnored private var recentlySaid: [String] = []
    /// When the voice last went quiet, on the host clock.
    @ObservationIgnored private var voiceEndedMs: Int64?
    /// The phrase under way silenced the voice, so it is the owner's.
    @ObservationIgnored private var isCutting = false
    @ObservationIgnored private var hasAnswered = false
    /// The owner talked over the last answer. It goes with their next phrase.
    @ObservationIgnored private var cutIn = false
    /// Ended while it was still connecting.
    @ObservationIgnored private var isGivenUp = false
    @ObservationIgnored private var lastSound = Date.now
    @ObservationIgnored private var watch: Task<Void, Never>?

    @ObservationIgnored private let recognizer: @MainActor () async throws -> SFSpeechRecognizer

    init(_ model: PhoneModel, recognizer: @escaping @MainActor () async throws -> SFSpeechRecognizer = { try await PhoneCall.recognizer() }) {
        (self.model, self.recognizer) = (model, recognizer)
    }

    var name: String { model.name(of: agent) }

    var phase: Phase {
        if isConnecting { return .connecting }
        if isSpeaking { return .speaking }
        if !hearing.isEmpty { return .hearing }
        if isAsking { return .thinking }
        return isMuted ? .muted : .listening
    }

    // MARK: What the avatar follows

    func mouth(at time: CFTimeInterval) -> AvatarMouth? { isSpeakingUnheard ? Self.talking(at: time) : heard.map { $0.motion.mouth(at: time - $0.from) } }

    /// A mouth that only talks, for a voice it can't follow: the movement `characters.js` makes when it is given none.
    static func talking(at time: CFTimeInterval) -> AvatarMouth {
        AvatarMouth(open: Float(0.75 * abs(sin(time * 9) * sin(time * 3.7))), wide: Float(0.4 * sin(time * 5.3)),
                    stress: Float(pow(max(0, sin(time * 2.6)), 6)))
    }

    var ownerLevel: Float? { isOn ? ears?.level : nil }

    // MARK: The call

    /// `opening` is what the agent says first when it was the one who called.
    // In small steps on purpose: Swift 6.4's optimizer stops on them in one function.
    func start(_ agent: String, opening: String? = nil) async {
        guard !model.isPracticing else { return note = "End practice first, then start a call." }
        guard !isOn, !isConnecting, model.mayTalk() else { return }
        clear(for: agent)
        await know()
        // No call came of it, such as when the microphone is off.
        defer { if !isOn { forgetOwner() } }
        // Hung up, or practice began, while Face ID was on the screen.
        guard !isGivenUp, !model.isPracticing else { return isConnecting = false }
        let isOpen = await openSound()
        isConnecting = false
        if isOpen, isGivenUp || model.isPracticing { closeSound() } else if isOpen { begin(opening) }
    }

    private func clear(for agent: String) {
        self.agent = agent
        (isConnecting, isSmall, isMuted, hasAnswered, cutIn) = (true, false, false, false, false)
        isGivenUp = false
        (voiceEndedMs, isCutting) = (nil, false)
        (note, session, hearing, card) = (nil, nil, "", nil)
        lines = []
        forgetOwner()
    }

    // MARK: Who speaks

    /// One look at the phone before the call begins. Without it the computer hears a voice it can't place.
    private func know() async {
        guard !isInCar, let line = model.line, let given = await model.proveCall() else { return }
        pass = (given, line)
        // A call given up meanwhile, or taken into the car, has no use for it.
        if isGivenUp || isInCar { forgetOwner() } else { knowsOwner = true }
    }

    /// From here on the call can't show who speaks: it ended, it went on out of sight or with the phone locked, or in the car.
    func forgetOwner() {
        knowsOwner = false
        guard let old = pass else { return }
        pass = nil
        Task { try? await old.line.endCall(old.word) }
    }

    /// False when there will be no call. `note` then says why.
    private func openSound() async -> Bool {
        do {
            try await listen()
            return true
        } catch {
            if isGivenUp || model.isPracticing {
                sound.close()
                return false
            }
            // The demo has nothing to hear, so it also shows a call on a phone that can't.
            if model.isDemo, await openSilently() { return true }
            sound.close()
            note = (error as? Off)?.errorDescription ?? "The microphone could not be opened. Try again."
            return false
        }
    }

    private func openSilently() async -> Bool {
        do {
            try await sound.open(hear: nil) { }
            return true
        } catch { return false }
    }

    private func begin(_ opening: String?) {
        (isOn, startedAt, lastSound) = (true, .now, .now)
        watch = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(10))
                guard !Task.isCancelled else { return }
                self?.endIfQuiet()
            }
        }
        let hello = opening.flatMap { $0.isEmpty ? nil : $0 }
        // It also stays on screen, because it is longer than a hello.
        if let hello { _ = add(hello, mine: false) }
        say(hello ?? "Hi, it's \(name). I'm listening.")
        // Nothing can be heard in the demo here, so it goes on with something said for you.
        if ears == nil { takes(HeardPhrase(words: "What are you working on?")) }
    }

    /// Opens the microphone and the ears.
    private func listen() async throws {
        let recognizer = try await recognizer()
        guard !isGivenUp, !model.isPracticing else { throw CancellationError() }
        let ears = CallEars(recognizer: recognizer,
                            onWords: { [weak self] words in Task { @MainActor in self?.hears(words) } },
                            onUtterance: { [weak self] phrase in Task { @MainActor in self?.takes(phrase) } },
                            onProblem: { [weak self] why in Task { @MainActor in self?.note = why } })
        try await sound.open(hear: { ears.hear($0) }) { [weak self] in Task { @MainActor in self?.end("Your call ended because something else needed the sound.") } }
        ears.open()
        self.ears = ears
    }

    /// Ends the call and the talking. Work the agent was asked to do goes on in its conversation.
    func hangUp() { end(nil) }

    func end(_ why: String?) {
        if isConnecting { (isGivenUp, note) = (true, why) }
        forgetOwner()
        guard isOn else { return }
        (isOn, isSmall, note, hearing) = (false, false, why, "")
        watch?.cancel()
        asking?.cancel()
        (asking, isAsking) = (nil, false)
        hush()
        closeSound()
    }

    private func closeSound() {
        ears?.close()
        ears = nil
        sound.close()
    }

    func setMuted(_ on: Bool) {
        isMuted = on
        ears?.setMuted(on)
        hearing = ""
    }

    private func endIfQuiet() {
        if isSpeaking || isAsking { lastSound = .now }
        if Date.now.timeIntervalSince(lastSound) >= Double(quiet) * 60 { end("Your call ended because nobody spoke for \(isInCar ? "a minute" : "five minutes").") }
    }

    /// Asks for the microphone.
    static func microphone() async throws {
        #if targetEnvironment(simulator)
        // Its microphone is the Mac's, and without the Mac's own permission opening it ends the app.
        throw Off(errorDescription: "The simulator has no microphone. Use a real iPhone.")
        #else
        guard await AVAudioApplication.requestRecordPermission() else { throw Off(errorDescription: "\(AppName.text) can't use the microphone. Turn it on in the Settings app, under \(AppName.text).") }
        #endif
    }

    /// Turns speech into words on this phone, in the phone's own language. Asks for what it needs.
    // Inlined, it crashes the optimizer of Swift 6.4.4 in a Release build for the simulator.
    @inline(never)
    static func recognizer() async throws -> SFSpeechRecognizer {
        try await microphone()
        let answer = await withCheckedContinuation { (done: CheckedContinuation<SFSpeechRecognizerAuthorizationStatus, Never>) in SFSpeechRecognizer.requestAuthorization { done.resume(returning: $0) } }
        guard answer == .authorized else { throw Off(errorDescription: "\(AppName.text) can't turn speech into words. Turn on Speech Recognition in the Settings app, under \(AppName.text).") }
        guard let made = SFSpeechRecognizer(), made.supportsOnDeviceRecognition else { throw Off(errorDescription: "This phone can't recognize speech in your language by itself, so this doesn't work here.") }
        return made
    }

    // MARK: Hearing

    /// The phrase under way grew. Real words over the agent's voice silence it at once.
    private func hears(_ words: String) {
        guard isOn else { return }
        if words.isEmpty { isCutting = false } else { lastSound = .now }
        if isSpeaking {
            // Its own voice and a "yeah" are not shown as something the owner said.
            guard cuts(words) else {
                hearing = ""
                return
            }
            (cutIn, isCutting, hearing) = (hasAnswered, true, words)
            hush()
            return
        }
        // Only the caption, so the full second counts with the echo canceller too.
        let isEcho = !isCutting && CallWords.isEcho(words, of: recentlySaid, beganMs: HostClock.nowMs(), voiceEndedMs: voiceEndedMs, echoCancelled: false)
        hearing = isEcho ? "" : words
    }

    private func cuts(_ words: String) -> Bool { CallWords.interrupt(words, over: recentlySaid, echoCancelled: sound.cancelsEcho) }

    private func takes(_ phrase: HeardPhrase) {
        guard isOn else { return }
        (lastSound, hearing) = (.now, "")
        let words = phrase.words
        let didCut = isCutting
        isCutting = false
        if CallWords.hangsUp(words, agent: name) { return hangUp() }
        if isSpeaking {
            guard cuts(words) else { return }
            hush()
        } else if !didCut, CallWords.isEcho(words, of: recentlySaid, beganMs: phrase.startMs ?? HostClock.nowMs(), voiceEndedMs: voiceEndedMs, echoCancelled: sound.cancelsEcho) {
            return
        }
        if CallWords.stops.contains(CallWords.tokens(words).joined(separator: " ")), cutIn || isAsking {
            cutIn = false
            return stopAnswer()
        }
        // A yes can't be given by voice, and sent on it would only end the work that waits.
        if CallWords.isAssent(words), !model.needs(of: agent).isEmpty { return say(isInCar ? "That needs your yes on the iPhone, once you've parked." : "That needs your yes on the screen.") }
        // A nod or a thank-you asks for nothing, and sent on it would end the work under way or waiting for a yes.
        if isAsking || !model.needs(of: agent).isEmpty, CallWords.isNodOrThanks(words) { return }
        ask(phrase)
    }

    /// "Stop": the answer ends, not only its sound.
    private func stopAnswer() {
        asking?.cancel()
        (asking, isAsking) = (nil, false)
        if let session, let line = model.line { Task { try? await line.stop(session) } }
    }

    // MARK: Asking

    private func add(_ text: String, mine: Bool) -> Int {
        nextLine += 1
        lines = lines.suffix(5) + [Line(id: nextLine, mine: mine, text: text)]
        return nextLine
    }

    private func ask(_ phrase: HeardPhrase) {
        guard let line = model.line, model.mayTalk() else { return }
        _ = add(phrase.words, mine: true)
        let now = HostClock.nowMs()
        let said = Said(text: phrase.words, agent: agent, session: session, start: phrase.startMs ?? now, end: now, interrupted: cutIn, inCar: isInCar, pass: pass?.word)
        (cutIn, note, isAsking) = (false, nil, true)
        // The computer ends the answer before this one by itself.
        asking?.cancel()
        asking = Task { [weak self] in
            do { for try await event in try await line.say(said) { self?.follow(event) } } catch {
                if !Task.isCancelled { self?.failed(error) }
            }
            if !Task.isCancelled { self?.answered() }
        }
        (reply, answerLine) = (ReplyStream(), nil)
    }

    @ObservationIgnored private var reply = ReplyStream()
    @ObservationIgnored private var answerLine: Int?

    private func follow(_ event: HeronEvent) {
        guard isOn, !Task.isCancelled else { return }
        switch event.type {
        case "verdict":
            session = event.sessionId ?? session
            if let id = event.agentId { agent = id }
            // The computer has the last word, such as after an hour.
            if event.verdict != "owner" { forgetOwner() }
        case "text": write(event.text ?? "")
        case "done":
            if !reply.hasText { write(event.text ?? "") }
        case "tool_start":
            if let ready = reply.next(flush: true) { say(ready) }
        case "approval":
            if let ready = reply.next(flush: true) { say(ready) }
            asksOwner()
        case "call_card": card = event.card ?? card
        case "error": failed(event.message ?? "\(name) could not finish this answer.")
        default: break
        }
    }

    /// Only the phone's screen can say yes. In the car it isn't even brought up.
    private func asksOwner() {
        guard !isInCar else { return say("I need your OK for that on your iPhone. Leave it until you've parked, and ask me again then if it's gone.") }
        say(isOutOfSight ? "I need your OK for that. Open \(AppName.text) to answer." : "I need your OK for that. It's on your screen.")
        onAsk?(agent)
    }

    /// The screen says what went wrong. In the car the voice does.
    private func failed(_ why: String) {
        note = why
        if isInCar { say(why) }
    }

    private func write(_ text: String) {
        guard !text.isEmpty else { return }
        reply.add(text)
        if let i = lines.firstIndex(where: { $0.id == answerLine }) { lines[i].text += text } else { answerLine = add(text, mine: false) }
        if let ready = reply.next() { say(ready) }
    }

    private func failed(_ error: Error) {
        failed(PhoneModel.describe(error))
        if isOutOfSight { say("I couldn't get an answer. Your computer may be out of reach.") }
    }

    private func answered() {
        if let ready = reply.next(flush: true) { say(ready) }
        (isAsking, hasAnswered) = (false, true)
    }

    // MARK: Speaking

    /// The open app has a question, and nobody sees it.
    func pointToPhone() { say(isInCar ? "I need to ask you something on your iPhone. Leave it until you've parked." : "I need to ask you something. Open \(AppName.text) to answer.") }

    /// Says it after whatever is being said.
    private func say(_ text: String) {
        guard isOn, let line = model.line else { return }
        let agent = agent, own = model.personal(agent).flatMap { PersonalVoice.isHere($0) ? $0 : nil }
        for sentence in SentenceSplitter.split(SpokenText.plain(text)) {
            let before = queue.last?.sound
            queue.append(Piece(text: sentence, personal: own, sound: Task {
                // One after another, so the first sentence never waits for a later one.
                _ = await before?.value
                guard own == nil, !Task.isCancelled else { return nil }
                var samples = (try? await line.speak(sentence, agent: agent)).flatMap { $0 }.map(Spoken.samples)
                if samples?.isEmpty ?? true, !Task.isCancelled { samples = try? await PhoneVoice.render(sentence) }
                guard let samples, !samples.isEmpty, !Task.isCancelled else { return nil }
                return await Spoken.make(samples)
            }))
        }
        if speaking == nil, !queue.isEmpty { speaking = Task { await playAll() } }
    }

    private func playAll() async {
        let mine = turn
        while !queue.isEmpty {
            let piece = queue[0]
            let spoken = await piece.sound.value
            guard mine == turn else { return }
            queue.removeFirst()
            guard spoken != nil || piece.personal != nil else { continue }
            isSpeaking = true
            recentlySaid = recentlySaid.suffix(2) + [piece.text]
            if let own = piece.personal {
                isSpeakingUnheard = true
                await personal.say(piece.text, own)
                // A cut-off sentence was already ended by `hush`, and another may be under way.
                guard mine == turn else { return }
                isSpeakingUnheard = false
            }
            guard let spoken else { continue }
            heard = (spoken.motion, CACurrentMediaTime() + sound.delay)
            await sound.play(spoken.samples)
            guard mine == turn else { return }
            heard = nil
        }
        if isSpeaking { voiceEndedMs = HostClock.nowMs() }
        (isSpeaking, speaking, lastSound) = (false, nil, .now)
    }

    /// Stops the voice now, and drops what it still had to say.
    private func hush() {
        turn += 1
        for piece in queue { piece.sound.cancel() }
        speaking?.cancel()
        if isSpeaking { voiceEndedMs = HostClock.nowMs() }
        (queue, speaking, isSpeaking, heard) = ([], nil, false, nil)
        isSpeakingUnheard = false
        sound.silence()
        personal.stop()
    }
}
#endif
