import Foundation

/// One event from `GET /api/events` (and from the `/api/chat` subset): the envelope
/// `{seq, session_id, run_id, type, ...fields}` of heron-v1.md §3 "One event bus".
public struct CoreEvent: Sendable, Equatable {
    public var seq: Int
    public var sessionID: String?
    public var runID: String?
    public var kind: Kind

    public init(seq: Int = 0, sessionID: String? = nil, runID: String? = nil, kind: Kind) {
        self.seq = seq
        self.sessionID = sessionID
        self.runID = runID
        self.kind = kind
    }

    public enum Kind: Sendable, Equatable {
        case session(id: String, runID: String)
        case text(String)
        case toolStart(id: String, name: String, summary: String, risk: String)
        case toolEnd(id: String, name: String, ok: Bool, preview: String)
        case approval(ApprovalRequest)
        case approvalResolved(id: String, decision: String)
        case approvalParked(id: String, parkedID: Int)
        case usage(prompt: Int, completion: Int)
        case model(name: String, why: String)
        case notice(String)
        /// About the owner's "Always allow" answers: what Heron did on one without asking, or, when not `kept`,
        /// that an answer wasn't kept.
        case allowed(text: String, kept: Bool)
        /// Something the owner should see outside the app: a scheduled job's result, an automation's notice.
        /// Not part of any conversation, so `sessionID` and `runID` are empty.
        /// `suggestion` is the id of the one offer it is about, which can be answered from the notification.
        /// `kind` is `brief`, `meeting`, `urgent`, `suggestion` or `other`, and `priority` is `normal` or `high`: what the core says the
        /// notification is. A core that doesn't say gets `other` and `normal`.
        case notification(title: String, body: String, kind: String = "other", priority: String = "normal", suggestion: Int? = nil, quiet: Bool = false, parked: Int? = nil)
        /// Who is at the desk, as the core decides it (`{type: "presence", faces, owner}`). No score, no time, no frame.
        /// `owner` is false until the Mac can tell whose face it is.
        case presence(faces: Int, owner: Bool)
        /// The owner allowed one camera frame (`camera_look`): post the next frame, as a JPEG, to `/api/voice/look/{id}` within
        /// 5 seconds. The id is single use.
        case lookRequest(id: String)
        /// Something Heron should say out loud now, unasked: the morning brief, a meeting in 5 minutes, urgent mail.
        /// `kind` is `brief`, `meeting` or `urgent`; `key` names the alert, so one is never said twice.
        /// `text` is for the owner's ears: it may name a meeting or a sender. `line` never does, so it may be shown.
        case speak(kind: String, key: String, text: String, line: String? = nil)
        /// Heron is about to call. The app has a moment to say that the owner is busy (`IncomingCallRequest.busy`).
        case ringAsk(id: String)
        /// Heron calls: it rings until `ringEnd`.
        case ring(IncomingCall)
        /// The call is over. `how` says who ended it, or that nobody did.
        case ringEnd(id: String, how: IncomingCall.End)
        case learned([String])
        /// The ruling on a spoken turn, first in its stream: the owner's, or outside content with the reason.
        /// The event's `sessionID` is the conversation the turn went to.
        case verdict(isOwner: Bool, reason: String, agentID: String? = nil)
        /// An agent started or stopped talking or listening. It holds until that agent's next one.
        case agentVoice(agentID: String, state: AgentVoiceState)
        /// `sources`: the passages from the owner's files that `text` cites as `[1]`, `[2]`.
        case done(text: String, title: String?, sources: [FileSource] = [])
        case cancelled
        /// `code` is `cli_version_untested` (with `provider` and `version`), `cli_logged_out` (with
        /// `provider`, the CLI's name; `login`, a command that runs as is, only when the CLI has one;
        /// and `hint`, how to sign in, in words), `risk_notice_not_accepted`, `workspace_refused`, or nil.
        case error(message: String, code: String?, provider: String?, version: String?, login: String? = nil, hint: String? = nil)
        case runEnd
        /// The messages that wait in a conversation now, oldest first.
        case waiting([WaitingMessage])
        /// Heron read a waiting message at this point: in the reply under way, or at the start of a new one.
        case messageTaken(id: String, text: String)
        /// In a team chat: another bot takes its turn. Its text follows.
        case teamTurn(bot: String)
        /// The owner wrote in a team chat while the team was at work.
        case teamMessage(String)
        /// A bot's finished post. `speaker` is whose voice it has in `/api/voice/speak`.
        case teamSaid(bot: String, speaker: String, text: String)
        /// The team's task list changed.
        case teamTasks
        /// The owner changed, pinned or deleted an artifact in some window or on a phone.
        case artifactChanged
        /// The main bot's name or the list of agents changed.
        case officeChanged
        /// The focus timer was changed, here or on the phone.
        case focusChanged
        case memoryChanged
        case unrestrictedChanged
        /// Travel, Dress-Up finish, or feeding changed on this computer or a paired phone.
        case visitChanged
        /// One pass of a persistent run's verify loop.
        case feedbackTick(iteration: Int, verdict: String, status: String)
        /// How full the session's context window is.
        case contextPressure(utilization: Double, threshold: Double, estimatedTokens: Int, contextLimit: Int)
        /// The run moved from one session to a fresh one. `tainted` is never cleared by the move.
        case sessionHandoff(fromSession: String, toSession: String, generation: Int, reason: String, tainted: Bool)
        /// A run started or stopped waiting for the owner in Heron's browser. Nil means nobody is waiting now.
        case browserWaiting(BrowserWaiting?)
        /// The client fell behind or asked for a `since` the ring no longer holds: reload, then continue.
        case resync(oldest: Int)
    }
}

extension CoreEvent {
    /// One of the events that end a run's reply: `done`, `error`, `cancelled` or `run_end`.
    public var isRunEnding: Bool {
        switch kind {
        case .done, .error, .cancelled, .runEnd: true
        default: false
        }
    }
}

/// Errors the core's routes return that a screen reacts to.
public enum CoreError: Error, Sendable, Equatable {
    /// `409 session_busy` on `POST /api/chat`.
    case sessionBusy
    /// `428 risk_notice_not_accepted`: open the risk notice.
    case riskNoticeNotAccepted
    /// `409` on `POST /api/risk-notice`: the register changed while the screen was open.
    case riskNoticeOutdated
    /// `409` on a change to an artifact: a bot or another window changed it since it was opened.
    case artifactChanged
    case lookChanged
    case finishChanged
    /// `409` on adding a shared bot: it needs another name. The core says why.
    case nameTaken(String)
    case notFound
    /// The core stopped twice within a minute and is not running. The details (exit, last log lines) are for
    /// the "Heron's core stopped" card's Copy button, not for a screen's text.
    case coreStopped(details: String)
    case failed(String)
}

extension CoreError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .failed(let message), .nameTaken(let message): message
        case .finishChanged: "The finish changed. Review it before saving again."
        case .lookChanged: "The saved look changed. Review it before saving again."
        case .artifactChanged: "This was changed since you opened it."
        case .notFound: "That item no longer exists."
        case .sessionBusy: "Heron is still working on this conversation."
        case .riskNoticeNotAccepted: "Accept the risk notice first."
        case .riskNoticeOutdated: "The risk notice was updated."
        case .coreStopped: "Heron's core isn't running."
        }
    }
}
