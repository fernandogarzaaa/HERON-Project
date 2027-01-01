import Foundation

struct PreviewSession {
    var summary: SessionSummary
    var detail: SessionDetail

    init(id: String, title: String, now: Date) {
        summary = SessionSummary(id: id, title: title, updatedAt: now, messages: 0)
        detail = SessionDetail(id: id, title: title, messages: [], busy: false, interrupted: false, tainted: false)
    }

    mutating func append(role: String, content: String, now: Date) {
        detail.messages.append(SessionMessage(id: detail.messages.count, role: role, content: content, toolCalls: []))
        summary.messages = detail.messages.count
        // A finished reply is no longer cut off.
        if role == "assistant" { detail.interrupted = false }
        summary.updatedAt = now
    }
}

/// Long demo content, so overflow can be seen and snapshot-tested (heron-v1.md item 41b): a long risk list,
/// long tool output, long approval details and a long transcript. Nothing here is shown in the running app.
public enum PreviewDemo {
    public static let alwaysWrites = "Heron stops asking before changing files in the working folder this way. It still asks when one is risky, and once it has read a web page, mail or other outside content."

    /// A risk list far taller than the 230 pt risk box, so the box scrolls.
    public static let longRiskNotice = RiskNotice(version: 3, text: longRiskText, acceptedVersion: nil)

    /// A risk list that fits in the box with room to spare, so the box is as tall as its text.
    public static let shortRiskNotice = RiskNotice(
        version: 3,
        text: "**C35-8. Heron can act on your files and accounts.** It reads and changes files in your working folder when you allow it.",
        acceptedVersion: nil)

    /// Twelve "never" rules, taller than the Settings page at its fixed size, so the page scrolls. Every third
    /// rule lives only in Heron's store (not in `config.toml`).
    public static let longNevers: [NeverRule] = (1...12).map { n in
        NeverRule(rule: n % 4 == 0 ? "shell:*blocked-command-\(n)*" : "web_fetch:*blocked-site-\(n).example*",
                  tool: n % 4 == 0 ? "shell" : "web_fetch", inFile: n % 3 != 0)
    }

    public static let longRiskText: String = (1...14).map { n in
        "**R-\(n). Risk number \(n).** This is one entry of a long risk list. It says what can go wrong, why Heron can't prevent it completely, and what Heron does to reduce it, in a few plain sentences so the entry wraps over more than one line in the box."
    }.joined(separator: "\n\n")

    /// What a command printed: dozens of lines, as a tool's preview in the transcript.
    public static let longToolOutput: String = (1...40).map { n in
        "src/module\(n)/handler.swift:\(n * 7): note: processed item \(n) of 40 and wrote the result to ~/Work/out/item-\(n).json"
    }.joined(separator: "\n")

    /// An action text far taller than the approval sheet allows, so "Show details" scrolls.
    public static let longApprovalDetail: String = (1...30).map { n in
        "To: person\(n)@northwind.example   Subject: Friday summary, part \(n)"
    }.joined(separator: "\n")

    /// A delivered Inbox item's text, far taller than the detail pane, so the pane scrolls.
    public static let longInboxBody: String = (1...30).map { n in
        "Result \(n): the Northwind account changed in a way that needs a decision, and Heron wrote down what it found and what it suggests, in a few plain sentences so the entry wraps over more than one line."
    }.joined(separator: "\n\n")

    /// A short exchange whose reply holds `longToolOutput`: the output is longer than the transcript is tall.
    static func toolOutputSession(id: String, now: Date) -> PreviewSession {
        var s = PreviewSession(id: id, title: "Build output", now: now)
        s.append(role: "user", content: "Run the build and show me what it printed.", now: now)
        s.detail.messages.append(SessionMessage(
            id: s.detail.messages.count, role: "assistant", content: "The build finished. Here is what it printed.",
            toolCalls: [ToolCallInfo(id: "t-out", name: "shell", summary: longToolOutput, ok: true, durationMs: 1_240, untrusted: false)]))
        s.summary.messages = s.detail.messages.count
        return s
    }

    /// A conversation of 16 messages, with the long tool output in one reply.
    static func longSession(id: String, now: Date) -> PreviewSession {
        var s = PreviewSession(id: id, title: "Quarterly review", now: now)
        for n in 1...8 {
            s.append(role: "user", content: "Question \(n): what changed in the Northwind account this quarter, and what should I do about item \(n)?", now: now)
            var reply = SessionMessage(
                id: s.detail.messages.count, role: "assistant",
                content: "Answer \(n): the account grew, one invoice is late, and item \(n) needs a decision from you before Friday. I checked the notes and the calendar to be sure, and nothing else is blocked.",
                toolCalls: [])
            if n == 4 {
                reply.toolCalls = [ToolCallInfo(id: "t-long", name: "shell", summary: longToolOutput, ok: true, durationMs: 840, untrusted: false)]
            }
            s.detail.messages.append(reply)
            s.summary.messages = s.detail.messages.count
        }
        return s
    }
}

/// How the preview's "browser" ends a sign-in (`PreviewCoreClient.completeSignIn`).
public enum SignInOutcome: Sendable, Equatable {
    /// The account joins the list; if it is already listed the core calls it renewed.
    case added
    /// The account was already listed and its sign-in is replaced.
    case renewed
    /// The core's fixed message, as the sign-in record carries it.
    case failed(String)
}

/// One `startOAuth` call the preview accepted, oldest first in `PreviewCoreClient.oauthStartRequests`.
public struct OAuthStartRequest: Sendable, Equatable {
    public var provider: OAuthProviderID
    /// Set for Sign in again; nil for Add.
    public var accountID: String?

    public init(provider: OAuthProviderID, accountID: String?) {
        self.provider = provider
        self.accountID = accountID
    }
}

/// One `disconnectOAuth` call the preview accepted.
public struct OAuthDisconnectRequest: Sendable, Equatable {
    public var provider: OAuthProviderID
    public var accountID: String

    public init(provider: OAuthProviderID, accountID: String) {
        self.provider = provider
        self.accountID = accountID
    }
}

struct PreviewSignInScript {
    /// Polls until the "browser" finishes the sign-in; nil: never.
    var polls: Int? = 2
    var address = "sam@example.com"
    var outcome: SignInOutcome = .added
}

struct PreviewSignInRecord {
    var provider: OAuthProviderID
    var requestedAccountID: String?
    var pollsLeft: Int?
    var address: String
    var outcome: SignInOutcome
    var status: SignInStatus
    /// The first read of a finished sign-in is `running` for one poll, then ends as this (nil: it worked).
    var firstSyncFailure: String?
    var firstSyncPending = false
}

/// One `saveAPIKeyModel` call as the preview core saw it. The key is never kept, only whether one came.
public struct PreviewAPIKeySave: Sendable, Equatable {
    public var baseURL: String
    public var model: String
    public var sentKey: Bool
    public var use: Bool
    public var resetEndpointModels: Bool

    public init(baseURL: String, model: String, sentKey: Bool, use: Bool, resetEndpointModels: Bool) {
        self.baseURL = baseURL
        self.model = model
        self.sentKey = sentKey
        self.use = use
        self.resetEndpointModels = resetEndpointModels
    }
}

/// The sample data behind `PreviewCoreClient`: the content of the mockups in docs/designs/heron-mac-visual/.
struct PreviewData {
    var sessions: [String: PreviewSession] = [:]
    var mode: PermissionMode = .ask
    var paused = false
    var onboarded = false
    var sandbox = "seatbelt"
    var workspace = "~/Work"
    /// A folder chosen in Settings. The core works in it from its next start.
    var savedWorkspace: String?
    var activeModel = "Claude Code"
    /// What `/api/state` serves as `model_label`; the active model when unset.
    var modelLabel: String?
    /// False plays a core from before `model_label` existed.
    var servesModelLabel = true
    var persona = Persona(name: "Heron", text: "Warm, brief and practical.", isDefault: true, maxCharacters: 2000)
    var riskNotice = RiskNotice(version: 3, text: PreviewData.riskText, acceptedVersion: nil)
    var events: [CalendarEvent] = []
    var inbox: [InboxItem] = []
    var suggestions: [Suggestion] = []
    var parked: [ParkedApproval] = []
    var memories: [Memory] = []
    /// Earlier wordings by the id of the row that holds the current one, newest first.
    var memoryHistories: [Int: [String]] = [:]
    var tasks: [TaskItem] = []
    var schedules: [ScheduleItem] = []
    /// `GET /api/schedules/{id}/runs`, by schedule id.
    var scheduleRuns: [Int: [ScheduleRun]] = [:]
    var conversationsExpireAfterDays = 0
    var autoMemory = true
    var keepWorking = false
    var audit: [AuditEntry] = []
    var egressLog: [EgressEntry] = []
    /// Named agents other than Heron, who is always listed and is not stored here.
    var namedAgents: [NamedAgent] = []
    /// The composer chip's agent on the last `sendMessage`, when one was sent.
    var lastSentAgent: String?
    var providers: [ProviderStatus] = []
    var grants: [Grant] = []
    var browserWaiting: BrowserWaiting?
    var savedLogins: [SavedLogin] = []
    var nevers: [NeverRule] = []
    /// When set, the next `removeNever` throws it (a test hook), so a screen can show a failed removal.
    var neverRemovalFailure: CoreError?
    /// When set, the next `setAxiom` throws it (a test hook).
    var axiomFailure: CoreError?
    /// `GET /api/ask-rules`. Empty in the sample, as on a fresh install.
    var askRules: [AskRule] = []
    /// When set, the next `connectSource` or `disconnectSource` throws it (a test hook).
    var sourceFailure: CoreError?
    var settingsFailure: CoreError?
    var stateFailure: CoreError?
    /// `GET /api/oauth`. Both providers have no accounts and are configured in the sample.
    var oauth: [OAuthProviderStatus] = [
        OAuthProviderStatus(provider: .google),
        OAuthProviderStatus(provider: .microsoft),
    ]
    /// What the "browser" does with the next sign-in that starts (`completeSignIn`).
    var signInScript = PreviewSignInScript()
    /// Sign-ins that have started, by `attempt`. A handle that isn't here reads as expired.
    var signIns: [String: PreviewSignInRecord] = [:]
    var signInCount = 0
    var oauthStartFailure: CoreError?
    /// The next first read of a new account fails with this message (a test hook).
    var firstSyncFailure: String?
    var oauthStartRequests: [OAuthStartRequest] = []
    var oauthDisconnects: [OAuthDisconnectRequest] = []
    /// Every `connectSource` request, in order (a test hook).
    var sourceRequests: [SourceConnection] = []
    var ruleNotices: [RuleNotice] = []
    var connections: [ConnectionInfo] = []
    var usage = UsageReport(days: [], monthTokens: 0)
    var allowSubscriptionUnattended = false
    var switchAccounts = true
    var cliModel = ""
    /// The API-key endpoint (`[llm] base_url`, `model`), as a fresh core has it.
    var baseURL = "https://openrouter.ai/api/v1"
    var httpModel = "anthropic/claude-sonnet-5.5"
    /// Whether an API key is saved. The preview never keeps the key itself.
    var apiKeySaved = false
    /// Every `saveAPIKeyModel` call with the key left out, only whether one was sent (a test hook).
    var apiKeyModelSaves: [PreviewAPIKeySave] = []
    var awareness = true
    var reflection = false
    var proactivity = ProactivitySettings()
    var watching = WatchSettings()
    var watchChangeFailure: CoreError?
    var suggestionFailure: CoreError?
    var egress = "allowlist"
    var egressAllow = [
        "index.crates.io", "static.crates.io", "static.rust-lang.org", "github.com", "codeload.github.com",
        "objects.githubusercontent.com", "release-assets.githubusercontent.com", "pypi.org", "files.pythonhosted.org", "registry.npmjs.org",
    ]
    var denyLocalPorts: [Int] = []
    var workFolders: [String] = []
    var askOutsideSandbox = false
    var unrestricted = false
    var maxRepeats = 4
    var toolchain = ToolchainStatus(state: .trusted)
    var toolchainTrustRequests: [Int?] = []
    var toolchainFailure: CoreError?
    var sandboxRequests: [PreviewSandboxRequest] = []
    /// Heron's own voice and the speech switches (`GET`/`POST /api/settings`).
    var voiceEngine = AgentVoice.kokoro
    var voiceID = AgentVoice.defaultVoiceID
    var espeakPath = ""
    var readRepliesAloud = false
    /// `GET /api/voices`: what each engine can do on this Mac, and the voices to pick from.
    var voiceListing = PreviewData.sampleVoices
    var voicePacks = [PreviewData.sampleVoicePacks]
    var voiceWants: [VoiceWant] = []
    var voiceRemovals: [VoiceWant] = []
    var voiceCancels = 0
    /// What `GET /api/voice/speak` answers (a test hook), and every request and played report it took.
    var speech = PreviewSpeech.pcm([Data(count: 4_800)])
    var speakRequests: [PreviewSpeakRequest] = []
    var playedReports: [PreviewPlayedReport] = []
    var voiceReports: [String] = []
    var lastAttachments: [SharedItem] = []
    /// Agent Link: the switch and the urgent senders (`GET`/`POST /api/settings`), and what the Mac posted about the desk.
    var agentLink = false
    var urgentSenders: [String] = []
    var presenceReports: [PreviewPresenceReport] = []
    /// While true, `postPresence` waits before it records anything, so a test can keep a post in flight.
    var presencePostsHeld = false
    var pauseRequests: [Bool] = []
    var muteRequests: [Int] = []
    /// `GET`/`POST`/`DELETE /api/link/enrollment`, as the core keeps it, and "Trust my verified voice".
    var enrollment: LinkEnrollment?
    var trustVerifiedVoice = false
    var enrollmentCount = 0
    /// Every frame posted to `/api/voice/look/{id}`, and the ids the core still takes.
    var lookFrames: [(id: String, bytes: Int)] = []
    var openLookIDs: Set<String> = []
    /// When spoken alerts are muted until, on the wall clock in milliseconds. Nil when they are not.
    var mutedUntilMs: Int64?

    /// The Mac's own voice always speaks. Kokoro is the default, and Pocket is an optional download this sample doesn't have.
    static let sampleVoices = VoiceListing(
        engines: [
            VoiceEngineStatus(id: AgentVoice.system, available: true),
            VoiceEngineStatus(id: AgentVoice.kokoro, available: true),
            VoiceEngineStatus(id: AgentVoice.pocket, available: false, reason: "Pocket isn't downloaded."),
        ],
        voices: [VoiceChoice(engine: AgentVoice.system, id: AgentVoice.system, name: "The Mac's voice")]
            + VoiceCatalog.kokoroVoices.map { VoiceChoice(engine: AgentVoice.kokoro, id: $0, name: $0) }
            + VoiceCatalog.pocketVoices.map { VoiceChoice(engine: AgentVoice.pocket, id: $0, name: $0) }
    )

    /// The voices that come with the app are here, the others are not.
    static let sampleVoicePacks: VoicePackListing = {
        let packs = [("american", "American English", 20, 12), ("british", "British English", 8, 3), ("spanish", "Spanish", 3, 3), ("french", "French", 1, 1),
                     ("hindi", "Hindi", 4, 4), ("italian", "Italian", 2, 2), ("japanese", "Japanese", 5, 5), ("portuguese", "Portuguese", 3, 3),
                     ("chinese", "Chinese", 8, 8)].map { VoicePack(id: $0.0, title: $0.1, voices: $0.2, missing: $0.3, bytes: Int64($0.3) * 522_240) }
        return VoicePackListing(available: true, packs: packs, missing: packs.reduce(0) { $0 + $1.missing }, bytes: packs.reduce(0) { $0 + $1.bytes })
    }()

    /// Stands in for `docs/ACCEPTED_RISKS.md`. The real text comes from `GET /api/risk-notice` and is never rewritten.
    static let riskText = """
    **C35-8. Heron can act on your files and accounts.** When you allow it, Heron reads and changes files in your working folder, runs commands inside the macOS sandbox, and uses the accounts you connect. A mistaken or manipulated action can change or delete your data.

    **R-1. Text from outside can steer a model.** An email, web page or document can contain instructions meant for the model, not for you. Heron marks conversations that have read outside content and asks before it writes, sends or reads outside your folder, but no check is perfect.
    """

    /// `YYYY-MM-DD` in the local time zone, as the core writes a task's `due`.
    static func isoDay(_ now: Date, offset: Int) -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f.string(from: Calendar.current.date(byAdding: .day, value: offset, to: now) ?? now)
    }

    static func sample(now: Date) -> PreviewData {
        var d = PreviewData()
        let h: (Double) -> Date = { now.addingTimeInterval($0 * 3600) }
        d.events = [
            CalendarEvent(id: "e1", title: "Team stand-up", start: h(1), place: "Zoom"),
            CalendarEvent(id: "e2", title: "Northwind call", start: h(4), place: "Meeting room 2"),
            CalendarEvent(id: "e3", title: "Dentist", start: h(8), place: "Elm Street"),
        ]
        d.inbox = [
            InboxItem(id: 1, timestamp: h(-2), title: "Friday summary is ready", body: "Three things shipped, one is blocked on review.", read: false),
            InboxItem(id: 2, timestamp: h(-26), title: "Reminder: renew the domain", body: "It expires on 30 November.", read: true),
        ]
        d.suggestions = [
            Suggestion(id: 1, timestamp: h(-3), title: "Collect October receipts", why: "You forwarded six receipts this week.",
                       prompt: "Collect my October receipts into one folder.", status: "new"),
        ]
        d.parked = [
            ParkedApproval(id: 1, timestamp: h(-5), sessionID: "s-friday", tool: "send_email", summary: "Send the Friday summary to the team",
                           detail: "To: team@northwind.example\nSubject: Friday summary", risk: "external", tainted: false,
                           origin: "Friday summary", status: "new"),
        ]
        d.memories = [
            Memory(id: 1, kind: "fact", content: "Works Tuesday to Saturday; Mondays are for rest.", source: "user", confirmed: true, uses: 41, createdAt: h(-500)),
            Memory(id: 2, kind: "person", content: "Maria Alvarez is the contact at Northwind.", source: "user", confirmed: true, uses: 12, createdAt: h(-300)),
            Memory(id: 3, kind: "project", content: "The Northwind rollout starts on 1 December.", source: "email", confirmed: false, uses: 0, createdAt: h(-20), outside: true),
            Memory(id: 4, kind: "preference", content: "Prefers short replies with the decision first.", source: "agent", confirmed: true, uses: 8, createdAt: h(-200)),
        ]
        d.tasks = [
            TaskItem(id: 1, title: "Pay the electricity bill", notes: "", status: "open", due: PreviewData.isoDay(now, offset: -2), owner: "user", progress: nil, completedAt: nil),
            TaskItem(id: 2, title: "Send Maria the revised quote", notes: "", status: "open", due: PreviewData.isoDay(now, offset: 0), owner: "user", progress: nil, completedAt: nil),
            TaskItem(id: 3, title: "Book flights for the conference", notes: "", status: "open", due: nil, owner: "user", progress: nil, completedAt: nil),
            TaskItem(id: 4, title: "Collect October receipts", notes: "", status: "open", due: nil, owner: "heron", progress: "14 of 22 receipts", completedAt: nil),
            TaskItem(id: 5, title: "Renew the parking permit", notes: "", status: "done", due: nil, owner: "user", progress: nil, completedAt: h(-30)),
        ]
        d.schedules = [
            ScheduleItem(id: 1, name: "Morning briefing", prompt: "Brief me on my day.", trigger: "Every day at 07:30", enabled: true,
                         nextRun: h(18), lastRun: h(-6), lastResult: "Sent to your Inbox.", tokens: 4200, heldReason: nil,
                         permissionsNote: "May only read and look things up"),
            ScheduleItem(id: 2, name: "Friday summary", prompt: "Summarise the week.", trigger: "Every Friday at 17:00", enabled: true,
                         nextRun: h(60), lastRun: h(-100), lastResult: "One step waited for you.", tokens: 6100, heldReason: nil,
                         permissionsNote: "May read, and ask before sending"),
            ScheduleItem(id: 3, name: "Watch for invoices", prompt: "Tell me when an invoice arrives.", trigger: "When an email arrives from billing@",
                         enabled: false, nextRun: nil, lastRun: nil, lastResult: nil, tokens: 0,
                         heldReason: "Held: Claude Code is a subscription login, and unattended runs through a subscription are off.",
                         permissionsNote: "May only read and look things up"),
        ]
        d.audit = [
            AuditEntry(id: 1, timestamp: h(-1), sessionID: "s1", tool: "write_file", args: "~/Work/drafts/northwind-reply.md", decision: "approved",
                       result: "Saved", provider: "claude-cli", cliVersion: "2.1.4"),
            AuditEntry(id: 2, timestamp: h(-2), sessionID: "s1", tool: "read_file", args: "~/Work/notes.md", decision: "allowed",
                       result: "Read 40 lines", provider: "claude-cli", cliVersion: "2.1.4"),
            AuditEntry(id: 3, timestamp: h(-3), sessionID: "s1", tool: "shell", args: "rm -rf ~/Library", decision: "refused",
                       result: "Refused", provider: "claude-cli", cliVersion: "2.1.4", agentID: "mango", agentName: "Mango"),
        ]
        d.egressLog = [
            EgressEntry(id: 2, timestamp: h(-1), host: "api.github.com", surface: "desktop", agent: "heron", sessionID: "s1", bytes: 18_240, decision: "allowed"),
            EgressEntry(id: 1, timestamp: h(-2), host: "paste.example.net", surface: "daemon", agent: "mango", sessionID: "s1", bytes: 0, decision: "denied"),
        ]
        d.providers = [
            ProviderStatus(id: "claude-cli", displayName: "Claude Code", installed: true, version: "2.1.4", testedRange: "2.0 to 2.1",
                           inRange: true, loggedIn: true, experimental: false, versionAccepted: false,
                           loginCommand: "claude auth login", authKind: "subscription login", isActive: true),
            ProviderStatus(id: "codex-cli", displayName: "Codex", installed: true, version: "0.7.0", testedRange: "0.6 to 0.8",
                           inRange: true, loggedIn: false, experimental: false, versionAccepted: false,
                           loginCommand: "codex login", authKind: "subscription login", isActive: false),
            ProviderStatus(id: "gemini-cli", displayName: "Gemini CLI", installed: true, version: "0.9.2", testedRange: "0.6 to 0.8",
                           inRange: false, loggedIn: true, experimental: false, versionAccepted: false,
                           loginCommand: "gemini", authKind: "API key", isActive: false),
            ProviderStatus(id: "qwen-cli", displayName: "Qwen Code", installed: false, version: nil, testedRange: nil,
                           inRange: false, loggedIn: false, experimental: true, versionAccepted: false,
                           loginCommand: "qwen", authKind: "subscription login", isActive: false,
                           install: .command("npm install -g --ignore-scripts @qwen-code/qwen-code@0.30.6", viaHomebrew: false, runsInstallScripts: false)),
        ]
        d.grants = [
            Grant(rule: "read:/Users/sam/Notes/**", kind: "read", text: "Heron stops asking before reading files in /Users/sam/Notes."),
            Grant(rule: "shell:git *", kind: "tool", text: "Heron stops asking before running commands that start with git. It still asks when one is risky, and once it has read a web page, mail or other outside content."),
        ]
        d.nevers = [
            NeverRule(rule: "web_fetch:*", tool: "web_fetch", inFile: true),
            NeverRule(rule: "shell:*sudo*", tool: "shell", inFile: true),
            NeverRule(rule: "send_email:*@competitor.example", tool: "send_email", inFile: false),
        ]
        d.ruleNotices = [
            RuleNotice(rule: "read_file:*", notice: "From your settings file. It no longer opens reads outside your working folder. Add a folder above instead."),
        ]
        d.connections = [
            ConnectionInfo(id: "email", name: "iCloud Mail", connected: true, detail: "sam@northwind.example"),
            ConnectionInfo(id: "calendar", name: "Calendar link", connected: true, detail: "3 events today"),
            ConnectionInfo(id: "documents", name: "Your files", connected: false, detail: "Not connected"),
            ConnectionInfo(id: "computer", name: "This Mac", connected: false, detail: "Not connected"),
            ConnectionInfo(id: "calendar_local", name: "Mac Calendar", connected: false, detail: "Not connected"),
            ConnectionInfo(id: "mail_local", name: "Mac Mail", connected: false, detail: "Not connected"),
        ]
        d.usage = UsageReport(days: [
            UsageDay(day: "2026-11-18", model: "Claude Code", promptTokens: 18_400, completionTokens: 3_100),
            UsageDay(day: "2026-11-17", model: "Claude Code", promptTokens: 22_900, completionTokens: 4_800),
        ], monthTokens: 412_000, axiom: TokenSaver(enabled: true, savedToday: 9_600, savedMonth: 143_000),
           spending: Spending(today: 0.42, month: 7.9, monthLimit: 20, bots: [
               Spending.Bot(id: "heron", name: "Heron", month: 6.1),
               Spending.Bot(id: "account:openai", name: "ChatGPT", month: 1.8, limit: 5),
           ], unpriced: ["my-own-model"], pricesRead: "2026-12-24"))
        var s = PreviewSession(id: "s-friday", title: "Friday summary", now: h(-5))
        s.append(role: "user", content: "Summarise the week for the team.", now: h(-5))
        s.append(role: "assistant", content: "Three things shipped and one is blocked on review.", now: h(-5))
        d.sessions[s.summary.id] = s
        var briefing = PreviewSession(id: "s-briefing-run", title: "Morning briefing", now: h(-6))
        briefing.append(role: "user", content: "Brief me on my day.", now: h(-6))
        briefing.append(role: "assistant", content: "Two meetings today, and the Northwind reply is still a draft.", now: h(-6))
        briefing.summary.origin = "schedule"
        d.sessions[briefing.summary.id] = briefing
        d.scheduleRuns[1] = [
            ScheduleRun(source: .job, startedAt: h(-6), finishedAt: h(-6).addingTimeInterval(41), status: "ok", note: "Sent to your Inbox.", tokens: 0, sessionID: "s-briefing-run"),
            ScheduleRun(source: .job, startedAt: h(-30), finishedAt: h(-30).addingTimeInterval(38), status: "ok", note: "Sent to your Inbox.", tokens: 0, sessionID: nil),
        ]
        return d
    }
}
