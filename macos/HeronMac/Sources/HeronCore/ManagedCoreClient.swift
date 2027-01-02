import HeronInspector
import Foundation
import HeronPractice

/// The runtime client: a `CoreClientProtocol` that follows the core process.
///
/// The stores are built before the core has printed its endpoint, and a restart gives the core a new port
/// and token, so this forwards each call to a `CoreClient` made for the current endpoint:
/// * a call made while the core is starting **waits** for its endpoint (it doesn't fail, or the first
///   `state()` would fail and first run would be skipped);
/// * once the core has stopped for good, calls fail with `CoreError.coreStopped` instead of waiting, except
///   `sendMessage` and `sendUtterance`: a message, spoken or typed, is the user asking Heron to work, so it starts the core once more and waits;
/// * `events(since:)` reconnects through whichever endpoint is current, so a restart shows up as the
///   `resync` the new core's bus sends for the old position.
public final class ManagedCoreClient: CoreClientProtocol, @unchecked Sendable {
    private let process: CoreProcess
    private let makeClient: @Sendable (CoreEndpoint) -> CoreClient
    private let retryDelay: Duration

    private let lock = NSLock()
    private var client: CoreClient?
    private var waiting: [UUID: CheckedContinuation<CoreClient, Error>] = [:]
    private var down: String?
    private var watcher: Task<Void, Never>?

    public init(process: CoreProcess,
                retryDelay: Duration = .seconds(1),
                makeClient: @escaping @Sendable (CoreEndpoint) -> CoreClient = { CoreClient(endpoint: $0) }) {
        self.process = process
        self.makeClient = makeClient
        self.retryDelay = retryDelay
        let statuses = process.statuses()
        watcher = Task { [weak self] in
            for await status in statuses {
                guard let self else { return }
                self.apply(status)
            }
        }
    }

    deinit { watcher?.cancel() }

    /// Until the first endpoint line, a placeholder; afterwards the current core's.
    public var endpoint: CoreEndpoint {
        lock.withLock { client?.endpoint } ?? CoreEndpoint(port: 0, token: "", backgroundOwner: true, version: "")
    }

    private func apply(_ status: CoreProcess.Status) {
        // Decide under the lock, resume outside it.
        let (woken, outcome): ([CheckedContinuation<CoreClient, Error>], Result<CoreClient, Error>?) = lock.withLock {
            switch status {
            case .starting:
                client = nil
                down = nil
                return ([], nil)
            case .upgrading:
                // Still the same start: calls already waiting keep waiting for the endpoint.
                return ([], nil)
            case .running(let e), .restarted(let e):
                let c = makeClient(e)
                client = c
                down = nil
                defer { waiting.removeAll() }
                return (Array(waiting.values), .success(c))
            case .stopped(let details):
                client = nil
                down = details
                defer { waiting.removeAll() }
                return (Array(waiting.values), .failure(CoreError.coreStopped(details: details)))
            }
        }
        if let outcome { woken.forEach { $0.resume(with: outcome) } }
        // A core that crashed can't say so itself, so the next one is told. It keeps that only while crash reports are on.
        if case .success(let c)? = outcome, let exit = process.takeBadExit(for: c.endpoint) {
            Task { _ = try? await c.crashReports(.coreEnded(exit)) }
        }
    }

    /// The client for the current endpoint, waiting for the core to start if it hasn't yet.
    func current() async throws -> CoreClient {
        let id = UUID()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let immediate: Result<CoreClient, Error>? = lock.withLock {
                    if let client { return .success(client) }
                    if let down { return .failure(CoreError.coreStopped(details: down)) }
                    // Cancelled before this: `onCancel` has run already and found nothing to wake.
                    if Task.isCancelled { return .failure(CancellationError()) }
                    waiting[id] = continuation
                    return nil
                }
                if let immediate { continuation.resume(with: immediate) }
            }
        } onCancel: {
            let c = lock.withLock { waiting.removeValue(forKey: id) }
            c?.resume(throwing: CancellationError())
        }
    }

    /// Like `current()`, but a core that stopped for good is started again first (the "Restart Heron's core"
    /// button, pressed for the user). If it stops again, this fails with `coreStopped`, and it is not retried.
    func currentStartingIfStopped() async throws -> CoreClient {
        let restart = lock.withLock { () -> Bool in
            guard down != nil else { return false }
            // Cleared here, not when `.starting` comes through the watcher, so the wait below is for the new core.
            down = nil
            client = nil
            return true
        }
        if restart { process.restart() }
        return try await current()
    }

    // MARK: Events

    public func events(since: Int?) -> AsyncStream<CoreEvent> {
        EventStream(retryDelay: retryDelay, connect: { [self] since in
            try await current().openEventConnection(since: since)
        }).events(since: since)
    }

    // MARK: Forwarding

    public func intelligence(_ request: IntelligenceRequest) async throws -> Data { try await current().intelligence(request) }

    public func evolution(_ request: EvolutionRequest) async throws -> Data { try await current().evolution(request) }
    public func modelTrial(_ request: ModelTrialRequest) async throws -> Data { try await current().modelTrial(request) }
    public func debugger(_ request: DebuggerRequest) async throws -> Data { try await current().debugger(request) }
    public func office(_ request: OfficeRequest) async throws -> Data { try await current().office(request) }
    public func lake(_ request: LakeRequest) async throws -> LakeDay { try await current().lake(request) }
    public func recap(_ request: RecapRequest) async throws -> Data { try await current().recap(request) }
    public func teams(_ request: TeamRequest) async throws -> Data { try await current().teams(request) }
    public func passwords(_ request: PasswordRequest) async throws -> Data { try await current().passwords(request) }
    public func artifacts(_ request: ArtifactRequest) async throws -> Data { try await current().artifacts(request) }
    public func practice(_ request: PracticeRequest) async throws -> Data { try await current().practice(request) }
    public func livePracticeChannel() async throws -> LivePracticeChannel { try await current().livePracticeChannel() }
    public func calls(_ request: CallRequest) async throws -> Data { try await current().calls(request) }
    public func standIn(_ request: StandInRequest) async throws -> Data { try await current().standIn(request) }
    public func followUps(_ request: FollowUpRequest) async throws -> Data { try await current().followUps(request) }
    public func bills(_ request: BillRequest) async throws -> Data { try await current().bills(request) }
    public func crypto(_ request: CryptoRequest) async throws -> Data { try await current().crypto(request) }
    public func inherit(_ request: InheritRequest) async throws -> Data { try await current().inherit(request) }
    public func shared(_ request: SharedRequest) async throws -> Data { try await current().shared(request) }
    public func show(_ request: ShowRequest) async throws -> Data { try await current().show(request) }
    public func phones(_ request: PhoneRequest) async throws -> Data { try await current().phones(request) }
    public func incomingCalls(_ request: IncomingCallRequest) async throws -> Data { try await current().incomingCalls(request) }
    public func work(_ request: WorkRequest) async throws -> Data { try await current().work(request) }
    public func copies(_ request: CopyRequest) async throws -> Data { try await current().copies(request) }
    public func changes(_ request: ChangeRequest) async throws -> Data { try await current().changes(request) }
    public func moveBackup(_ request: MoveBackupRequest) async throws -> Data { try await current().moveBackup(request) }
    public func crashReports(_ request: CrashReportRequest) async throws -> Data { try await current().crashReports(request) }

    public func sendWhileBusy(sessionID: String, message: String, when: WaitingMessage.When) async throws -> BusySend {
        try await current().sendWhileBusy(sessionID: sessionID, message: message, when: when)
    }
    public func releaseWaiting(sessionID: String, id: String, when: WaitingMessage.When) async throws {
        try await current().releaseWaiting(sessionID: sessionID, id: id, when: when)
    }
    public func removeWaiting(sessionID: String, id: String) async throws -> String { try await current().removeWaiting(sessionID: sessionID, id: id) }

    public func plugins(_ request: PluginsRequest) async throws -> Data { try await current().plugins(request) }
    public func files(_ request: FilesRequest) async throws -> Data { try await current().files(request) }

    public func state() async throws -> CoreState { try await current().state() }
    public func sessions(includeScheduled: Bool) async throws -> [SessionSummary] { try await current().sessions(includeScheduled: includeScheduled) }
    public func session(id: String) async throws -> SessionDetail { try await current().session(id: id) }
    public func deleteSession(id: String) async throws { try await current().deleteSession(id: id) }
    public func archivedSessions() async throws -> [SessionSummary] { try await current().archivedSessions() }
    public func updateSession(id: String, title: String?, pinned: Bool?, archived: Bool?) async throws {
        try await current().updateSession(id: id, title: title, pinned: pinned, archived: archived)
    }
    public func paidText(_ request: PaidTextRequest) async throws -> Data { try await current().paidText(request) }

    public func sendMessage(sessionID: String?, message: String, title: String?, agent: String?, attachments: [SharedItem]) async throws -> ChatStart {
        try await currentStartingIfStopped().sendMessage(sessionID: sessionID, message: message, title: title, agent: agent, attachments: attachments)
    }
    public func sendUtterance(_ utterance: SpokenUtterance, sessionID: String?, agent: String?) async throws -> UtteranceOutcome {
        try await currentStartingIfStopped().sendUtterance(utterance, sessionID: sessionID, agent: agent)
    }
    public func cancel(sessionID: String) async throws -> Bool { try await current().cancel(sessionID: sessionID) }
    public func approve(id: String, decision: ApprovalDecision) async throws { try await current().approve(id: id, decision: decision) }
    public func approvals() async throws -> [ParkedApproval] { try await current().approvals() }
    public func liveApprovals() async throws -> [ApprovalRequest] { try await current().liveApprovals() }
    @discardableResult
    public func answerParked(id: Int, card: String, action: ParkedAction) async throws -> String? { try await current().answerParked(id: id, card: card, action: action) }
    public func setMode(_ mode: PermissionMode) async throws { try await current().setMode(mode) }
    public func setUnrestricted(_ on: Bool) async throws { try await current().setUnrestricted(on) }
    public func setPaused(_ paused: Bool) async throws { try await current().setPaused(paused) }
    public func resumeBackgroundWork(expectedRevision: String, endpoint: CoreEndpoint) async throws {
        try await current().resumeBackgroundWork(expectedRevision: expectedRevision, endpoint: endpoint)
    }
    public func setOrganismPaused(_ id: String, _ paused: Bool) async throws { try await current().setOrganismPaused(id, paused) }
    public func today() async throws -> TodaySummary { try await current().today() }
    public func inbox() async throws -> [InboxItem] { try await current().inbox() }
    public func habits() async throws -> [HabitProposal] { try await current().habits() }
    public func answerHabit(_ proposal: HabitProposal, _ answer: HabitAnswer) async throws -> Int? {
        try await current().answerHabit(proposal, answer)
    }
    public func markInboxRead() async throws { try await current().markInboxRead() }
    public func suggestions() async throws -> [Suggestion] { try await current().suggestions() }
    @discardableResult
    public func answerSuggestion(id: Int, answer: SuggestionAnswer) async throws -> String? { try await current().answerSuggestion(id: id, answer: answer) }
    public func memoryRequest(_ request: MemoryRequest) async throws -> Data { try await current().memoryRequest(request) }
    public func memories(query: String?) async throws -> [Memory] { try await current().memories(query: query) }
    public func addMemory(content: String, kind: String, source: String, confirmed: Bool) async throws -> Int {
        try await current().addMemory(content: content, kind: kind, source: source, confirmed: confirmed)
    }
    public func confirmMemory(id: Int, content: String) async throws { try await current().confirmMemory(id: id, content: content) }
    public func deleteMemory(id: Int) async throws { try await current().deleteMemory(id: id) }
    public func restoreMemory(id: Int) async throws { try await current().restoreMemory(id: id) }
    public func reviseMemory(id: Int, content: String) async throws -> Int { try await current().reviseMemory(id: id, content: content) }
    public func memoryHistory(id: Int) async throws -> [String] { try await current().memoryHistory(id: id) }
    public func addSlackTask(title: String, permalink: String) async throws -> Int { try await current().addSlackTask(title: title, permalink: permalink) }
    public func slackTaskLink(id: Int) async throws -> URL { try await current().slackTaskLink(id: id) }
    public func tasks() async throws -> [TaskItem] { try await current().tasks() }
    public func addTask(title: String, due: String?) async throws -> Int { try await current().addTask(title: title, due: due) }
    public func setTaskDone(id: Int, done: Bool) async throws { try await current().setTaskDone(id: id, done: done) }
    public func deleteTask(id: Int) async throws { try await current().deleteTask(id: id) }
    public func schedules() async throws -> [ScheduleItem] { try await current().schedules() }
    public func runSchedule(id: Int) async throws { try await current().runSchedule(id: id) }
    public func setScheduleEnabled(id: Int, enabled: Bool) async throws { try await current().setScheduleEnabled(id: id, enabled: enabled) }
    public func deleteSchedule(id: Int) async throws { try await current().deleteSchedule(id: id) }
    public func lookAtPage(url: String) async throws -> PagePreview { try await current().lookAtPage(url: url) }
    public func addPageWatch(_ draft: PageWatchDraft) async throws { try await current().addPageWatch(draft) }
    public func audit() async throws -> AuditLog { try await current().audit() }
    public func egress() async throws -> [EgressEntry] { try await current().egress() }
    public func runs() async throws -> [RunSummary] { try await current().runs() }
    public func backgroundService() async throws -> Bool { try await current().backgroundService() }
    public func setBackgroundService(_ on: Bool) async throws { try await current().setBackgroundService(on) }
    public func undoRunFiles(id: String, restoreAnyway: String?) async throws -> RunUndoResult {
        try await current().undoRunFiles(id: id, restoreAnyway: restoreAnyway)
    }
    public func runDiff(id: String) async throws -> [RunFileDiff] { try await current().runDiff(id: id) }
    public func agents() async throws -> [NamedAgent] { try await current().agents() }
    public func agentStarters() async throws -> [AgentStarter] { try await current().agentStarters() }
    public func addAgent(name: String) async throws -> NamedAgent { try await current().addAgent(name: name) }
    public func addAgent(name: String, instructions: String?, modeCeiling: PermissionMode?, identity: AgentIdentity?, look: AgentLook?, starter: String?) async throws -> NamedAgent {
        try await current().addAgent(name: name, instructions: instructions, modeCeiling: modeCeiling, identity: identity, look: look, starter: starter)
    }
    public func editAgent(id: String, instructions: String, ceiling: PermissionMode, voice: AgentVoice?, model: String?, account: String?, identity: AgentIdentity?) async throws -> NamedAgent {
        try await current().editAgent(id: id, instructions: instructions, ceiling: ceiling, voice: voice, model: model, account: account, identity: identity)
    }
    public func archiveAgent(id: String) async throws { try await current().archiveAgent(id: id) }
    public func agentDesk(_ request: AgentDeskRequest) async throws -> Data { try await current().agentDesk(request) }
    public func persona() async throws -> Persona { try await current().persona() }
    public func setPersona(name: String?, text: String?) async throws -> Persona { try await current().setPersona(name: name, text: text) }
    public func riskNotice() async throws -> RiskNotice { try await current().riskNotice() }
    public func acceptRiskNotice(version: Int) async throws { try await current().acceptRiskNotice(version: version) }
    public func providers() async throws -> [ProviderStatus] { try await current().providers() }
    public func acceptProviderVersion(id: String, version: String) async throws { try await current().acceptProviderVersion(id: id, version: version) }
    public func startInstall(providerID: String) async throws { try await current().startInstall(providerID: providerID) }
    public func installStatus(providerID: String, from: Int) async throws -> InstallJobStatus { try await current().installStatus(providerID: providerID, from: from) }
    public func cancelInstall(providerID: String) async throws { try await current().cancelInstall(providerID: providerID) }
    public func selectProvider(id: String) async throws { try await current().selectProvider(id: id) }
    public func setOnboarded() async throws { try await current().setOnboarded() }
    public func settings() async throws -> CoreSettings { try await current().settings() }
    public func setUnattendedSubscription(_ allowed: Bool) async throws { try await current().setUnattendedSubscription(allowed) }
    public func setSwitchAccounts(_ on: Bool) async throws { try await current().setSwitchAccounts(on) }
    public func setCLIModel(_ model: String) async throws { try await current().setCLIModel(model) }
    public func saveAPIKeyModel(baseURL: String, model: String, apiKey: String?, use: Bool, resetEndpointModels: Bool) async throws {
        try await current().saveAPIKeyModel(baseURL: baseURL, model: model, apiKey: apiKey, use: use, resetEndpointModels: resetEndpointModels)
    }
    public func removeAPIKey() async throws { try await current().removeAPIKey() }
    public func awarenessStatus() async throws -> AwarenessStatus { try await current().awarenessStatus() }
    public func clearAwareness() async throws { try await current().clearAwareness() }
    public func setAwareness(_ enabled: Bool, expectedRevision: String? = nil) async throws {
        try await current().setAwareness(enabled, expectedRevision: expectedRevision)
    }
    public func setReflection(_ enabled: Bool, expectedRevision: String) async throws {
        try await current().setReflection(enabled, expectedRevision: expectedRevision)
    }
    public func watching() async throws -> WatchSettings { try await current().watching() }
    public func setWatching(_ change: WatchChange) async throws -> WatchSettings { try await current().setWatching(change) }
    public func forgetWatched() async throws -> WatchSettings { try await current().forgetWatched() }
    public func sendVisits(_ visits: [WatchVisit]) async throws { try await current().sendVisits(visits) }
    public func proactivity() async throws -> ProactivitySettings { try await current().proactivity() }
    public func setProactivity(level: String, sources: [OfferSource], expectedRevision: String? = nil) async throws -> ProactivitySettings {
        try await current().setProactivity(level: level, sources: sources, expectedRevision: expectedRevision)
    }
    public func browserWaiting() async throws -> BrowserWaiting? { try await current().browserWaiting() }
    public func handBrowserBack() async throws { try await current().handBrowserBack() }
    @discardableResult
    public func forgetBrowserSite(_ site: String) async throws -> Int { try await current().forgetBrowserSite(site) }
    public func savedLogins() async throws -> [SavedLogin] { try await current().savedLogins() }
    public func saveLogin(_ login: SavedLogin) async throws -> [SavedLogin] { try await current().saveLogin(login) }
    public func deleteLogin(id: String) async throws -> [SavedLogin] { try await current().deleteLogin(id: id) }
    public func grants() async throws -> [Grant] { try await current().grants() }
    public func revokeGrant(rule: String) async throws { try await current().revokeGrant(rule: rule) }
    public func recipes() async throws -> [RecipeSummary] { try await current().recipes() }
    public func previewRecipe(_ source: RecipeSource, values: [String: String]) async throws -> RecipePreview { try await current().previewRecipe(source, values: values) }
    public func dryRunRecipe(_ source: RecipeSource, values: [String: String]) async throws -> RecipeDryRun { try await current().dryRunRecipe(source, values: values) }
    public func importRecipe(_ source: RecipeSource, values: [String: String], check: String) async throws -> Int {
        try await current().importRecipe(source, values: values, check: check)
    }
    public func exportRecipe(scheduleID: Int) async throws -> String { try await current().exportRecipe(scheduleID: scheduleID) }
    public func nevers() async throws -> [NeverRule] { try await current().nevers() }
    public func removeNever(rule: String) async throws { try await current().removeNever(rule: rule) }
    public func askRules() async throws -> [AskRule] { try await current().askRules() }
    public func addAskRule(rule: String) async throws -> [AskRule] { try await current().addAskRule(rule: rule) }
    public func removeAskRule(rule: String) async throws -> [AskRule] { try await current().removeAskRule(rule: rule) }
    public func connectSource(_ source: SourceConnection) async throws { try await current().connectSource(source) }
    public func disconnectSource(id: String) async throws { try await current().disconnectSource(id: id) }
    public func oauthProviders() async throws -> [OAuthProviderStatus] { try await current().oauthProviders() }
    public func saveSignInApp(_ provider: OAuthProviderID, clientID: String, clientSecret: String) async throws {
        try await current().saveSignInApp(provider, clientID: clientID, clientSecret: clientSecret)
    }

    public func removeSignInApp(_ provider: OAuthProviderID) async throws { try await current().removeSignInApp(provider) }

    public func startOAuth(provider: OAuthProviderID, accountID: String?) async throws -> SignInStart {
        try await current().startOAuth(provider: provider, accountID: accountID)
    }
    public func signInStatus(attempt: String) async throws -> SignInStatus { try await current().signInStatus(attempt: attempt) }
    public func refreshOAuth(provider: OAuthProviderID, accountID: String) async throws {
        try await current().refreshOAuth(provider: provider, accountID: accountID)
    }
    public func disconnectOAuth(provider: OAuthProviderID, accountID: String) async throws -> DisconnectResult {
        try await current().disconnectOAuth(provider: provider, accountID: accountID)
    }
    public func usage() async throws -> UsageReport { try await current().usage() }
    public func setAxiom(_ enabled: Bool) async throws -> UsageReport { try await current().setAxiom(enabled) }
    public func setSpending(_ change: SpendingChange) async throws -> UsageReport { try await current().setSpending(change) }
    public func toolchain() async throws -> ToolchainStatus { try await current().toolchain() }
    public func trustToolchain(since: Int?) async throws -> ToolchainStatus { try await current().trustToolchain(since: since) }
    public func setWorkspace(_ path: String) async throws { try await current().setWorkspace(path) }
    public func setWorkFolders(_ folders: [String]) async throws { try await current().setWorkFolders(folders) }
    public func setAskOutsideSandbox(_ on: Bool) async throws { try await current().setAskOutsideSandbox(on) }
    public func setSandbox(egress: String, hosts: [String], denyPorts: [Int], maxRepeats: Int) async throws {
        try await current().setSandbox(egress: egress, hosts: hosts, denyPorts: denyPorts, maxRepeats: maxRepeats)
    }
    public func voices() async throws -> VoiceListing { try await current().voices() }
    public func voicePacks() async throws -> VoicePackListing { try await current().voicePacks() }
    public func downloadVoices(_ want: VoiceWant) async throws -> VoicePackListing { try await current().downloadVoices(want) }
    public func removeVoices(_ want: VoiceWant) async throws -> VoicePackListing { try await current().removeVoices(want) }
    public func cancelVoiceDownload() async throws { try await current().cancelVoiceDownload() }
    public func speak(text: String, agent: String?, voice: AgentVoice?) async throws -> AsyncThrowingStream<Data, Error> {
        try await current().speak(text: text, agent: agent, voice: voice)
    }
    public func reportPlayed(text: String, startMs: Int64, endMs: Int64) async throws {
        try await current().reportPlayed(text: text, startMs: startMs, endMs: endMs)
    }
    public func reportVoice(agent: String, state: AgentVoiceState) async throws { try await current().reportVoice(agent: agent, state: state) }
    public func setVoice(_ voice: AgentVoice) async throws { try await current().setVoice(voice) }
    public func dryRunSchedule(id: Int) async throws -> ScheduleDryRun { try await current().dryRunSchedule(id: id) }
    public func scheduleRuns(id: Int, limit: Int) async throws -> [ScheduleRun] { try await current().scheduleRuns(id: id, limit: limit) }
    public func setAutomaticMemory(_ on: Bool) async throws { try await current().setAutomaticMemory(on) }
    public func setKeepWorking(_ on: Bool) async throws { try await current().setKeepWorking(on) }
    public func setConversationsExpireAfterDays(_ days: Int) async throws { try await current().setConversationsExpireAfterDays(days) }
    public func setReadRepliesAloud(_ on: Bool) async throws { try await current().setReadRepliesAloud(on) }
    public func setEspeakPath(_ path: String) async throws { try await current().setEspeakPath(path) }
    public func setAgentLink(_ on: Bool) async throws { try await current().setAgentLink(on) }
    public func setUrgentSenders(_ addresses: [String]) async throws { try await current().setUrgentSenders(addresses) }
    public func postPresence(faces: Int, faceScore: Double?, enrollmentVersion: String?) async throws {
        try await current().postPresence(faces: faces, faceScore: faceScore, enrollmentVersion: enrollmentVersion)
    }
    public func setLinkPaused(_ paused: Bool) async throws { try await current().setLinkPaused(paused) }
    public func linkEnrollment() async throws -> (enrollment: LinkEnrollment?, trustVerifiedVoice: Bool) { try await current().linkEnrollment() }
    public func enroll(face: [Float], voice: [Float], pins: IdentityModelPins) async throws -> String {
        try await current().enroll(face: face, voice: voice, pins: pins)
    }
    public func deleteEnrollment() async throws { try await current().deleteEnrollment() }
    public func setTrustVerifiedVoice(_ on: Bool) async throws { try await current().setTrustVerifiedVoice(on) }
    public func postLookFrame(id: String, jpeg: Data) async throws { try await current().postLookFrame(id: id, jpeg: jpeg) }
    @discardableResult
    public func muteSpokenAlerts(minutes: Int) async throws -> Int64? { try await current().muteSpokenAlerts(minutes: minutes) }
}
