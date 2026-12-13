import Foundation
import Observation
import HeronCore

/// Why Talk did not start. The microphone and speech recognition are asked for on this Mac only.
public enum TalkBlock: Equatable, Sendable {
    case microphoneDenied
    case speechDenied
    case speechUnavailable

    public var message: String {
        switch self {
        case .microphoneDenied:
            "Heron can't use the microphone. Turn it on in System Settings. Audio stays in memory and is not saved."
        case .speechDenied:
            "Heron can't use speech recognition. Turn it on in System Settings. What you say is turned into text on this Mac."
        case .speechUnavailable:
            "Speech recognition on this Mac isn't available, so Talk stays off. Nothing was recorded."
        }
    }

    public var settingsURL: URL? {
        switch self {
        case .microphoneDenied:
            URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")
        case .speechDenied:
            URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_SpeechRecognition")
        case .speechUnavailable:
            nil
        }
    }

    public var actionTitle: String? {
        switch self {
        case .microphoneDenied, .speechDenied: "System Settings"
        case .speechUnavailable: nil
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
    /// Start listening. `onUtterance` is a finished phrase. The capture keeps audio in memory and writes no file.
    func start(onUtterance: @escaping @Sendable (String) -> Void) throws
    func stop()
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
    /// True once the owner's face and voice are enrolled. Nothing enrolls them yet (identity comes later in
    /// Agent Link), so until then every Talk turn is outside content and the Talk surface says so.
    public var enrollmentExists = false

    private let capture: any TalkCapture
    private let utterances = UtteranceBox()
    private let clock: @Sendable () -> Int64
    /// Host time Talk last heard a phrase end, or when it opened: where the next phrase can have started.
    private var heardUntilMs: Int64?
    /// Wired by the app to the open conversation. Speech is delivered here and nowhere else.
    public var onUtterance: (@MainActor (String) async -> Void)? {
        get { utterances.handler }
        set { utterances.handler = newValue }
    }
    /// Heron's own voice: what a phrase reports about it (`heron_speaking`, `last_playback_end_ms`).
    public var playback: (any PlaybackTiming)?
    /// Talk was pressed (button or hotkey). Pressing it ends Heron's speech, whichever way Talk goes.
    public var onTalkPress: (@MainActor () -> Void)?
    /// The core took a phrase as a stop command ("stop", "not now"): playback ends.
    public var onStop: (@MainActor () -> Void)?
    /// A spoken turn started a run; its reply is read aloud when it arrives.
    public var onReplyStarted: (@MainActor (_ runID: String) -> Void)?

    public init(capture: any TalkCapture = SystemTalkCapture(), clock: @escaping @Sendable () -> Int64 = { HostClock.nowMs() }) {
        self.capture = capture
        self.clock = clock
    }

    /// "Heard as outside content: Heron will ask before changing anything", while Talk is open and nothing is enrolled.
    public var outsideLine: String? {
        microphoneIsOn && !enrollmentExists ? LiveVoiceSession.outsideContentLine : nil
    }

    public func toggle() async {
        onTalkPress?()
        if microphoneIsOn {
            end()
            return
        }
        switch await capture.prepare() {
        case .ready:
            do {
                let utterances = utterances
                try capture.start { words in
                    Task { @MainActor in await utterances.handler?(words) }
                }
                _ = session.toggle()
                microphoneIsOn = session.isOpen
                heardUntilMs = clock()
                block = nil
            } catch {
                end()
                block = .speechUnavailable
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
    public func apply(_ words: String, chat: ChatStore, approvalWaiting otherCardUp: Bool = false) async {
        let waiting = chat.liveApproval != nil || otherCardUp
        let turn = LiveVoiceSession.interpret(words, approvalWaiting: waiting)
        guard turn.send else {
            ignoredUtterance = turn.words
            return
        }
        ignoredUtterance = nil
        let end = clock()
        let start = min(heardUntilMs ?? end, end)
        heardUntilMs = end
        let spoken = SpokenUtterance(text: turn.words, source: .talk, startMs: start, endMs: end,
                                     heronSpeaking: playback?.heronSpeaking(from: start, to: end) ?? false,
                                     lastPlaybackEndMs: playback?.lastPlaybackEndMs)
        do {
            let outcome = try await chat.sendSpoken(spoken)
            switch outcome {
            case .started(let verdict, let runID):
                lastVerdict = verdict
                onReplyStarted?(runID)
            case .stop:
                onStop?()
            case .dropped:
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
        capture.stop()
        if session.isOpen { _ = session.toggle() }
        microphoneIsOn = false
        heardUntilMs = nil
    }
}

/// The capture callback is not on the main actor. The box is the only thing it holds.
private final class UtteranceBox: @unchecked Sendable {
    var handler: (@MainActor (String) async -> Void)?
}
