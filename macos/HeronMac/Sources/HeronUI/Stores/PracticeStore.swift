import Foundation
import Observation
import HeronAvatar
import HeronCore

/// The practice room: choosing what to rehearse and with whom, the call with the character, and the feedback after it. It uses
/// the microphone and Heron's voice as a call does, but what is heard goes to the character only: no agent, no tools.
@MainActor
@Observable
public final class PracticeStore: AvatarVoice {
    /// How long the owner may be silent within an answer, after the pause that ends a phrase. People think before they go on.
    static let patience: Duration = .milliseconds(1_200)
    static let quietSeconds: TimeInterval = 300

    public private(set) var room = PracticeRoom()
    public private(set) var loadState: LoadState = .idle

    // What is chosen
    public var kindID = "interview"
    public var personID = "maple"
    public var about = ""
    public var minutes = 10

    // The call
    public private(set) var isConnecting = false
    public private(set) var isOn = false
    public private(set) var practice: Practice?
    /// The phrase the owner is saying now.
    public private(set) var hearing = ""
    /// What they said since the character last spoke, not answered yet.
    public private(set) var pending = ""
    public private(set) var problem: String?
    private var asking: Task<Void, Never>?

    // Afterwards
    /// The practice that is open to read.
    public private(set) var shown: Practice?
    public private(set) var isWritingFeedback = false
    public private(set) var feedbackProblem: String?
    /// Why starting, opening or deleting did not work, or why the last call ended by itself.
    public private(set) var note: String?

    @ObservationIgnored private let client: any CoreClientProtocol
    @ObservationIgnored private let voice: VoiceStore
    @ObservationIgnored private let audio: AudioOut
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let sleep: @Sendable (Duration) async throws -> Void
    @ObservationIgnored private var waiting: Task<Void, Never>?
    @ObservationIgnored private var quietCheck: Task<Void, Never>?
    @ObservationIgnored private var lastSound = Date.distantPast
    @ObservationIgnored private var cutIn = false
    /// Bumped when a call starts or ends: what an older one still answers is ignored.
    @ObservationIgnored private var turn = 0

    init(client: any CoreClientProtocol, voice: VoiceStore, audio: AudioOut, now: @escaping () -> Date = Date.init,
         sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
        self.client = client
        self.voice = voice
        self.audio = audio
        self.now = now
        self.sleep = sleep
    }

    /// The microphone is the practice's, so nothing heard goes to an agent.
    public var isActive: Bool { isConnecting || isOn }
    public var isMuted: Bool { voice.isMuted }
    public var kind: PracticeKind? { room.kinds.first { $0.id == kindID } }
    public var person: PracticePerson? { room.people.first { $0.id == personID } }

    public func title(ofKind id: String) -> String { room.kinds.first { $0.id == id }?.title ?? "Practice" }
    public func person(_ id: String) -> PracticePerson? { room.people.first { $0.id == id } }

    public var phase: CallStore.Phase {
        if isConnecting { return .connecting }
        if audio.isSpeaking { return .speaking }
        if !hearing.isEmpty { return .hearing }
        if asking != nil { return .thinking }
        if !pending.isEmpty { return .hearing }
        return isMuted ? .muted : .listening
    }

    public func mouth(at time: CFTimeInterval) -> AvatarMouth? { audio.mouth(at: time) }
    public var ownerLevel: Float? { isOn ? voice.level : nil }

    // MARK: Choosing

    public func load() async {
        if loadState != .loaded { loadState = .loading }
        do {
            room = try await client.practiceRoom()
            loadState = .loaded
        } catch {
            loadState = .failed(describe(error))
        }
    }

    public var canStart: Bool {
        !isActive && !isWritingFeedback && kind != nil && person != nil && !about.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// The same practice once more.
    public func repeatShown() {
        guard let shown else { return }
        kindID = shown.kind
        personID = shown.person
        about = shown.about
        minutes = shown.minutes
        close()
    }

    // MARK: The call

    public func start() async {
        guard canStart else { return }
        let setup = PracticeSetup(kind: kindID, person: personID, about: about.trimmingCharacters(in: .whitespacesAndNewlines), minutes: minutes)
        // Talk or a call that is open gives way first, so that its end is not taken for this one's.
        if voice.microphoneIsOn { await voice.toggle() }
        turn += 1
        let mine = turn
        note = nil
        close()
        isConnecting = true
        guard await voice.startCall() else {
            if mine == turn { isConnecting = false }
            return
        }
        guard mine == turn else {
            // The owner cancelled while macOS was still opening the microphone.
            if !isActive { voice.endCall() }
            return
        }
        do {
            let begun = try await client.startPractice(setup)
            guard mine == turn else {
                // The owner hung up before it connected.
                _ = try? await client.practice(.delete(begun.id))
                return
            }
            practice = begun
            isConnecting = false
            isOn = true
            lastSound = now()
            watchForQuiet()
            speakLast()
        } catch {
            guard mine == turn else { return }
            note = describe(error)
            reset()
            voice.endCall()
        }
    }

    public func setMuted(_ on: Bool) {
        voice.setMuted(on)
        hearing = ""
        waitThenSend()
    }

    /// Ends the call. With something said, the feedback follows. A practice in which nothing was said is not kept.
    public func end(because reason: String? = nil) async {
        guard isActive else { return }
        let last = practice
        let unsent = [pending, hearing].filter { !$0.isEmpty }.joined(separator: " ")
        let wasCutIn = cutIn
        reset()
        voice.endCall()
        audio.stop()
        note = reason
        guard var done = last else { return }
        guard done.hasSpoken || !unsent.isEmpty else {
            _ = try? await client.practice(.delete(done.id))
            return
        }
        shown = done
        isWritingFeedback = true
        // What was said just before hanging up counts too.
        if !unsent.isEmpty, let whole = try? await client.say(unsent, in: done, cutIn: wasCutIn) { done = whole }
        isWritingFeedback = false
        guard shown?.id == done.id else { return }
        shown = done
        guard done.hasSpoken else {
            feedbackProblem = "Heron couldn't save what you said."
            return
        }
        await writeFeedback()
    }

    /// The microphone closed for another reason: the screen locked, or something else took it.
    func closed() {
        guard isActive else { return }
        Task { await end(because: isOn ? "Your practice ended because the microphone was closed." : nil) }
    }

    func failed(_ reason: String) {
        if isOn { problem = reason }
    }

    private func reset() {
        turn += 1
        isConnecting = false
        isOn = false
        practice = nil
        hearing = ""
        pending = ""
        problem = nil
        cutIn = false
        asking?.cancel()
        asking = nil
        waiting?.cancel()
        waiting = nil
        quietCheck?.cancel()
        quietCheck = nil
    }

    private func watchForQuiet() {
        quietCheck = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(10))
                guard !Task.isCancelled else { return }
                await self?.endIfQuiet()
            }
        }
    }

    func endIfQuiet() async {
        guard isOn else { return }
        if audio.isSpeaking || asking != nil { lastSound = now() }
        guard now().timeIntervalSince(lastSound) >= Self.quietSeconds else { return }
        await end(because: "Your practice ended because nobody spoke for five minutes.")
    }

    // MARK: Hearing

    /// The phrase under way grew. Going on talking takes back what the character was about to answer.
    func hears(_ words: String) {
        guard isOn else { return }
        hearing = words
        guard !words.isEmpty else { return }
        lastSound = now()
        waiting?.cancel()
        if asking != nil {
            asking?.cancel()
            asking = nil
        }
        interruptIfMeant(words)
    }

    /// A finished phrase. It is part of the answer until the owner has been silent for a while.
    func takes(_ phrase: HeardPhrase) {
        guard isOn else { return }
        lastSound = now()
        hearing = ""
        if CallWords.hangsUp(phrase.words, agent: practice.flatMap { person($0.person)?.name } ?? "") {
            // Said in the practice too: "goodbye" is how a real call ends.
            pending = [pending, phrase.words].filter { !$0.isEmpty }.joined(separator: " ")
            Task { await end() }
            return
        }
        if audio.isSpeaking {
            // A "yeah" while the character talks, or its own voice coming back.
            guard interruptIfMeant(phrase.words) else { return waitThenSend() }
        } else if !cutIn, voice.echoProblem != nil, audio.heronSpeaking(from: phrase.startMs ?? HostClock.nowMs(), to: HostClock.nowMs()) {
            let said = Set(audio.recentlySaid.flatMap(CallWords.tokens))
            guard !CallWords.tokens(phrase.words).allSatisfy(said.contains) else { return waitThenSend() }
        }
        pending = [pending, phrase.words].filter { !$0.isEmpty }.joined(separator: " ")
        waitThenSend()
    }

    @discardableResult
    private func interruptIfMeant(_ words: String) -> Bool {
        guard audio.isSpeaking, CallWords.interrupt(words, over: audio.recentlySaid, echoCancelled: voice.echoProblem == nil) else { return false }
        cutIn = true
        audio.stop()
        return true
    }

    private func waitThenSend() {
        waiting?.cancel()
        guard isOn, !pending.isEmpty else { return }
        waiting = Task { [weak self, sleep] in
            try? await sleep(Self.patience)
            guard !Task.isCancelled else { return }
            self?.send()
        }
    }

    // MARK: Answering

    /// Gives the character what the owner said. Also the "Try again" after it did not answer.
    public func send() {
        guard isOn, let current = practice, !pending.isEmpty, hearing.isEmpty, asking == nil else { return }
        let words = pending, wasCutIn = cutIn, mine = turn
        problem = nil
        asking = Task { [weak self, client] in
            let answer: Result<Practice, Error>
            do { answer = .success(try await client.say(words, in: current, cutIn: wasCutIn)) } catch { answer = .failure(error) }
            guard let self, !Task.isCancelled, self.turn == mine else { return }
            self.asking = nil
            switch answer {
            case .success(let next):
                self.practice = next
                self.pending = ""
                self.cutIn = false
                self.speakLast()
            case .failure(let error):
                self.problem = describe(error)
            }
        }
    }

    /// Says the character's newest line. After the one that closes the conversation, the practice is over.
    private func speakLast() {
        guard let practice, let line = practice.lines.last, !line.you else { return }
        let saying = audio.enqueue(line.text, voice: person(practice.person)?.speaksWith)
        guard practice.hasSpoken, now() >= practice.timeIsUpAt else { return }
        let mine = turn, count = practice.lines.count
        Task { [weak self] in
            await saying?.value
            guard let self, self.turn == mine, self.practice?.lines.count == count, !self.cutIn, self.hearing.isEmpty, self.pending.isEmpty else { return }
            await self.end()
        }
    }

    // MARK: Afterwards

    /// Asks for the feedback, or asks again.
    public func writeFeedback() async {
        guard let id = shown?.id, !isWritingFeedback else { return }
        isWritingFeedback = true
        feedbackProblem = nil
        do {
            let done = try await client.finishPractice(id: id)
            if shown?.id == id { shown = done }
        } catch {
            if shown?.id == id { feedbackProblem = describe(error) }
        }
        isWritingFeedback = false
        await load()
    }

    public func open(_ id: String) async {
        do {
            shown = try await client.practice(id: id)
            feedbackProblem = nil
            note = nil
        } catch {
            note = describe(error)
        }
    }

    public func close() {
        shown = nil
        feedbackProblem = nil
    }

    public func delete(_ id: String) async {
        do {
            _ = try await client.practice(.delete(id))
            if shown?.id == id { close() }
        } catch {
            note = describe(error)
        }
        await load()
    }
}
