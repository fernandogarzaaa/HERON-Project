import HeronInspector
import HeronPractice
import Foundation
import HeronVisit

/// One `setSandbox` call the preview client saw (a test hook).
public struct PreviewSandboxRequest: Sendable, Equatable {
    public var egress: String
    public var hosts: [String]
    public var denyPorts: [Int]
    public var maxRepeats: Int

    public init(egress: String, hosts: [String], denyPorts: [Int], maxRepeats: Int) {
        self.egress = egress; self.hosts = hosts; self.denyPorts = denyPorts; self.maxRepeats = maxRepeats
    }
}

/// One `GET /api/voice/speak` the preview client took (a test hook).
public struct PreviewSpeakRequest: Sendable, Equatable {
    public var text: String
    public var agent: String?
    /// The voice asked for instead of the saved one.
    public var voice: AgentVoice?

    public init(text: String, agent: String?, voice: AgentVoice? = nil) {
        self.text = text
        self.agent = agent
        self.voice = voice
    }
}

/// One `POST /api/voice/played` the preview client took (a test hook).
public struct PreviewPlayedReport: Sendable, Equatable {
    public var text: String
    public var startMs: Int64
    public var endMs: Int64

    public init(text: String, startMs: Int64, endMs: Int64) { self.text = text; self.startMs = startMs; self.endMs = endMs }
}

/// One `POST /api/presence` the preview client took (a test hook): the whole body, so a test can see nothing else was sent.
public struct PreviewPresenceReport: Sendable, Equatable {
    public var faces: Int
    public var faceScore: Double?
    public var enrollmentVersion: String?

    public init(faces: Int, faceScore: Double?, enrollmentVersion: String?) {
        self.faces = faces
        self.faceScore = faceScore
        self.enrollmentVersion = enrollmentVersion
    }
}

/// What the preview core's `GET /api/voice/speak` answers: PCM chunks, or a 503 with a reason.
public enum PreviewSpeech: Sendable, Equatable {
    case pcm([Data])
    case unavailable(String)
}

/// A `CoreClientProtocol` backed by in-memory sample data. It drives the app shell in U4a, and stays for
/// previews and tests after U4b adds the live client. Replies are scripted: ask for a "draft" or a "file"
/// and a tool call waits for approval; say "fail" and the run ends with an `error`.
public final class PreviewCoreClient: CoreClientProtocol, @unchecked Sendable {
    public let endpoint: CoreEndpoint

    private let intelligenceState = PreviewIntelligence()
    let pluginsState = PreviewPlugins()
    let filesState = PreviewFiles()
    private let lock = NSLock()
    private var data: PreviewData
    private let now: Date
    private let pace: Duration

    // Event bus: a ring of everything published, and the live subscribers.
    private var seq = 0
    private var ring: [CoreEvent] = []
    private var subscribers: [UUID: AsyncStream<CoreEvent>.Continuation] = [:]
    /// What each scripted run left in the working folder, as `runDiff` tells it.
    private var runFiles: [String: [RunFileDiff]] = [:]
    private var moreRuns: [RunSummary] = []
    private var undoResults: [String: RunUndoResult] = [:]
    private var waiters: [String: (sid: String, continuation: CheckedContinuation<ApprovalDecision, Never>)] = [:]
    private var activeRuns: Set<String> = []
    /// Approvals a run is waiting on, as `GET /api/approvals/live` returns them.
    private var liveRequests: [String: ApprovalRequest] = [:]
    private var beforeSendReturns: (@Sendable (String) async -> Void)?
    private var beforeCancelReturns: (@Sendable () async -> Void)?
    private var beforeWaitingReturns: (@Sendable () async -> Void)?
    private var beforeAgentReturns: (@Sendable () async -> Void)?
    private var beforeEnrollReturns: (@Sendable () async -> Void)?
    private var beforeStateReturns: (@Sendable () async -> Void)?
    private var sendFailure: CoreError?
    private var writeFailure: CoreError?
    private var notKept: String?
    private var callHook: (@Sendable (String) async throws -> Void)?
    private var starterResult: Result<[AgentStarter], CoreError> = .success([])
    private var createdStarter: String?
    private var previewVisit = VisitRecord()
    private var agentLooks: [String: AgentLook] = [:]
    private var putAway: [(agent: NamedAgent, look: AgentLook?, at: Int)] = []
    private var deskHook: (@Sendable (AgentDeskRequest) async throws -> Data?)?
    private var beforeSessionReturns: (@Sendable (String) async -> Void)?
    private var forgotten: Memory?
    /// The install the preview is "running" (test hook state): its lines, and whether it waits for Cancel.
    private var installJob: (providerID: String, holds: Bool, cancelled: Bool)?
    private var installOutput: [String] = ["added 1 package in 2s"]
    private var installHolds = false
    private var installStatusFailures: (left: Int, error: CoreError)?
    /// Every install request in order, as `start:id`, `status:id:from` and `cancel:id` (test hook).
    private var installCalls: [String] = []
    private var cancelFailure: CoreError?
    private var projectLookupFailure: CoreError?
    private var intelligenceHook: (@Sendable (IntelligenceRequest) async throws -> Data?)?
    private var officeHook: (@Sendable (OfficeRequest) async throws -> Data?)?
    private var lakeHook: (@Sendable (LakeRequest) async throws -> LakeDay?)?
    private var recapHook: (@Sendable (RecapRequest) async throws -> Data?)?
    private var teamsHook: (@Sendable (TeamRequest) async throws -> Data?)?
    private var passwordsHook: (@Sendable (PasswordRequest) async throws -> Data?)?
    private var artifactsHook: (@Sendable (ArtifactRequest) async throws -> Data?)?
    private var practiceHook: (@Sendable (PracticeRequest) async throws -> Data?)?
    private var callsHook: (@Sendable (CallRequest) async throws -> Data?)?
    private var standInHook: (@Sendable (StandInRequest) async throws -> Data?)?
    private var followUpsHook: (@Sendable (FollowUpRequest) async throws -> Data?)?
    private var billsHook: (@Sendable (BillRequest) async throws -> Data?)?
    private var cryptoHook: (@Sendable (CryptoRequest) async throws -> Data?)?
    private var inheritHook: (@Sendable (InheritRequest) async throws -> Data?)?
    private var sharedHook: (@Sendable (SharedRequest) async throws -> Data?)?
    private var showHook: (@Sendable (ShowRequest) async throws -> Data?)?
    private var phonesHook: (@Sendable (PhoneRequest) async throws -> Data?)?
    private var incomingCallsHook: (@Sendable (IncomingCallRequest) async throws -> Data?)?
    private var workHook: (@Sendable (WorkRequest) async throws -> Data?)?
    private var copiesHook: (@Sendable (CopyRequest) async throws -> Data?)?
    private var changesHook: (@Sendable (ChangeRequest) async throws -> Data?)?
    private var moveBackupHook: (@Sendable (MoveBackupRequest) async throws -> Data?)?
    private var crashReportsHook: (@Sendable (CrashReportRequest) async throws -> Data?)?
    private var slowProposal = false
    private var slowDrafts: [Int: IntelligenceExecution] = [:]
    private var slowPending: Set<Int> = []
    private var pinned: Set<String> = []
    private var archived: Set<String> = []
    /// Every `sendMessage` text, and every utterance with the conversation it named, in order (test hooks).
    private var typedMessages: [String] = []
    private var spokenTurns: [(utterance: SpokenUtterance, sessionID: String?, agent: String?)] = []
    /// The Talk session the next outside utterance joins, as the core keeps one open for 10 minutes.
    private var talkSessionID: String?
    /// - Parameters:
    ///   - pace: the pause between scripted events. Zero in tests, a little in the running app.
    public init(endpoint: CoreEndpoint = CoreEndpoint(port: 0, token: "preview", backgroundOwner: true, version: "preview"),
                now: Date = Date(), pace: Duration = .zero) {
        self.endpoint = endpoint
        self.now = now
        self.pace = pace
        self.data = PreviewData.sample(now: now)
    }

    private func with<T>(_ body: (inout PreviewData) throws -> T) rethrows -> T {
        lock.lock(); defer { lock.unlock() }
        return try body(&data)
    }

    // MARK: Test hooks

    /// Runs `body` with the new conversation's id after the run has started but before `sendMessage`
    /// returns, as a real core can deliver events before its `/api/chat` response.
    public func runBeforeSendReturns(_ body: (@Sendable (String) async -> Void)?) { lock.withLock { beforeSendReturns = body } }

    /// Runs `body` once, before the next `state()` answers. A real core's scheduler can publish while the app is still loading. Later `state()` calls do not run it again.
    public func runBeforeStateReturns(_ body: (@Sendable () async -> Void)?) { lock.withLock { beforeStateReturns = body } }

    /// What the next install prints, and whether it keeps running until `cancelInstall` (test hooks).
    public func scriptInstall(lines: [String], holds: Bool = false) { lock.withLock { installOutput = lines; installHolds = holds } }
    /// The next `times` calls of `installStatus` throw `error` (test hook).
    public func failInstallStatus(times: Int, with error: CoreError) { lock.withLock { installStatusFailures = (times, error) } }
    /// Adds a provider row (test hook), for example one whose install is a vendor page.
    public func addProvider(_ provider: ProviderStatus) { lock.withLock { data.providers.append(provider) } }

    /// A CLI the owner installed outside Heron, so the next `providers()` finds it (test hook).
    public func markProviderInstalled(_ id: String) {
        lock.withLock { if let i = data.providers.firstIndex(where: { $0.id == id }) { data.providers[i].installed = true; data.providers[i].version = "1.0.0" } }
    }
    public var recordedInstallCalls: [String] { lock.withLock { installCalls } }

    /// Publishes a `notification` event, as the core does for a finished job.
    public func publishNotification(title: String, body: String) {
        publish("", "", .notification(title: title, body: body))
    }

    /// The risk register changed while a screen was open.
    public func simulateRiskNoticeChange() {
        with { $0.riskNotice.version += 1; $0.riskNotice.acceptedVersion = nil }
    }

    public func setSandbox(_ kind: String) { with { $0.sandbox = kind } }

    /// What a core restart does to a conversation mid-reply: the run is gone without a `run_end`, its live
    /// approvals are gone, what it saved stays (so `session(id:)` reports it `interrupted`), and the event
    /// stream comes back with `resync`.
    public func simulateCoreRestart() {
        let stranded = lock.withLock { () -> [CheckedContinuation<ApprovalDecision, Never>] in
            for sid in activeRuns { data.sessions[sid]?.detail.interrupted = true }
            if let folder = data.savedWorkspace { data.workspace = folder }
            activeRuns.removeAll()
            liveRequests.removeAll()
            defer { waiters.removeAll() }
            return waiters.values.map(\.continuation)
        }
        // The scripted runs see they are no longer active and publish nothing more.
        stranded.forEach { $0.resume(returning: .deny) }
        publish(nil, nil, .resync(oldest: lock.withLock { seq } + 1))
    }

    /// Every `sendMessage` throws `error` until it is set back to nil.
    public func failSends(with error: CoreError?) { lock.withLock { sendFailure = error } }

    /// Every answer to an approval, and every change to the Inbox, memories, tasks, schedules, the mode, the pause, the name and
    /// the setup state throws `error` until it is set back to nil.
    /// Runs `body` with the name of each call that announces itself, before the call does its work. It can wait, or throw to fail the call.
    public func beforeCalls(_ body: (@Sendable (String) async throws -> Void)?) { lock.withLock { callHook = body } }
    func announce(_ call: String) async throws { try await lock.withLock { callHook }?(call) }

    public func failWrites(with error: CoreError?) { lock.withLock { writeFailure = error } }

    /// Runs `body` after `session(id:)` has read a conversation and before it answers.
    public func runBeforeSessionReturns(_ body: (@Sendable (String) async -> Void)?) { lock.withLock { beforeSessionReturns = body } }

    /// Every `cancel` throws `error` until it is set back to nil.
    public func failCancels(with error: CoreError?) { lock.withLock { cancelFailure = error } }

    public func runBeforeCancelReturns(_ body: @escaping @Sendable () async -> Void) { lock.withLock { beforeCancelReturns = body } }

    /// Runs `body` after `removeWaiting` took a message back and before it answers.
    public func runBeforeWaitingReturns(_ body: (@Sendable () async -> Void)?) { lock.withLock { beforeWaitingReturns = body } }

    /// Runs `body` before `editAgent` answers.
    public func runBeforeAgentReturns(_ body: (@Sendable () async -> Void)?) { lock.withLock { beforeAgentReturns = body } }

    /// Runs `body` after `enroll` kept the templates and before it answers.
    public func runBeforeEnrollReturns(_ body: (@Sendable () async -> Void)?) { lock.withLock { beforeEnrollReturns = body } }

    /// The next conversation-project lookup throws `error`, then lookups work again.
    public func failNextProjectLookup(with error: CoreError) { lock.withLock { projectLookupFailure = error } }

    /// The texts `sendMessage` took, in order: what typing (and nothing spoken) puts through `/api/chat`.
    public var sentMessages: [String] { lock.withLock { typedMessages } }

    /// The spoken turns `sendUtterance` took, in order, with the conversation and agent each named.
    public var sentUtterances: [(utterance: SpokenUtterance, sessionID: String?, agent: String?)] { lock.withLock { spokenTurns } }

    /// Adds a conversation the core would list with `origin` (`talk`, `desk`, `user`).
    public func seedSession(id: String, title: String, origin: String, messages: Int = 2) {
        with { d in
            var s = PreviewSession(id: id, title: title, now: now)
            for n in 0..<messages { s.append(role: n.isMultiple(of: 2) ? "user" : "assistant", content: "…", now: now) }
            s.summary.origin = origin
            s.detail.origin = origin
            s.detail.tainted = origin != SessionSummary.typedOrigin
            d.sessions[id] = s
        }
    }

    /// Tests: a team chat whose bots are at work.
    public func seedTeamChat(id: String) {
        seedSession(id: id, title: "Team", origin: SessionSummary.typedOrigin, messages: 1)
        with { $0.sessions[id]?.detail.isTeam = true }
        lock.withLock { _ = activeRuns.insert(id) }
    }

    /// Adds a conversation with a reply that stays under way, for tests that send while Heron is busy.
    public func seedBusySession(id: String) {
        seedSession(id: id, title: "Busy", origin: SessionSummary.typedOrigin, messages: 1)
        lock.withLock { _ = activeRuns.insert(id) }
    }

    /// Sets what `/api/state` serves as `model` and `model_label` (`servesLabel: false` omits the label, as an older core does).
    public func setModel(_ model: String, label: String?, servesLabel: Bool = true) {
        with { $0.activeModel = model; $0.modelLabel = label; $0.servesModelLabel = servesLabel }
    }

    /// Adds the long demo conversation (`PreviewDemo.longSession`) so a screen can show a transcript that
    /// overflows. It is not part of the sample data, so no other test sees it.
    public func seedLongConversation(id: String = "s-long") {
        let session = PreviewDemo.longSession(id: id, now: now)
        with { $0.sessions[id] = session }
    }

    /// Replaces the "never" list with `PreviewDemo.longNevers`, so the Permissions page can show a list that overflows.
    public func seedLongNevers() { with { $0.nevers = PreviewDemo.longNevers } }

    /// Makes the next `removeNever` fail with `error`, as a core that can't write `config.toml` would.
    public func failNextNeverRemoval(with error: CoreError) { with { $0.neverRemovalFailure = error } }

    /// Makes the next `setAxiom` fail with `error`.
    public func failNextAxiomChange(with error: CoreError) { with { $0.axiomFailure = error } }

    /// Makes the next `connectSource` or `disconnectSource` fail with `error`, as a core that can't reach a mail server would.
    public func failNextSourceChange(with error: CoreError) { with { $0.sourceFailure = error } }
    /// Every `state()` read fails until this is called with nil, as while the core is down.
    public func failStateReads(with error: CoreError?) { with { $0.stateFailure = error } }
    /// The next `settings()` read fails (the rows can't be refreshed after a connect).
    public func failNextSettingsRead(with error: CoreError) { with { $0.settingsFailure = error } }

    /// Marks a provider as having (or lacking) an OAuth client in this build.
    public func setOAuthConfigured(_ provider: OAuthProviderID, _ configured: Bool) {
        updateOAuth(provider) { $0.clientConfigured = configured }
    }

    /// Replaces a provider's accounts, as a core that already holds them would list them (`connected` follows the accounts).
    public func seedOAuthAccounts(_ provider: OAuthProviderID, _ accounts: [OAuthAccount]) {
        updateOAuth(provider) { $0.accounts = accounts }
    }

    /// The core still has the single-account layout to move: the section shows the upgrade notice.
    public func setUpgradePending(_ provider: OAuthProviderID, _ pending: Bool) {
        updateOAuth(provider) { $0.upgradePending = pending }
    }

    /// The account ID the preview gives an address: 32 hex characters, the same every time for the same provider and address.
    public static func accountID(_ provider: OAuthProviderID, address: String) -> String {
        var hash: UInt64 = 14_695_981_039_346_656_037
        var id = ""
        for round in 0..<2 {
            for byte in "\(provider.rawValue)\n\(address)\n\(round)".utf8 {
                hash ^= UInt64(byte)
                hash = hash &* 1_099_511_628_211
            }
            let hex = String(hash, radix: 16)
            id += String(repeating: "0", count: 16 - hex.count) + hex
        }
        return id
    }

    private func updateOAuth(_ provider: OAuthProviderID, _ change: (inout OAuthProviderStatus) -> Void) {
        with { d in
            guard let i = d.oauth.firstIndex(where: { $0.provider == provider }) else { return }
            change(&d.oauth[i])
            d.oauth[i].connected = d.oauth[i].accounts.contains { $0.connected }
        }
    }

    /// The signed-in "browser" finishes the next sign-in after this many `signInStatus` polls (default 2). Nil: never.
    /// `outcome` says how it ends: `.added`, `.renewed`, or `.failed(message)` with the core's message. After a success the
    /// first read of the account's mail and calendar reads `running` for one more poll (see `failNextFirstSync`).
    public func completeSignIn(afterPolls polls: Int?, address: String = "sam@example.com", outcome: SignInOutcome = .added) {
        with { $0.signInScript = PreviewSignInScript(polls: polls, address: address, outcome: outcome) }
    }

    public func failNextOAuthStart(with error: CoreError) { with { $0.oauthStartFailure = error } }

    /// Makes the first read of the next account that signs in fail, as a core whose first sync hit an error would report it.
    public func failNextFirstSync(with error: CoreError) {
        let message: String
        if case .failed(let text) = error { message = text } else { message = "The first read failed." }
        with { $0.firstSyncFailure = message }
    }

    /// Every sign-in record disappears, as when the core's ten minutes pass: a poll then reads `expired`.
    public func expireSignIns() { with { $0.signIns = [:] } }

    /// Every `startOAuth` the preview accepted, oldest first.
    public var oauthStartRequests: [OAuthStartRequest] { with { $0.oauthStartRequests } }

    /// Every `disconnectOAuth` the preview accepted, oldest first.
    public var oauthDisconnects: [OAuthDisconnectRequest] { with { $0.oauthDisconnects } }

    /// Every request `connectSource` has accepted or refused, oldest first.
    public var sourceRequests: [SourceConnection] { with { $0.sourceRequests } }

    /// Adds a short conversation whose reply holds very long tool output (`PreviewDemo.longToolOutput`).
    public func seedLongToolOutputConversation(id: String = "s-tool") {
        let session = PreviewDemo.toolOutputSession(id: id, now: now)
        with { $0.sessions[id] = session }
    }

    /// Adds a delivered Inbox item whose body (`PreviewDemo.longInboxBody`) is far taller than the detail pane.
    public func seedLongInboxItem(id: Int = 100) {
        let item = InboxItem(id: id, timestamp: now, title: "Quarterly review results", body: PreviewDemo.longInboxBody, read: false)
        with { $0.inbox.insert(item, at: 0) }
    }

    // MARK: State and conversations

    /// Tests: answers intelligence requests before the preview does. Returning nil falls through to it.
    private var paidTextHook: (@Sendable (PaidTextRequest) async throws -> Data)?

    public func interceptPaidText(_ hook: @escaping @Sendable (PaidTextRequest) async throws -> Data) {
        lock.withLock { paidTextHook = hook }
    }

    public func paidText(_ request: PaidTextRequest) async throws -> Data {
        guard let hook = lock.withLock({ paidTextHook }) else {
            if request == .unconfirmedCosts { return Data(#"{"requests":[]}"#.utf8) }
            throw CoreError.failed("Paid text is off in previews.")
        }
        return try await hook(request)
    }

    public func interceptIntelligence(_ hook: (@Sendable (IntelligenceRequest) async throws -> Data?)?) {
        lock.withLock { intelligenceHook = hook }
    }

    /// Tests: answers office requests before the preview does. Returning nil falls through to it.
    public func interceptOffice(_ hook: (@Sendable (OfficeRequest) async throws -> Data?)?) {
        lock.withLock { officeHook = hook }
    }

    /// Tests: answers lake requests. Without it the preview has the plain lake of the hour, with no day.
    public func interceptLake(_ hook: (@Sendable (LakeRequest) async throws -> LakeDay?)?) {
        lock.withLock { lakeHook = hook }
    }

    /// Tests: answers the recap's requests before the preview does. Returning nil falls through to it.
    public func interceptRecap(_ hook: (@Sendable (RecapRequest) async throws -> Data?)?) {
        lock.withLock { recapHook = hook }
    }

    /// Tests: answers team requests before the preview does. Returning nil falls through to it.
    public func interceptAgentDesk(_ hook: (@Sendable (AgentDeskRequest) async throws -> Data?)?) {
        lock.withLock { deskHook = hook }
    }

    public func interceptTeams(_ hook: (@Sendable (TeamRequest) async throws -> Data?)?) {
        lock.withLock { teamsHook = hook }
    }

    /// Tests: answers password requests before the preview does. Returning nil falls through to it.
    public func interceptPasswords(_ hook: (@Sendable (PasswordRequest) async throws -> Data?)?) {
        lock.withLock { passwordsHook = hook }
    }

    /// Tests: answers artifact requests before the preview does. Returning nil falls through to it.
    public func interceptArtifacts(_ hook: (@Sendable (ArtifactRequest) async throws -> Data?)?) {
        lock.withLock { artifactsHook = hook }
    }

    /// Tests: answers call requests before the preview does. Returning nil falls through to it.
    public func interceptCalls(_ hook: (@Sendable (CallRequest) async throws -> Data?)?) {
        lock.withLock { callsHook = hook }
    }

    /// Tests: answers requests about jobs before the preview does. Returning nil falls through to it.
    public func interceptShared(_ hook: (@Sendable (SharedRequest) async throws -> Data?)?) {
        lock.withLock { sharedHook = hook }
    }

    /// Tests: answers requests about shown tasks before the preview does. Returning nil falls through to it.
    public func interceptShow(_ hook: (@Sendable (ShowRequest) async throws -> Data?)?) {
        lock.withLock { showHook = hook }
    }

    /// Tests: answers requests about guessed answers before the preview does. Returning nil falls through to it.
    public func interceptStandIn(_ hook: (@Sendable (StandInRequest) async throws -> Data?)?) {
        lock.withLock { standInHook = hook }
    }

    /// Tests: answers follow-up requests before the preview does. Returning nil falls through to it.
    public func interceptFollowUps(_ hook: (@Sendable (FollowUpRequest) async throws -> Data?)?) {
        lock.withLock { followUpsHook = hook }
    }

    /// Tests: answers bill requests before the preview does. Returning nil falls through to it.
    public func interceptBills(_ hook: (@Sendable (BillRequest) async throws -> Data?)?) {
        lock.withLock { billsHook = hook }
    }

    /// Tests: answers crypto requests before the preview does. Returning nil falls through to it.
    public func interceptCrypto(_ hook: (@Sendable (CryptoRequest) async throws -> Data?)?) {
        lock.withLock { cryptoHook = hook }
    }

    /// Tests: answers session-inheritance requests before the preview does. Returning nil falls through to it.
    public func interceptInherit(_ hook: (@Sendable (InheritRequest) async throws -> Data?)?) {
        lock.withLock { inheritHook = hook }
    }

    /// Tests: answers paired-phone requests before the preview does. Returning nil falls through to it.
    public func interceptPhones(_ hook: (@Sendable (PhoneRequest) async throws -> Data?)?) {
        lock.withLock { phonesHook = hook }
    }

    /// Tests: answers what is asked about calls from Heron before the preview does. Returning nil falls through to it.
    public func interceptIncomingCalls(_ hook: (@Sendable (IncomingCallRequest) async throws -> Data?)?) {
        lock.withLock { incomingCallsHook = hook }
    }

    /// Tests: answers requests about who leads the work before the preview does.
    public func interceptWork(_ hook: (@Sendable (WorkRequest) async throws -> Data?)?) {
        lock.withLock { workHook = hook }
    }

    /// Tests: answers project-copy requests before the preview does. Returning nil falls through to it.
    public func interceptCopies(_ hook: (@Sendable (CopyRequest) async throws -> Data?)?) {
        lock.withLock { copiesHook = hook }
    }

    /// Tests: answers change-timeline requests before the preview does. Returning nil falls through to it.
    public func interceptChanges(_ hook: (@Sendable (ChangeRequest) async throws -> Data?)?) {
        lock.withLock { changesHook = hook }
    }

    /// Tests: answers backup requests before the preview does. Returning nil falls through to it.
    public func interceptMoveBackup(_ hook: (@Sendable (MoveBackupRequest) async throws -> Data?)?) {
        lock.withLock { moveBackupHook = hook }
    }

    /// Tests: answers crash-report requests before the preview does. Returning nil falls through to it.
    public func interceptCrashReports(_ hook: (@Sendable (CrashReportRequest) async throws -> Data?)?) {
        lock.withLock { crashReportsHook = hook }
    }

    /// Tests and proofs: a model proposal answers 202 like a core whose model is slow, and the draft only
    /// appears in the task's executions after `finishSlowProposal()`.
    public func setSlowProposal(_ on: Bool) { lock.withLock { slowProposal = on } }
    public func finishSlowProposal() {
        lock.withLock {
            for task in slowPending {
                slowDrafts[task] = IntelligenceExecution(id: "draft-\(task)", task_id: task, project_id: nil, schedule_id: nil, session_id: "s",
                    phase: .draft, workflow: .null, inputs: .null, criteria: [], definition_hash: "preview",
                    created_at: Int64(now.timeIntervalSince1970), updated_at: Int64(now.timeIntervalSince1970))
            }
            slowPending.removeAll()
        }
    }

    private func slowAnswer(_ request: IntelligenceRequest) throws -> Data? {
        let (isSlow, drafts) = lock.withLock { (slowProposal, slowDrafts) }
        guard isSlow else { return nil }
        let encoder = JSONEncoder()
        switch request {
        case .proposePlan(let task, _, _):
            lock.withLock { _ = slowPending.insert(task) }
            return Data(#"{"status":"proposing","task_id":\#(task),"message":"The plan is still being written. It will appear in this task's plans when it is ready."}"#.utf8)
        case .taskExecutions(let task):
            return try encoder.encode(["executions": drafts[task].map { [$0] } ?? []])
        case .execution(let id):
            guard let draft = drafts.values.first(where: { $0.id == id }) else { return nil }
            return try encoder.encode(IntelligenceExecutionDetail(execution: draft, steps: [], checks: []))
        default: return nil
        }
    }

    public func intelligence(_ request: IntelligenceRequest) async throws -> Data {
        if let hook = lock.withLock({ intelligenceHook }), let data = try await hook(request) { return data }
        if let data = try slowAnswer(request) { return data }
        if case .newSession(let project) = request {
            let id = UUID().uuidString
            _ = try await intelligenceState.request(.bindProject(id, project))
            seedSession(id: id, title: "New conversation", origin: "user", messages: 0)
            return try JSONEncoder().encode(["id": id])
        }
        if case .sessionProject(let id) = request {
            if let failure = lock.withLock({ () -> CoreError? in defer { projectLookupFailure = nil }; return projectLookupFailure }) { throw failure }
            _ = try readSession(id: id)
        }
        if case .bindProject(let id, _) = request {
            let detail = try readSession(id: id)
            guard detail.messages.isEmpty else { throw CoreError.failed("Start a new conversation to change its project.") }
        }
        switch request {
        case .moveSession(let id, _): _ = try readSession(id: id)
        case .projectsOverview, .projectOverview:
            let all = with { d in d.sessions.values.map { (id: $0.summary.id, title: $0.summary.title, updated: Int($0.summary.updatedAt.timeIntervalSince1970)) } }
            await intelligenceState.know(all.sorted { $0.updated > $1.updated })
        default: break
        }
        return try await intelligenceState.request(request)
    }

    public func office(_ request: OfficeRequest) async throws -> Data {
        if let hook = lock.withLock({ officeHook }), let data = try await hook(request) { return data }
        switch request {
        case .now, .looks:
            let rows = try await agents()
            let looks = lock.withLock { agentLooks }
            let records = rows.map { agent in
                IntelligenceJSON.object(["id": .string(agent.id), "name": .string(agent.name), "look": (looks[agent.id] ?? AgentLook()).json,
                                         "saved": .bool(true), "state": .string("idle"), "team": .bool(false), "outside": .bool(false)])
            }
            let key = request == .now ? "agents" : "looks"
            return try JSONEncoder().encode([key: records])
        case .describe, .redecorate: throw CoreError.failed("The preview has no model to ask.")
        case .room: return Data(#"{"plan":{"style":"lakeside"}}"#.utf8)
        case .arrange(let plan): return try JSONEncoder().encode(["plan": JSONDecoder().decode(IntelligenceJSON.self, from: plan)])
        case let .manner(agent, manner): return try JSONEncoder().encode(IntelligenceJSON.object(["id": .string(agent), "manner": .string(manner)]))
        case let .wear(agent, look), let .replaceLook(agent, _, look):
            try lock.withLock {
                if case let .replaceLook(_, expected, _) = request, (agentLooks[agent] ?? AgentLook()) != expected {
                    throw CoreError.lookChanged
                }
                agentLooks[agent] = look
            }
            let name = try await agents().first { $0.id == agent }?.name ?? agent
            let row: IntelligenceJSON = .object(["id": .string(agent), "name": .string(name), "look": (look ?? AgentLook()).json])
            return try JSONEncoder().encode(row)
        case .visit:
            return try JSONEncoder().encode(["visit": lock.withLock { previewVisit }])
        case let .replaceFinish(expected, next):
            let saved = try lock.withLock {
                guard previewVisit.finish == expected else { throw CoreError.finishChanged }
                previewVisit.finish = next
                return previewVisit
            }
            return try JSONEncoder().encode(["visit": saved])
        case let .keepVisit(data, change):
            let request = try JSONDecoder().decode(VisitRecord.self, from: data)
            let saved = lock.withLock {
                if change != .finish { previewVisit.visit = request.visit }
                if change != .travel { previewVisit.finish = request.finish }
                return previewVisit
            }
            return try JSONEncoder().encode(["visit": saved])
        case let .feed(treat, at):
            guard let treat = VisitTreat(rawValue: treat) else { throw CoreError.failed("Choose a treat from the list.") }
            let saved = lock.withLock {
                previewVisit.care = previewVisit.care.fed(treat, at: at)
                return previewVisit
            }
            return try JSONEncoder().encode(["visit": saved])
        }
    }

    public func lake(_ request: LakeRequest) async throws -> LakeDay {
        if let hook = lock.withLock({ lakeHook }), let day = try await hook(request) { return day }
        throw CoreError.failed("The preview has no day for the lake.")
    }

    public func recap(_ request: RecapRequest) async throws -> Data {
        if let hook = lock.withLock({ recapHook }), let data = try await hook(request) { return data }
        switch request {
        case .recap: return Data(#"{"since":0,"until":0,"show":false,"items":[],"more":0,"finished":0,"failed":0}"#.utf8)
        case let .year(year): return Data("{\"year\":\(year),\"jobs\":0,\"since\":null,\"months\":[0,0,0,0,0,0,0,0,0,0,0,0],\"worked_seconds\":0,\"agents\":[],\"saved_minutes\":null}".utf8)
        case .seen, .estimate: return Data("{}".utf8)
        }
    }

    public func teams(_ request: TeamRequest) async throws -> Data {
        if let hook = lock.withLock({ teamsHook }), let data = try await hook(request) { return data }
        switch request {
        case .teams: return Data(#"{"teams":[]}"#.utf8)
        case .accounts: return Data(#"{"accounts":[],"presets":[],"clis":[]}"#.utf8)
        case let .offeredModels(_, baseURL, _):
            return Data((baseURL.contains("anthropic") ? #"{"models":["claude-opus-5-6","claude-sonnet-5-6"]}"# : #"{"models":["gpt-6.2-sol","gpt-5.5"]}"#).utf8)
        case .localModels: return Data(#"{"servers":[]}"#.utf8)
        case .opinion(.all): return Data(#"{"opinions":[]}"#.utf8)
        case let .chooseMain(account, model):
            return try JSONEncoder().encode(IntelligenceJSON.object(["account": account.isEmpty ? .null : .string(account), "name": .string("Preview"), "model": .string(model)]))
        default: throw CoreError.failed("The preview has no teams.")
        }
    }

    public func passwords(_ request: PasswordRequest) async throws -> Data {
        if let hook = lock.withLock({ passwordsHook }), let data = try await hook(request) { return data }
        guard request == .list else { throw CoreError.failed("The preview keeps no passwords.") }
        return Data(#"{"logins":[],"vault":{"available":true,"problem":null}}"#.utf8)
    }

    public func artifacts(_ request: ArtifactRequest) async throws -> Data {
        if let hook = lock.withLock({ artifactsHook }), let data = try await hook(request) { return data }
        guard request == .all else { throw CoreError.notFound }
        return Data(#"{"artifacts":[]}"#.utf8)
    }

    public func interceptPractice(_ hook: (@Sendable (PracticeRequest) async throws -> Data?)?) {
        lock.withLock { practiceHook = hook }
    }

    public func practice(_ request: PracticeRequest) async throws -> Data {
        if let hook = lock.withLock({ practiceHook }), let data = try await hook(request) { return data }
        throw CoreError.failed("Connect to a running core to practice.")
    }

    public func calls(_ request: CallRequest) async throws -> Data {
        if let hook = lock.withLock({ callsHook }), let data = try await hook(request) { return data }
        guard request == .calls else { throw CoreError.failed("The preview joins no calls.") }
        return Data(#"{"server":{"address":"http://localhost:8000","has_key":false},"calls":[]}"#.utf8)
    }

    public func standIn(_ request: StandInRequest) async throws -> Data {
        if let hook = lock.withLock({ standInHook }), let data = try await hook(request) { return data }
        return Data(#"{"on":false,"daily":100,"left_today":100,"answered":0,"to_guess":0,"calls":0,"dollars":null,"has_guesses":false,"waiting":0,"before":0,"score":{"total":0,"right":0,"yes":0,"yes_right":0,"no":0,"no_right":0,"verdict":"early"},"kinds":[],"guesses":[],"note":null}"#.utf8)
    }

    public func followUps(_ request: FollowUpRequest) async throws -> Data {
        if let hook = lock.withLock({ followUpsHook }), let data = try await hook(request) { return data }
        guard request == .list else { throw CoreError.failed("The preview has no follow-ups.") }
        return Data(#"{"open":[],"closed":[],"me":[],"mail":false,"wait_days":3,"can_read_mail":false,"has_mail":false,"looked_at":0,"note":""}"#.utf8)
    }

    public func bills(_ request: BillRequest) async throws -> Data {
        if let hook = lock.withLock({ billsHook }), let data = try await hook(request) { return data }
        guard request == .list else { throw CoreError.failed("The preview has no bills.") }
        return Data(#"{"bills":[],"a_month":[],"on":false,"days":3,"can_read_mail":false,"looked_at":0,"note":""}"#.utf8)
    }

    public func crypto(_ request: CryptoRequest) async throws -> Data {
        if let hook = lock.withLock({ cryptoHook }), let data = try await hook(request) { return data }
        guard request == .list else { throw CoreError.failed("The preview has no crypto accounts.") }
        return Data(#"{"accounts":[],"platforms":[{"id":"binance","name":"Binance","trades":true,"passphrase":false,"standing":"Not licensed in the Philippines."}],"chains":[{"id":"solana","name":"Solana"}],"alerts":[],"trades":[],"practice":[{"coin":"PHP","amount":"100000"}],"practised":false,"spent_today":"0.00","can_keep_keys":true,"in_chat":false,"tell_changes":false,"stopped":false,"per_trade":"20","per_day":"50"}"#.utf8)
    }

    public func inherit(_ request: InheritRequest) async throws -> Data {
        if let hook = lock.withLock({ inheritHook }), let data = try await hook(request) { return data }
        guard case .sessions = request else { throw CoreError.failed("The preview has no sessions from other tools.") }
        return Data(#"{"enabled":false,"days":14,"on_limit":"auto","tools":[],"sessions":[]}"#.utf8)
    }

    public func shared(_ request: SharedRequest) async throws -> Data {
        if let hook = lock.withLock({ sharedHook }), let data = try await hook(request) { return data }
        guard request == .list else { throw CoreError.failed("The preview can't start or share a job.") }
        return Data(#"{"ready":[{"key":"ready:tidy","job":{"name":"Tidy a folder","about":"Sorts the files in a folder.","steps":[{"text":"Look through [[folder]]","how":"files","asks":false}],"inputs":[{"name":"folder","value":"","changes":true}],"rules":""}}],"files":[],"shown":[]}"#.utf8)
    }

    public func show(_ request: ShowRequest) async throws -> Data {
        if let hook = lock.withLock({ showHook }), let data = try await hook(request) { return data }
        guard request == .state else { throw CoreError.failed("The preview can't be shown a task.") }
        return Data(#"{"recording":null,"learned":[],"max_minutes":10}"#.utf8)
    }

    public func phones(_ request: PhoneRequest) async throws -> Data {
        if let hook = lock.withLock({ phonesHook }), let data = try await hook(request) { return data }
        if request == .telegram { return Data(#"{"configured":false,"paired":false,"rebind_pending":false,"code":null,"link":null}"#.utf8) }
        guard request == .list else { throw CoreError.failed("The preview can't pair a phone.") }
        return Data(#"{"on":false,"port":null,"fingerprint":null,"hosts":[],"pairing":false,"problem":null,"phones":[]}"#.utf8)
    }

    public func incomingCalls(_ request: IncomingCallRequest) async throws -> Data {
        if let hook = lock.withLock({ incomingCallsHook }), let data = try await hook(request) { return data }
        switch request {
        case .settings: return Data(#"{"call_morning":false,"call_morning_at":"08:00","call_weekends":false,"call_waiting":false,"call_mail":false,"morning_brief":false,"morning_brief_at":"08:00","watch_next_meeting":false,"watch_calendar_conflicts":false,"watch_urgent_mail":false,"quiet_hours":""}"#.utf8)
        case .ringing: return Data("null".utf8)
        case .change, .headsUp, .busy: return Data("{}".utf8)
        case .now, .end: throw CoreError.failed("The preview can't call.")
        }
    }

    public func work(_ request: WorkRequest) async throws -> Data {
        if let hook = lock.withLock({ workHook }), let data = try await hook(request) { return data }
        return Data(#"{"harness":"heron","agent_harness":"heron","harnesses":[{"id":"heron","name":"Heron","blocked":null}],"check":null}"#.utf8)
    }

    public func copies(_ request: CopyRequest) async throws -> Data {
        if let hook = lock.withLock({ copiesHook }), let data = try await hook(request) { return data }
        guard request == .list else { throw CoreError.failed("The preview has no project copies.") }
        return Data(#"{"copies":[]}"#.utf8)
    }

    public func changes(_ request: ChangeRequest) async throws -> Data {
        if let hook = lock.withLock({ changesHook }), let data = try await hook(request) { return data }
        guard case .list = request else { throw CoreError.failed("The preview has nothing to undo.") }
        return Data(#"{"changes":[],"next":null}"#.utf8)
    }

    public func moveBackup(_ request: MoveBackupRequest) async throws -> Data {
        if let hook = lock.withLock({ moveBackupHook }), let data = try await hook(request) { return data }
        guard request == .status else { throw CoreError.failed("The preview makes no backups.") }
        return Data(#"{"last_made":null,"left_out":[],"extension":"heronbackup","min_password":10,"pending":false,"report":null}"#.utf8)
    }

    public func crashReports(_ request: CrashReportRequest) async throws -> Data {
        if let hook = lock.withLock({ crashReportsHook }), let data = try await hook(request) { return data }
        guard request == .list else { throw CoreError.failed("The preview keeps no crash reports.") }
        return Data(#"{"enabled":false,"can_send":false,"reports":[]}"#.utf8)
    }

    public func evolution(_ request: EvolutionRequest) async throws -> Data {
        switch request {
        case .signals: return Data(#"{"signals":[]}"#.utf8)
        case .candidates: return Data(#"{"candidates":[]}"#.utf8)
        case .history: return Data(#"{"history":[]}"#.utf8)
        case .timeline, .memoryTimeline: return Data(#"{"items":[]}"#.utf8)
        case .proposals: return Data(#"{"memory":[],"skills":[]}"#.utf8)
        case .approveProposal, .rejectProposal: return Data(#"{"kind":"memory","proposal":{"id":"","kind":"","status":"approved","memory_ids":[],"summary":"","detail":{},"origin_tainted":false,"outside":false,"created_at":0,"decided_at":0}}"#.utf8)
        case .revisions: return Data(#"{"revisions":[]}"#.utf8)
        case .rollbackRevision: return Data(#"{"revision":{"id":"","proposal_id":"","name":"","previous_body":"","new_body":"","diff":"","applied_at":0,"rolled_back_at":0}}"#.utf8)
        case .scorecards: return Data(#"{"scorecards":[]}"#.utf8)
        case .idlePass: return Data(#"{"memory_proposals":[],"skill_proposals":[]}"#.utf8)
        case .consolidate, .distill: return Data(#"{"proposals":[]}"#.utf8)
        case .organismRuns: return Data(#"{"runs":[]}"#.utf8)
        case .ownCode, .setOwnCode: return Data(#"{"version":"1.0.0-preview","commit":null,"repository":"https://github.com/fernandogarzaaa/HERON-Project","folder":null,"missing":false,"suggested":[],"official":false,"open_pull_request":false,"changes":[],"gaps":[]}"#.utf8)
        case .createOrganismRun: return Data(#"{"id":"","goal":"","status":"active","stop_reason":"","iteration":0,"created_at":0,"updated_at":0}"#.utf8)
        default: return Data(#"{"candidate":{"id":"","title":"","diagnosis":"","proposed_plan":"","diff_patch":"","fence_verdict":"deny","status":"Proposed","approval_nonce":"","approval_diff_hash":"","approval_expires_at":0,"origin_tainted":false,"research_tainted":true,"regression_test_summary":"","rollback_reason":"","references":[]}}"#.utf8)
        }
    }

    public func debugger(_ request: DebuggerRequest) async throws -> Data {
        switch request {
        case .listRuns: return Data(#"{"runs":[]}"#.utf8)
        case .listEvals: return Data(#"{"evals":[]}"#.utf8)
        case .sharedTrial, .run, .step, .snapshot, .replay, .otlp, .eval, .evalDiff, .runDiff, .evalReplay, .calibrate:
            throw CoreError.failed("The preview keeps no debugger traces.")
        }
    }

    public func state() async throws -> CoreState {
        let hook = lock.withLock { () -> (@Sendable () async -> Void)? in
            let hook = beforeStateReturns
            beforeStateReturns = nil
            return hook
        }
        let snapshot = try with { d in
            if let failure = d.stateFailure { throw failure }
            var state = CoreState(name: d.persona.name, version: "1.0.0-preview", model: d.activeModel, modelLabel: d.servesModelLabel ? (d.modelLabel ?? d.activeModel) : nil, mode: d.mode,
                      workspace: d.workspace, paused: d.paused, waiting: d.parked.filter { $0.status == "new" }.count,
                      unread: d.inbox.filter { !$0.read }.count, memories: d.memories.count, onboarded: d.onboarded,
                      riskNoticeAccepted: d.riskNotice.acceptedVersion == d.riskNotice.version,
                      sandbox: d.sandbox, hasKey: true)
            state.unrestricted = d.unrestricted
            return state
        }
        if let hook { await hook() }
        return snapshot
    }

    /// As the core lists them: no empty sessions, pinned first, then the most recent.
    public func sessions(includeScheduled: Bool) async throws -> [SessionSummary] {
        listed(archived: false).filter { includeScheduled || !$0.isScheduledRun }
    }

    public func archivedSessions() async throws -> [SessionSummary] { listed(archived: true) }

    private func listed(archived wanted: Bool) -> [SessionSummary] {
        lock.withLock {
            data.sessions.values
                .filter { $0.summary.messages > 0 && archived.contains($0.summary.id) == wanted }
                .sorted { $0.summary.updatedAt > $1.summary.updatedAt }
                .map { s in
                    var summary = s.summary
                    summary.pinned = pinned.contains(summary.id)
                    summary.archived = wanted
                    return summary
                }
                .enumerated().sorted { ($0.element.pinned ? 0 : 1, $0.offset) < ($1.element.pinned ? 0 : 1, $1.offset) }.map(\.element)
        }
    }

    public func updateSession(id: String, title: String?, pinned pin: Bool?, archived archive: Bool?) async throws {
        let name = title?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let name, name.isEmpty || name.count > 120 { throw CoreError.failed(name.isEmpty ? "A conversation needs a name." : "Keep the name to 120 characters.") }
        try lock.withLock {
            guard data.sessions[id] != nil else { throw CoreError.notFound }
            if let name { data.sessions[id]?.summary.title = name; data.sessions[id]?.detail.title = name }
            if let pin { if pin { pinned.insert(id) } else { pinned.remove(id) } }
            if let archive { if archive { archived.insert(id) } else { archived.remove(id) } }
        }
    }

    public func session(id: String) async throws -> SessionDetail {
        let read = try readSession(id: id)
        if let hook = lock.withLock({ beforeSessionReturns }) { await hook(id) }
        return read
    }

    private func readSession(id: String) throws -> SessionDetail {
        let busy = lock.withLock { activeRuns.contains(id) }
        return try with { d in
            guard let s = d.sessions[id] else { throw CoreError.notFound }
            var detail = s.detail
            detail.busy = busy
            return detail
        }
    }

    public func deleteSession(id: String) async throws {
        if lock.withLock({ activeRuns.contains(id) }) { throw CoreError.sessionBusy }
        lock.withLock {
            data.sessions.removeValue(forKey: id)
            pinned.remove(id)
            archived.remove(id)
        }
    }

    public func sendMessage(sessionID: String?, message: String, title: String?, agent: String?, attachments: [SharedItem]) async throws -> ChatStart {
        lock.withLock { typedMessages.append(message) }
        with { $0.lastAttachments = attachments }
        if let failure = lock.withLock({ sendFailure }) { throw failure }
        let accepted = with { $0.riskNotice.acceptedVersion == $0.riskNotice.version }
        guard accepted else { throw CoreError.riskNoticeNotAccepted }
        let chosen = agent?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let chosen, !chosen.isEmpty, chosen != NamedAgent.defaultID {
            let known = with { $0.namedAgents.contains { $0.id == chosen } }
            guard known else { throw CoreError.notFound }
        }
        with { $0.lastSentAgent = (chosen?.isEmpty == false) ? chosen : nil }
        let sid = sessionID ?? "s-\(UUID().uuidString.prefix(8).lowercased())"
        let runID = UUID().uuidString.lowercased()
        let busy = lock.withLock { () -> Bool in
            if activeRuns.contains(sid) { return true }
            activeRuns.insert(sid)
            return false
        }
        if busy { throw CoreError.sessionBusy }
        with { d in
            var s = d.sessions[sid] ?? PreviewSession(id: sid, title: title ?? Self.title(from: message), now: now)
            // As the core does: a named agent, or one the message calls with "@Name", takes the conversation.
            if let chosen, !chosen.isEmpty {
                s.detail.agent = chosen
            } else if let called = d.namedAgents.first(where: { message.hasPrefix("@\($0.name)") }) {
                s.detail.agent = called.id
            }
            s.append(role: "user", content: message, now: now)
            d.sessions[sid] = s
        }
        publish(sid, runID, .session(id: sid, runID: runID))
        let script = Self.script(for: message)
        Task { [self] in await run(script: script, sid: sid, runID: runID) }
        if let hook = lock.withLock({ beforeSendReturns }) { await hook(sid) }
        return ChatStart(sessionID: sid, runID: runID)
    }

    public func sendWhileBusy(sessionID: String, message: String, when: WaitingMessage.When) async throws -> BusySend {
        guard lock.withLock({ activeRuns.contains(sessionID) }) else {
            return .started(try await sendMessage(sessionID: sessionID, message: message, title: nil, agent: nil, attachments: []))
        }
        let kept = WaitingMessage(id: UUID().uuidString.lowercased(), text: message, when: when)
        changeWaiting(sessionID) { $0.append(kept) }
        return .waiting(kept)
    }

    public func releaseWaiting(sessionID: String, id: String, when: WaitingMessage.When) async throws {
        if lock.withLock({ activeRuns.contains(sessionID) }) {
            changeWaiting(sessionID) { list in
                for i in list.indices where list[i].id == id { list[i].when = when; list[i].held = false }
            }
            return
        }
        let text = try await removeWaiting(sessionID: sessionID, id: id)
        publish(sessionID, nil, .messageTaken(id: id, text: text))
        _ = try await sendMessage(sessionID: sessionID, message: text, title: nil, agent: nil, attachments: [])
    }

    public func removeWaiting(sessionID: String, id: String) async throws -> String {
        guard let item = with({ $0.sessions[sessionID]?.detail.waiting.first { $0.id == id } }) else { throw CoreError.notFound }
        changeWaiting(sessionID) { $0.removeAll { $0.id == id } }
        if let hook = lock.withLock({ beforeWaitingReturns }) { await hook() }
        return item.text
    }

    /// Changes what waits in a conversation, and tells every client (also a test hook).
    public func changeWaiting(_ sessionID: String, _ change: (inout [WaitingMessage]) -> Void) {
        let list = with { d -> [WaitingMessage] in
            guard var detail = d.sessions[sessionID]?.detail else { return [] }
            change(&detail.waiting)
            d.sessions[sessionID]?.detail = detail
            return detail.waiting
        }
        publish(sessionID, nil, .waiting(list))
    }

    /// As the core does with no enrollment: the words are outside content (`no_evidence`) and go to the open Talk
    /// session, or a new one that is outside content from its first message. The owner's conversation is untouched.
    public func sendUtterance(_ utterance: SpokenUtterance, sessionID: String?, agent: String?) async throws -> UtteranceOutcome {
        lock.withLock { spokenTurns.append((utterance, sessionID, agent)) }
        if let failure = lock.withLock({ sendFailure }) { throw failure }
        guard with({ $0.riskNotice.acceptedVersion == $0.riskNotice.version }) else { throw CoreError.riskNoticeNotAccepted }
        // As the core does: a stop command stops Heron's speech and starts no run.
        let spoken = utterance.text.lowercased().trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        if spoken == "stop" || spoken == "not now" {
            // "Not now" mutes spoken alerts for an hour, as the core does; a plain "stop" only stops.
            guard spoken == "not now" else { return .stop(mutedUntilMs: nil) }
            return .stop(mutedUntilMs: with { d in
                let until = Int64(now.timeIntervalSince1970 * 1_000) + 60 * 60_000
                d.mutedUntilMs = until
                return until
            })
        }
        let origin = utterance.source.rawValue
        let (sid, busy) = lock.withLock { () -> (String, Bool) in
            let sid = talkSessionID ?? "s-\(origin)-\(UUID().uuidString.prefix(8).lowercased())"
            talkSessionID = sid
            if activeRuns.contains(sid) { return (sid, true) }
            activeRuns.insert(sid)
            return (sid, false)
        }
        if busy { throw CoreError.sessionBusy }
        let runID = UUID().uuidString.lowercased()
        with { d in
            var s = d.sessions[sid] ?? PreviewSession(id: sid, title: Self.title(from: utterance.text), now: now)
            s.summary.origin = origin
            s.detail.tainted = true
            s.append(role: "user", content: utterance.text, now: now)
            d.sessions[sid] = s
        }
        publish(sid, runID, .verdict(isOwner: false, reason: "no_evidence"))
        publish(sid, runID, .session(id: sid, runID: runID))
        let script = Self.script(for: utterance.text)
        Task { [self] in await run(script: script, sid: sid, runID: runID) }
        return .started(verdict: SpokenVerdict(isOwner: false, reason: "no_evidence", sessionID: sid), runID: runID)
    }

    public func cancel(sessionID: String) async throws -> Bool {
        let hook = lock.withLock { () -> (@Sendable () async -> Void)? in
            defer { beforeCancelReturns = nil }
            return beforeCancelReturns
        }
        if let hook { await hook() }
        if let failure = lock.withLock({ cancelFailure }) { throw failure }
        let wasActive = lock.withLock { activeRuns.contains(sessionID) }
        guard wasActive else { return false }
        // Release a run that waits for an approval, then end it.
        let ids = lock.withLock { Array(waiters.keys) }
        for id in ids where lock.withLock({ waiters[id]?.sid == sessionID }) { resolveWaiter(id, .deny, event: "cancelled") }
        // As on the core: the stopped reply is kept unfinished, so the conversation reopens as `interrupted`.
        lock.withLock {
            activeRuns.remove(sessionID)
            data.sessions[sessionID]?.detail.interrupted = true
        }
        publish(sessionID, nil, .cancelled)
        publish(sessionID, nil, .runEnd)
        return true
    }

    public func events(since: Int?) -> AsyncStream<CoreEvent> {
        AsyncStream { continuation in
            let token = UUID()
            lock.lock()
            if let since { ring.filter { $0.seq > since }.forEach { continuation.yield($0) } }
            subscribers[token] = continuation
            lock.unlock()
            continuation.onTermination = { [weak self] _ in
                guard let self else { return }
                self.lock.lock(); self.subscribers[token] = nil; self.lock.unlock()
            }
        }
    }

    // MARK: Approvals

    public func approve(id: String, decision: ApprovalDecision) async throws {
        if let failure = lock.withLock({ writeFailure }) { throw failure }
        resolveWaiter(id, decision, event: decision.rawValue)
    }

    public func approvals() async throws -> [ParkedApproval] {
        with { $0.parked.filter { $0.status == "new" } }
    }

    public func liveApprovals() async throws -> [ApprovalRequest] {
        lock.withLock { liveRequests.values.sorted { $0.id < $1.id } }
    }

    /// What the next "Always allow" answers say when they aren't kept.
    public var alwaysNotKept: String? {
        get { lock.withLock { notKept } }
        set { lock.withLock { notKept = newValue } }
    }

    @discardableResult
    public func answerParked(id: Int, card: String, action: ParkedAction) async throws -> String? {
        try with { d in
            guard let i = d.parked.firstIndex(where: { $0.id == id }) else { throw CoreError.notFound }
            d.parked[i].status = action == .dismiss ? "dismissed" : "approved"
        }
        return [.always, .alwaysSite].contains(action) ? alwaysNotKept : nil
    }

    // MARK: Mode, pause, today, inbox

    public func setMode(_ mode: PermissionMode) async throws {
        if let failure = lock.withLock({ writeFailure }) { throw failure }
        with { $0.mode = mode; $0.unrestricted = false }
    }
    public func setUnrestricted(_ on: Bool) async throws {
        if let failure = lock.withLock({ writeFailure }) { throw failure }
        with { $0.unrestricted = on }
    }
    public func setPaused(_ paused: Bool) async throws {
        if let failure = lock.withLock({ writeFailure }) { throw failure }
        with { $0.paused = paused }
    }

    public func resumeBackgroundWork(expectedRevision: String, endpoint: CoreEndpoint) async throws {
        if let failure = lock.withLock({ writeFailure }) { throw failure }
        try with { d in
            guard self.endpoint == endpoint, (d.proactivity.settingsRevision ?? "preview") == expectedRevision else {
                throw CoreError.failed("Awareness changed. Refresh and try again.")
            }
            d.paused = false
        }
    }
    public func setOrganismPaused(_ id: String, _ paused: Bool) async throws { _ = (id, paused) }

    public func today() async throws -> TodaySummary {
        let today = PreviewData.isoDay(now, offset: 0)
        return with { d in
            TodaySummary(events: d.events, dueTasks: d.tasks.filter { $0.status == "open" && $0.owner == "user" && ($0.due ?? "9999") <= today }
                .map { DueTask(id: $0.id, title: $0.title, due: $0.due, overdue: ($0.due ?? "") < today) },
                         openTasks: d.tasks.filter { $0.status == "open" && $0.owner == "user" }.count,
                         heronTasks: d.tasks.filter { $0.status == "open" && $0.owner == "heron" }.count,
                         waiting: d.parked.filter { $0.status == "new" }.count, unconfirmed: d.memories.filter { !$0.confirmed }.count,
                         newMail: 4, unread: d.inbox.filter { !$0.read }.count, paused: d.paused)
        }
    }

    public func inbox() async throws -> [InboxItem] {
        try await announce("inbox")
        return with { $0.inbox }
    }
    public func markInboxRead() async throws {
        if let failure = lock.withLock({ writeFailure }) { throw failure }
        with { d in for i in d.inbox.indices { d.inbox[i].read = true } }
    }
    public func suggestions() async throws -> [Suggestion] {
        try await announce("suggestions")
        return with { $0.suggestions }
    }

    @discardableResult
    public func answerSuggestion(id: Int, answer: SuggestionAnswer) async throws -> String? {
        try with { d in
            guard let i = d.suggestions.firstIndex(where: { $0.id == id }) else { throw CoreError.notFound }
            if let failure = d.suggestionFailure { d.suggestionFailure = nil; throw failure }
            d.suggestions[i].status = switch answer {
            case .approve: "approved"
            case .accept: "accepted"
            case .snooze: "snoozed"
            case .dismiss, .neverSource, .neverKind: "dismissed"
            }
        }
        return answer == .approve || answer == .accept ? "s-suggestion-\(id)" : nil
    }

    // MARK: Memory, tasks, schedules, audit

    public func memories(query: String?) async throws -> [Memory] {
        with { d in
            guard let q = query?.trimmingCharacters(in: .whitespaces).lowercased(), !q.isEmpty else { return d.memories }
            return d.memories.filter { $0.content.lowercased().contains(q) || $0.kind.lowercased().contains(q) }
        }
    }

    public func addMemory(content: String, kind: String, source: String, confirmed: Bool) async throws -> Int {
        if let failure = lock.withLock({ writeFailure }) { throw failure }
        return with { d in
            let id = (d.memories.map(\.id).max() ?? 0) + 1
            let trusted = confirmed && ["user", "onboarding", "about", "agent", "auto"].contains(source)
            d.memories.append(Memory(id: id, kind: kind, content: content, source: source, confirmed: trusted, uses: 0, createdAt: now,
                                     outside: Self.previewOutside(source)))
            return id
        }
    }

    /// Stand-in for the flag the core serves (`is_outside` in the core's memory module): preview fixtures only.
    private static func previewOutside(_ source: String) -> Bool {
        ["email", "calendar", "documents", "observed", "computer", "outside", "google_email", "google_calendar",
         "microsoft_email", "microsoft_calendar", "calendar_local", "mail_local"].contains(source.split(separator: ":").first.map(String.init) ?? source)
    }

    public func confirmMemory(id: Int, content: String) async throws {
        if let failure = lock.withLock({ writeFailure }) { throw failure }
        try with { d in
            guard let i = d.memories.firstIndex(where: { $0.id == id }) else { throw CoreError.notFound }
            guard d.memories[i].content == content else { throw CoreError.failed("This memory changed. Refresh before confirming it.") }
            d.memories[i].confirmed = true
        }
    }

    public func deleteMemory(id: Int) async throws {
        if let failure = lock.withLock({ writeFailure }) { throw failure }
        try with { d in
            guard let memory = d.memories.first(where: { $0.id == id }) else { throw CoreError.notFound }
            forgotten = memory
            d.memories.removeAll { $0.id == id }
        }
    }

    public func restoreMemory(id: Int) async throws {
        if let failure = lock.withLock({ writeFailure }) { throw failure }
        guard let memory = lock.withLock({ forgotten }), memory.id == id else { throw CoreError.notFound }
        lock.withLock { forgotten = nil }
        with { $0.memories.append(memory) }
    }

    /// As the core does: the new wording gets a new row, the old one becomes history, and the standing is kept.
    public func reviseMemory(id: Int, content: String) async throws -> Int {
        if let failure = lock.withLock({ writeFailure }) { throw failure }
        return try with { d in
            let text = content.trimmingCharacters(in: .whitespacesAndNewlines)
            guard text.count >= 3 else { throw CoreError.failed("Enter at least three characters.") }
            guard let i = d.memories.firstIndex(where: { $0.id == id }) else { throw CoreError.notFound }
            let old = d.memories[i]
            if old.content == text { return id }
            let newID = (d.memories.map(\.id).max() ?? 0) + 1
            d.memories[i] = Memory(id: newID, kind: old.kind, content: text, source: old.confirmed ? "user" : old.source,
                                   confirmed: old.confirmed, uses: old.uses, createdAt: old.createdAt, outside: old.outside)
            d.memoryHistories[newID] = [old.content] + (d.memoryHistories.removeValue(forKey: id) ?? [])
            return newID
        }
    }

    public func memoryHistory(id: Int) async throws -> [String] {
        try with { d in
            guard d.memories.contains(where: { $0.id == id }) else { throw CoreError.notFound }
            return d.memoryHistories[id] ?? []
        }
    }

    public func tasks() async throws -> [TaskItem] { with { $0.tasks } }

    private var launchAtLogin = false

    public func backgroundService() async throws -> Bool {
        lock.withLock { launchAtLogin }
    }

    public func setBackgroundService(_ on: Bool) async throws {
        lock.withLock { launchAtLogin = on }
    }

    /// More runs for `runs()`, before the sample one (a test hook).
    public func addRun(_ run: RunSummary) { lock.withLock { moreRuns.append(run) } }

    public func runs() async throws -> [RunSummary] {
        lock.withLock { moreRuns } + [RunSummary(id: "turn:preview", sessionID: "s", title: "Planning the trip", origin: "user", status: "done",
                    started: now, ended: now,
                    files: [RunChange(tool: "write_file", summary: "notes.md")],
                    memories: [RunChange(tool: "remember", summary: "Prefers the morning ferry")],
                    schedules: [RunChange(tool: "schedule_add", summary: "Renew passport")],
                    shell: [RunChange(tool: "shell", summary: "ls")])]
    }

    /// What `undoRunFiles` answers for one run (a test hook). Every other run is put back.
    public func setUndoResult(_ result: RunUndoResult, for run: String) { lock.withLock { undoResults[run] = result } }

    public func undoRunFiles(id: String, restoreAnyway: String?) async throws -> RunUndoResult {
        try await announce("undoRunFiles \(id) \(restoreAnyway ?? "")")
        return lock.withLock { undoResults[id] } ?? RunUndoResult(undone: ["notes.md"], conflict: nil, confirm: nil)
    }

    public func runDiff(id: String) async throws -> [RunFileDiff] {
        if let files = lock.withLock({ runFiles[id] }) { return files }
        return [RunFileDiff(path: "notes.md", status: "changed",
                     lines: ["@@ -1,3 +1,3 @@", " # Trip", "-Ferry at 10", "+Ferry at 9", " Pack the charger"],
                     added: 1, removed: 1, truncated: false, note: nil)]
    }

    public func addTask(title: String, due: String?) async throws -> Int {
        try await announce("addTask \(title)")
        if let failure = lock.withLock({ writeFailure }) { throw failure }
        return with { d in
            let id = (d.tasks.map(\.id).max() ?? 0) + 1
            d.tasks.append(TaskItem(id: id, title: title, notes: "", status: "open", due: due, owner: "user", progress: nil, completedAt: nil))
            return id
        }
    }

    public func setTaskDone(id: Int, done: Bool) async throws {
        if let failure = lock.withLock({ writeFailure }) { throw failure }
        try with { d in
            guard let i = d.tasks.firstIndex(where: { $0.id == id }) else { throw CoreError.notFound }
            d.tasks[i].status = done ? "done" : "open"
            d.tasks[i].completedAt = done ? now : nil
        }
    }

    public func deleteTask(id: Int) async throws {
        try with { d in
            guard d.tasks.contains(where: { $0.id == id }) else { throw CoreError.notFound }
            d.tasks.removeAll { $0.id == id }
        }
    }

    public func schedules() async throws -> [ScheduleItem] { with { $0.schedules } }

    // MARK: Recipes (one bundled example, as the core describes it)

    static let sampleRecipe = RecipeSummary(id: "ticket-watch", name: "Watch a page for a phrase",
                                             description: "Checks a web page on a schedule and tells you when a phrase appears or disappears.",
                                             when: "every 2h",
                                             placeholders: [RecipePlaceholder(name: "url", label: "Page to watch", example: "https://example.com/tickets"),
                                                            RecipePlaceholder(name: "phrase", label: "Phrase to look for", example: "sold out")])

    private func previewRecipeFor(_ source: RecipeSource) throws -> RecipeSummary {
        switch source {
        case .bundled(let id) where id == Self.sampleRecipe.id: return Self.sampleRecipe
        case .bundled: throw CoreError.notFound
        case .text(let text):
            guard text.contains("\"recipe\"") || text.contains("recipe =") else { throw CoreError.failed("this is not a Heron recipe") }
            return Self.sampleRecipe
        }
    }

    private static func checkFor(_ values: [String: String]) -> String {
        "preview-" + values.keys.sorted().map { "\($0)=\(values[$0] ?? "")" }.joined(separator: "&")
    }

    public func recipes() async throws -> [RecipeSummary] { [Self.sampleRecipe] }

    public func previewRecipe(_ source: RecipeSource, values: [String: String]) async throws -> RecipePreview {
        let r = try previewRecipeFor(source)
        let missing = r.placeholders.map(\.name).filter { (values[$0] ?? "").trimmingCharacters(in: .whitespaces).isEmpty }
        guard missing.isEmpty else { return RecipePreview(name: r.name, description: r.description, when: r.when, placeholders: r.placeholders, missing: missing) }
        return RecipePreview(name: r.name, description: r.description, when: r.when, placeholders: r.placeholders, missing: [],
                             outline: "1. Use web_fetch {\"url\":\"\(values["url"] ?? "")\"}\n2. If the page contains \"\(values["phrase"] ?? "")\": stop, otherwise tell you",
                             usesModel: false,
                             needs: [RecipeNeed(step: "page", tool: "web_fetch", effect: "network", sentence: "reads a web page you named", waits: false)])
    }

    public func dryRunRecipe(_ source: RecipeSource, values: [String: String]) async throws -> RecipeDryRun {
        let preview = try await previewRecipe(source, values: values)
        if let name = preview.missing.first { throw CoreError.failed("no value for [[\(name)]]") }
        try await announce("dryRunRecipe")
        return RecipeDryRun(status: "ok", steps: [RecipeDryRunStep(id: "page", what: "web_fetch", status: "ok", output: "(dry run: would call web_fetch with {\"url\":\"\(values["url"] ?? "")\"})"),
                                                  RecipeDryRunStep(id: "check", what: "if", status: "ok", output: "no")],
                            check: Self.checkFor(values))
    }

    public func importRecipe(_ source: RecipeSource, values: [String: String], check: String) async throws -> Int {
        let r = try previewRecipeFor(source)
        guard check == Self.checkFor(values) else { throw CoreError.failed("Run the dry run of this recipe, with these values, before importing it.") }
        return with { d in
            let id = (d.schedules.map(\.id).max() ?? 0) + 1
            d.schedules.append(ScheduleItem(id: id, name: r.name, prompt: "automation", trigger: r.when, enabled: false, nextRun: nil, lastRun: nil,
                                            lastResult: nil, tokens: 0, heldReason: "Imported recipe: off until you turn it on", permissionsNote: "May only read and look things up", hasSteps: true))
            return id
        }
    }

    public func exportRecipe(scheduleID: Int) async throws -> String {
        try with { d in
            guard let s = d.schedules.first(where: { $0.id == scheduleID }) else { throw CoreError.notFound }
            return "{\"recipe\": 1, \"name\": \"\(s.name)\", \"when\": \"\(s.trigger)\", \"steps\": []}"
        }
    }

    public func dryRunSchedule(id: Int) async throws -> ScheduleDryRun {
        try with { d in
            guard let s = d.schedules.first(where: { $0.id == id }) else { throw CoreError.notFound }
            guard s.hasSteps else { throw CoreError.failed("This job is a request in your words, not a list of steps, so there is nothing to list.") }
            return ScheduleDryRun(steps: [
                .init(id: 0, stepID: "page", what: "Would use web_fetch: https://example.com/tickets", decision: .allowed),
                .init(id: 1, stepID: "save", what: "Would wait for your approval to use write_file: tickets.md", input: "{\"path\":\"tickets.md\"}", decision: .asks),
                .init(id: 2, stepID: "tell", what: "Would tell you this.", input: "Saved.", reached: false),
            ], endsAt: "save", ends: "The run ends here until you approve. Approving carries out this step only.", wouldAsk: 1)
        }
    }

    public func scheduleRuns(id: Int, limit: Int) async throws -> [ScheduleRun] {
        try await announce("scheduleRuns \(id)")
        return try with { d in
            guard d.schedules.contains(where: { $0.id == id }) else { throw CoreError.notFound }
            let runs = (d.scheduleRuns[id] ?? []).map { run -> ScheduleRun in
                var run = run
                if let sid = run.sessionID, d.sessions[sid] == nil { run.sessionID = nil }
                return run
            }
            return Array(runs.sorted { $0.startedAt > $1.startedAt }.prefix(max(1, min(limit, 50))))
        }
    }

    /// The runs `GET /api/schedules/{id}/runs` serves for one schedule (a test hook).
    public func seedScheduleRuns(scheduleID: Int, _ runs: [ScheduleRun]) { with { $0.scheduleRuns[scheduleID] = runs } }

    /// What the last `setConversationsExpireAfterDays` saved (a test hook).
    public var conversationsExpireAfterDays: Int { lock.withLock { data.conversationsExpireAfterDays } }

    public func runSchedule(id: Int) async throws {
        if let failure = lock.withLock({ writeFailure }) { throw failure }
        try with { d in
            guard let i = d.schedules.firstIndex(where: { $0.id == id }) else { throw CoreError.notFound }
            d.schedules[i].lastRun = now
            d.schedules[i].lastResult = "Ran just now."
        }
    }

    public func setScheduleEnabled(id: Int, enabled: Bool) async throws {
        if let failure = lock.withLock({ writeFailure }) { throw failure }
        try with { d in
            guard let i = d.schedules.firstIndex(where: { $0.id == id }) else { throw CoreError.notFound }
            d.schedules[i].enabled = enabled
            d.schedules[i].heldReason = enabled ? nil : d.schedules[i].heldReason
        }
    }

    public func deleteSchedule(id: Int) async throws { with { $0.schedules.removeAll { $0.id == id } } }

    public func lookAtPage(url: String) async throws -> PagePreview {
        guard url.hasPrefix("https://") else { throw CoreError.failed("That is not a web address. Paste the page's full link, starting with https://.") }
        return PagePreview(title: "Desk lamp", text: "Desk lamp", cut: false, prices: [
            PagePrice(shown: "$60.00", currency: "$", from: "text", label: "Our price:", nth: 0),
            PagePrice(shown: "$35.00", currency: "$", from: "text", label: "Free delivery over", nth: 0),
        ])
    }

    public func addPageWatch(_ draft: PageWatchDraft) async throws {
        with { d in
            let id = (d.schedules.map(\.id).max() ?? 0) + 1
            let trigger = "When \(draft.condition.words)"
            d.schedules.append(ScheduleItem(id: id, name: trigger, prompt: draft.prompt, trigger: trigger, enabled: true, nextRun: nil, lastRun: nil, lastResult: nil, tokens: 0,
                                            heldReason: nil, permissionsNote: "May only read and look things up",
                                            page: PageWatch(url: draft.url, once: draft.once, tellsOnly: draft.prompt.isEmpty, shows: draft.price?.shown ?? "")))
        }
    }

    public func audit() async throws -> AuditLog {
        try await announce("audit")
        return with { AuditLog(entries: $0.audit, intact: true) }
    }
    public func egress() async throws -> [EgressEntry] { with { $0.egressLog } }

    /// The agent id the last `sendMessage` named, if it named one.
    public func lastSentAgent() -> String? { with { $0.lastSentAgent } }

    public func setAgentStarters(_ result: Result<[AgentStarter], CoreError>) {
        lock.withLock { starterResult = result }
    }

    public func agentStarters() async throws -> [AgentStarter] {
        try lock.withLock { try starterResult.get() }
    }

    public var lastCreatedStarter: String? { lock.withLock { createdStarter } }

    public func agents() async throws -> [NamedAgent] {
        with { d in
            [NamedAgent(id: NamedAgent.defaultID, name: d.persona.name, callNames: ["heron"], instructions: "", modeCeiling: d.mode)] + d.namedAgents
        }
    }

    public func addAgent(name: String) async throws -> NamedAgent {
        try await addAgent(name: name, instructions: nil, modeCeiling: nil, identity: nil, look: nil)
    }

    public func addAgent(name: String, instructions: String?, modeCeiling: PermissionMode?, identity: AgentIdentity?, look: AgentLook?, starter: String?) async throws -> NamedAgent {
        try with { d in
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            let id = NamedAgent.id(from: trimmed)
            if trimmed.isEmpty || id.isEmpty || id == NamedAgent.defaultID || NamedAgent.isReservedName(trimmed) {
                throw CoreError.failed("Give the agent a name that is not reserved.")
            }
            if d.persona.name.lowercased() == trimmed.lowercased() || d.namedAgents.contains(where: { $0.id == id || $0.matchesName(trimmed) }) {
                throw CoreError.failed("An agent already uses that name.")
            }
            createdStarter = starter
            agentLooks[id] = look
            let ceiling = (modeCeiling ?? .ask).clamped(to: d.mode)
            let agent = NamedAgent(id: id, name: trimmed, callNames: [trimmed], instructions: instructions ?? "", modeCeiling: ceiling, voice: .kokoroDefault, identity: identity ?? AgentIdentity())
            d.namedAgents.append(agent)
            return agent
        }
    }

    public func editAgent(id: String, instructions: String, ceiling: PermissionMode, voice: AgentVoice?, model: String?, account: String?, identity: AgentIdentity?) async throws -> NamedAgent {
        if let hook = lock.withLock({ beforeAgentReturns }) { await hook() }
        return try with { d in
            if id == NamedAgent.defaultID { throw CoreError.failed("\(d.persona.name) is edited in Settings.") }
            guard let index = d.namedAgents.firstIndex(where: { $0.id == id }) else { throw CoreError.notFound }
            if let voice {
                guard VoiceCatalog.isAllowed(voice) else {
                    throw CoreError.failed(voice.voiceID == "owner" ? "Record your own voice before an agent can use it." : "Unknown voice.")
                }
                d.namedAgents[index].voice = voice
            }
            if let model {
                let trimmed = model.trimmingCharacters(in: .whitespacesAndNewlines)
                guard NamedAgent.isValidModelName(trimmed) || trimmed.isEmpty else {
                    throw CoreError.failed("That is not a model name: no spaces, no leading dash, at most 80 characters.")
                }
                d.namedAgents[index].model = trimmed.isEmpty ? nil : trimmed
            }
            if let account { d.namedAgents[index].account = account.isEmpty ? nil : account }
            if let identity { d.namedAgents[index].identity = identity }
            d.namedAgents[index].instructions = instructions
            // The screen clamps first. The stub clamps again, so a direct call cannot raise the ceiling either.
            d.namedAgents[index].modeCeiling = ceiling.clamped(to: d.mode)
            return d.namedAgents[index]
        }
    }

    public func archiveAgent(id: String) async throws {
        try with { d in
            if id == NamedAgent.defaultID { throw CoreError.failed("\(d.persona.name) is the default agent and stays.") }
            guard d.namedAgents.contains(where: { $0.id == id }) else { throw CoreError.notFound }
            if let gone = d.namedAgents.first(where: { $0.id == id }) { putAway.insert((gone, agentLooks[id], 1_795_000_000), at: 0) }
            d.namedAgents.removeAll { $0.id == id }
            agentLooks[id] = nil
        }
    }

    public func agentDesk(_ request: AgentDeskRequest) async throws -> Data {
        if let hook = lock.withLock({ deskHook }), let data = try await hook(request) { return data }
        switch request {
        case .pick:
            let name = with { $0.persona.name }
            return try JSONEncoder().encode(IntelligenceJSON.object(["kind": .string("main"), "members": .array([]), "names": .array([]),
                "roles": .null, "line": .string("\(name) does it, and asks your other agents when that helps.")]))
        case .draft, .suggest: throw CoreError.failed("The preview has no model to ask.")
        case let .change(id, change): return try Self.wire(try changed(id, change))
        case .recent: return Data(#"{"sessions":[]}"#.utf8)
        case .archived:
            let rows = lock.withLock { putAway }.map { row in
                IntelligenceJSON.object(["id": .string(row.agent.id), "name": .string(row.agent.name), "title": .string(row.agent.identity.title),
                                         "look": (row.look ?? AgentLook()).json, "at": .number(Double(row.at))])
            }
            return try JSONEncoder().encode(IntelligenceJSON.object(["agents": .array(rows)]))
        case .restore(let id):
            let agent = try with { d -> NamedAgent in
                guard let index = putAway.firstIndex(where: { $0.agent.id == id }) else { throw CoreError.notFound }
                let row = putAway[index]
                guard !d.namedAgents.contains(where: { $0.matchesName(row.agent.name) }) else {
                    throw CoreError.failed("Another agent uses this name now. Rename that one first.")
                }
                putAway.remove(at: index)
                agentLooks[id] = row.look
                d.namedAgents.append(row.agent)
                return row.agent
            }
            return try Self.wire(agent)
        case .deleteArchived(let id):
            try lock.withLock {
                guard putAway.contains(where: { $0.agent.id == id }) else { throw CoreError.notFound }
                putAway.removeAll { $0.agent.id == id }
            }
            return Data(#"{"deleted":true}"#.utf8)
        }
    }

    private func changed(_ id: String, _ change: AgentChange) throws -> NamedAgent {
        try with { d in
            guard let index = d.namedAgents.firstIndex(where: { $0.id == id }) else { throw CoreError.notFound }
            var agent = d.namedAgents[index]
            if let name = change.name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
                guard !NamedAgent.isReservedName(name) else { throw CoreError.failed("That agent could not be saved.") }
                guard d.persona.name.lowercased() != name.lowercased(), !d.namedAgents.contains(where: { $0.id != id && $0.matchesName(name) }) else {
                    throw CoreError.failed("An agent already uses that name.")
                }
                agent.name = name
            }
            if let voice = change.voice {
                guard VoiceCatalog.isAllowed(voice) else { throw CoreError.failed("Unknown voice.") }
                agent.voice = voice
            }
            if let model = change.model {
                let trimmed = model.trimmingCharacters(in: .whitespacesAndNewlines)
                guard NamedAgent.isValidModelName(trimmed) || trimmed.isEmpty else {
                    throw CoreError.failed("That is not a model name: no spaces, no leading dash, at most 80 characters.")
                }
                agent.model = trimmed.isEmpty ? nil : trimmed
            }
            if let account = change.account { agent.account = account.isEmpty ? nil : account }
            if let identity = change.identity { agent.identity = identity }
            if let instructions = change.instructions { agent.instructions = instructions }
            if let ceiling = change.modeCeiling { agent.modeCeiling = ceiling.clamped(to: d.mode) }
            if let look = change.look { agentLooks[id] = look }
            d.namedAgents[index] = agent
            return agent
        }
    }

    /// One agent as the core sends it.
    private static func wire(_ agent: NamedAgent) throws -> Data {
        var fields: [String: IntelligenceJSON] = [
            "id": .string(agent.id), "name": .string(agent.name), "call_names": .array(agent.callNames.map(IntelligenceJSON.string)),
            "instructions": .string(agent.instructions), "mode_ceiling": .string(agent.modeCeiling.rawValue),
            "voice": .object(["engine": .string(agent.voice.engine), "voice_id": .string(agent.voice.voiceID)]),
            "identity": .object(["title": .string(agent.identity.title), "personality": .string(agent.identity.personality),
                                 "expertise": .array(agent.identity.expertise.map(IntelligenceJSON.string))]),
            "borrowed": .bool(agent.borrowed),
        ]
        if let model = agent.model { fields["model"] = .string(model) }
        if let account = agent.account { fields["account"] = .string(account) }
        return try JSONEncoder().encode(IntelligenceJSON.object(fields))
    }

    // MARK: Persona and first run

    public func persona() async throws -> Persona { with { $0.persona } }

    public func setPersona(name: String?, text: String?) async throws -> Persona {
        if let failure = lock.withLock({ writeFailure }) { throw failure }
        return try with { d in
            if let name {
                if let problem = Persona.nameProblem(name) { throw CoreError.failed(problem) }
                let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !d.namedAgents.contains(where: { $0.matchesName(trimmed) }) else {
                    throw CoreError.failed("An agent already uses that name.")
                }
                d.persona.name = trimmed
            }
            if let text { d.persona.text = text; d.persona.isDefault = false }
            return d.persona
        }
    }

    public func riskNotice() async throws -> RiskNotice { with { $0.riskNotice } }

    public func acceptRiskNotice(version: Int) async throws {
        try with { d in
            guard version == d.riskNotice.version else { throw CoreError.riskNoticeOutdated }
            d.riskNotice.acceptedVersion = version
        }
    }

    public func providers() async throws -> [ProviderStatus] {
        try await announce("providers")
        return with { $0.providers }
    }

    public func acceptProviderVersion(id: String, version: String) async throws {
        try with { d in
            guard let i = d.providers.firstIndex(where: { $0.id == id }) else { throw CoreError.notFound }
            d.providers[i].versionAccepted = true
        }
    }

    public func startInstall(providerID: String) async throws {
        try with { d in
            installCalls.append("start:\(providerID)")
            guard let p = d.providers.first(where: { $0.id == providerID }) else { throw CoreError.notFound }
            guard case .command = p.install else { throw CoreError.failed("There is nothing for Heron to install for \(p.displayName).") }
            if let job = installJob, job.holds, !job.cancelled { throw CoreError.failed("Another install is running. Wait for it or cancel it.") }
            installJob = (providerID, installHolds, false)
            if !installHolds, let i = d.providers.firstIndex(where: { $0.id == providerID }) {
                d.providers[i].installed = true
                d.providers[i].version = "1.0.0"
            }
        }
    }

    public func installStatus(providerID: String, from: Int) async throws -> InstallJobStatus {
        try with { d in
            installCalls.append("status:\(providerID):\(from)")
            if let failure = installStatusFailures, failure.left > 0 {
                installStatusFailures = (failure.left - 1, failure.error)
                throw failure.error
            }
            guard let job = installJob, job.providerID == providerID else { throw CoreError.notFound }
            let lines = installOutput
            let done = !job.holds || job.cancelled
            return InstallJobStatus(lines: Array(lines.dropFirst(min(from, lines.count))), next: lines.count, done: done,
                                    exitCode: done ? (job.cancelled ? nil : 0) : nil, error: job.cancelled ? "Cancelled." : nil,
                                    installed: done && !job.cancelled ? true : nil)
        }
    }

    public func cancelInstall(providerID: String) async throws {
        try with { d in
            installCalls.append("cancel:\(providerID)")
            guard var job = installJob, job.providerID == providerID, job.holds, !job.cancelled else { throw CoreError.notFound }
            job.cancelled = true
            installJob = job
        }
    }

    public func selectProvider(id: String) async throws {
        try with { d in
            guard let p = d.providers.first(where: { $0.id == id }) else { throw CoreError.notFound }
            // As the core does: a model name belongs to the CLI it was set for.
            if !p.isActive { d.cliModel = "" }
            for i in d.providers.indices { d.providers[i].isActive = d.providers[i].id == id }
            d.activeModel = p.displayName
        }
    }

    public func setOnboarded() async throws {
        if let failure = lock.withLock({ writeFailure }) { throw failure }
        with { $0.onboarded = true }
    }

    // MARK: Settings

    public func settings() async throws -> CoreSettings {
        try with { d in
            if let failure = d.settingsFailure { d.settingsFailure = nil; throw failure }
            var settings = CoreSettings(workspace: d.workspace, mode: d.mode, ruleNotices: d.ruleNotices,
                         allowSubscriptionUnattended: d.allowSubscriptionUnattended, connections: d.connections,
                         awareness: d.awareness, phoneConnected: false, cliModel: d.cliModel,
                         egress: d.egress, egressAllow: d.egressAllow, denyLocalPorts: d.denyLocalPorts, maxRepeats: d.maxRepeats,
                         voiceEngine: d.voiceEngine, voiceID: d.voiceID, espeakPath: d.espeakPath, readRepliesAloud: d.readRepliesAloud,
                         agentLink: d.agentLink, urgentSenders: d.urgentSenders,
                         provider: d.providers.first(where: \.isActive)?.id ?? "http", baseURL: d.baseURL, model: d.httpModel,
                         keySource: d.apiKeySaved ? "saved" : "none",
                         conversationsExpireAfterDays: d.conversationsExpireAfterDays, keepWorking: d.keepWorking)
            settings.autoMemory = d.autoMemory
            settings.switchAccounts = d.switchAccounts
            settings.workFolders = d.workFolders
            settings.askOutsideSandbox = d.askOutsideSandbox
            settings.unrestricted = d.unrestricted
            return settings
        }
    }

    public func saveAPIKeyModel(baseURL: String, model: String, apiKey: String?, use: Bool, resetEndpointModels: Bool) async throws {
        let key = apiKey?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        with { d in
            d.apiKeyModelSaves.append(PreviewAPIKeySave(baseURL: baseURL, model: model, sentKey: !key.isEmpty, use: use, resetEndpointModels: resetEndpointModels))
            d.baseURL = baseURL
            if !model.isEmpty { d.httpModel = model }
            if !key.isEmpty { d.apiKeySaved = true }
            if use {
                // As the core does when the provider changes: the CLI's model name is dropped.
                if d.providers.contains(where: \.isActive) { d.cliModel = "" }
                for i in d.providers.indices { d.providers[i].isActive = false }
                d.activeModel = d.httpModel
            }
        }
    }

    public func removeAPIKey() async throws { with { $0.apiKeySaved = false } }

    /// Every `saveAPIKeyModel` call, in order, with only whether a key came (a test hook).
    public var apiKeyModelSaves: [PreviewAPIKeySave] { with { $0.apiKeyModelSaves } }

    public func setUnattendedSubscription(_ allowed: Bool) async throws { with { $0.allowSubscriptionUnattended = allowed } }
    public func setSwitchAccounts(_ on: Bool) async throws { with { $0.switchAccounts = on } }
    public func setCLIModel(_ model: String) async throws { with { $0.cliModel = model } }
    public func awarenessStatus() async throws -> AwarenessStatus {
        try with { d in
            let json = #"""
            {"as_of":\#(Int(Date().timeIntervalSince1970)),"paused":\#(d.paused),"background_owner":true,"background_eligible":\#(d.awareness && !d.paused),
             "files":{"count":0,"last_at":null},"chats":{"count":0,"last_at":null},
             "scan":{"result":"never","attempted_at":null,"recorded":null},
             "reflection_enabled":\#(d.reflection),"reflection_attempted_at":null,
             "pending_memories":{"count":0,"last_at":null},"confirmed_memories":0}
            """#
            let evidence = try CoreWire.decode(AwarenessStatus.Evidence.self, Data(json.utf8))
            return AwarenessStatus(enabled: d.awareness, settingsRevision: d.proactivity.settingsRevision ?? "preview", evidence: evidence)
        }
    }
    public func clearAwareness() async throws { throw CoreError.notFound }
    public func setReflection(_ enabled: Bool, expectedRevision: String) async throws {
        try with { d in
            guard (d.proactivity.settingsRevision ?? "preview") == expectedRevision else {
                throw CoreError.failed("Awareness changed. Refresh and try again.")
            }
            d.reflection = enabled
            d.proactivity.settingsRevision = UUID().uuidString
        }
    }
    public func setAwareness(_ enabled: Bool, expectedRevision: String? = nil) async throws {
        try with { d in
            if let expectedRevision, (d.proactivity.settingsRevision ?? "preview") != expectedRevision {
                throw CoreError.failed("Awareness changed. Refresh and try again.")
            }
            d.awareness = enabled
            d.proactivity.settingsRevision = UUID().uuidString
        }
    }
    public func watching() async throws -> WatchSettings { with { $0.watching } }
    public func failNextWatchChange(with error: CoreError) { with { $0.watchChangeFailure = error } }
    public func setWatching(_ change: WatchChange) async throws -> WatchSettings {
        try with { d in
            if let failure = d.watchChangeFailure { d.watchChangeFailure = nil; throw failure }
            if let apps = change.apps { d.watching.apps = apps }
            if let screen = change.screen { d.watching.screen = screen }
            if let keys = change.keys { d.watching.keys = keys }
            if let exclude = change.exclude { d.watching.exclude = exclude }
            if let pause = change.pause { d.watching.paused = pause != .resume }
            return d.watching
        }
    }
    public func forgetWatched() async throws -> WatchSettings {
        with { d in
            d.watching = WatchSettings(exclude: d.watching.exclude)
            return d.watching
        }
    }
    public func sendVisits(_ visits: [WatchVisit]) async throws { with { $0.watching.held += visits.count } }
    public func proactivity() async throws -> ProactivitySettings { with { $0.proactivity } }
    public func setProactivity(level: String, sources: [OfferSource], expectedRevision: String? = nil) async throws -> ProactivitySettings {
        try with { d in
            if let expectedRevision, d.proactivity.settingsRevision != expectedRevision {
                throw CoreError.failed("Suggestion settings changed. Reload and try again.")
            }
            d.proactivity.settingsRevision = UUID().uuidString
            d.proactivity.level = level
            d.proactivity.sources = sources
            return d.proactivity
        }
    }

    /// Makes the next `answerSuggestion` fail with `error`, as a core that refuses it would.
    public func failNextSuggestionAnswer(with error: CoreError) { with { $0.suggestionFailure = error } }
    /// Replaces the offers and the switch behind them.
    public func seedOffers(_ suggestions: [Suggestion], settings: ProactivitySettings) {
        with { $0.suggestions = suggestions; $0.proactivity = settings }
    }
    public func browserWaiting() async throws -> BrowserWaiting? { with { $0.browserWaiting } }
    public func handBrowserBack() async throws { with { $0.browserWaiting = nil } }
    @discardableResult
    public func forgetBrowserSite(_ site: String) async throws -> Int {
        guard site.hasPrefix("https://") || site.hasPrefix("http://") else { throw CoreError.failed("That is not a web address.") }
        return 0
    }
    public func savedLogins() async throws -> [SavedLogin] { with { $0.savedLogins } }
    public func saveLogin(_ login: SavedLogin) async throws -> [SavedLogin] {
        guard login.site.hasPrefix("https://") else { throw CoreError.failed("A saved login needs an id, a label, an https:// site and a Keychain or 1Password item.") }
        return with { d in
            if let i = d.savedLogins.firstIndex(where: { $0.id == login.id }) { d.savedLogins[i] = login } else { d.savedLogins.append(login) }
            return d.savedLogins
        }
    }
    public func deleteLogin(id: String) async throws -> [SavedLogin] {
        try with { d in
            guard d.savedLogins.contains(where: { $0.id == id }) else { throw CoreError.notFound }
            d.savedLogins.removeAll { $0.id == id }
            return d.savedLogins
        }
    }
    /// Test hook: a run starts or stops waiting for the owner in the browser.
    public func setBrowserWaiting(_ waiting: BrowserWaiting?) { with { $0.browserWaiting = waiting } }
    public func grants() async throws -> [Grant] { with { $0.grants } }

    public func revokeGrant(rule: String) async throws {
        try with { d in
            guard d.grants.contains(where: { $0.rule == rule }) else { throw CoreError.notFound }
            d.grants.removeAll { $0.rule == rule }
        }
    }

    public func nevers() async throws -> [NeverRule] { with { $0.nevers } }

    public func removeNever(rule: String) async throws {
        try with { d in
            if let failure = d.neverRemovalFailure { d.neverRemovalFailure = nil; throw failure }
            guard d.nevers.contains(where: { $0.rule == rule }) else { throw CoreError.notFound }
            d.nevers.removeAll { $0.rule == rule }
        }
    }

    public func askRules() async throws -> [AskRule] { with { $0.askRules } }

    /// Refuses what the core refuses (an empty rule, one with no `tool:`, an unbalanced `[`), with a sentence like its own.
    public func addAskRule(rule: String) async throws -> [AskRule] {
        try await announce("addAskRule \(rule)")
        return try with { d in
            guard !rule.isEmpty, rule == rule.trimmingCharacters(in: .whitespacesAndNewlines) else {
                throw CoreError.failed("an ask rule cannot be empty or start or end with a space")
            }
            guard rule == "*" || rule.contains(":") else { throw CoreError.failed("an ask rule is tool:pattern, such as shell:*git push*") }
            guard rule.filter({ $0 == "[" }).count == rule.filter({ $0 == "]" }).count else {
                throw CoreError.failed("'\(rule)' is not a valid glob")
            }
            if !d.askRules.contains(where: { $0.rule == rule }) {
                let tool = rule.split(separator: ":", maxSplits: 1).first.map(String.init) ?? rule
                d.askRules.append(AskRule(rule: rule, tool: tool, inFile: true))
            }
            return d.askRules
        }
    }

    public func removeAskRule(rule: String) async throws -> [AskRule] {
        try with { d in
            guard d.askRules.contains(where: { $0.rule == rule }) else { throw CoreError.notFound }
            d.askRules.removeAll { $0.rule == rule }
            return d.askRules
        }
    }

    /// Checks the fields as the core does (same sentences), then marks the row connected.
    public func connectSource(_ source: SourceConnection) async throws {
        try with { d in
            d.sourceRequests.append(source)
            if let failure = d.sourceFailure { d.sourceFailure = nil; throw failure }
            func filled(_ text: String) -> Bool { !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            let detail: String
            switch source {
            case .documents(let path):
                guard filled(path) else { throw CoreError.failed("Enter the folder that holds your notes or documents.") }
                detail = "\(countPhrase(1, "folder")), \(countPhrase(12, "file")) indexed"
            case .calendar(let url):
                guard filled(url) else { throw CoreError.failed("Paste your calendar's private ICS link.") }
                detail = "\(countPhrase(8, "item")) indexed"
            case .email(let host, let username, let password, _, _):
                guard filled(host) else { throw CoreError.failed("Enter your mail server, for example imap.gmail.com.") }
                guard filled(username) else { throw CoreError.failed("Enter your email address.") }
                guard filled(password) else { throw CoreError.failed("Enter the app password for this account.") }
                detail = username
            case .computer:
                detail = "1 system profile saved"
            case .localCalendar(let events, _):
                detail = "\(countPhrase(events.count, "event")) indexed"
            case .localMail(let messages, _):
                detail = "\(countPhrase(messages.count, "message")) indexed"
            }
            guard let i = d.connections.firstIndex(where: { $0.id == source.sourceID }) else { throw CoreError.notFound }
            d.connections[i].connected = true
            d.connections[i].detail = detail
        }
    }

    public func disconnectSource(id: String) async throws {
        try with { d in
            if let failure = d.sourceFailure { d.sourceFailure = nil; throw failure }
            guard let i = d.connections.firstIndex(where: { $0.id == id }) else { throw CoreError.notFound }
            d.connections[i].connected = false
            d.connections[i].detail = "Not connected"
        }
    }

    public func oauthProviders() async throws -> [OAuthProviderStatus] { with { $0.oauth } }

    public func saveSignInApp(_ provider: OAuthProviderID, clientID: String, clientSecret: String) async throws {
        guard provider == .google ? clientID.hasSuffix(".apps.googleusercontent.com") : UUID(uuidString: clientID) != nil else {
            throw CoreError.failed("That isn't a \(provider.displayName) app ID.")
        }
        updateOAuth(provider) { $0.clientConfigured = true; $0.ownClientID = clientID }
    }

    public func removeSignInApp(_ provider: OAuthProviderID) async throws { updateOAuth(provider) { $0.clientConfigured = false; $0.ownClientID = nil } }

    public func startOAuth(provider: OAuthProviderID, accountID: String?) async throws -> SignInStart {
        try with { d in
            if let failure = d.oauthStartFailure { d.oauthStartFailure = nil; throw failure }
            guard let status = d.oauth.first(where: { $0.provider == provider }), status.clientConfigured else {
                throw CoreError.failed("This build has no public desktop OAuth client ID.")
            }
            // Sign in again names a listed account; the core answers 404 for any other ID.
            if let accountID, !status.accounts.contains(where: { $0.id == accountID }) { throw CoreError.notFound }
            d.signInCount += 1
            let attempt = "attempt-\(d.signInCount)"
            let script = d.signInScript
            d.signIns[attempt] = PreviewSignInRecord(provider: provider, requestedAccountID: accountID, pollsLeft: script.polls,
                                                     address: script.address, outcome: script.outcome,
                                                     status: SignInStatus(status: .waiting, provider: provider))
            d.oauthStartRequests.append(OAuthStartRequest(provider: provider, accountID: accountID))
            return SignInStart(url: URL(string: "https://accounts.example.com/consent?provider=\(provider.rawValue)")!, attempt: attempt)
        }
    }

    public func signInStatus(attempt: String) async throws -> SignInStatus {
        with { d in
            guard var record = d.signIns[attempt] else { return SignInStatus(status: .expired) }
            if record.status.status == .waiting {
                // The "browser" hasn't finished until the scripted number of polls has passed (nil: never).
                guard let left = record.pollsLeft else { return record.status }
                if left > 1 {
                    record.pollsLeft = left - 1
                    d.signIns[attempt] = record
                    return record.status
                }
                Self.finish(&record, in: &d)
                d.signIns[attempt] = record
                return record.status
            }
            if record.firstSyncPending {
                record.firstSyncPending = false
                record.status.firstSync = record.firstSyncFailure == nil ? .done : .failed
                record.status.firstSyncMessage = record.firstSyncFailure
                d.signIns[attempt] = record
            }
            return record.status
        }
    }

    /// The "browser" finished: apply the scripted outcome to the accounts and set the sign-in record's result.
    private static func finish(_ record: inout PreviewSignInRecord, in d: inout PreviewData) {
        let provider = record.provider
        guard let index = d.oauth.firstIndex(where: { $0.provider == provider }) else { return }
        func failed(_ message: String) {
            record.status = SignInStatus(status: .failed, provider: provider, message: message)
        }
        if case .failed(let message) = record.outcome { failed(message); return }
        let id = record.requestedAccountID ?? accountID(provider, address: record.address)
        let listed = d.oauth[index].accounts.firstIndex { $0.id == id }
        let renews = listed != nil || record.outcome == .renewed
        if !renews, d.oauth[index].accounts.count >= d.oauth[index].maxAccounts {
            let max = d.oauth[index].maxAccounts
            failed("Heron can connect up to \(max == 5 ? "five" : String(max)) \(provider.displayName) accounts. Disconnect one to add another.")
            return
        }
        var label = record.address
        if let listed {
            label = d.oauth[index].accounts[listed].label ?? record.address
            d.oauth[index].accounts[listed].connected = true
            d.oauth[index].accounts[listed].needsSignIn = false
            d.oauth[index].accounts[listed].label = label
        } else {
            d.oauth[index].accounts.append(OAuthAccount(id: id, label: record.address, connected: true, needsSignIn: false))
        }
        d.oauth[index].connected = d.oauth[index].accounts.contains { $0.connected }
        record.status = SignInStatus(status: renews ? .renewed : .added, provider: provider, accountID: id, label: label, firstSync: .running)
        record.firstSyncFailure = d.firstSyncFailure
        d.firstSyncFailure = nil
        record.firstSyncPending = true
    }

    public func refreshOAuth(provider: OAuthProviderID, accountID: String) async throws {
        try with { d in
            guard let p = d.oauth.firstIndex(where: { $0.provider == provider }),
                  let a = d.oauth[p].accounts.firstIndex(where: { $0.id == accountID && $0.connected && !$0.needsSignIn }) else {
                throw CoreError.notFound
            }
            d.oauth[p].accounts[a].mailProgress = "Preview only. No account was read."
        }
    }

    public func disconnectOAuth(provider: OAuthProviderID, accountID: String) async throws -> DisconnectResult {
        try with { d in
            guard let index = d.oauth.firstIndex(where: { $0.provider == provider }),
                  d.oauth[index].accounts.contains(where: { $0.id == accountID }) else { throw CoreError.notFound }
            d.oauth[index].accounts.removeAll { $0.id == accountID }
            d.oauth[index].connected = d.oauth[index].accounts.contains { $0.connected }
            d.oauthDisconnects.append(OAuthDisconnectRequest(provider: provider, accountID: accountID))
            return DisconnectResult(removedItems: 12, removedMemories: 2)
        }
    }

    public func usage() async throws -> UsageReport { with { $0.usage } }
    public func setAxiom(_ enabled: Bool) async throws -> UsageReport {
        try with { d in
            if let failure = d.axiomFailure { d.axiomFailure = nil; throw failure }
            d.usage.axiom?.enabled = enabled
            return d.usage
        }
    }
    public func setSpending(_ change: SpendingChange) async throws -> UsageReport {
        with { d in
            guard var spending = d.usage.spending else { return d.usage }
            spending.dayLimit = change.day
            spending.monthLimit = change.month
            for index in spending.bots.indices {
                if let limit = change.bots[spending.bots[index].id] { spending.bots[index].limit = limit }
            }
            for (model, price) in change.prices {
                spending.ownPrices.removeAll { $0.model == model }
                if let price {
                    spending.unpriced.removeAll { $0 == model }
                    spending.ownPrices.append(Spending.OwnPrice(model: model, input: price.input, output: price.output))
                }
            }
            d.usage.spending = spending
            return d.usage
        }
    }

    // MARK: Sandbox

    /// Sets what `GET /api/toolchain` serves (a test hook).
    public func setToolchain(_ status: ToolchainStatus) { with { $0.toolchain = status } }

    /// Every `since` a `trustToolchain` call carried, in order (a test hook).
    public var toolchainTrustRequests: [Int?] { with { $0.toolchainTrustRequests } }

    /// Every `setSandbox` call, in order (a test hook).
    public var sandboxRequests: [PreviewSandboxRequest] { with { $0.sandboxRequests } }

    public func toolchain() async throws -> ToolchainStatus {
        try with { d in
            if let failure = d.toolchainFailure { d.toolchainFailure = nil; throw failure }
            return d.toolchain
        }
    }

    /// Makes the next `toolchain()` read fail with `error` (a test hook).
    public func failNextToolchainRead(with error: CoreError) { with { $0.toolchainFailure = error } }

    /// As the core does: a `since` that is no longer the recorded one is refused with its sentence, and the toolchain stays as it was.
    public func trustToolchain(since: Int?) async throws -> ToolchainStatus {
        try with { d in
            d.toolchainTrustRequests.append(since)
            if let recorded = d.toolchain.since, d.toolchain.state == .changed, since != recorded {
                throw CoreError.failed("The toolchain changed again since you looked. Check it again before you trust it.")
            }
            d.toolchain = ToolchainStatus(state: .trusted)
            return d.toolchain
        }
    }

    public func setWorkFolders(_ folders: [String]) async throws {
        try with { d in
            for folder in folders where !folder.hasPrefix("/") { throw CoreError.failed("A work folder needs its full path: \(folder).") }
            d.workFolders = folders
        }
    }

    public func setAskOutsideSandbox(_ on: Bool) async throws {
        if let failure = lock.withLock({ writeFailure }) { throw failure }
        with { $0.askOutsideSandbox = on }
    }

    public func setWorkspace(_ path: String) async throws {
        try await announce("setWorkspace \(path)")
        if let failure = lock.withLock({ writeFailure }) { throw failure }
        with { $0.savedWorkspace = path }
    }

    /// Checks the fields as the core does (same sentences), then keeps them.
    public func setSandbox(egress: String, hosts: [String], denyPorts: [Int], maxRepeats: Int) async throws {
        try with { d in
            d.sandboxRequests.append(PreviewSandboxRequest(egress: egress, hosts: hosts, denyPorts: denyPorts, maxRepeats: maxRepeats))
            guard egress == "allowlist" || egress == "open" else { throw CoreError.failed("egress must be \"allowlist\" or \"open\".") }
            guard maxRepeats != 1, maxRepeats >= 0 else { throw CoreError.failed("max_repeats must be 0 or at least 2.") }
            guard !denyPorts.contains(0) else { throw CoreError.failed("Port 0 can't be denied.") }
            guard denyPorts.allSatisfy({ $0 <= 65535 }) else { throw CoreError.failed("deny_local_ports must be a list of port numbers.") }
            for host in hosts where !Self.isHostName(host) { throw CoreError.failed("Not a host name: \(host).") }
            d.egress = egress
            d.egressAllow = hosts
            d.denyLocalPorts = denyPorts
            d.maxRepeats = maxRepeats
        }
    }

    // MARK: Speech

    /// Sets what `GET /api/voices` serves (a test hook).
    public func setVoiceListing(_ listing: VoiceListing) { with { $0.voiceListing = listing } }

    /// Sets what `GET /api/voice/speak` answers from now on (a test hook).
    public func setSpeech(_ speech: PreviewSpeech) { with { $0.speech = speech } }

    /// Every `speak` request, in order (a test hook).
    public var speakRequests: [PreviewSpeakRequest] { with { $0.speakRequests } }

    /// Every `reportPlayed` call, in order (a test hook).
    public var playedReports: [PreviewPlayedReport] { with { $0.playedReports } }

    public func voices() async throws -> VoiceListing { with { $0.voiceListing } }

    /// Sets what `GET /api/voices/packs` answers, one after the other; the last one stays (a test hook).
    public func setVoicePacks(_ answers: [VoicePackListing]) { with { $0.voicePacks = answers } }
    /// What was asked to be downloaded, and how often a download was cancelled (a test hook).
    public var voiceWants: [VoiceWant] { with { $0.voiceWants } }
    public var voiceRemovals: [VoiceWant] { with { $0.voiceRemovals } }
    public var voiceCancels: Int { with { $0.voiceCancels } }

    public func voicePacks() async throws -> VoicePackListing {
        with { d in d.voicePacks.count > 1 ? d.voicePacks.removeFirst() : d.voicePacks[0] }
    }

    public func downloadVoices(_ want: VoiceWant) async throws -> VoicePackListing {
        with { $0.voiceWants.append(want) }
        return try await voicePacks()
    }

    public func removeVoices(_ want: VoiceWant) async throws -> VoicePackListing {
        with { $0.voiceRemovals.append(want) }
        return try await voicePacks()
    }

    public func cancelVoiceDownload() async throws { with { $0.voiceCancels += 1 } }

    public func speak(text: String, agent: String?, voice: AgentVoice?) async throws -> AsyncThrowingStream<Data, Error> {
        let speech = with { d -> PreviewSpeech in
            d.speakRequests.append(PreviewSpeakRequest(text: text, agent: agent, voice: voice))
            return d.speech
        }
        switch speech {
        case .unavailable(let reason):
            throw SpeechUnavailable(reason: reason)
        case .pcm(let chunks):
            return AsyncThrowingStream<Data, Error> { continuation in
                for chunk in chunks { continuation.yield(chunk) }
                continuation.finish()
            }
        }
    }

    public func reportPlayed(text: String, startMs: Int64, endMs: Int64) async throws {
        with { $0.playedReports.append(PreviewPlayedReport(text: text, startMs: startMs, endMs: endMs)) }
    }

    /// Every `reportVoice` call, in order, as "agent state" (a test hook).
    public var voiceReports: [String] { with { $0.voiceReports } }

    /// What the last typed message carried (a test hook).
    public var lastAttachments: [SharedItem] { with { $0.lastAttachments } }

    public func reportVoice(agent: String, state: AgentVoiceState) async throws {
        with { $0.voiceReports.append("\(agent) \(state.rawValue)") }
    }

    /// As the core does: only a voice it can use is kept.
    public func setVoice(_ voice: AgentVoice) async throws {
        try with { d in
            guard voice.engine == AgentVoice.system || VoiceCatalog.isAllowed(voice) else {
                throw CoreError.failed(voice.voiceID == "owner" ? "Record your own voice before an agent can use it." : "Unknown voice.")
            }
            d.voiceEngine = voice.engine
            d.voiceID = voice.voiceID
        }
    }

    public func setReadRepliesAloud(_ on: Bool) async throws { with { $0.readRepliesAloud = on } }

    public func setEspeakPath(_ path: String) async throws {
        try with { d in
            guard path.isEmpty || path.hasPrefix("/") else {
                throw CoreError.failed("espeak_path must be empty or the absolute path to the espeak-ng program.")
            }
            d.espeakPath = path
        }
    }

    // MARK: Agent Link

    /// Keeps every `POST /api/presence` waiting until released (a test hook).
    public func holdPresencePosts(_ held: Bool) { with { $0.presencePostsHeld = held } }

    /// Every `POST /api/presence` body, in order (a test hook).
    public var presenceReports: [PreviewPresenceReport] { with { $0.presenceReports } }

    /// Every `POST /api/link/pause` value, in order (a test hook).
    public var pauseRequests: [Bool] { with { $0.pauseRequests } }

    /// Every `POST /api/link/mute` minutes value, in order (a test hook).
    public var muteRequests: [Int] { with { $0.muteRequests } }

    /// When spoken alerts are muted until, as wall-clock milliseconds, or nil (a test hook).
    public var mutedUntilMs: Int64? { with { $0.mutedUntilMs } }

    /// Publishes a `presence` or `speak` event, as the core does (a test hook).
    public func publishSpeak(kind: String, key: String, text: String) { publish("", "", .speak(kind: kind, key: key, text: text)) }
    public func publishPresence(faces: Int, owner: Bool) { publish("", "", .presence(faces: faces, owner: owner)) }

    public func setAutomaticMemory(_ on: Bool) async throws { with { $0.autoMemory = on } }
    public func setKeepWorking(_ on: Bool) async throws { with { $0.keepWorking = on } }

    /// As the core does: 0, 7, 30 or 90, and anything else is refused with nothing changed.
    public func setConversationsExpireAfterDays(_ days: Int) async throws {
        try with { d in
            guard [0, 7, 30, 90].contains(days) else { throw CoreError.failed("conversations_expire_after_days must be 0 (never), 7, 30 or 90.") }
            d.conversationsExpireAfterDays = days
        }
    }

    /// As the core does: the switch is kept as set. (The core also deletes the face and voice templates when it goes off.)
    public func setAgentLink(_ on: Bool) async throws { with { $0.agentLink = on } }

    /// As the core does: an address, lowercase, once.
    public func setUrgentSenders(_ addresses: [String]) async throws {
        try with { d in
            var kept: [String] = []
            for raw in addresses {
                let address = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                guard address.contains("@"), !address.hasPrefix("@"), !address.hasSuffix("@"), !address.contains(" ") else {
                    throw CoreError.failed("\(raw) is not an email address.")
                }
                if !kept.contains(address) { kept.append(address) }
            }
            d.urgentSenders = kept
        }
    }

    /// As the core does: refused while Agent Link is off.
    public func postPresence(faces: Int, faceScore: Double?, enrollmentVersion: String?) async throws {
        while with({ $0.presencePostsHeld }) { try await Task.sleep(nanoseconds: 1_000_000) }
        try with { d in
            guard d.agentLink else { throw CoreError.failed("Agent Link is off, so Heron is not watching the desk.") }
            d.presenceReports.append(PreviewPresenceReport(faces: faces, faceScore: faceScore, enrollmentVersion: enrollmentVersion))
        }
    }

    public func setLinkPaused(_ paused: Bool) async throws {
        if let failure = lock.withLock({ writeFailure }) { throw failure }
        with { $0.pauseRequests.append(paused) }
    }

    public func linkEnrollment() async throws -> (enrollment: LinkEnrollment?, trustVerifiedVoice: Bool) {
        with { ($0.enrollment, $0.trustVerifiedVoice) }
    }

    /// As the core does: refused while Agent Link is off, and for templates of the wrong length.
    public func enroll(face: [Float], voice: [Float], pins: IdentityModelPins) async throws -> String {
        let version = try keepEnrollment(face: face, voice: voice, pins: pins)
        if let hook = lock.withLock({ beforeEnrollReturns }) { await hook() }
        return version
    }

    private func keepEnrollment(face: [Float], voice: [Float], pins: IdentityModelPins) throws -> String {
        try with { d in
            guard d.agentLink else { throw CoreError.failed("Agent Link is off, so there is nothing to enroll for.") }
            guard face.count == IdentityModelID.faceDimension, voice.count == IdentityModelID.voiceDimension else {
                throw CoreError.failed("face must have 128 values and voice 256.")
            }
            let version = "preview-\(d.enrollmentCount + 1)"
            d.enrollmentCount += 1
            d.enrollment = LinkEnrollment(version: version, stale: false, faceThreshold: 0.45, voiceThreshold: 0.55, face: face, voice: voice, pins: pins)
            return version
        }
    }

    public func deleteEnrollment() async throws { with { $0.enrollment = nil } }

    public func setTrustVerifiedVoice(_ on: Bool) async throws { with { $0.trustVerifiedVoice = on } }

    /// As the core does: an id is taken once, and only while it is open.
    public func postLookFrame(id: String, jpeg: Data) async throws {
        try with { d in
            guard d.openLookIDs.remove(id) != nil else { throw CoreError.failed("This look already has its frame or expired.") }
            d.lookFrames.append((id, jpeg.count))
        }
    }

    /// Opens a look id as `camera_look` would (a test hook).
    public func openLook(id: String) { with { _ = $0.openLookIDs.insert(id) } }
    /// Every frame posted, in order (a test hook).
    public var lookFrames: [(id: String, bytes: Int)] { with { $0.lookFrames } }
    /// Marks the stored enrollment stale, as a model or threshold change would (a test hook).
    public func markEnrollmentStale() { with { $0.enrollment?.stale = true } }

    @discardableResult
    public func muteSpokenAlerts(minutes: Int) async throws -> Int64? {
        if let failure = lock.withLock({ writeFailure }) { throw failure }
        return try with { d in
            guard (0...1_440).contains(minutes) else { throw CoreError.failed("minutes must be from 0 to 1440.") }
            d.muteRequests.append(minutes)
            d.mutedUntilMs = minutes == 0 ? nil : Int64(now.timeIntervalSince1970 * 1_000) + Int64(minutes) * 60_000
            return d.mutedUntilMs
        }
    }

    /// The core's rule for an allowlist entry: dot-separated letters, digits and hyphens, or `*.` and a name of two labels or more.
    static func isHostName(_ entry: String) -> Bool {
        let wildcard = entry.hasPrefix("*.")
        let name = wildcard ? String(entry.dropFirst(2)) : entry
        let labels = name.split(separator: ".", omittingEmptySubsequences: false)
        func labelOK(_ l: Substring) -> Bool {
            !l.isEmpty && l.count <= 63 && !l.hasPrefix("-") && !l.hasSuffix("-")
                && l.unicodeScalars.allSatisfy { $0.isASCII && (CharacterSet.alphanumerics.contains($0) || $0 == "-") }
        }
        return name.count <= 253 && labels.allSatisfy(labelOK)
            && !(labels.last?.allSatisfy(\.isNumber) ?? true) && (!wildcard || labels.count >= 2)
    }

    // MARK: Scripted runs

    private enum Script { case plain, approval(needsSession: Bool), failure }

    private static func script(for message: String) -> Script {
        let m = message.lowercased()
        if m.contains("fail") { return .failure }
        if m.contains("draft") || m.contains("file") || m.contains("tidy") { return .approval(needsSession: true) }
        return .plain
    }

    private static func title(from message: String) -> String {
        let t = message.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.count > 40 ? String(t.prefix(40)) + "…" : t
    }

    private func pause() async { if pace != .zero { try? await Task.sleep(for: pace) } }

    private func run(script: Script, sid: String, runID: String) async {
        func alive() -> Bool { lock.withLock { activeRuns.contains(sid) } }
        lock.withLock { runFiles[runID] = [] }
        await pause()
        guard alive() else { return }
        publish(sid, runID, .toolStart(id: "t1", name: "upcoming_events", summary: "Reading your calendar…", risk: "safe"))
        await pause()
        guard alive() else { return }
        publish(sid, runID, .toolEnd(id: "t1", name: "upcoming_events", ok: true, preview: "3 events today"))

        switch script {
        case .failure:
            publish(sid, runID, .error(message: "Claude Code version 3.0.1 hasn't been tested with Heron.", code: "cli_version_untested",
                                       provider: "claude-cli", version: "3.0.1"))
            finish(sid: sid, runID: runID, text: nil)
            return
        case .approval:
            let request = ApprovalRequest(
                id: "a-\(UUID().uuidString.prefix(8).lowercased())", tool: "write_file",
                summary: "~/Work/drafts/northwind-reply.md", risk: "write",
                detail: "~/Work/drafts/northwind-reply.md", alwaysRule: "write_file:*",
                canAlways: true, canSession: true, tainted: false, outsideSource: nil,
                reason: "Heron wants to save the reply draft for Northwind.", sessionID: sid, alwaysText: PreviewDemo.alwaysWrites)
            lock.withLock { liveRequests[request.id] = request }
            publish(sid, runID, .approval(request))
            let decision = await withCheckedContinuation { (c: CheckedContinuation<ApprovalDecision, Never>) in
                lock.withLock { waiters[request.id] = (sid, c) }
            }
            guard alive() else { return }
            if decision == .deny {
                publish(sid, runID, .text("Understood. I didn't save the draft."))
                finish(sid: sid, runID: runID, text: "Understood. I didn't save the draft.")
                return
            }
            publish(sid, runID, .toolStart(id: "t2", name: "write_file", summary: "Saving the draft", risk: "write"))
            await pause()
            lock.withLock {
                runFiles[runID] = [RunFileDiff(path: "northwind-reply.md", status: "created",
                                               lines: ["@@ -0,0 +1,3 @@", "+# Reply to Northwind", "+Thank you, Maria.", "+Would Thursday at 14:00 suit you?"],
                                               added: 3, removed: 0, truncated: false, note: nil)]
            }
            publish(sid, runID, .toolEnd(id: "t2", name: "write_file", ok: true, preview: "Saved northwind-reply.md"))
            fallthroughReply(sid: sid, runID: runID, text: "I saved the draft in ~/Work/drafts. It thanks Maria and offers Thursday.")
        case .plain:
            fallthroughReply(sid: sid, runID: runID, text: "You have three events today. The Northwind call at 14:00 matters most; the other two can move.")
        }
    }

    private func fallthroughReply(sid: String, runID: String, text: String) {
        publish(sid, runID, .text(text))
        finish(sid: sid, runID: runID, text: text)
    }

    private func finish(sid: String, runID: String, text: String?) {
        lock.withLock {
            if let text { data.sessions[sid]?.append(role: "assistant", content: text, now: now) }
            activeRuns.remove(sid)
        }
        if text != nil { publish(sid, runID, .done(text: text ?? "", title: nil)) }
        publish(sid, runID, .runEnd)
    }

    private func resolveWaiter(_ id: String, _ decision: ApprovalDecision, event: String) {
        let waiter = lock.withLock { () -> (sid: String, continuation: CheckedContinuation<ApprovalDecision, Never>)? in
            liveRequests.removeValue(forKey: id)
            return waiters.removeValue(forKey: id)
        }
        guard let waiter else { return }
        publish(waiter.sid, nil, .approvalResolved(id: id, decision: event))
        waiter.continuation.resume(returning: decision)
    }

    private func publish(_ sid: String?, _ runID: String?, _ kind: CoreEvent.Kind) {
        lock.lock()
        seq += 1
        let event = CoreEvent(seq: seq, sessionID: sid, runID: runID, kind: kind)
        ring.append(event)
        if ring.count > 10_000 { ring.removeFirst(ring.count - 10_000) }
        let targets = Array(subscribers.values)
        lock.unlock()
        targets.forEach { $0.yield(event) }
    }
}
