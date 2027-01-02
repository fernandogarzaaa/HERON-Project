import HeronInspector
import Foundation
import HeronPractice

/// Everything the app asks of the core. The views and stores talk only to this protocol; U4a backs it
/// with `PreviewCoreClient` stubs and U4b adds the `URLSession` client. Each method maps to one route
/// of the API in heron-v1.md §3 and §4 (`GET /api/state` is `state()`, and so on).
public protocol CoreClientProtocol: Sendable {
    func intelligence(_ request: IntelligenceRequest) async throws -> Data
    /// Evolution v1 candidates and v2 timeline, proposals, revisions, scorecards, and desktop passes (`EvolutionRequest` names the routes).
    func evolution(_ request: EvolutionRequest) async throws -> Data
    /// Recorded runs, stored evals and judge calibration.
    func modelTrial(_ request: ModelTrialRequest) async throws -> Data
    func debugger(_ request: DebuggerRequest) async throws -> Data
    /// Bot teams and the model accounts they run on (`TeamRequest` names the routes).
    func teams(_ request: TeamRequest) async throws -> Data
    /// Agents in video calls (`CallRequest` names the routes).
    func calls(_ request: CallRequest) async throws -> Data
    func practice(_ request: PracticeRequest) async throws -> Data
    func livePracticeChannel() async throws -> LivePracticeChannel
    /// The Passwords page (`PasswordRequest` names the routes).
    func passwords(_ request: PasswordRequest) async throws -> Data
    /// What the bots made and keep (`ArtifactRequest` names the routes).
    func artifacts(_ request: ArtifactRequest) async throws -> Data
    /// Who owes what (`FollowUpRequest` names the routes).
    func followUps(_ request: FollowUpRequest) async throws -> Data
    /// How well Heron guesses the owner's answers (`StandInRequest` names the routes).
    func standIn(_ request: StandInRequest) async throws -> Data
    /// Bills and subscriptions (`BillRequest` names the routes).
    func bills(_ request: BillRequest) async throws -> Data
    /// Crypto accounts, alerts and trades (`CryptoRequest` names the routes).
    func crypto(_ request: CryptoRequest) async throws -> Data
    /// The agents' office and their looks.
    func office(_ request: OfficeRequest) async throws -> Data
    /// The lake on Today: its season, weather and visitors, and Focus together.
    func lake(_ request: LakeRequest) async throws -> LakeDay
    /// What happened while the owner was away, and the year in numbers.
    func recap(_ request: RecapRequest) async throws -> Data
    /// Sessions other AI tools keep on this Mac (`InheritRequest` names the routes).
    func inherit(_ request: InheritRequest) async throws -> Data
    /// Showing Heron a task once (`ShowRequest` names the routes).
    func show(_ request: ShowRequest) async throws -> Data
    /// Ready-made jobs, and jobs and bots as files (`SharedRequest` names the routes).
    func shared(_ request: SharedRequest) async throws -> Data
    /// Conversations with their own copy of a project (`CopyRequest` names the routes). Throws `CopyRefusal` when the core refuses.
    func copies(_ request: CopyRequest) async throws -> Data
    func work(_ request: WorkRequest) async throws -> Data
    /// What Heron changed, and taking it back (`ChangeRequest` names the routes).
    func changes(_ request: ChangeRequest) async throws -> Data
    func phones(_ request: PhoneRequest) async throws -> Data
    /// Calls from Heron to the owner (`/api/ring`), and when it may make them.
    func incomingCalls(_ request: IncomingCallRequest) async throws -> Data
    /// Connected apps and plugins (`/api/apps`, `/api/plugins`).
    func plugins(_ request: PluginsRequest) async throws -> Data
    /// The folders Heron answers from (`/api/files`).
    func files(_ request: FilesRequest) async throws -> Data
    /// One encrypted file that carries Heron to another Mac (`MoveBackupRequest` names the routes).
    func moveBackup(_ request: MoveBackupRequest) async throws -> Data
    /// Reports of Heron's own crashes, kept on this Mac (`CrashReportRequest` names the routes).
    func crashReports(_ request: CrashReportRequest) async throws -> Data
    /// What the endpoint line said. `backgroundOwner == false` shows the "another Heron" banner.
    var endpoint: CoreEndpoint { get }

    // State and conversations
    func state() async throws -> CoreState                                   // GET /api/state
    /// `GET /api/sessions`. Conversations that a schedule or an automation made are listed only with `includeScheduled`.
    func sessions(includeScheduled: Bool) async throws -> [SessionSummary]
    func session(id: String) async throws -> SessionDetail                   // GET /api/sessions/{id}
    func deleteSession(id: String) async throws                              // DELETE /api/sessions/{id}
    func archivedSessions() async throws -> [SessionSummary]                 // GET /api/sessions?archived=true
    /// Rename, pin or archive one conversation; nil leaves that part as it is.
    func updateSession(id: String, title: String?, pinned: Bool?, archived: Bool?) async throws // POST /api/sessions/{id}

    /// `POST /api/chat`. Returns once the run has started (its `session` event arrived); the run's events
    /// then arrive on `events(since:)`. Throws `CoreError.sessionBusy` (409) or `.riskNoticeNotAccepted` (428).
    /// `attachments` are shared with the message; each agent gets them in the form its model takes.
    /// `agent` is the composer chip. Nil leaves the field off, so the core keeps the thread's agent.
    func paidText(_ request: PaidTextRequest) async throws -> Data
    func sendMessage(sessionID: String?, message: String, title: String?, agent: String?, attachments: [SharedItem]) async throws -> ChatStart
    /// `POST /api/chat` with `while_busy`: a message for a conversation that is still replying. Files can't wait, so there are none.
    func sendWhileBusy(sessionID: String, message: String, when: WaitingMessage.When) async throws -> BusySend
    /// `POST /api/sessions/{id}/waiting/{message}`: says when a waiting message is read. In an idle conversation it is sent at once.
    func releaseWaiting(sessionID: String, id: String, when: WaitingMessage.When) async throws
    /// `DELETE /api/sessions/{id}/waiting/{message}`: takes it back. Returns its words.
    func removeWaiting(sessionID: String, id: String) async throws -> String
    /// `POST /api/voice/utterance`: one spoken turn from Talk. The core decides whose words they are and which
    /// conversation they go to; words that are not provably the owner's start or continue a Talk session of their
    /// own. `sessionID` is the owner's open conversation, `agent` the composer chip. Like `sendMessage` it returns
    /// once the run has started, and the run's events arrive on `events(since:)`. Throws `CoreError.sessionBusy`
    /// (409) or `.riskNoticeNotAccepted` (428).
    func sendUtterance(_ utterance: SpokenUtterance, sessionID: String?, agent: String?) async throws -> UtteranceOutcome
    func cancel(sessionID: String) async throws -> Bool                      // POST /api/cancel
    /// `GET /api/events?since=`. One stream of every session's events.
    func events(since: Int?) -> AsyncStream<CoreEvent>

    // Approvals
    func approve(id: String, decision: ApprovalDecision) async throws        // POST /api/approve
    func approvals() async throws -> [ParkedApproval]                        // GET /api/approvals
    func liveApprovals() async throws -> [ApprovalRequest]                   // GET /api/approvals/live
    /// What the owner has to know about their "Always allow" when it wasn't kept; nil otherwise.
    @discardableResult
    func answerParked(id: Int, card: String, action: ParkedAction) async throws -> String? // POST /api/approvals/{id}

    // Mode and pause
    func setMode(_ mode: PermissionMode) async throws                        // POST /api/mode
    /// `POST /api/unrestricted`: only after the owner read what it does and proved it's them.
    func setUnrestricted(_ on: Bool) async throws
    func setPaused(_ paused: Bool) async throws                              // POST /api/pause
    func resumeBackgroundWork(expectedRevision: String, endpoint: CoreEndpoint) async throws

    // Today and inbox
    func today() async throws -> TodaySummary                                // GET /api/today
    func inbox() async throws -> [InboxItem]                                 // GET /api/inbox
    func habits() async throws -> [HabitProposal]
    func answerHabit(_ proposal: HabitProposal, _ answer: HabitAnswer) async throws -> Int?
    func markInboxRead() async throws                                        // POST /api/inbox/read
    func suggestions() async throws -> [Suggestion]                          // GET /api/suggestions
    /// Accepting returns the conversation the suggestion runs in: the core opens a new one, already tainted.
    @discardableResult
    func answerSuggestion(id: Int, answer: SuggestionAnswer) async throws -> String?    // POST /api/suggestions/{id}

    // Memory, tasks, schedules, audit
    func memoryRequest(_ request: MemoryRequest) async throws -> Data
    func memories(query: String?) async throws -> [Memory]                   // GET /api/memories
    func addMemory(content: String, kind: String, source: String, confirmed: Bool) async throws -> Int  // POST /api/memories
    func confirmMemory(id: Int, content: String) async throws                                 // POST /api/memories/{id}/confirm
    func deleteMemory(id: Int) async throws                                  // DELETE /api/memories/{id}
    /// `POST /api/memories/{id}/restore`: puts back the memory deleted last, as it was. `CoreError.notFound` when the core no longer has it.
    func restoreMemory(id: Int) async throws
    /// `POST /api/memories/{id}/revise {"content"}`: new wording that keeps the memory's standing (one still waiting for the
    /// owner keeps waiting). The old wording is kept as history. Returns the id of the current row.
    func reviseMemory(id: Int, content: String) async throws -> Int          // POST /api/memories/{id}/revise
    /// `GET /api/memories/{id}/history`: the earlier wordings, newest first.
    func memoryHistory(id: Int) async throws -> [String]                     // GET /api/memories/{id}/history
    func addSlackTask(title: String, permalink: String) async throws -> Int
    func slackTaskLink(id: Int) async throws -> URL
    func tasks() async throws -> [TaskItem]                                  // GET /api/tasks
    func addTask(title: String, due: String?) async throws -> Int            // POST /api/tasks
    func setTaskDone(id: Int, done: Bool) async throws                       // POST /api/tasks/{id}
    func deleteTask(id: Int) async throws                                    // DELETE /api/tasks/{id}
    func schedules() async throws -> [ScheduleItem]                          // GET /api/schedules
    func runSchedule(id: Int) async throws                                   // POST /api/schedules/{id}/run
    /// `GET /api/schedules/{id}/dry-run`: what each step would do. Nothing runs.
    func dryRunSchedule(id: Int) async throws -> ScheduleDryRun
    /// `GET /api/schedules/{id}/runs?limit=`: the newest runs first, each with the conversation it wrote to (nil once deleted).
    func scheduleRuns(id: Int, limit: Int) async throws -> [ScheduleRun]
    func setScheduleEnabled(id: Int, enabled: Bool) async throws             // POST /api/schedules/{id}
    func deleteSchedule(id: Int) async throws                                // DELETE /api/schedules/{id}
    func lookAtPage(url: String) async throws -> PagePreview                 // POST /api/page-watches/look
    func addPageWatch(_ draft: PageWatchDraft) async throws                  // POST /api/page-watches
    // Recipes: shareable automation templates. Import needs a dry run's `check` and saves the automation off,
    // with no permissions.
    func recipes() async throws -> [RecipeSummary]                           // GET /api/recipes
    func previewRecipe(_ source: RecipeSource, values: [String: String]) async throws -> RecipePreview // POST /api/recipes/preview
    func dryRunRecipe(_ source: RecipeSource, values: [String: String]) async throws -> RecipeDryRun   // POST /api/recipes/dry-run
    /// Returns the new schedule's id. Throws `CoreError.failed` (409) without a matching dry run.
    func importRecipe(_ source: RecipeSource, values: [String: String], check: String) async throws -> Int // POST /api/recipes/import
    func exportRecipe(scheduleID: Int) async throws -> String                // GET /api/recipes/export/{id}
    func audit() async throws -> AuditLog                                    // GET /api/audit
    func egress() async throws -> [EgressEntry]                              // GET /api/egress
    func runs() async throws -> [RunSummary]                                 // GET /api/runs
    func backgroundService() async throws -> Bool                            // GET /api/service
    func setBackgroundService(_ on: Bool) async throws                       // POST /api/service
    /// `POST /api/runs/{id}/undo-files`. `restoreAnyway` quotes the confirmation a conflict returned.
    func undoRunFiles(id: String, restoreAnyway: String?) async throws -> RunUndoResult
    /// `GET /api/runs/{id}/diff`: what the run did to each file. Read only.
    func runDiff(id: String) async throws -> [RunFileDiff]

    // Named agents
    func agents() async throws -> [NamedAgent]                               // GET /api/agents
    func addAgent(name: String) async throws -> NamedAgent                   // POST /api/agents
    /// `POST /api/agents` with the fields the daemon already accepts on create. Nil leaves the daemon default.
    func addAgent(name: String, instructions: String?, modeCeiling: PermissionMode?, identity: AgentIdentity?, look: AgentLook?, starter: String?) async throws -> NamedAgent
    /// `POST /api/agents/{id}`. The ceiling is the one the screen already clamped to the desktop mode.
    /// `voice` is sent only when the screen chose one. Nil leaves the agent's voice as it is.
    /// `model`: nil leaves the agent's model as it is, an empty string clears it (Same as Heron). `account` works the same way.
    /// `identity`: nil leaves who the agent is as it is.
    func editAgent(id: String, instructions: String, ceiling: PermissionMode, voice: AgentVoice?, model: String?, account: String?, identity: AgentIdentity?) async throws -> NamedAgent
    /// Ready-made identities to start an agent from.
    func agentStarters() async throws -> [AgentStarter]                      // GET /api/agent-starters
    func archiveAgent(id: String) async throws                               // DELETE /api/agents/{id}
    /// The Agents page's other routes (`AgentDeskRequest` names them).
    func agentDesk(_ request: AgentDeskRequest) async throws -> Data

    // Persona and first run
    func persona() async throws -> Persona                                   // GET /api/persona
    func setPersona(name: String?, text: String?) async throws -> Persona    // POST /api/persona
    func riskNotice() async throws -> RiskNotice                             // GET /api/risk-notice
    /// `POST /api/risk-notice {"version": n}`. Throws `CoreError.riskNoticeOutdated` on 409.
    func acceptRiskNotice(version: Int) async throws
    func providers() async throws -> [ProviderStatus]                        // GET /api/providers
    func acceptProviderVersion(id: String, version: String) async throws     // POST /api/providers/{id}/accept-version
    func startInstall(providerID: String) async throws                       // POST /api/providers/{id}/install (owner only)
    func installStatus(providerID: String, from: Int) async throws -> InstallJobStatus   // GET /api/providers/{id}/install?from=N
    func cancelInstall(providerID: String) async throws                      // DELETE /api/providers/{id}/install
    func selectProvider(id: String) async throws                             // POST /api/settings
    func setOnboarded() async throws                                         // POST /api/onboarded

    // Settings
    func settings() async throws -> CoreSettings                             // GET /api/settings
    func setUnattendedSubscription(_ allowed: Bool) async throws             // POST /api/settings
    func setSwitchAccounts(_ on: Bool) async throws                          // POST /api/settings
    /// `conversations_expire_after_days`: 0, 7, 30 or 90. The core refuses any other value.
    func setAutomaticMemory(_ on: Bool) async throws
    func setKeepWorking(_ on: Bool) async throws                             // POST /api/settings
    /// `workspace`, a full path. The core works in it from its next start.
    func setWorkspace(_ path: String) async throws                           // POST /api/settings
    func setConversationsExpireAfterDays(_ days: Int) async throws           // POST /api/settings
    func setCLIModel(_ model: String) async throws                           // POST /api/settings
    /// Saves an API-key endpoint: `base_url`, `model`, and `api_key` when one is given (write-only; the core keeps it in
    /// its secret store). `use` also makes it the provider (`"provider": "http"`). `resetEndpointModels` clears
    /// `fast_model` and `fallback_models`, names that belonged to the endpoint being replaced.
    func saveAPIKeyModel(baseURL: String, model: String, apiKey: String?, use: Bool, resetEndpointModels: Bool) async throws // POST /api/settings
    /// Deletes the saved API key (`{"remove_api_key": true}`).
    func removeAPIKey() async throws                                         // POST /api/settings
    // POST /api/awareness
    func awarenessStatus() async throws -> AwarenessStatus
    func clearAwareness() async throws
    func setReflection(_ enabled: Bool, expectedRevision: String) async throws
    func setAwareness(_ enabled: Bool, expectedRevision: String?) async throws
    /// What Heron watches on this Mac.
    func watching() async throws -> WatchSettings                            // GET /api/observe
    func setWatching(_ change: WatchChange) async throws -> WatchSettings    // POST /api/observe
    func forgetWatched() async throws -> WatchSettings                       // DELETE /api/observe
    func sendVisits(_ visits: [WatchVisit]) async throws                     // POST /api/observe/visits
    /// The tasks Heron offers: on or off, and from what.
    func proactivity() async throws -> ProactivitySettings                   // GET /api/awareness
    func setProactivity(level: String, sources: [OfferSource], expectedRevision: String?) async throws -> ProactivitySettings // POST /api/awareness
    func grants() async throws -> [Grant]                                    // GET /api/grants
    func revokeGrant(rule: String) async throws                              // DELETE /api/grants
    func nevers() async throws -> [NeverRule]                                // GET /api/nevers
    /// `DELETE /api/nevers {"rule"}`. Throws `CoreError.notFound` (404) for a rule that isn't a "never".
    func removeNever(rule: String) async throws                              // DELETE /api/nevers
    func askRules() async throws -> [AskRule]                                // GET /api/ask-rules
    /// `POST /api/ask-rules {"rule"}`. Returns the list as it is now. Throws `CoreError.failed` with the core's reason
    /// for a rule that isn't a `tool:pattern` glob (400 `bad_rule`).
    func addAskRule(rule: String) async throws -> [AskRule]                  // POST /api/ask-rules
    /// `DELETE /api/ask-rules {"rule"}`. Throws `CoreError.notFound` (404) for a rule that isn't an ask rule.
    func removeAskRule(rule: String) async throws -> [AskRule]               // DELETE /api/ask-rules
    /// `POST /api/sources/{name}`. Returns once the core has proved the sign-in (email) or finished the first sync;
    /// throws `CoreError.failed` with the core's user-facing sentence ("Heron could not find that folder…").
    func connectSource(_ source: SourceConnection) async throws
    /// `DELETE /api/sources/{name}`: disconnects and forgets what came from it.
    func disconnectSource(id: String) async throws
    /// `GET /api/oauth`: Google and Microsoft, each with its accounts, whether this build can sign in to it, the cap,
    /// and whether the upgrade from the single-account layout is still pending.
    func oauthProviders() async throws -> [OAuthProviderStatus]
    func refreshOAuth(provider: OAuthProviderID, accountID: String) async throws
    /// `POST /api/oauth/{provider}/start`: the consent URL to open in the system browser, and the `attempt` handle.
    /// `accountID` is the account to sign in again (Sign in again); nil adds an account. The core finishes the sign-in
    /// itself when the browser reaches its loopback callback; the app polls `signInStatus(attempt:)` for the result.
    func startOAuth(provider: OAuthProviderID, accountID: String?) async throws -> SignInStart
    /// `PUT /api/oauth/{provider}/client`: the owner's own Google or Microsoft app. The core keeps it in the Keychain and never
    /// sends the secret back. Microsoft's has no secret.
    func saveSignInApp(_ provider: OAuthProviderID, clientID: String, clientSecret: String) async throws
    func removeSignInApp(_ provider: OAuthProviderID) async throws          // DELETE /api/oauth/{provider}/client
    /// `GET /api/oauth/sign-ins/{attempt}`: waiting, added, renewed, failed or expired, and the first read's state.
    func signInStatus(attempt: String) async throws -> SignInStatus
    /// `DELETE /api/oauth/{provider}/accounts/{id}`: signs one account out and forgets what came from it.
    func disconnectOAuth(provider: OAuthProviderID, accountID: String) async throws -> DisconnectResult
    func usage() async throws -> UsageReport                                // GET /api/usage
    /// Turns AXIOM, the token saver, on or off, and returns the report as the core now has it.
    func setAxiom(_ enabled: Bool) async throws -> UsageReport              // POST /api/usage
    /// Saves the spending limits and the owner's own prices, and returns the report as the core now has it.
    func setSpending(_ change: SpendingChange) async throws -> UsageReport  // POST /api/usage/spending

    // Sandbox
    func toolchain() async throws -> ToolchainStatus                         // GET /api/toolchain
    /// `POST /api/toolchain/trust {"since"}`: trusts the toolchain as it is now. `since` is the one the screen showed; a
    /// toolchain that changed again after the owner looked is refused with a 409 (`CoreError.failed`).
    func trustToolchain(since: Int?) async throws -> ToolchainStatus
    /// `POST /api/settings`: replaces the egress mode, the allowed hosts, the denied local ports and the repeat limit.
    func setSandbox(egress: String, hosts: [String], denyPorts: [Int], maxRepeats: Int) async throws
    /// `POST /api/settings`: the folders besides the working folder. The core refuses one it can't work in, with its reason.
    func setWorkFolders(_ folders: [String]) async throws
    func setAskOutsideSandbox(_ on: Bool) async throws

    // Speech
    /// `GET /api/voices`: the engines (with whether each can speak and why not) and the voices to pick from.
    func voices() async throws -> VoiceListing
    /// `GET /api/voices/packs`: what can be downloaded, by accent, and how the download is going.
    func voicePacks() async throws -> VoicePackListing
    /// `POST /api/voices/packs`: starts one. The core checks every file before it keeps it, and refuses a second download.
    func downloadVoices(_ want: VoiceWant) async throws -> VoicePackListing
    /// `POST /api/voices/packs/remove`: a voice that an agent speaks with stays.
    func removeVoices(_ want: VoiceWant) async throws -> VoicePackListing
    /// `DELETE /api/voices/packs`: voices that already arrived stay.
    func cancelVoiceDownload() async throws
    /// `GET /api/voice/speak?text=&agent_id=`: `text` (at most 2,000 characters) as 16-bit signed little-endian mono PCM at
    /// 24 kHz, in chunks of whatever size the network gave. Throws `SpeechUnavailable` (503, with the core's reason) when the
    /// agent's engine can't speak, so the caller uses the Mac's voice. Ending the stream early closes the connection, and the
    /// core stops making sound. `agent` is a named agent's id; nil is Heron's own voice. `voice` speaks instead of the saved
    /// one, so a voice can be heard before it is chosen.
    func speak(text: String, agent: String?, voice: AgentVoice?) async throws -> AsyncThrowingStream<Data, Error>
    /// `POST /api/voice/played`: one sentence the app said, on the host clock (`HostClock`), whatever engine said it.
    func reportPlayed(text: String, startMs: Int64, endMs: Int64) async throws
    /// `POST /api/voice/activity`: `agent` started or stopped talking or listening here. Every client hears of it.
    func reportVoice(agent: String, state: AgentVoiceState) async throws
    /// `POST /api/settings {voice_engine, voice_id}`: Heron's own voice. The core refuses a voice it can't use.
    func setVoice(_ voice: AgentVoice) async throws
    /// `POST /api/settings {read_replies_aloud}`.
    func setReadRepliesAloud(_ on: Bool) async throws
    /// `POST /api/settings {espeak_path}`: the absolute path of espeak-ng, or empty for off. The core refuses a relative path.
    func setEspeakPath(_ path: String) async throws

    // Agent Link
    /// `POST /api/settings {agent_link}`: the switch behind the camera, the microphone and speaking first. Turning it off
    /// also makes the core delete the face and voice templates. The core refuses it while an agent uses the cloned voice.
    func setAgentLink(_ on: Bool) async throws
    /// `POST /api/settings {urgent_senders}`: the addresses smart triage treats as urgent. The core refuses one that isn't an address.
    func setUrgentSenders(_ addresses: [String]) async throws
    /// `POST /api/presence`: what the camera saw, as a face count. `faceScore` and `enrollmentVersion` stay nil until the Mac can
    /// tell whose face it is. Throws `CoreError.failed` when Agent Link is off in the core (409).
    func postPresence(faces: Int, faceScore: Double?, enrollmentVersion: String?) async throws
    /// `POST /api/link/pause`: Pause lives in the app. This tells the core to speak nothing first and to refuse hands-free input.
    func setLinkPaused(_ paused: Bool) async throws
    /// `POST /api/organism/runs/{id}/pause` or `/resume`. The bar moves first; this tells the core.
    func setOrganismPaused(_ id: String, _ paused: Bool) async throws
    /// `POST /api/link/mute`: "Not now". Mutes spoken alerts for `minutes` (0 clears). Returns when the mute ends, as wall-clock
    /// milliseconds since 1970, or nil once cleared.
    @discardableResult
    func muteSpokenAlerts(minutes: Int) async throws -> Int64?

    // Agent Link identity (agent-link.md §7, §8)
    /// `GET /api/link/enrollment`: the owner's templates and thresholds, or nil before enrollment. `trustVerifiedVoice` is the
    /// core's `link_owner_verdict`.
    func linkEnrollment() async throws -> (enrollment: LinkEnrollment?, trustVerifiedVoice: Bool)
    /// `POST /api/link/enrollment`: the averaged templates. Returns the enrollment version evidence must carry.
    func enroll(face: [Float], voice: [Float], pins: IdentityModelPins) async throws -> String
    /// `DELETE /api/link/enrollment`: "Delete my face and voice data".
    func deleteEnrollment() async throws
    /// `POST /api/settings {link_owner_verdict}`: "Trust my verified voice".
    func setTrustVerifiedVoice(_ on: Bool) async throws
    /// `POST /api/voice/look/{id}`: the one JPEG a `look_request` asked for. Throws for an expired or used id.
    func postLookFrame(id: String, jpeg: Data) async throws

    // MARK: Browser handoff and saved logins

    /// `GET /api/browser/waiting`: the run waiting for the owner in the browser, if one is.
    func browserWaiting() async throws -> BrowserWaiting?
    /// `POST /api/browser/release`: "Hand back to Heron". It approves nothing and clears no taint.
    func handBrowserBack() async throws
    /// `POST /api/browser/forget`: clear one site's cookies and data in Heron's browser. Returns the cookies removed.
    @discardableResult
    func forgetBrowserSite(_ site: String) async throws -> Int
    /// `GET /api/logins`.
    func savedLogins() async throws -> [SavedLogin]
    /// `POST /api/logins`: add or replace by id. Returns the list as it is now.
    func saveLogin(_ login: SavedLogin) async throws -> [SavedLogin]
    /// `DELETE /api/logins/{id}`. Returns the list as it is now.
    func deleteLogin(id: String) async throws -> [SavedLogin]
}

/// The `session` event that starts a run.
public struct ChatStart: Sendable, Equatable {
    public var sessionID: String
    public var runID: String
    public init(sessionID: String, runID: String) {
        self.sessionID = sessionID
        self.runID = runID
    }
}

public extension CoreClientProtocol {
    func habits() async throws -> [HabitProposal] { [] }
    func answerHabit(_ proposal: HabitProposal, _ answer: HabitAnswer) async throws -> Int? { throw CoreError.notFound }

    func evolution(_ request: EvolutionRequest) async throws -> Data {
        throw CoreError.failed("This client does not support evolution.")
    }

    func modelTrial(_ request: ModelTrialRequest) async throws -> Data {
        throw CoreError.failed("Model comparisons need a connected Mac core.")
    }

    func debugger(_ request: DebuggerRequest) async throws -> Data {
        throw CoreError.failed("This client does not support the agent debugger.")
    }

    // A client that doesn't know the browser handoff or saved logins: nobody is waiting, and there are none.
    func browserWaiting() async throws -> BrowserWaiting? { nil }
    func handBrowserBack() async throws {}
    @discardableResult
    func forgetBrowserSite(_ site: String) async throws -> Int { throw CoreError.failed("This client does not support forgetting a site.") }
    func savedLogins() async throws -> [SavedLogin] { [] }
    func saveLogin(_ login: SavedLogin) async throws -> [SavedLogin] { throw CoreError.failed("This client does not support saved logins.") }
    func deleteLogin(id: String) async throws -> [SavedLogin] { throw CoreError.failed("This client does not support saved logins.") }

    /// The owner's conversations, without the ones a schedule made.
    func paidText(_ request: PaidTextRequest) async throws -> Data {
        throw CoreError.failed("This client cannot submit paid text requests.")
    }

    func sessions() async throws -> [SessionSummary] { try await sessions(includeScheduled: false) }

    /// A memory the owner writes themselves.
    func addMemory(content: String, kind: String) async throws -> Int { try await addMemory(content: content, kind: kind, source: "user", confirmed: true) }

    /// A message with no composer chip: the core keeps the thread's agent.
    func sendMessage(sessionID: String?, message: String, title: String?) async throws -> ChatStart {
        try await sendMessage(sessionID: sessionID, message: message, title: title, agent: nil, attachments: [])
    }

    /// A message with nothing attached.
    func sendMessage(sessionID: String?, message: String, title: String?, agent: String?) async throws -> ChatStart {
        try await sendMessage(sessionID: sessionID, message: message, title: title, agent: agent, attachments: [])
    }

    /// Edit instructions and the ceiling and leave the voice and the model as they are.
    func editAgent(id: String, instructions: String, ceiling: PermissionMode) async throws -> NamedAgent {
        try await editAgent(id: id, instructions: instructions, ceiling: ceiling, voice: nil, model: nil)
    }

    /// An edit that leaves the agent on the model account it has, and who it is.
    func editAgent(id: String, instructions: String, ceiling: PermissionMode, voice: AgentVoice?, model: String?) async throws -> NamedAgent {
        try await editAgent(id: id, instructions: instructions, ceiling: ceiling, voice: voice, model: model, account: nil, identity: nil)
    }

    func addAgent(name: String, instructions: String?, modeCeiling: PermissionMode?, identity: AgentIdentity?, look: AgentLook?) async throws -> NamedAgent {
        try await addAgent(name: name, instructions: instructions, modeCeiling: modeCeiling, identity: identity, look: look, starter: nil)
    }

    func agentStarters() async throws -> [AgentStarter] { [] }

    func agentDesk(_ request: AgentDeskRequest) async throws -> Data {
        throw CoreError.failed("This client can't do that with agents.")
    }

    func office(_ request: OfficeRequest) async throws -> Data {
        throw CoreError.failed("This client does not have an office.")
    }

    func lake(_ request: LakeRequest) async throws -> LakeDay {
        throw CoreError.failed("This client does not have a lake.")
    }

    func recap(_ request: RecapRequest) async throws -> Data {
        throw CoreError.failed("This client keeps no recap.")
    }

    func setSpending(_ change: SpendingChange) async throws -> UsageReport {
        throw CoreError.failed("This client does not keep spending limits.")
    }

    func teams(_ request: TeamRequest) async throws -> Data {
        throw CoreError.failed("This client does not support bot teams.")
    }

    func sendWhileBusy(sessionID: String, message: String, when: WaitingMessage.When) async throws -> BusySend { throw CoreError.sessionBusy }
    func releaseWaiting(sessionID: String, id: String, when: WaitingMessage.When) async throws { throw CoreError.notFound }
    func removeWaiting(sessionID: String, id: String) async throws -> String { throw CoreError.notFound }

    func passwords(_ request: PasswordRequest) async throws -> Data {
        throw CoreError.failed("This client does not support saved passwords.")
    }

    func livePracticeChannel() async throws -> LivePracticeChannel {
        throw CoreError.failed("Live rehearsal is unavailable in this client.")
    }

    func practice(_ request: PracticeRequest) async throws -> Data {
        throw CoreError.failed("This computer doesn’t have Practice Room yet.")
    }

    func calls(_ request: CallRequest) async throws -> Data {
        throw CoreError.failed("This client does not support video calls.")
    }

    func artifacts(_ request: ArtifactRequest) async throws -> Data {
        throw CoreError.failed("This client keeps no artifacts.")
    }

    func refreshOAuth(provider: OAuthProviderID, accountID: String) async throws { throw CoreError.failed("Account refresh unavailable.") }
    func addSlackTask(title: String, permalink: String) async throws -> Int { throw CoreError.failed("Slack message unavailable.") }
    func slackTaskLink(id: Int) async throws -> URL { throw CoreError.failed("Slack message unavailable.") }

    func standIn(_ request: StandInRequest) async throws -> Data {
        throw CoreError.failed("This client does not guess answers.")
    }

    func followUps(_ request: FollowUpRequest) async throws -> Data {
        throw CoreError.failed("This client does not keep follow-ups.")
    }

    func bills(_ request: BillRequest) async throws -> Data {
        throw CoreError.failed("This client does not keep bills.")
    }

    func crypto(_ request: CryptoRequest) async throws -> Data {
        throw CoreError.failed("This client has no crypto accounts.")
    }

    func inherit(_ request: InheritRequest) async throws -> Data {
        throw CoreError.failed("This client can't read sessions from other AI tools.")
    }

    func shared(_ request: SharedRequest) async throws -> Data {
        throw CoreError.failed("This client has no jobs.")
    }
    func show(_ request: ShowRequest) async throws -> Data {
        throw CoreError.failed("This client can't be shown a task.")
    }

    func copies(_ request: CopyRequest) async throws -> Data {
        throw CoreError.failed("This client does not support project copies.")
    }

    func work(_ request: WorkRequest) async throws -> Data {
        throw CoreError.failed("This client can't choose who leads the work.")
    }

    func changes(_ request: ChangeRequest) async throws -> Data {
        throw CoreError.failed("This client can't list what Heron changed.")
    }

    func moveBackup(_ request: MoveBackupRequest) async throws -> Data {
        throw CoreError.failed("This client does not support backups.")
    }

    func crashReports(_ request: CrashReportRequest) async throws -> Data {
        throw CoreError.failed("This client does not support crash reports.")
    }

    func phones(_ request: PhoneRequest) async throws -> Data {
        throw CoreError.failed("This client can't pair phones.")
    }
    func incomingCalls(_ request: IncomingCallRequest) async throws -> Data {
        throw CoreError.failed("This client can't be called.")
    }
}

public extension CoreClientProtocol {
    func speak(text: String, agent: String?) async throws -> AsyncThrowingStream<Data, Error> {
        try await speak(text: text, agent: agent, voice: nil)
    }
}
