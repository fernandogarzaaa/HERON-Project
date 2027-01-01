import Foundation
import Observation
import HeronCore
import HeronPractice

/// Why Talk did not start. The microphone and speech recognition are asked for on this Mac only.
public enum TalkBlock: Equatable, Sendable {
    case microphoneDenied
    case speechDenied
    case speechUnavailable
    case noMicrophone
    case lidShut
    case stopped

    public var message: String {
        switch self {
        case .microphoneDenied:
            "Heron can't use the microphone. Turn it on in System Settings. Audio stays in memory and is not saved."
        case .speechDenied:
            "Heron can't use speech recognition. Turn it on in System Settings. What you say is turned into text on this Mac."
        case .speechUnavailable:
            "Speech recognition on this Mac isn't available, so Talk stays off. Nothing was recorded."
        case .noMicrophone:
            "This Mac has no microphone connected. Connect one, then turn Talk on again."
        case .lidShut:
            VoiceSessionError.lidShut.message
        case .stopped:
            "Heron stopped hearing you, so Talk is off. Check your microphone, then turn Talk on again."
        }
    }

    public var settingsURL: URL? {
        switch self {
        case .microphoneDenied:
            URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")
        case .speechDenied:
            URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_SpeechRecognition")
        case .lidShut:
            URL(string: "x-apple.systempreferences:com.apple.Sound-Settings.extension")
        case .speechUnavailable, .noMicrophone, .stopped:
            nil
        }
    }

    public var actionTitle: String? {
        switch self {
        case .microphoneDenied, .speechDenied, .lidShut: "System Settings"
        case .speechUnavailable, .noMicrophone, .stopped: nil
        }
    }
}

public enum TalkReadiness: Equatable, Sendable {
    case ready
    case microphoneDenied
    case speechDenied
    case speechUnavailable
}

public protocol TalkCapture: Sendable {
    func prepare() async -> TalkReadiness
    /// Start listening. `onUtterance` gets each finished phrase. The capture keeps audio in memory and writes no file.
    func start(onUtterance: @escaping @Sendable (HeardPhrase) -> Void) throws
    /// The same, and `onProblem` says why listening ended by itself.
    func start(onUtterance: @escaping @Sendable (HeardPhrase) -> Void, onProblem: @escaping @Sendable (String) -> Void) throws
    /// Start listening for a whole call: one phrase after another until `stop()`. `onWords` gets the phrase under way as it
    /// grows, `onUtterance` each finished one, and `onProblem` says why listening ended by itself.
    func startCall(practice: PracticeListening?, onWords: @escaping @Sendable (String) -> Void, onUtterance: @escaping @Sendable (HeardPhrase) -> Void,
                   onProblem: @escaping @Sendable (String) -> Void) throws
    /// While muted, what the microphone hears is dropped before anything listens to it.
    func setMuted(_ on: Bool)
    func stop()
    /// Why the echo canceller is off while this capture listens. Nil while it is on.
    var echoCancellationProblem: String? { get }
    /// How loud the microphone is now, 0 to 1. 0 while muted or closed.
    var level: Float { get }
}

public extension TalkCapture {
    var echoCancellationProblem: String? { nil }
    var level: Float { 0 }
    func start(onUtterance: @escaping @Sendable (HeardPhrase) -> Void, onProblem: @escaping @Sendable (String) -> Void) throws { try start(onUtterance: onUtterance) }
    func startCall(practice: PracticeListening?, onWords: @escaping @Sendable (String) -> Void, onUtterance: @escaping @Sendable (HeardPhrase) -> Void,
                   onProblem: @escaping @Sendable (String) -> Void) throws { throw VoiceSessionError.unavailable }
    func setMuted(_ on: Bool) {}
}

/// Talk: the button, the hotkey, the microphone indicator, and the rule that speech never approves.
/// What Talk hears goes to `POST /api/voice/utterance`, where the core decides whose words they are. It
/// never goes to `chat.send`, which is for typed text.
@MainActor
@Observable
public final class VoiceStore {
    public private(set) var microphoneIsOn = false
    public private(set) var block: TalkBlock?
    public private(set) var session = LiveVoiceSession()
    /// The last words that were dropped because an approval card was on screen.
    public private(set) var ignoredUtterance: String?
    /// The core's ruling on the last turn Talk sent. Nil until one went through.
    public private(set) var lastVerdict: SpokenVerdict?
    /// Why the last turn did not reach the core, in words. Nil once a turn does.
    public private(set) var sendError: String?
    /// Why the echo canceller is off for this Talk session. Nil while it is on, or Talk is closed.
    public private(set) var echoProblem: String?

    /// The open microphone belongs to a voice call: it hears phrase after phrase, and the core answers as on the phone.
    public private(set) var isOnCall = false
    /// On a call, whether the owner muted the microphone.
    public private(set) var isMuted = false

    private let capture: any TalkCapture
    private let watcher: any SessionWatching
    @ObservationIgnored private weak var rehearsal: MacPracticeVoice?
    @ObservationIgnored var practiceActive: @MainActor () -> Bool = { false }
    private var liveRehearsal: UUID?
    var isPracticing: Bool { rehearsal != nil || liveRehearsal != nil }
    var canRehearse: Bool { !microphoneIsOn && opening == nil && !isPracticing }
    private let clock: @Sendable () -> Int64
    /// Host time Talk last heard a phrase end, or when it opened: the earliest the next phrase can have started.
    private var heardUntilMs: Int64?
    /// The opening under way: macOS may be asking for the microphone. Only the latest one may open it.
    private var opening: (id: Int, isCall: Bool)?
    private var openings = 0
    /// On a call: the phrase the owner is in the middle of, as it grows.
    public var onWords: (@MainActor (String) -> Void)?
    /// On a call: why the microphone stopped hearing, in words.
    public var onProblem: (@MainActor (String) -> Void)?
    /// Wired by the app to the open conversation. Speech is delivered here and nowhere else.
    public var onUtterance: (@MainActor (HeardPhrase) async -> Void)?
    /// Heron's own voice: what a phrase reports about it (`heron_speaking`, `last_playback_end_ms`).
    public var playback: (any PlaybackTiming)?
    /// Talk was pressed (button or hotkey). Pressing it ends Heron's speech, whichever way Talk goes.
    public var onTalkPress: (@MainActor () -> Void)?
    /// The core took a phrase as a stop command ("stop", "not now"): playback ends.
    public var onStop: (@MainActor () -> Void)?
    /// A "not now" was heard: spoken alerts are muted until this wall-clock time, in milliseconds since 1970.
    public var onMuted: (@MainActor (_ untilMs: Int64) -> Void)?
    /// Talk is about to open (true) or has closed (false). Hands-free listening shares the microphone, so it steps aside
    /// before Talk takes it, and comes back once Talk lets go (also when Talk failed to open).
    public var onOpenChanged: (@MainActor (_ isOpen: Bool) -> Void)?
    /// A spoken turn started a run; its reply is read aloud when it arrives.
    public var onReplyStarted: (@MainActor (_ runID: String) -> Void)?

    /// The screen locked, slept, or went to another user while the microphone was open. It closes right after.
    public var onLocked: (@MainActor () -> Void)?

    public init(capture: any TalkCapture = SystemTalkCapture(), watcher: (any SessionWatching)? = nil,
                clock: @escaping @Sendable () -> Int64 = { HostClock.nowMs() }) {
        self.capture = capture
        self.watcher = watcher ?? SystemSessionWatcher()
        self.clock = clock
    }

    /// "Heard as outside content: Heron will ask before changing anything", while Talk is open, unless the core's
    /// last ruling in this Talk session was that the words were the owner's.
    public var outsideLine: String? {
        microphoneIsOn && lastVerdict?.isOwner != true ? LiveVoiceSession.outsideContentLine : nil
    }

    /// The echo canceller is off on purpose, to leave a headset at music quality: nothing went wrong.
    public var sparesHeadset: Bool { echoProblem == SharedAudioEngine.headsetSpared }

    /// Said while Talk listens without the echo canceller: Heron's own voice reaches the microphone at full strength.
    public var echoLine: String? {
        if sparesHeadset { return "Heron listens through the Mac's own microphone, so your headset keeps its sound quality." }
        return echoProblem.map { "Echo cancelling is off (\($0)), so Talk may hear Heron's own voice." }
    }

    public func toggle() async {
        guard !practiceActive(), !isPracticing else { return }
        onTalkPress?()
        if microphoneIsOn {
            end()
            return
        }
        // Pressed again while it opens: it is opening already.
        guard opening == nil else { return }
        await open(call: false)
    }

    /// Opens the microphone for a call. Talk gives way to it, also while it is still opening. False when it could not, with the reason in `block`.
    public func startCall() async -> Bool {
        guard !practiceActive(), !isPracticing, opening?.isCall != true else { return false }
        if microphoneIsOn { end() }
        await open(call: true)
        return microphoneIsOn && isOnCall
    }

    /// How loud the microphone is now, 0 to 1.
    public var level: Float { microphoneIsOn ? capture.level : 0 }

    public func endCall() {
        if isOnCall && !isPracticing { end() }
    }

    func openPractice(_ owner: MacPracticeVoice, listening: PracticeListening) async -> Bool {
        guard canRehearse else { return false }
        rehearsal = owner
        await open(call: true, practice: listening)
        return rehearsal === owner && microphoneIsOn
    }

    func closePractice(_ owner: MacPracticeVoice) {
        guard rehearsal === owner else { return }
        if microphoneIsOn || opening != nil { end() }
        rehearsal = nil
    }

    public func setMuted(_ on: Bool) {
        guard isOnCall else { return }
        isMuted = on
        capture.setMuted(on)
    }

    // Resuming can wait for the Mac to read the saved session before open(call:) takes over.
    func claimLivePractice(_ id: UUID, onLock: @escaping @MainActor () -> Void) -> Bool {
        guard canRehearse, !practiceActive() else { return false }
        liveRehearsal = id
        watcher.start { [weak self] locked in
            if locked, self?.liveRehearsal == id { onLock() }
        }
        return liveRehearsal == id
    }

    func releaseLivePractice(_ id: UUID) {
        guard liveRehearsal == id else { return }
        liveRehearsal = nil
        watcher.stop()
    }

    func watchPracticeStart(_ room: PracticeStore) {
        guard canRehearse else { return }
        guard room.isVoice else { watcher.stop(); return }
        watcher.start { [weak room] locked in
            if locked { room?.suspend() }
        }
    }

    private func open(call: Bool, practice: PracticeListening? = nil) async {
        openings += 1
        let id = openings
        opening = (id, call)
        onOpenChanged?(true)
        watcher.start { [weak self] locked in
            guard let self, locked, self.openings == id, self.microphoneIsOn || self.opening != nil else { return }
            if let rehearsal = self.rehearsal {
                rehearsal.lost("Practice ended when the screen locked.")
            } else {
                self.onLocked?()
            }
            if self.microphoneIsOn || self.opening != nil { self.end() }
        }
        let readiness = await capture.prepare()
        // A call took over, or the screen locked, while macOS was asking.
        guard opening?.id == id else { return }
        opening = nil
        switch readiness {
        case .ready:
            do {
                // A recognizer can deliver one last phrase after another conversation took the microphone.
                let hear: @Sendable (HeardPhrase) -> Void = { [weak self] phrase in
                    Task { @MainActor in
                        guard let self, self.openings == id else { return }
                        if let rehearsal = self.rehearsal { rehearsal.takes(phrase) }
                        else { await self.onUtterance?(phrase) }
                    }
                }
                if call {
                    try capture.startCall(practice: practice, onWords: { [weak self] words in
                        Task { @MainActor in
                            guard let self, self.openings == id else { return }
                            if let rehearsal = self.rehearsal { rehearsal.hears(words) }
                            else { self.onWords?(words) }
                        }
                    }, onUtterance: hear, onProblem: { [weak self] reason in
                        Task { @MainActor in
                            guard let self, self.openings == id else { return }
                            if let rehearsal = self.rehearsal { rehearsal.lost(reason) }
                            else { self.onProblem?(reason) }
                        }
                    })
                } else {
                    try capture.start(onUtterance: hear, onProblem: { [weak self] _ in
                        Task { @MainActor in
                            guard let self, self.openings == id else { return }
                            self.end()
                            self.block = .stopped
                        }
                    })
                }
                isOnCall = call
                if !session.isOpen { _ = session.toggle() }
                microphoneIsOn = true
                heardUntilMs = clock()
                echoProblem = capture.echoCancellationProblem
                block = nil
            } catch {
                end()
                block = switch error as? VoiceSessionError {
                case .noMicrophone: .noMicrophone
                case .lidShut: .lidShut
                default: .speechUnavailable
                }
            }
        case .microphoneDenied:
            end()
            block = .microphoneDenied
        case .speechDenied:
            end()
            block = .speechDenied
        case .speechUnavailable:
            end()
            block = .speechUnavailable
        }
    }

    public func dismissBlock() { block = nil }

    /// A finished utterance. While an approval card is up, "yes" and "approve" change nothing. `approvalWaiting`
    /// says a card for another conversation is up (the Inbox's), which the open chat does not know about.
    ///
    /// The words go to the utterance route as a Talk turn. Without an enrollment the core takes them as outside
    /// content and answers in a Talk session of its own, not in the open conversation, so one stray phrase
    /// cannot taint the owner's work. Nothing sent from here can answer an approval.
    ///
    /// `startedAtMs` is when the recognizer heard the phrase begin. Without it the phrase is taken to start no
    /// earlier than the last phrase's end or Heron's last playback, whichever is later.
    public func apply(_ words: String, chat: ChatStore, approvalWaiting otherCardUp: Bool = false, startedAtMs: Int64? = nil,
                      interrupted: Bool = false) async {
        let waiting = chat.liveApproval != nil || otherCardUp
        let turn = LiveVoiceSession.interpret(words, approvalWaiting: waiting)
        guard turn.send else {
            ignoredUtterance = turn.words
            return
        }
        ignoredUtterance = nil
        let end = clock()
        let earliest = max(heardUntilMs ?? end, playback?.lastPlaybackEndMs ?? .min)
        let start = min(startedAtMs ?? earliest, end)
        heardUntilMs = end
        var spoken = SpokenUtterance(text: turn.words, source: .talk, startMs: start, endMs: end,
                                     heronSpeaking: playback?.heronSpeaking(from: start, to: end) ?? false,
                                     lastPlaybackEndMs: playback?.lastPlaybackEndMs)
        spoken.isCall = isOnCall
        spoken.interrupted = isOnCall && interrupted
        do {
            let outcome = try await chat.sendSpoken(spoken)
            switch outcome {
            case .started(let verdict, let runID):
                lastVerdict = verdict
                onReplyStarted?(runID)
            case .stop(let mutedUntilMs):
                onStop?()
                if let mutedUntilMs { onMuted?(mutedUntilMs) }
            case .dropped, .draft:
                break
            }
            sendError = nil
        } catch CoreError.riskNoticeNotAccepted {
            chat.requestRiskNotice()
        } catch {
            sendError = describe(error)
        }
    }

    private func end() {
        openings += 1
        opening = nil
        watcher.stop()
        capture.stop()
        if session.isOpen { _ = session.toggle() }
        microphoneIsOn = false
        isOnCall = false
        isMuted = false
        heardUntilMs = nil
        lastVerdict = nil
        echoProblem = nil
        onOpenChanged?(false)
    }
}
