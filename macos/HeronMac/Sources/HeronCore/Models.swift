import Foundation
import HeronInspector

// Plain value types the views read. They are shaped after the core's API (heron-v1.md §3 and §4,
// src/store.rs, src/server.rs) so U4b can add decoding without touching a view. U4a decodes nothing.

/// The endpoint line printed by `heron-cli serve --print-endpoint`: `{port, token, background_owner, version}`.
public struct CoreEndpoint: Sendable, Equatable {
    public var port: Int
    public var token: String
    /// False when another `heron serve` already owns schedules and the phone connection.
    public var backgroundOwner: Bool
    public var version: String

    public init(port: Int, token: String, backgroundOwner: Bool, version: String) {
        self.port = port
        self.token = token
        self.backgroundOwner = backgroundOwner
        self.version = version
    }
}

/// `readonly`, `ask`, `auto` or `yolo` (src/permissions.rs `Mode::name`).
public enum PermissionMode: String, Sendable, CaseIterable, Equatable {
    case readonly, ask, auto, yolo

    public var title: String {
        switch self {
        case .readonly: "Read only"
        case .ask: "Ask first"
        case .auto: "Auto"
        case .yolo: "Don't ask"
        }
    }

    public var sentence: String {
        switch self {
        case .readonly: "Heron can look and search, and changes nothing."
        case .ask: "Heron asks before it writes, sends or runs anything."
        case .auto: "Heron does safe things on its own and asks before anything risky."
        case .yolo: "Heron rarely asks. It still does for secrets, and after it has read outside content. Commands stay in the sandbox."
        }
    }

    /// Lower is stricter. `readonly` is 0 and `yolo` is 3.
    public var strictness: Int {
        switch self {
        case .readonly: 0
        case .ask: 1
        case .auto: 2
        case .yolo: 3
        }
    }

    /// The stricter of this ceiling and the desktop mode. A named agent can never be looser than the mode
    /// the owner set for the desktop.
    public func clamped(to desktop: PermissionMode) -> PermissionMode {
        strictness <= desktop.strictness ? self : desktop
    }

    /// Ceilings the editor may offer while the desktop is in this mode: this mode, and every stricter one.
    public var ceilingChoices: [PermissionMode] {
        Self.allCases.filter { $0.strictness <= strictness }
    }
}

/// Kokoro is the default voice. Pocket is optional. `owner` is a Pocket id and stays off until the owner has recorded.
public struct AgentVoice: Sendable, Equatable, Hashable {
    public static let kokoro = "kokoro"
    public static let pocket = "pocket"
    public static let defaultVoiceID = "af_heart"

    public var engine: String
    public var voiceID: String

    public init(engine: String = AgentVoice.kokoro, voiceID: String = AgentVoice.defaultVoiceID) {
        self.engine = engine
        self.voiceID = voiceID
    }

    public static let kokoroDefault = AgentVoice()
    /// The Mac's own voice: what Heron speaks with where no model can run (Intel Macs) and before Agent Link.
    public static let system = "system"
    public static let systemDefault = AgentVoice(engine: AgentVoice.system, voiceID: AgentVoice.system)

    /// `kokoro:af_heart`, the form the Agents screen edits.
    public var label: String { "\(engine):\(voiceID)" }
}

/// One engine from `GET /api/voices`: whether it can speak right now, and if not, why not in the core's words.
public struct VoiceEngineStatus: Sendable, Equatable, Hashable {
    public var id: String
    public var available: Bool
    public var reason: String?

    public init(id: String, available: Bool, reason: String? = nil) {
        self.id = id
        self.available = available
        self.reason = reason
    }
}

/// One voice from `GET /api/voices`, with the name the picker shows.
public struct VoiceChoice: Sendable, Equatable, Hashable {
    public var engine: String
    public var id: String
    public var name: String
    /// False when its files are not on this Mac, so the Mac's own voice would speak instead.
    public var installed: Bool

    public init(engine: String, id: String, name: String, installed: Bool = true) {
        self.engine = engine
        self.id = id
        self.name = name
        self.installed = installed
    }

    public var voice: AgentVoice { AgentVoice(engine: engine, voiceID: id) }
}

/// `GET /api/voices`: the engines and what each can do now, and the voices to pick from. The Swift
/// `VoiceCatalog` is the fallback until this has loaded (and when the core can't be asked).
public struct VoiceListing: Sendable, Equatable {
    public var engines: [VoiceEngineStatus]
    public var voices: [VoiceChoice]

    public init(engines: [VoiceEngineStatus], voices: [VoiceChoice]) {
        self.engines = engines
        self.voices = voices
    }

    /// Engines the picker offers: the ones that can speak. The Mac's own voice always can.
    public var availableEngines: [String] { engines.filter(\.available).map(\.id) }

    /// Why an engine can't speak, nil when it can or the core didn't say.
    public func reason(for engine: String) -> String? {
        engines.first { $0.id == engine && !$0.available }?.reason
    }

    /// The voices of one engine, in the core's order.
    public func voices(for engine: String) -> [VoiceChoice] { voices.filter { $0.engine == engine } }
}

/// `GET /api/voice/speak` could not make sound with the agent's engine: the app speaks with the Mac's voice and
/// shows `reason` (`503 {"reason"}`, or a request that failed).
public struct SpeechUnavailable: Error, Sendable, Equatable {
    public var reason: String
    public init(reason: String) { self.reason = reason }
}

/// Whether an agent's model takes one kind of input.
public enum Sense: String, Sendable, Equatable, Hashable {
    case yes, no
    /// The core can't tell before it tries.
    case maybe
}

/// What an agent's model takes: pictures and sound.
public struct AgentSenses: Sendable, Equatable, Hashable {
    public var see: Sense
    public var hear: Sense

    public init(see: Sense, hear: Sense) {
        self.see = see
        self.hear = hear
    }
}

/// Whether an agent is talking or being talked to, as every window shows it.
public enum AgentVoiceState: String, Sendable, Equatable {
    case speaking, listening, idle
}

/// Something the owner shares with a message: a picture, a recording or a document. It is held in memory until it is sent.
public struct SharedItem: Sendable, Equatable, Identifiable {
    public enum Kind: Sendable, Equatable { case picture, recording, document }

    public var id = UUID()
    public var kind: Kind
    public var name: String
    /// The bytes of a picture or a recording.
    public var data: Data?
    /// A document's text, or the words in a recording.
    public var text: String?

    public init(kind: Kind, name: String, data: Data? = nil, text: String? = nil) {
        self.kind = kind
        self.name = name
        self.data = data
        self.text = text
    }

    /// One entry of a message's `attachments`.
    public var wire: [String: Any] {
        var body: [String: Any] = ["name": name]
        if let data { body["data"] = data.base64EncodedString() }
        if let text { body["text"] = text }
        return body
    }
}

/// Who an agent is, in the owner's words. It shapes how the agent works and speaks, never what it may do.
public struct AgentIdentity: Sendable, Equatable, Hashable, Codable {
    /// What it is, in a few words, such as "Careful code reviewer".
    public var title: String
    public var personality: String
    /// What it is good at, one short phrase each.
    public var expertise: [String]

    public init(title: String = "", personality: String = "", expertise: [String] = []) {
        self.title = title
        self.personality = personality
        self.expertise = expertise
    }
}

/// One named agent from `GET /api/agents`. `heron` is always first and cannot be archived.
public struct NamedAgent: Sendable, Equatable, Identifiable, Hashable {
    public static let defaultID = "heron"

    public var id: String
    public var name: String
    public var callNames: [String]
    public var instructions: String
    public var modeCeiling: PermissionMode
    public var voice: AgentVoice
    /// A model name on the configured provider. nil runs on Heron's own model.
    public var model: String?
    /// The model account it runs on. nil is the provider Heron is set to.
    public var account: String?
    public var identity: AgentIdentity
    /// Whether it can see and hear. nil from a core that doesn't say.
    public var senses: AgentSenses?
    /// It came from a file someone else made.
    public var borrowed: Bool

    public var isDefault: Bool { id == Self.defaultID }

    public init(id: String, name: String, callNames: [String], instructions: String, modeCeiling: PermissionMode, voice: AgentVoice = .kokoroDefault, model: String? = nil, account: String? = nil, identity: AgentIdentity = AgentIdentity(), senses: AgentSenses? = nil, borrowed: Bool = false) {
        self.id = id
        self.name = name
        self.callNames = callNames
        self.instructions = instructions
        self.modeCeiling = modeCeiling
        self.voice = voice
        self.model = model
        self.account = account
        self.identity = identity
        self.senses = senses
        self.borrowed = borrowed
    }

    func matchesName(_ candidate: String) -> Bool {
        let folded = candidate.lowercased()
        return name.lowercased() == folded || callNames.contains { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == folded }
    }

    /// The same id the core makes from a display name: lowercase letters, digits and single hyphens.
    public static func id(from name: String) -> String {
        var id = ""
        for character in name {
            if isASCIIAlphanumeric(character) {
                id.append(String(character).lowercased())
            } else if (character == " " || character == "-"), !id.hasSuffix("-"), !id.isEmpty {
                id.append("-")
            }
        }
        while id.hasSuffix("-") { id.removeLast() }
        return String(id.prefix(40))
    }

    /// The core's check on a model name: short, no spaces or control characters, no leading dash.
    public static func isValidModelName(_ name: String) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty && trimmed.count <= 80 && !trimmed.hasPrefix("-")
            && !trimmed.unicodeScalars.contains { $0.properties.isWhitespace || $0.properties.generalCategory == .control }
    }

    /// Names the core refuses for an agent or a call name.
    public static func isReservedName(_ name: String) -> Bool {
        switch name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "hey", "all", "everyone", "heron": true
        default: false
        }
    }

    private static func isASCIIAlphanumeric(_ character: Character) -> Bool {
        guard character.unicodeScalars.count == 1, let scalar = character.unicodeScalars.first, scalar.isASCII else { return false }
        let value = scalar.value
        return (value >= 48 && value <= 57) || (value >= 65 && value <= 90) || (value >= 97 && value <= 122)
    }
}

/// The core alone decides whether the window has ended. The Mac uses the deadline to check again.
public struct UnrestrictedMode: Decodable, Sendable, Equatable {
    public let active: Bool
    public let expiresAt: Int64?
    public let remainingSecs: Int?
    public let expired: Bool?

    public var activeUntil: Date? {
        guard active && expired != true, let expiresAt, expiresAt > 0 else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(expiresAt))
    }
}

/// `GET /api/state`.
public struct CoreState: Sendable, Equatable {
    public var name: String
    public var version: String
    public var model: String
    /// What the sidebar footer names: the CLI provider's short name ("Claude Code") when one is active, else the model.
    /// Nil from a core that predates `model_label`; use `modelDisplayName`.
    public var modelLabel: String?
    public var mode: PermissionMode
    public var workspace: String
    public var paused: Bool
    public var waiting: Int
    public var unread: Int
    public var memories: Int
    public var onboarded: Bool
    public var riskNoticeAccepted: Bool
    /// The core serves the sandbox kind as a name: `seatbelt`, `bubblewrap` or `none`.
    public var sandbox: String
    public var hasKey: Bool
    /// Whether the core has what it needs to ask a model: a key, a model on this computer, a CLI provider or the demo.
    /// Nil from a core that does not say.
    public var modelReady: Bool?
    /// Unrestricted mode: in conversations typed on this Mac nothing asks, and commands run without the sandbox.
    public var unrestricted: Bool = false
    public var unrestrictedMode: UnrestrictedMode?
    public var unrestrictedUntil: Date? { unrestrictedMode?.activeUntil }

    /// On macOS the sandbox is on when the core reports anything but `none`.
    public var sandboxOn: Bool { sandbox != "none" }

    /// `modelLabel` when the core serves a non-empty one, else the model name.
    public var modelDisplayName: String {
        if let label = modelLabel?.trimmingCharacters(in: .whitespaces), !label.isEmpty { return label }
        return model
    }

    public init(name: String, version: String, model: String, modelLabel: String? = nil, mode: PermissionMode, workspace: String,
                paused: Bool, waiting: Int, unread: Int, memories: Int, onboarded: Bool,
                riskNoticeAccepted: Bool, sandbox: String, hasKey: Bool) {
        self.name = name; self.version = version; self.model = model; self.modelLabel = modelLabel; self.mode = mode
        self.workspace = workspace; self.paused = paused; self.waiting = waiting; self.unread = unread
        self.memories = memories; self.onboarded = onboarded; self.riskNoticeAccepted = riskNoticeAccepted
        self.sandbox = sandbox; self.hasKey = hasKey
    }
}

// MARK: Sessions

public struct SessionSummary: Sendable, Equatable, Identifiable {
    public var id: String
    public var title: String
    public var updatedAt: Date
    public var messages: Int
    /// Listed first in the sidebar.
    public var pinned: Bool
    /// Listed only under "Archived".
    public var archived: Bool
    /// Who started it: `user` (typed, Siri), or `talk` and `desk` for words the Mac heard. A core that
    /// does not say is an older one, and every conversation on it was typed.
    public var origin: String

    public init(id: String, title: String, updatedAt: Date, messages: Int, pinned: Bool = false, archived: Bool = false, origin: String = SessionSummary.typedOrigin) {
        self.id = id
        self.title = title
        self.updatedAt = updatedAt
        self.messages = messages
        self.pinned = pinned
        self.archived = archived
        self.origin = origin
    }

    public static let typedOrigin = "user"

    /// Heard at the desk: a Talk or hands-free session. It is outside content, so it sits apart from the owner's own conversations.
    public var isHeardAtTheDesk: Bool { origin == "talk" || origin == "desk" }

    /// A conversation a schedule or an automation wrote. The core leaves these out of the list unless asked.
    public var isScheduledRun: Bool { origin == "schedule" || origin == "automation" }

    /// Work nobody was typing for: a scheduled run, or something Heron started itself. Activity lists these.
    public var isHeronsOwnRun: Bool { isScheduledRun || origin == "proactive" || origin == "organism" }
}

/// One run of a schedule, from `GET /api/schedules/{id}/runs`: a plain job's `job_runs` row or an automation's `runs` row.
public struct ScheduleRun: Sendable, Equatable, Identifiable {
    public enum Source: String, Sendable, Equatable { case job, automation }
    public var source: Source
    public var startedAt: Date
    /// Nil while the run is still going.
    public var finishedAt: Date?
    public var status: String
    public var note: String
    public var tokens: Int
    /// The conversation the run wrote to. Nil for a run from before the link and after the conversation was deleted.
    public var sessionID: String?

    public var id: String { "\(source.rawValue)-\(Int(startedAt.timeIntervalSince1970))" }
    public var statusLabel: String { status == "waiting" ? "Waiting for you" : status.capitalized }
    public var canOpenTranscript: Bool { sessionID != nil }
    /// The text of the transcript button, or of the line that stands in for it.
    public var transcriptLabel: String { canOpenTranscript ? "Open transcript" : "Transcript deleted" }

    public init(source: Source, startedAt: Date, finishedAt: Date?, status: String, note: String, tokens: Int, sessionID: String?) {
        self.source = source
        self.startedAt = startedAt
        self.finishedAt = finishedAt
        self.status = status
        self.note = note
        self.tokens = tokens
        self.sessionID = sessionID
    }
}

/// Where a spoken turn was heard. Siri is not one of these: it stays on `/api/ask`.
public enum UtteranceSource: String, Sendable, Equatable {
    case talk
    case desk
}

/// One finished phrase for `POST /api/voice/utterance`. Times are host milliseconds (`HostClock`). Until the
/// Mac has an enrollment there is no evidence to send, so the core takes the words as outside content.
public struct SpokenUtterance: Sendable, Equatable {
    public var text: String
    public var source: UtteranceSource
    public var startMs: Int64
    public var endMs: Int64
    public var heronSpeaking: Bool
    public var lastPlaybackEndMs: Int64?
    /// Heron's own voice was playing during the phrase itself, with no margin around it.
    public var overlapsPlayback: Bool = false
    /// Another app was playing sound, or could have been, so the words may be a video's.
    public var othersPlaying: Bool = false
    /// Face and voice scores for this phrase, once the owner is enrolled. Numbers only.
    public var evidence: UtteranceEvidence?
    /// What was in the message box when Talk heard this. Hands-free phrases carry nothing.
    public var attachments: [SharedItem] = []
    /// Said on a voice call: the agent answers in a few spoken sentences, and a new question ends its last answer.
    public var isCall = false
    /// The owner talked over the last answer, so they may not have heard its end.
    public var interrupted = false

    public init(text: String, source: UtteranceSource, startMs: Int64, endMs: Int64, heronSpeaking: Bool = false, lastPlaybackEndMs: Int64? = nil,
                evidence: UtteranceEvidence? = nil) {
        self.text = text
        self.source = source
        self.startMs = startMs
        self.endMs = endMs
        self.heronSpeaking = heronSpeaking
        self.lastPlaybackEndMs = lastPlaybackEndMs
        self.evidence = evidence
    }
}

/// The core's ruling on a spoken turn: the `verdict` event that opens the reply.
public struct SpokenVerdict: Sendable, Equatable {
    /// True only for a turn that passed every check. Everything else is outside content.
    public var isOwner: Bool
    /// Why it was outside content (`no_evidence`, `not_enrolled`, …), as the core names it.
    public var reason: String
    public var sessionID: String
    /// Who answers: the agent the words named, or else the one the owner was talking with.
    public var agentID: String?

    public init(isOwner: Bool, reason: String, sessionID: String, agentID: String? = nil) {
        self.isOwner = isOwner
        self.reason = reason
        self.sessionID = sessionID
        self.agentID = agentID
    }
}

/// What `POST /api/voice/utterance` did with a phrase.
public enum UtteranceOutcome: Sendable, Equatable {
    /// A run started in the conversation the verdict names.
    case started(verdict: SpokenVerdict, runID: String)
    /// The open conversation is a team's: the words go in the message box, for the owner to read and send.
    case draft(String)
    /// A hands-free phrase that was not addressed to Heron. Nothing was stored.
    case dropped
    /// A stop command ("stop", "not now"). Nothing was stored. `mutedUntilMs` is when spoken alerts are muted until, on the
    /// wall clock in milliseconds, after a "not now"; nil for a plain "stop".
    case stop(mutedUntilMs: Int64?)
}

public struct ToolCallInfo: Sendable, Equatable, Identifiable {
    public var id: String
    public var name: String
    public var summary: String
    public var ok: Bool?
    public var durationMs: Int?
    /// True when the step read outside content (the core's untrusted-output flag).
    public var untrusted: Bool

    public init(id: String, name: String, summary: String, ok: Bool?, durationMs: Int?, untrusted: Bool) {
        self.id = id
        self.name = name
        self.summary = summary
        self.ok = ok
        self.durationMs = durationMs
        self.untrusted = untrusted
    }
}

public struct SessionMessage: Sendable, Equatable, Identifiable {
    public var id: Int
    /// `user` or `assistant`. Tool results are folded into `toolCalls`.
    public var role: String
    public var content: String
    public var toolCalls: [ToolCallInfo]
    /// The passages from the owner's files that `content` cites as `[1]`, `[2]`.
    public var sources: [FileSource]

    public init(id: Int, role: String, content: String, toolCalls: [ToolCallInfo], sources: [FileSource] = []) {
        self.id = id
        self.role = role
        self.content = content
        self.toolCalls = toolCalls
        self.sources = sources
    }
}

/// `GET /api/sessions/{id}`.
public struct SessionDetail: Sendable, Equatable {
    public var id: String
    public var title: String
    public var messages: [SessionMessage]
    public var busy: Bool
    public var interrupted: Bool
    /// The conversation has read outside content (the taint flag).
    public var tainted: Bool
    /// Who started it. A core that does not say is an older one; typed is the default.
    public var origin: String
    /// The chat a team of bots works in.
    public var isTeam: Bool
    /// Messages the owner sent that Heron has not read yet.
    public var waiting: [WaitingMessage]
    /// It follows a job or a bot someone else wrote.
    public var borrowed: Bool
    /// The id of the agent it belongs to, also one that was removed. Nil from an older core.
    public var agent: String?

    public init(id: String, title: String, messages: [SessionMessage], busy: Bool, interrupted: Bool, tainted: Bool, origin: String = SessionSummary.typedOrigin, isTeam: Bool = false, waiting: [WaitingMessage] = [], borrowed: Bool = false, agent: String? = nil) {
        self.id = id
        self.title = title
        self.messages = messages
        self.busy = busy
        self.interrupted = interrupted
        self.tainted = tainted
        self.origin = origin
        self.isTeam = isTeam
        self.waiting = waiting
        self.borrowed = borrowed
        self.agent = agent
    }

    /// A conversation a schedule or an automation wrote. Opening one is read-only.
    public var isScheduledRun: Bool { origin == "schedule" || origin == "automation" }
}

// MARK: Approvals

/// A live approval from the `approval` event.
public struct ApprovalRequest: Sendable, Equatable, Identifiable {
    public var id: String
    public var tool: String
    public var summary: String
    /// The effect label from the core: `write`, `exec`, `external`, `sensitive-write`, ...
    public var risk: String
    public var detail: String
    public var alwaysRule: String?
    public var canAlways: Bool
    /// What "Always allow" covers, in the core's words.
    public var alwaysText: String?
    /// It also covers risky actions, or ones after outside content, so it takes a second press.
    public var alwaysSerious: Bool
    /// The website "Always allow" can be held to, and the core's sentence for that. Nil where it isn't offered.
    public var alwaysSite: String?
    public var alwaysSiteText: String?
    public var canSession: Bool
    /// Not in the §4 event table: whether the conversation had read outside content, and what.
    /// The client derives them (see DESIGN-CHOICES.md); the stub sets them directly.
    public var tainted: Bool
    public var outsideSource: String?
    /// One line of why, from the run ("Heron wants to save the reply draft for Northwind.").
    public var reason: String?
    public var sessionID: String?
    /// The name of who asks. Nil from an older core.
    public var asker: String?
    /// It was asked in quiet hours, so it is told without a sound.
    public var quiet: Bool

    /// Sends, deletes, spends and other actions that can't be undone.
    public var isHighRisk: Bool {
        ["sensitive", "sensitive-write", "DANGEROUS", "refused", "forbidden", "external", "egress"].contains(risk)
    }

    public init(id: String, tool: String, summary: String, risk: String, detail: String, alwaysRule: String?, canAlways: Bool, canSession: Bool, tainted: Bool, outsideSource: String?, reason: String?, sessionID: String?,
                alwaysText: String? = nil, alwaysSerious: Bool = false, alwaysSite: String? = nil, alwaysSiteText: String? = nil,
                asker: String? = nil, quiet: Bool = false) {
        self.asker = asker
        self.quiet = quiet
        self.id = id
        self.tool = tool
        self.summary = summary
        self.risk = risk
        self.detail = detail
        self.alwaysRule = alwaysRule
        self.canAlways = canAlways
        self.alwaysText = alwaysText
        self.alwaysSerious = alwaysSerious
        self.alwaysSite = alwaysSite
        self.alwaysSiteText = alwaysSiteText
        self.canSession = canSession
        self.tainted = tainted
        self.outsideSource = outsideSource
        self.reason = reason
        self.sessionID = sessionID
    }

    /// The choice of one website, only where "Always allow" is offered at all.
    public var siteChoice: AlwaysSiteChoice? { canAlways ? AlwaysSiteChoice(site: alwaysSite, text: alwaysSiteText) : nil }
}

/// "Always allow" held to one website: the site, and the core's sentence for it.
public struct AlwaysSiteChoice: Sendable, Equatable {
    public var site: String
    public var text: String

    /// Nil unless the core sent both, so a half-sent offer is not shown.
    public init?(site: String?, text: String?) {
        guard let site, !site.isEmpty, let text, !text.isEmpty else { return nil }
        self.site = site
        self.text = text
    }
}

public enum ApprovalDecision: String, Sendable, Equatable {
    case once, always, session, deny
    /// "Always allow", on the offered website only.
    case alwaysSite = "always_site"
}

/// A parked approval (`GET /api/approvals`, src/store.rs `ParkedApproval`).
public struct ParkedApproval: Sendable, Equatable, Identifiable {
    public var id: Int
    public var timestamp: Date
    public var sessionID: String
    public var tool: String
    public var summary: String
    public var detail: String
    public var risk: String
    public var tainted: Bool
    /// What Heron was doing at the time (the job or suggestion title).
    public var origin: String
    /// The title of the conversation that asked. Nil when a job did, and then `origin` is its name.
    public var chat: String?
    public var status: String
    /// The core's name for what this card says. A yes sends it back, so it counts for this card only.
    public var card: String
    /// What "Always allow" covers, in the core's words. Nil where it isn't offered.
    public var alwaysText: String?
    /// The website "Always allow" can be held to, and the core's sentence for that. Nil where it isn't offered.
    public var alwaysSite: String?
    public var alwaysSiteText: String?

    /// The choice of one website, only where "Always allow" is offered at all.
    public var siteChoice: AlwaysSiteChoice? { alwaysText != nil ? AlwaysSiteChoice(site: alwaysSite, text: alwaysSiteText) : nil }

    public var isHighRisk: Bool {
        ["sensitive", "sensitive-write", "DANGEROUS", "refused", "forbidden", "external", "egress"].contains(risk)
    }

    public init(id: Int, timestamp: Date, sessionID: String, tool: String, summary: String, detail: String, risk: String, tainted: Bool, origin: String, status: String, card: String = "", alwaysText: String? = nil, alwaysSite: String? = nil, alwaysSiteText: String? = nil, chat: String? = nil) {
        self.chat = chat
        self.id = id
        self.timestamp = timestamp
        self.sessionID = sessionID
        self.tool = tool
        self.summary = summary
        self.detail = detail
        self.risk = risk
        self.tainted = tainted
        self.origin = origin
        self.status = status
        self.card = card
        self.alwaysText = alwaysText
        self.alwaysSite = alwaysSite
        self.alwaysSiteText = alwaysSiteText
    }
}

/// `always` is yes, and yes to every later one like it.
/// `alwaysSite` is the same, for the offered website only.
public enum ParkedAction: String, Sendable, Equatable {
    case approve, always, dismiss
    case alwaysSite = "always_site"
}

// MARK: Today, inbox, memory, tasks, schedules, activity

public struct CalendarEvent: Sendable, Equatable, Identifiable {
    public var id: String
    public var title: String
    /// Nil when the core's text for the time isn't a date ("tomorrow 10:00"); then `whenText` is what to show.
    public var start: Date?
    public var place: String?
    /// The time as the core served it (`GET /api/today` sends `"Title — When: tomorrow 10:00"` lines, not dates).
    public var whenText: String

    public init(id: String, title: String, start: Date?, place: String?, whenText: String = "") {
        self.id = id
        self.title = title
        self.start = start
        self.place = place
        self.whenText = whenText
    }
}

public struct DueTask: Sendable, Equatable, Identifiable {
    public var id: Int
    public var title: String
    public var due: String?
    public var overdue: Bool

    public init(id: Int, title: String, due: String?, overdue: Bool) {
        self.id = id
        self.title = title
        self.due = due
        self.overdue = overdue
    }
}

/// `GET /api/today`.
public struct TodaySummary: Sendable, Equatable {
    public var events: [CalendarEvent]
    public var calendarChanges: [String]
    public var mailProgress: [String]
    public var dueTasks: [DueTask]
    public var openTasks: Int
    public var heronTasks: Int
    public var waiting: Int
    public var unconfirmed: Int
    public var newMail: Int
    public var unread: Int
    public var paused: Bool

    public init(events: [CalendarEvent], dueTasks: [DueTask], openTasks: Int, heronTasks: Int, waiting: Int, unconfirmed: Int, newMail: Int, unread: Int, paused: Bool, calendarChanges: [String] = [], mailProgress: [String] = []) {
        self.events = events
        self.calendarChanges = calendarChanges
        self.mailProgress = mailProgress
        self.dueTasks = dueTasks
        self.openTasks = openTasks
        self.heronTasks = heronTasks
        self.waiting = waiting
        self.unconfirmed = unconfirmed
        self.newMail = newMail
        self.unread = unread
        self.paused = paused
    }
}

public struct InboxItem: Sendable, Equatable, Identifiable {
    public var id: Int
    public var timestamp: Date
    public var title: String
    public var body: String
    public var read: Bool

    public init(id: Int, timestamp: Date, title: String, body: String, read: Bool) {
        self.id = id
        self.timestamp = timestamp
        self.title = title
        self.body = body
        self.read = read
    }
}

public struct Suggestion: Sendable, Equatable, Identifiable {
    public var id: Int
    public var timestamp: Date
    public var title: String
    public var why: String
    public var prompt: String
    /// new | prepared | waiting | done | failed | accepted | dismissed
    public var status: String
    /// A suggestion card's class: `run` (approving starts its fixed brief in a conversation the core opens)
    /// or `direct` (status only). nil for an older suggestion, which carries its own `prompt`.
    public var cardClass: String?
    /// What the card was made from, in the core's words: "An email from ana@example.com, today 09:41".
    public var evidence: [String]
    /// The whole brief of work a bot offered. nil for every other card, whose brief is Heron's own.
    public var brief: String?
    /// The conversation Heron did the work in.
    public var sessionID: String?

    /// Heron has started it, and a step needs the owner's approval.
    public var isWaiting: Bool { status == "waiting" }

    public init(id: Int, timestamp: Date, title: String, why: String, prompt: String, status: String, cardClass: String? = nil,
                evidence: [String] = [], brief: String? = nil, sessionID: String? = nil) {
        self.id = id
        self.timestamp = timestamp
        self.title = title
        self.why = why
        self.prompt = prompt
        self.status = status
        self.cardClass = cardClass
        self.evidence = evidence
        self.brief = brief
        self.sessionID = sessionID
    }
}

public enum SuggestionAnswer: String, Sendable, Equatable {
    case accept, dismiss, approve
    /// Not now: says nothing about whether it was useful.
    case snooze
    /// "Don't suggest this again": from this sender, meeting, task, checkout or bot; or any work of this kind.
    case neverSource, neverKind

    var body: [String: Any] {
        switch self {
        case .neverSource: ["action": "never", "scope": "source"]
        case .neverKind: ["action": "never", "scope": "kind"]
        default: ["action": rawValue]
        }
    }
}

public struct Memory: Sendable, Equatable, Identifiable {
    public var id: Int
    /// fact, person, project, preference...
    public var kind: String
    public var content: String
    /// user, agent, auto, onboarding, email, calendar, documents, observed, computer.
    public var source: String
    public var confirmed: Bool
    public var uses: Int
    public var createdAt: Date
    /// Whether the core counts `source` as outside content. The core decides; the app never classifies sources.
    public var outside: Bool
    /// For a waiting memory: the confirmed one that confirming it replaces.
    public var corrects: String?
    public var validUntil: Date?
    public var hasExpired: Bool { validUntil.map { $0 <= Date() } ?? false }

    public init(id: Int, kind: String, content: String, source: String, confirmed: Bool, uses: Int, createdAt: Date, outside: Bool = false,
                corrects: String? = nil, validUntil: Date? = nil) {
        self.id = id
        self.kind = kind
        self.content = content
        self.source = source
        self.confirmed = confirmed
        self.uses = uses
        self.createdAt = createdAt
        self.outside = outside
        self.corrects = corrects
        self.validUntil = validUntil
    }
}

/// One change a run made, from `GET /api/runs`.
public struct RunChange: Sendable, Equatable, Hashable {
    public var tool: String
    public var summary: String

    public init(tool: String, summary: String) {
        self.tool = tool
        self.summary = summary
    }
}

/// What `POST /api/runs/{id}/undo-files` answers.
public struct RunUndoResult: Sendable, Equatable {
    public var undone: [String]
    public var conflict: String?
    public var confirm: String?

    public init(undone: [String], conflict: String?, confirm: String?) {
        self.undone = undone
        self.conflict = conflict
        self.confirm = confirm
    }
}

/// One file in `GET /api/runs/{id}/diff`: what the run did to it, as unified-style lines
/// (`@@ …`, ` context`, `-old`, `+new`).
public struct RunFileDiff: Sendable, Equatable, Hashable, Identifiable {
    public var path: String
    /// `created`, `changed`, `deleted` or `unchanged`.
    public var status: String
    public var lines: [String]
    public var added: Int
    public var removed: Int
    public var truncated: Bool
    /// Why the diff isn't shown in full (binary, too large, the run's version is gone).
    public var note: String?

    public var id: String { path }

    public init(path: String, status: String, lines: [String], added: Int, removed: Int, truncated: Bool, note: String?) {
        self.path = path
        self.status = status
        self.lines = lines
        self.added = added
        self.removed = removed
        self.truncated = truncated
        self.note = note
    }
}

/// One run from `GET /api/runs`, with the changes the owner can review.
public struct RunSummary: Sendable, Equatable, Identifiable, Hashable {
    public var id: String
    public var sessionID: String
    public var title: String
    public var origin: String
    public var status: String
    public var started: Date
    public var ended: Date?
    public var files: [RunChange]
    public var memories: [RunChange]
    public var schedules: [RunChange]
    public var shell: [RunChange]

    public init(id: String, sessionID: String, title: String, origin: String, status: String, started: Date, ended: Date?, files: [RunChange], memories: [RunChange], schedules: [RunChange], shell: [RunChange]) {
        self.id = id
        self.sessionID = sessionID
        self.title = title
        self.origin = origin
        self.status = status
        self.started = started
        self.ended = ended
        self.files = files
        self.memories = memories
        self.schedules = schedules
        self.shell = shell
    }

    /// File edits can be put back once the run has finished and it wrote something.
    public var canUndoFiles: Bool { !files.isEmpty && status != "running" }
}

public struct TaskItem: Sendable, Equatable, Identifiable {
    public var id: Int
    public var title: String
    public var notes: String
    /// open | done
    public var status: String
    public var due: String?
    /// `user` or `heron`.
    public var owner: String
    /// "14 of 22 receipts" for work Heron is doing.
    public var progress: String?
    public var completedAt: Date?
    public var slackSource: Bool

    public init(id: Int, title: String, notes: String, status: String, due: String?, owner: String, progress: String?, completedAt: Date?, slackSource: Bool = false) {
        self.slackSource = slackSource
        self.id = id
        self.title = title
        self.notes = notes
        self.status = status
        self.due = due
        self.owner = owner
        self.progress = progress
        self.completedAt = completedAt
    }
}

public struct ScheduleItem: Sendable, Equatable, Identifiable {
    public var id: Int
    public var name: String
    public var prompt: String
    /// "Every day at 07:30" (from `describe_trigger`) or the cron expression.
    public var trigger: String
    public var enabled: Bool
    public var nextRun: Date?
    public var lastRun: Date?
    public var lastResult: String?
    public var tokens: Int
    /// Why a held schedule is held, in one line.
    public var heldReason: String?
    /// "May only read and look things up".
    public var permissionsNote: String
    /// Set when this schedule watches a web page.
    public var page: PageWatch?
    /// A saved automation, whose steps a dry run can list. False for a plain request.
    public var hasSteps: Bool
    public var modelPolicy: JobModelPolicy?

    public init(id: Int, name: String, prompt: String, trigger: String, enabled: Bool, nextRun: Date?, lastRun: Date?, lastResult: String?, tokens: Int, heldReason: String?, permissionsNote: String, page: PageWatch? = nil, hasSteps: Bool = false, modelPolicy: JobModelPolicy? = nil) {
        self.id = id
        self.name = name
        self.prompt = prompt
        self.trigger = trigger
        self.enabled = enabled
        self.nextRun = nextRun
        self.lastRun = lastRun
        self.lastResult = lastResult
        self.tokens = tokens
        self.heldReason = heldReason
        self.permissionsNote = permissionsNote
        self.page = page
        self.hasSteps = hasSteps
        self.modelPolicy = modelPolicy
    }
}

/// One step of a dry run: what it would do.
public struct ScheduleDryRunStep: Sendable, Equatable, Identifiable {
    public enum Decision: String, Sendable, Decodable { case allowed, asks, refused }

    /// The step's place in the report: a step in a loop is listed more than once.
    public var id: Int
    public var stepID: String
    /// How deep inside branches and loops the step is.
    public var depth: Int
    public var what: String
    public var input: String?
    /// What the job's permissions say. Nil for a step that uses no tool.
    public var decision: Decision?
    /// `"check" is yes`, when only a real run can tell whether the step comes up.
    public var onlyIf: String?
    /// False when an earlier step would already have ended the run.
    public var reached: Bool

    public init(id: Int, stepID: String, depth: Int = 0, what: String, input: String? = nil, decision: Decision? = nil, onlyIf: String? = nil, reached: Bool = true) {
        self.id = id
        self.stepID = stepID
        self.depth = depth
        self.what = what
        self.input = input
        self.decision = decision
        self.onlyIf = onlyIf
        self.reached = reached
    }
}

/// `GET /api/schedules/{id}/dry-run`: what each step of a saved automation would do, with nothing done.
public struct ScheduleDryRun: Sendable, Equatable {
    public var steps: [ScheduleDryRunStep]
    /// The step no run gets past, and why.
    public var endsAt: String?
    public var ends: String?
    public var wouldAsk: Int
    public var wouldRefuse: Int
    public var usesModel: Bool

    public init(steps: [ScheduleDryRunStep], endsAt: String? = nil, ends: String? = nil, wouldAsk: Int = 0, wouldRefuse: Int = 0, usesModel: Bool = false) {
        self.steps = steps
        self.endsAt = endsAt
        self.ends = ends
        self.wouldAsk = wouldAsk
        self.wouldRefuse = wouldRefuse
        self.usesModel = usesModel
    }
}

public struct AuditEntry: Sendable, Equatable, Identifiable {
    public var id: Int
    public var timestamp: Date
    public var sessionID: String
    public var tool: String
    public var args: String
    /// allowed, approved, approved-always, approved-for-conversation, refused...
    public var decision: String
    public var result: String
    public var provider: String
    public var cliVersion: String
    /// The agent that owned the conversation when the action was taken. Older rows, and the default agent, are `heron`.
    public var agentID: String
    public var agentName: String
    /// Outside content (a web page, an email, another app) was in the run when this step was decided, the
    /// same mark an approval card carries. False for rows from a core that does not send it.
    public var tainted: Bool

    public var isRefused: Bool { decision.contains("refus") || decision.contains("denied") }
    public var isChange: Bool { !["read_file", "list_dir", "search_files", "find_files", "web_search", "read_artifact", "list_artifacts"].contains(tool) }

    public init(id: Int, timestamp: Date, sessionID: String, tool: String, args: String, decision: String, result: String, provider: String, cliVersion: String, agentID: String = NamedAgent.defaultID, agentName: String = "Heron", tainted: Bool = false) {
        self.id = id
        self.timestamp = timestamp
        self.sessionID = sessionID
        self.tool = tool
        self.args = args
        self.decision = decision
        self.result = result
        self.provider = provider
        self.cliVersion = cliVersion
        self.agentID = agentID
        self.agentName = agentName
        self.tainted = tainted
    }
}

public struct AuditLog: Sendable, Equatable {
    public var entries: [AuditEntry]
    public var intact: Bool

    public init(entries: [AuditEntry], intact: Bool) {
        self.entries = entries
        self.intact = intact
    }
}

/// One outbound connection the core recorded (`GET /api/egress`): where Heron's tools sent data, and whether it went.
public struct EgressEntry: Sendable, Equatable, Identifiable {
    public var id: Int
    public var timestamp: Date
    public var host: String
    /// Where the conversation came from: `desktop`, `telegram`, `daemon` (schedules and automations) or `mcp`.
    public var surface: String
    public var agent: String
    public var sessionID: String
    public var bytes: Int
    /// `allowed` or `denied`.
    public var decision: String

    public var isDenied: Bool { decision == "denied" }

    public init(id: Int, timestamp: Date, host: String, surface: String, agent: String, sessionID: String, bytes: Int, decision: String) {
        self.id = id
        self.timestamp = timestamp
        self.host = host
        self.surface = surface
        self.agent = agent
        self.sessionID = sessionID
        self.bytes = bytes
        self.decision = decision
    }
}

// MARK: Persona, risk notice, providers, settings

public struct Persona: Sendable, Equatable {
    public static let nameLimit = 40

    public static func nameProblem(_ input: String) -> String? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "Give the main bot a name." }
        guard trimmed.unicodeScalars.count <= nameLimit else { return "Use at most \(nameLimit) characters." }
        // The core also checks contextual joiners and selectors, which ordinary emoji can contain.
        let hidden = input.unicodeScalars.contains { scalar in
            switch scalar.value {
            case 0xAD, 0x34F, 0x61C, 0x115F, 0x1160, 0x17B4, 0x17B5, 0x180E, 0x200B, 0x200E, 0x200F,
                 0x2028...0x202E, 0x2060...0x2064, 0x2066...0x206F, 0x3164, 0xFEFF, 0xFFA0: true
            default: false
            }
        }
        if hidden || trimmed.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }) {
            return "Remove hidden characters and line breaks from the name."
        }
        return nil
    }

    public var name: String
    public var text: String
    public var isDefault: Bool
    public var maxCharacters: Int

    public init(name: String, text: String, isDefault: Bool, maxCharacters: Int) {
        self.name = name
        self.text = text
        self.isDefault = isDefault
        self.maxCharacters = maxCharacters
    }
}

/// `GET /api/risk-notice`. The text is shown exactly as served.
public struct RiskNotice: Sendable, Equatable {
    public var version: Int
    public var text: String
    public var acceptedVersion: Int?

    public init(version: Int, text: String, acceptedVersion: Int?) {
        self.version = version
        self.text = text
        self.acceptedVersion = acceptedVersion
    }
}

/// `GET /api/providers`, one row per registry entry.
/// How the core can install a missing CLI, from its own table (`install` in `GET /api/providers`).
public enum InstallOffer: Sendable, Equatable {
    /// `npm install -g pkg@version` or `brew install formula`: the exact command the sheet shows and Install runs.
    /// `runsInstallScripts` is true when that command runs the package's lifecycle scripts.
    case command(String, viaHomebrew: Bool, runsInstallScripts: Bool)
    /// Nothing Heron may run: the vendor's own page.
    case page(URL)
    case none
}

/// One poll of an install (`GET /api/providers/{id}/install?from=N`).
public struct InstallJobStatus: Sendable, Equatable {
    public var lines: [String]
    /// Pass this as `from` on the next poll.
    public var next: Int
    /// Lines before the core's 500-line buffer were asked for.
    public var dropped: Bool
    public var done: Bool
    public var exitCode: Int?
    public var error: String?
    /// After a clean exit: whether the binary was found again.
    public var installed: Bool?

    public init(lines: [String], next: Int, dropped: Bool = false, done: Bool, exitCode: Int? = nil, error: String? = nil, installed: Bool? = nil) {
        self.lines = lines; self.next = next; self.dropped = dropped; self.done = done
        self.exitCode = exitCode; self.error = error; self.installed = installed
    }
}

public struct ProviderStatus: Sendable, Equatable, Identifiable {
    public var id: String
    public var displayName: String
    public var installed: Bool
    public var version: String?
    /// "2.0 to 2.1", when the registry has a tested range.
    public var testedRange: String?
    public var inRange: Bool
    public var loggedIn: Bool
    public var experimental: Bool
    public var versionAccepted: Bool
    public var loginCommand: String
    public var authKind: String
    public var isActive: Bool
    public var install: InstallOffer

    public init(id: String, displayName: String, installed: Bool, version: String?, testedRange: String?, inRange: Bool, loggedIn: Bool, experimental: Bool, versionAccepted: Bool, loginCommand: String, authKind: String, isActive: Bool, install: InstallOffer = .none) {
        self.install = install
        self.id = id
        self.displayName = displayName
        self.installed = installed
        self.version = version
        self.testedRange = testedRange
        self.inRange = inRange
        self.loggedIn = loggedIn
        self.experimental = experimental
        self.versionAccepted = versionAccepted
        self.loginCommand = loginCommand
        self.authKind = authKind
        self.isActive = isActive
    }

    /// The Settings row line for a signed-in provider. An experimental provider is
    /// labelled "experimental, not tested yet" and never shows its tested range.
    public var signedInLine: String {
        let middle: String? = experimental ? "experimental, not tested yet" : testedRange.map { "tested range \($0)" }
        return ["Version \(version ?? "unknown")", middle, authKind].compactMap { $0 }.joined(separator: " · ")
    }
}

public struct Grant: Sendable, Equatable, Identifiable {
    public var rule: String
    /// `read` for `read:` rules, `tool` for the rest.
    public var kind: String
    /// What the rule covers, in the core's words. Empty from an older core.
    public var text: String
    /// When it was allowed. Nil for one from the settings file or from before this was kept.
    public var given: Date?
    /// When it was last used, as far as recent activity shows. Nil says nothing about older use.
    public var lastUsed: Date?
    public var id: String { rule }

    public init(rule: String, kind: String, text: String = "", given: Date? = nil, lastUsed: Date? = nil) {
        self.rule = rule
        self.kind = kind
        self.text = text
        self.given = given
        self.lastUsed = lastUsed
    }
}

/// One "never" rule from `GET /api/nevers`: something Heron always refuses, whatever the permission mode.
public struct NeverRule: Sendable, Equatable, Identifiable {
    /// The exact rule, such as `web_fetch:*` or `shell:*sudo*`. `DELETE /api/nevers` takes it back verbatim.
    public var rule: String
    /// The tool the rule is about (`web_fetch`).
    public var tool: String
    /// Whether `config.toml` lists the rule. False means only Heron's own store holds it.
    public var inFile: Bool
    public var id: String { rule }

    public init(rule: String, tool: String, inFile: Bool) {
        self.rule = rule
        self.tool = tool
        self.inFile = inFile
    }
}

/// One "always ask" rule from `GET /api/ask-rules` (heron-parity.md CUJ P-4): a call it matches asks every time,
/// in every mode, Yolo included, and only **Allow once** or **Deny** answers it.
public struct AskRule: Sendable, Equatable, Identifiable {
    /// The exact glob on `tool:summary`, such as `shell:*git push*`. `DELETE /api/ask-rules` takes it back verbatim.
    public var rule: String
    /// The tool the rule is about (`shell`).
    public var tool: String
    /// Whether `config.toml` lists the rule.
    public var inFile: Bool
    public var id: String { rule }

    public init(rule: String, tool: String, inFile: Bool) {
        self.rule = rule
        self.tool = tool
        self.inFile = inFile
    }
}

public struct RuleNotice: Sendable, Equatable, Identifiable {
    public var rule: String
    public var notice: String
    public var id: String { rule }

    public init(rule: String, notice: String) {
        self.rule = rule
        self.notice = notice
    }
}

/// One request to connect a place Heron learns from (`POST /api/sources/{name}`, heron-v1.md §3). The email
/// password is carried by this value only for the one request: the core proves the sign-in and stores it itself.
public enum SourceConnection: Sendable, Equatable, CustomStringConvertible {
    case documents(path: String)
    /// A calendar's private ICS link.
    case calendar(url: String)
    case email(host: String, username: String, password: String, port: Int?, tls: Bool?)
    /// Scans this Mac (the apps and files Heron may read).
    case computer
    /// Events the app read from the Mac's Calendar app (EventKit); each sync replaces the last.
    case localCalendar(events: [LocalCalendarEvent], refreshRevision: String? = nil)
    /// Inbox messages the app read from the Mac's Mail app (Apple Events); each sync replaces the last.
    case localMail(messages: [LocalMailMessage], refreshRevision: String? = nil)

    /// iCloud Mail is the `email` IMAP source with iCloud's server filled in: imap.mail.me.com, port 993, TLS,
    /// and the full address as the username. The app-specific password goes to the core once, as any IMAP password does.
    public static let iCloudMailHost = "imap.mail.me.com"

    public static func iCloudMail(address: String, password: String) -> SourceConnection {
        .email(host: iCloudMailHost, username: address, password: password, port: 993, tls: true)
    }

    /// The `{name}` in the route, and the id of the matching `ConnectionInfo`.
    public var sourceID: String {
        switch self {
        case .documents: "documents"
        case .calendar: "calendar"
        case .email: "email"
        case .computer: "computer"
        case .localCalendar: "calendar_local"
        case .localMail: "mail_local"
        }
    }

    /// Never prints the password.
    public var description: String {
        switch self {
        case .email(let host, let username, _, _, _): "email(\(username)@\(host), password hidden)"
        case .localCalendar(let events, _): "calendar_local(\(events.count) events)"
        case .localMail(let messages, _): "mail_local(\(messages.count) messages)"
        default: sourceID
        }
    }
}

/// "1 item", "2 items": the count with its noun in the right number.
public func countPhrase(_ count: Int, _ singular: String, _ plural: String? = nil) -> String {
    "\(count) \(count == 1 ? singular : (plural ?? singular + "s"))"
}

/// One event read from the Mac's Calendar app, as `POST /api/sources/calendar_local` takes it.
public struct LocalCalendarEvent: Sendable, Equatable {
    public var uid: String
    public var title: String
    /// Unix seconds.
    public var start: Int
    public var end: Int?
    public var allDay: Bool
    public var location: String
    /// What the owner answered to an invite: `accepted`, `tentative`, `declined` or `pending`. Empty when it was none.
    public var reply: String

    public init(uid: String, title: String, start: Int, end: Int? = nil, allDay: Bool = false, location: String = "", reply: String = "") {
        self.reply = reply
        self.uid = uid; self.title = title; self.start = start; self.end = end; self.allDay = allDay; self.location = location
    }
}

/// One inbox message read from the Mac's Mail app, as `POST /api/sources/mail_local` takes it.
public struct LocalMailMessage: Sendable, Equatable {
    /// The Message-ID header: stable, and the same message in two accounts is one.
    public var id: String
    public var from: String
    public var subject: String
    /// Unix seconds.
    public var date: Int
    /// The Mail account it arrived in.
    public var account: String
    /// Plain text, truncated.
    public var body: String

    public init(id: String, from: String = "", subject: String = "", date: Int, account: String = "", body: String = "") {
        self.id = id; self.from = from; self.subject = subject; self.date = date; self.account = account; self.body = body
    }
}

/// The accounts one sign-in can connect (`/api/oauth/{provider}`): each gives Email and Calendar, read-only.
public enum OAuthProviderID: String, CaseIterable, Sendable, Identifiable {
    case google, microsoft
    public var id: String { rawValue }
    public var displayName: String { self == .google ? "Google" : "Microsoft" }
}

/// The most accounts the core lets one provider hold (`max_accounts`), until it says otherwise.
public let defaultMaxOAuthAccounts = 5

/// One account of a provider, in `GET /api/oauth` (`accounts[]`). The id is the core's account ID: 32 hex characters.
public struct OAuthAccount: Sendable, Equatable, Identifiable {
    public var id: String
    /// The signed-in address, when the core recorded one.
    public var label: String?
    public var connected: Bool
    /// True when the provider stopped accepting the sign-in: the row is "Signed out" and offers Sign in again.
    public var needsSignIn: Bool
    public var mailProgress: String?

    public init(id: String, label: String? = nil, connected: Bool = true, needsSignIn: Bool = false, mailProgress: String? = nil) {
        self.mailProgress = mailProgress
        self.id = id; self.label = label; self.connected = connected; self.needsSignIn = needsSignIn
    }
}

/// One provider in `GET /api/oauth`, with every account Heron holds for it.
public struct OAuthProviderStatus: Sendable, Equatable, Identifiable {
    public var provider: OAuthProviderID
    /// False when a sign-in could not finish: no client ID, or for Google no client secret. The sign-in button stays off.
    public var clientConfigured: Bool
    public var readOnly: Bool
    /// True when any account is connected.
    public var connected: Bool
    public var maxAccounts: Int
    /// The account from before several accounts per provider hasn't finished moving yet.
    public var upgradePending: Bool
    public var accounts: [OAuthAccount]
    /// The client ID of the owner's own Google app, when one is set up. Its secret never leaves the core.
    public var ownClientID: String?
    public var id: String { provider.rawValue }

    public init(provider: OAuthProviderID, clientConfigured: Bool = true, readOnly: Bool = true, connected: Bool? = nil,
                maxAccounts: Int = defaultMaxOAuthAccounts, upgradePending: Bool = false, accounts: [OAuthAccount] = [], ownClientID: String? = nil) {
        self.provider = provider
        self.clientConfigured = clientConfigured
        self.readOnly = readOnly
        self.connected = connected ?? accounts.contains { $0.connected }
        self.maxAccounts = maxAccounts
        self.upgradePending = upgradePending
        self.accounts = accounts
        self.ownClientID = ownClientID
    }
}

/// `POST /api/oauth/{provider}/start`: the consent page to open and the handle to poll for the result.
public struct SignInStart: Sendable, Equatable {
    public var url: URL
    public var attempt: String

    public init(url: URL, attempt: String) {
        self.url = url
        self.attempt = attempt
    }
}

/// `GET /api/oauth/sign-ins/{attempt}`: how one sign-in stands.
public struct SignInStatus: Sendable, Equatable {
    public enum State: String, Sendable, Equatable {
        case waiting, added, renewed, failed, expired
    }

    /// The first read of a new or renewed account's mail and calendar.
    public enum FirstSync: String, Sendable, Equatable {
        case running, done, failed, pending
    }

    public var status: State
    public var provider: OAuthProviderID?
    public var accountID: String?
    public var label: String?
    /// The core's fixed message for a failed sign-in.
    public var message: String?
    /// Nil unless `status` is `added` or `renewed`.
    public var firstSync: FirstSync?
    public var firstSyncMessage: String?

    public init(status: State, provider: OAuthProviderID? = nil, accountID: String? = nil, label: String? = nil, message: String? = nil,
                firstSync: FirstSync? = nil, firstSyncMessage: String? = nil) {
        self.status = status
        self.provider = provider
        self.accountID = accountID
        self.label = label
        self.message = message
        self.firstSync = firstSync
        self.firstSyncMessage = firstSyncMessage
    }
}

/// `DELETE /api/oauth/{provider}/accounts/{id}`.
public struct DisconnectResult: Sendable, Equatable {
    public var removedItems: Int
    public var removedMemories: Int

    public init(removedItems: Int, removedMemories: Int) {
        self.removedItems = removedItems
        self.removedMemories = removedMemories
    }
}

public struct ConnectionInfo: Sendable, Equatable, Identifiable {
    public var id: String
    public var name: String
    public var connected: Bool
    public internal(set) var connectionReported = true
    public internal(set) var oauthAccountsListed: Bool?
    public internal(set) var localRefreshRevision: String?
    public var detail: String

    public init(id: String, name: String, connected: Bool, detail: String) {
        self.id = id
        self.name = name
        self.connected = connected
        self.detail = detail
    }
}

/// `GET /api/settings` (the parts the app shows).
public struct CoreSettings: Sendable, Equatable {
    public enum Unreported: Sendable, Hashable {
        case awareness, keepWorking, readRepliesAloud, agentLink, unrestricted
    }
    public internal(set) var unreported: Set<Unreported> = []
    public var workspace: String
    public var mode: PermissionMode
    public var ruleNotices: [RuleNotice]
    public var allowSubscriptionUnattended: Bool
    /// What keeps the main model from answering now, to follow its provider's name. nil when nothing does.
    public var modelTrouble: String?
    /// Another connected account answers when the chosen one can't. nil from a core that can't do that.
    public var autoMemory: Bool?
    public var switchAccounts: Bool?
    public var connections: [ConnectionInfo]
    public var awareness: Bool {
        didSet { unreported.remove(.awareness) }
    }
    public var phoneConnected: Bool
    /// `[llm] cli_model`: the model a CLI provider is asked for. Empty lets the CLI pick its own.
    public var cliModel: String
    /// `allowlist` (a sandboxed command reaches only `egressAllow`) or `open`.
    public var egress: String
    public var egressAllow: [String]
    public var denyLocalPorts: [Int]
    /// How many identical calls in a row stop a turn; 0 keeps only the nudge.
    public var maxRepeats: Int
    /// Heron's own voice (`voice_engine`, `voice_id`): kokoro, pocket or system. It lives in the core, so the core
    /// speaks with it.
    public var voiceEngine: String
    public var voiceID: String
    /// `espeak_path`: the absolute path of espeak-ng the owner confirmed. Empty is off.
    public var espeakPath: String
    /// `read_replies_aloud`: also speak the replies of typed conversations. Off by default.
    public var readRepliesAloud: Bool
    /// `agent_link`: the one switch behind the camera, the microphone and speaking first. Off by default.
    public var agentLink: Bool
    /// `urgent_senders`: addresses smart triage always treats as urgent (the core keeps them lowercase). Optional.
    public var urgentSenders: [String]
    /// `[llm] provider`: `http` (an API-key endpoint) or a CLI provider id.
    public var provider: String
    /// `[llm] base_url` and `model`: the API-key endpoint and the model asked for there. Used when `provider` is `http`.
    public var baseURL: String
    public var model: String
    /// Where the API key comes from: `saved` (Heron's secret store), `environment`, or `none`. The key itself is never sent.
    public var keySource: String
    /// `conversations_expire_after_days`: 0 keeps every conversation, 7, 30 or 90 deletes the idle ones older than that.
    public var conversationsExpireAfterDays: Int
    /// `keep_working`: a bot team that a restart cut off goes on by itself, and the app keeps the Mac awake. Off by default.
    public var keepWorking: Bool
    /// `model_context_limit`: the context window used for handoff pressure. 0 uses the agent's token budget.
    public var modelContextLimit: Int
    /// `handoff_threshold`: fraction of that window that starts a session handoff.
    public var handoffThreshold: Double
    /// `organism_max_iterations`: how many feedback-loop passes one persistent run may take.
    public var organismMaxIterations: Int
    /// Folders besides the working folder where Heron may read and change files.
    public var workFolders: [String] = []
    /// Heron may ask to run one command outside the sandbox. It asks every time.
    public var askOutsideSandbox: Bool = false
    public var unrestricted: Bool = false {
        didSet { unreported.remove(.unrestricted) }
    }
    public var unrestrictedMode: UnrestrictedMode?

    public init(workspace: String, mode: PermissionMode, ruleNotices: [RuleNotice], allowSubscriptionUnattended: Bool, connections: [ConnectionInfo], awareness: Bool, phoneConnected: Bool,
                cliModel: String = "", egress: String = "allowlist", egressAllow: [String] = [], denyLocalPorts: [Int] = [], maxRepeats: Int = 4,
                voiceEngine: String = AgentVoice.kokoro, voiceID: String = AgentVoice.defaultVoiceID, espeakPath: String = "", readRepliesAloud: Bool = false,
                agentLink: Bool = false, urgentSenders: [String] = [],
                provider: String = "", baseURL: String = "", model: String = "", keySource: String = "none",
                conversationsExpireAfterDays: Int = 0, keepWorking: Bool = false,
                modelContextLimit: Int = 0, handoffThreshold: Double = 0.82, organismMaxIterations: Int = 8) {
        self.agentLink = agentLink
        self.urgentSenders = urgentSenders
        self.provider = provider
        self.baseURL = baseURL
        self.model = model
        self.keySource = keySource
        self.conversationsExpireAfterDays = conversationsExpireAfterDays
        self.keepWorking = keepWorking
        self.modelContextLimit = modelContextLimit
        self.handoffThreshold = handoffThreshold
        self.organismMaxIterations = organismMaxIterations
        self.voiceEngine = voiceEngine
        self.voiceID = voiceID
        self.espeakPath = espeakPath
        self.readRepliesAloud = readRepliesAloud
        self.workspace = workspace
        self.mode = mode
        self.ruleNotices = ruleNotices
        self.allowSubscriptionUnattended = allowSubscriptionUnattended
        self.connections = connections
        self.awareness = awareness
        self.phoneConnected = phoneConnected
        self.cliModel = cliModel
        self.egress = egress
        self.egressAllow = egressAllow
        self.denyLocalPorts = denyLocalPorts
        self.maxRepeats = maxRepeats
    }
}

/// `GET /api/toolchain` and the answer of `POST /api/toolchain/trust`: whether the Rust toolchain a sandboxed command can
/// reach is still the one the owner trusted.
public struct ToolchainStatus: Sendable, Equatable {
    public enum State: String, Sendable, Equatable {
        case trusted
        case noBaseline = "no_baseline"
        case changed
    }

    public var state: State
    public var toolchains: [String]
    /// What changed, as the core names it (`bin/rustc`, or `stable-x:bin/rustc` with several toolchains).
    public var files: [String]
    /// Unix seconds of the change. `trustToolchain(since:)` sends it back, so a change after the owner looked is refused.
    public var since: Int?
    /// The command that was running when the change was seen.
    public var during: String?

    public init(state: State, toolchains: [String] = [], files: [String] = [], since: Int? = nil, during: String? = nil) {
        self.state = state
        self.toolchains = toolchains
        self.files = files
        self.since = since
        self.during = during
    }
}

public struct UsageDay: Sendable, Equatable, Identifiable {
    public var day: String
    public var model: String
    public var promptTokens: Int
    public var completionTokens: Int
    public var id: String { day + model }

    public init(day: String, model: String, promptTokens: Int, completionTokens: Int) {
        self.day = day
        self.model = model
        self.promptTokens = promptTokens
        self.completionTokens = completionTokens
    }
}

public struct UsageReport: Sendable, Equatable {
    public var days: [UsageDay]
    public var monthTokens: Int
    /// AXIOM, the built-in token saver. nil from a core that came before it.
    public var axiom: TokenSaver?
    /// Money spent and its limits. nil from a core that came before them.
    public var spending: Spending?

    public init(days: [UsageDay], monthTokens: Int, axiom: TokenSaver? = nil, spending: Spending? = nil) {
        self.days = days
        self.monthTokens = monthTokens
        self.axiom = axiom
        self.spending = spending
    }
}

/// Whether AXIOM is on, and the core's estimate of the tokens it kept out of requests. An estimate can be below zero:
/// loading a tool the request turned out to need costs a step.
public struct TokenSaver: Sendable, Equatable, Decodable {
    public var enabled: Bool
    public var savedToday: Int
    public var savedMonth: Int

    public init(enabled: Bool, savedToday: Int, savedMonth: Int) {
        self.enabled = enabled
        self.savedToday = savedToday
        self.savedMonth = savedMonth
    }
}

// MARK: Browser handoff and saved logins

/// What a run in the browser is waiting for the owner to do. Heron never does these itself.
public enum BrowserWaitReason: String, Sendable, Equatable, CaseIterable {
    case captcha
    case twoFactor = "two_factor"
    case passkey
    case signIn = "sign_in"

    /// "a CAPTCHA", "a two-factor code", …, as the core words it.
    public var label: String {
        switch self {
        case .captcha: "a CAPTCHA"
        case .twoFactor: "a two-factor code"
        case .passkey: "a passkey or security key"
        case .signIn: "a sign-in"
        }
    }
}

/// A run waiting for the owner in Heron's browser (`GET /api/browser/waiting`, the `browser_waiting` event).
public struct BrowserWaiting: Sendable, Equatable {
    public var sessionID: String
    public var reason: BrowserWaitReason
    /// The page's host, such as `github.com`. Empty when the page had none.
    public var site: String
    public var since: Int

    public init(sessionID: String, reason: BrowserWaitReason, site: String, since: Int) {
        self.sessionID = sessionID
        self.reason = reason
        self.site = site
        self.since = since
    }
}

/// Where a saved login's secret is kept. The app never sees the secret.
public enum SavedLoginVault: Sendable, Equatable {
    case keychain(service: String, account: String?)
    case onePassword(item: String, vault: String?)

    public var source: String {
        switch self {
        case .keychain: "Keychain"
        case .onePassword: "1Password"
        }
    }

    /// The item's name in its vault.
    public var item: String {
        switch self {
        case .keychain(let service, _): service
        case .onePassword(let item, _): item
        }
    }
}

/// A login the owner saved for one https site (`GET /api/logins`). Heron types it only on that site.
public struct SavedLogin: Sendable, Equatable, Identifiable {
    /// The id the model names, such as `work-github`.
    public var id: String
    public var label: String
    /// `https://host[:port]`, from the wire's `site.origin`.
    public var site: String
    public var vault: SavedLoginVault

    public init(id: String, label: String, site: String, vault: SavedLoginVault) {
        self.id = id
        self.label = label
        self.site = site
        self.vault = vault
    }
}
