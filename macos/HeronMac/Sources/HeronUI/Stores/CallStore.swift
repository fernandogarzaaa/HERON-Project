import Foundation
import Observation
import HeronAvatar
import HeronCore

/// A voice call with one agent. The microphone stays open from the first word to the last: the owner speaks, the agent answers
/// out loud, and speaking over it stops it. A call is Talk with other manners, so what is heard keeps Talk's rules: it is
/// outside content, every change asks on screen, and nothing said approves anything.
@MainActor
@Observable
public final class CallStore: AvatarVoice {
    public enum Phase: Equatable, Sendable {
        case connecting, listening, hearing, thinking, speaking, muted
    }

    public private(set) var isOn = false
    public private(set) var isConnecting = false
    /// The call goes on in a bar while the owner uses the rest of the app.
    public var isMinimized = false
    public private(set) var agentID = NamedAgent.defaultID
    public private(set) var startedAt: Date?
    /// The phrase the owner is saying now.
    public private(set) var hearing = ""
    /// The last thing the owner said that went to the agent.
    public private(set) var lastHeard = ""
    /// Why the call can't go on as it should, in words.
    public private(set) var problem: String?

    /// Why the last call ended by itself, until the owner has read it.
    public private(set) var endedNote: String?

    /// A call nobody speaks on for this long hangs up.
    static let quietSeconds: TimeInterval = 300
    @ObservationIgnored private var lastSound = Date.distantPast
    @ObservationIgnored private var quietCheck: Task<Void, Never>?

    @ObservationIgnored private let voice: VoiceStore
    @ObservationIgnored private let audio: AudioOut
    @ObservationIgnored private let client: any CoreClientProtocol
    @ObservationIgnored private let now: () -> Date
    /// The answer being worked on.
    private var run: (id: String, session: String)?
    @ObservationIgnored private var endedRuns: [String] = []
    @ObservationIgnored private var hasAnswered = false
    /// The owner talked over the last answer. It goes with their next phrase.
    @ObservationIgnored private var cutIn = false
    @ObservationIgnored private var sending: Task<Void, Never>?

    init(voice: VoiceStore, audio: AudioOut, client: any CoreClientProtocol, now: @escaping () -> Date) {
        self.voice = voice
        self.audio = audio
        self.client = client
        self.now = now
    }

    public var isMuted: Bool { voice.isMuted }

    public var phase: Phase {
        if isConnecting { return .connecting }
        if audio.isSpeaking, audio.speaker == agentID { return .speaking }
        if !hearing.isEmpty { return .hearing }
        if run != nil { return .thinking }
        return isMuted ? .muted : .listening
    }

    // MARK: What the avatar follows

    public func mouth(at time: CFTimeInterval) -> AvatarMouth? { audio.mouth(for: agentID, at: time) }
    public var ownerLevel: Float? { isOn ? voice.level : nil }

    // MARK: The call

    /// Opens the microphone and lets the agent say hello, which also gets its voice ready for the first answer.
    /// `opening` is what it says instead when it was the one who called.
    func start(agent: String, name: String, opening: String? = nil) async {
        guard !isOn, !isConnecting else { return }
        agentID = agent
        isConnecting = true
        let opened = await voice.startCall()
        isConnecting = false
        guard opened else { return }
        isOn = true
        isMinimized = false
        startedAt = now()
        lastSound = now()
        endedNote = nil
        quietCheck = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(10))
                guard !Task.isCancelled else { return }
                self?.hangUpIfQuiet()
            }
        }
        audio.enqueue(opening ?? "Hi, it's \(name). I'm listening.", agent: agent)
    }

    /// Ends the call and the talking. Work the agent was asked to do goes on in its conversation.
    public func hangUp() {
        guard isOn else { return }
        voice.endCall()
        audio.stop()
    }

    /// The owner is not at the screen, so nobody should be listening for them.
    func screenLocked() {
        guard isOn else { return }
        hangUp()
        endedNote = "Your call ended when the screen locked."
    }

    /// Ends a call that was forgotten. An answer that is being worked on or read out is not silence.
    func hangUpIfQuiet() {
        guard isOn else { return }
        if audio.isSpeaking || run != nil { lastSound = now() }
        guard now().timeIntervalSince(lastSound) >= Self.quietSeconds else { return }
        hangUp()
        endedNote = "Your call ended because nobody spoke for five minutes."
    }

    public func dismissEndedNote() { endedNote = nil }

    public func setMuted(_ on: Bool) {
        voice.setMuted(on)
        hearing = ""
    }

    /// The microphone closed, for whatever reason: the call is over.
    func closed() {
        isOn = false
        quietCheck?.cancel()
        quietCheck = nil
        startedAt = nil
        hearing = ""
        lastHeard = ""
        problem = nil
        run = nil
        hasAnswered = false
        cutIn = false
        sending = nil
    }

    // MARK: Hearing

    /// The phrase under way grew. Real words over the agent's voice silence it at once, before the phrase is finished.
    func hears(_ words: String) {
        guard isOn else { return }
        if !words.isEmpty { lastSound = now() }
        hearing = words
        guard audio.isSpeaking, isCuttingIn(words) else { return }
        cutIn = hasAnswered
        audio.stop()
    }

    /// A finished phrase: whether it is for the agent. The agent's own voice coming back, and a "yeah" said while it talks, are not.
    /// A "yes" right after it spoke is. While an answer is worked on or waits for a click, a nod or a thank-you is not.
    func takes(_ phrase: HeardPhrase, name: String, waiting: Bool = false) -> Bool {
        guard isOn else { return false }
        lastSound = now()
        hearing = ""
        if CallWords.hangsUp(phrase.words, agent: name) {
            hangUp()
            return false
        }
        if audio.isSpeaking {
            guard isCuttingIn(phrase.words) else { return false }
        } else if !cutIn, voice.echoProblem != nil, audio.heronSpeaking(from: phrase.startMs ?? HostClock.nowMs(), to: HostClock.nowMs()) {
            let said = Set(audio.recentlySaid.flatMap(CallWords.tokens))
            guard !CallWords.tokens(phrase.words).allSatisfy(said.contains) else { return false }
        }
        // Sent on, it would end the work. A "yes" to something that waits still gets told to click.
        if run != nil || waiting, CallWords.isNodOrThanks(phrase.words), !(waiting && CallWords.isAssent(phrase.words)) { return false }
        lastHeard = phrase.words
        return true
    }

    /// Whether the phrase being sent cut the last answer off. Asking takes it.
    func takeCutIn() -> Bool {
        defer { cutIn = false }
        return cutIn
    }

    /// Phrases reach the core one after another, also when the next is finished before the last has left.
    func inOrder(_ send: @escaping @MainActor () async -> Void) async {
        let previous = sending
        let task = Task { @MainActor in
            await previous?.value
            await send()
        }
        sending = task
        await task.value
    }

    func failed(_ reason: String) {
        if isOn { problem = reason }
    }

    private func isCuttingIn(_ words: String) -> Bool {
        CallWords.interrupt(words, over: audio.recentlySaid, echoCancelled: voice.echoProblem == nil)
    }

    // MARK: Answering

    /// The agent started on an answer. The core ends an earlier answer in the same conversation; one in another agent's is ended here.
    func answering(run id: String, session: String, agent: String?) {
        guard isOn else { return }
        if let old = run, old.session != session { cancel(old.session) }
        if let agent { agentID = agent }
        run = endedRuns.contains(id) ? nil : (id, session)
        hasAnswered = true
    }

    func ended(run id: String) {
        endedRuns = endedRuns.suffix(7) + [id]
        if run?.id == id { run = nil }
    }

    /// "Stop": the answer ends, not only its sound.
    func stopHeard() {
        guard isOn, let session = run?.session else { return }
        run = nil
        cancel(session)
    }

    /// The answer waits for the owner's click. Said out loud, since they may not be looking.
    func asks(run id: String?) {
        guard isOn, let id, id == run?.id else { return }
        audio.enqueue("I need your OK for that. It's on your screen.", agent: agentID)
    }

    private func cancel(_ session: String) {
        Task { [client] in _ = try? await client.cancel(sessionID: session) }
    }
}
