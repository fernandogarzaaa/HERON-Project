import Foundation
import HeronInspector
import Observation
import HeronAvatar
import HeronCore
import HeronPlaces
import HeronPractice

public enum Destination: String, CaseIterable, Sendable, Identifiable, Hashable {
    case today, chat, projects, artifacts, inbox, memory, tasks, schedules, followUps, bills, activity, agents, office, sessions, shown, jobs, runs, evolution, debugger, calls, practice, plugins, passwords
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .sessions: "AI sessions"
        case .shown: "Show Heron"
        case .followUps: "Follow-ups"
        case .debugger: "Debugger"
        default: rawValue.capitalized
        }
    }
    public var symbol: String {
        switch self {
        case .today: "sun.max"
        case .chat: "bubble.left"
        case .projects: "folder"
        case .artifacts: "square.on.square"
        case .inbox: "tray"
        case .memory: "brain"
        case .tasks: "checklist"
        case .schedules: "clock"
        case .followUps: "arrow.left.arrow.right"
        case .bills: "creditcard"
        case .activity: "list.bullet.rectangle"
        case .agents: "person.2"
        case .office: "building.2"
        case .sessions: "rectangle.stack"
        case .shown: "hand.point.up.left"
        case .jobs: "briefcase"
        case .runs: "list.bullet.indent"
        case .evolution: "arrow.triangle.2.circlepath"
        case .debugger: "ladybug"
        case .calls: "video"
        case .practice: "person.wave.2"
        case .passwords: "key"
        case .plugins: "puzzlepiece.extension"
        }
    }
    /// The sidebar's two groups, in the order of `allCases`, so the ⌘ digits still count down the sidebar.
    public static let everyday: [Destination] = [.today, .chat, .projects, .artifacts, .inbox, .memory, .tasks, .schedules, .followUps, .bills]
    public static let behindTheScenes: [Destination] = allCases.filter { !everyday.contains($0) }
    /// The sidebar's headings. Together they hold every page once, in the order of `allCases`.
    public enum Group: String, CaseIterable, Identifiable, Sendable {
        case main, track, team, automation, tools
        public var id: String { rawValue }
        public var pages: [Destination] {
            switch self {
            case .main: [.today, .chat, .projects, .artifacts, .inbox, .memory]
            case .track: [.tasks, .schedules, .followUps, .bills]
            case .team: [.activity, .agents, .office, .sessions, .shown]
            case .automation: [.jobs, .runs, .evolution, .debugger]
            case .tools: [.calls, .practice, .plugins, .passwords]
            }
        }
        /// The first group has no heading and never folds.
        public func title(agent: String) -> String? {
            switch self {
            case .main: nil
            case .track: "Keeping track"
            case .team: "\(agent)'s team"
            case .automation: "Automation"
            case .tools: "Tools"
            }
        }
        /// Folded until the owner opens it: the pages most people open least.
        public var startsFolded: Bool { self == .automation || self == .tools }
        /// What `folded` holds before the owner has folded or opened anything.
        public static let foldedAtFirst = allCases.filter(\.startsFolded).map(\.rawValue).joined(separator: ",")

        /// The rows to show. A folded group still shows the page that is open, so the sidebar always says where you are.
        public func rows(folded: String, selection: Destination) -> [Destination] {
            guard title(agent: "") != nil, Self.isFolded(self, in: folded) else { return pages }
            return pages.filter { $0 == selection }
        }
        public static func isFolded(_ group: Group, in folded: String) -> Bool {
            folded.split(separator: ",").contains(Substring(group.rawValue))
        }
        /// `folded` with this group folded or opened.
        public static func toggled(_ group: Group, in folded: String) -> String {
            var names = folded.split(separator: ",").map(String.init)
            if let at = names.firstIndex(of: group.rawValue) { names.remove(at: at) } else { names.append(group.rawValue) }
            return names.joined(separator: ",")
        }
    }
    /// Pages reached from the sidebar and the Go menu only.
    private static let unnumbered: Set<Destination> = [.projects, .artifacts, .followUps, .bills, .office, .sessions, .shown, .jobs, .evolution, .debugger, .calls, .practice, .plugins, .passwords]
    /// ⌘1 to ⌘9 for nine of the pages.
    public var shortcutDigit: Int? {
        guard !Self.unnumbered.contains(self) else { return nil }
        let numbered = Self.allCases.filter { !Self.unnumbered.contains($0) }
        return (numbered.firstIndex(of: self) ?? 0) + 1
    }
}

/// What `CoreProcess` (U4b) reports. U4a only renders it.
public enum CoreStatus: Equatable, Sendable {
    case starting, running
    /// The core is alive but slow to start, probably backing up and migrating the data after an update: shows "Starting Heron… (this can take a while after an update)".
    case upgrading
    /// The core exited once and was restarted: shows a dismissable banner.
    case restarted
    /// The core stopped twice within a minute: shows the "Heron's core stopped" card.
    case stopped(details: String)
}

/// The app's root model: the client, the nine screen stores (plus Inbox), preferences, the avatar and
/// navigation. It consumes the event stream and routes each event to the stores.
@MainActor
@Observable
public final class AppModel {
    public let client: any CoreClientProtocol
    /// Opens pages and System Settings panes. The default only records; the app target gives it `NSWorkspace`.
    public let urlOpener: URLOpener
    public let preferences: DisplayPreferences
    public let avatar: AvatarModel
    /// Feeds the project picker. Sheets take their own from `makeIntelligenceStore()`.
    public let intelligence: IntelligenceStore
    public let chat: ChatStore
    public let approvals: ApprovalsStore
    public let inbox: InboxStore
    public let today: TodayStore
    public let memory: MemoryStore
    public let tasks: TasksStore
    public let schedules: SchedulesStore
    public let activity: ActivityStore
    /// What Heron changed, with Undo.
    public let changes: ChangesStore
    /// Whether Heron looks for work to offer, and from what.
    public let offers: OffersStore
    /// App exclusions for Quick Heron and Show Heron, and any earlier visits.
    public let watch: WatchStore
    /// Offers approved without leaving the screen, newest first, so their conversations can be opened.
    public private(set) var startedOffers: [StartedOffer] = []
    public let agents: AgentsStore
    public let teams: TeamsStore
    /// Several AIs on one question.
    public let opinions: OpinionStore
    /// The Agents page: the box that starts work, profiles and the agents put away.
    public let desk: AgentDeskStore
    /// The logins Heron signs in to websites with.
    public let passwords: PasswordsStore
    /// Agents in video calls.
    public let calls: CallsStore
    /// What the bots made and keep.
    public let artifacts: ArtifactsStore
    /// Projects: the page that puts chats, results and other tools' sessions in one place.
    public let projects: ProjectsStore
    /// Who owes what, from calls and mail.
    public let followUps: FollowUpsStore
    public let standIn: StandInStore
    /// Bills and subscriptions, from mail.
    public let bills: BillsStore
    public let office: OfficeStore
    public let lake: LakeStore
    /// "While you were away", and the year in numbers.
    public let recap: RecapStore
    /// How Heron and the agents look.
    public let looks: LooksStore
    /// Sessions other AI tools left unfinished on this Mac.
    public let inherit: InheritStore
    /// Tasks the owner shows Heron once.
    public let show: ShowStore
    /// Ready-made jobs, and jobs and bots as files.
    public let jobs: JobsStore
    /// Conversations with their own copy of a project.
    public let copies: CopiesStore
    /// Settings › General › Move to another Mac.
    public let moveBackup: MoveBackupStore
    /// Settings › General › Crash reports.
    public let crashReports: CrashReportsStore
    public let phones: PhonesStore
    /// Settings › Phone: Heron's bot in Telegram.
    public let telegram: TelegramStore
    /// Settings › Model and the first-run guide: models that run on this Mac.
    public let localModels: LocalModelsStore
    /// Settings › General: what Heron says without being asked.
    public let headsUps: HeadsUpsStore
    /// Calls from Heron to the owner.
    public let incoming: IncomingCallStore
    /// "Always ask" rules, opened from the Activity screen.
    public let askRules: AskRulesStore
    /// The Memory screen's review sheet.
    public let memoryReview: MemoryReviewStore
    /// The Schedules screen's recipe sheet.
    public let recipes: RecipesStore
    /// Connected apps and plugins.
    public let plugins: PluginsStore
    public let runs: RunsStore
    /// Self-evolution: sensed limitations, owner-accepted upgrades, and the Memory & Evolution studio.
    public let evolution: EvolutionStore
    /// Heron's own code, and the changes it is making to itself.
    public let ownCode: OwnCodeStore
    /// Agent-run traces, OTel export, and stored evals. These routes stay on this Mac.
    public let debugger: DebuggerStore
    /// Persistent-run continuity: context pressure, handoffs, and the feedback loop.
    public let organism: OrganismStore
    /// The panel a shortcut opens over any app.
    public let quick: QuickStore
    public let voice: VoiceStore
    /// A voice call with an agent.
    public let call: CallStore
    public let practice: PracticeStore
    /// Heron's voice: what is said aloud, and the one place that stops it.
    public let audio: AudioOut
    /// Agent Link: the switch, Pause, "Not now", presence and hands-free listening, and the alerts Heron says on its own.
    public let link: AgentLinkStore
    public let settings: SettingsStore
    /// "Keep working while I'm away" (Settings › General).
    public let keepWorking: KeepWorkingStore
    /// Settings › General › Updates. The app connects its updater when the build has one.
    public let updates = UpdatesStore()
    /// "Heron needs you in the browser": a run waiting for the owner on a CAPTCHA, a code, a passkey or a sign-in.
    public let browserHandoff: BrowserHandoffStore
    /// Settings › Permissions › Saved logins.
    public let savedLogins: SavedLoginsStore
    public let persona: PersonaStore
    public let firstRun: FirstRunStore
    public let firstJob: FirstJobStore
    /// Co-working focus timer on the Office page, kept locally when the daemon is away.
    public let focus: FocusSessionStore
    /// Last spoken or shown morning briefing, including the offline fallback.
    public var briefingNote: String?

    public var selection: Destination = .today {
        didSet {
            if oldValue == .sessions, selection != .sessions {
                inherit.focusLibraryResult(nil)
            }
            if oldValue == .practice, selection != .practice, !practice.isActive {
                practice.suspend()
            }
        }
    }
    public var settingsTab: SettingsTab = .general
    public private(set) var state: CoreState?
    public private(set) var unrestrictedCheckFailed = false
    @ObservationIgnored private var unrestrictedAlarm: Task<Void, Never>?
    @ObservationIgnored private var stateRequest = 0
    /// True until the first bootstrap says the user is onboarded.
    public private(set) var needsFirstRun = true
    /// "Find your way around" is open.
    var showsFeatureTour = false
    public var showsWayAround = false { didSet { if showsWayAround { preferences.sawWayAround = true } } }
    public private(set) var hasBootstrapped = false
    /// The core did not answer when the app opened, so whether setup is needed is not known yet.
    private var startUnread = false
    /// "Run setup again" (Settings › General): the setup steps show over the main window for someone already onboarded.
    /// The core's `onboarded` flag is not touched, so quitting mid-way leaves nothing half-reset.
    public private(set) var isRerunningSetup = false
    /// Whether the setup steps are on screen, for a first run or a re-run.
    public var showsSetup: Bool { needsFirstRun || isRerunningSetup }
    /// After an update raised the risk register's version: the notice shows again as a sheet.
    public var showsRiskNoticeSheet = false
    public var coreStatus: CoreStatus = .running {
        didSet {
            switch coreStatus {
            case .stopped, .restarted:
                practice.suspend()
                plugins.invalidate()
            case .starting: plugins.invalidate()
            case .upgrading, .running: break
            }
        }
    }
    public var dismissedAnotherHeronBanner = false
    public var dismissedRestartBanner = false
    /// Set by `CoreProcess` in U4b; the "Restart Heron's core" button calls it.
    @ObservationIgnored public var restartCore: (() -> Void)?

    @ObservationIgnored private var eventTask: Task<Void, Never>?
    /// True while events come from the core. A test that sends them itself sees each at once.
    @ObservationIgnored private var gathersWords = false
    /// Words that wait for the next time the reply is drawn, and the newest event they came with.
    @ObservationIgnored private var words: (event: CoreEvent, text: String)?
    @ObservationIgnored private var wordsShown: ContinuousClock.Instant?
    @ObservationIgnored private var wordsTask: Task<Void, Never>?
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let notifier: (any NotificationPosting)?
    @ObservationIgnored private(set) var questions: QuestionNotices?
    /// Whether Heron's window is in front of the owner. The app says so; without it nothing is told that may be on screen.
    @ObservationIgnored public var ownerSeesHeron: @MainActor () -> Bool = { true }
    /// The highest `seq` already shown as a notification, so one event never posts twice. Each core
    /// process numbers events from 1, so a `resync` (which a restart causes) starts the count over.
    @ObservationIgnored private var lastNotifiedSeq = 0
    @ObservationIgnored private var notificationGeneration = 0
    /// Runs of spoken turns, whose replies are read aloud; the replies that finished lately (a reply can end before the
    /// run it answers is known to be a spoken one); and the runs already read, so none is read twice.
    @ObservationIgnored private var spokenRuns: Set<String> = []
    @ObservationIgnored private var finishedReplies: [(runID: String, text: String)] = []
    @ObservationIgnored private var readRuns: Set<String> = []
    /// Replies as they are written, newest last: a spoken turn's reply is said sentence by sentence.
    @ObservationIgnored private var replyStreams: [(runID: String, stream: ReplyStream)] = []
    /// The last report of who is talking or listening. The next one waits for it, so they arrive in order.
    @ObservationIgnored private var voiceReport: Task<Void, Never>?
    /// What each agent is reported to be doing with sound, while it is not idle, and the task that says it again.
    @ObservationIgnored private var voiceHeld: [String: AgentVoiceState] = [:]
    @ObservationIgnored private var voiceRenewal: Task<Void, Never>?
    /// Who Talk is listening for. nil while it is closed.
    @ObservationIgnored private var listeningAgent: String?
    /// The runs among `spokenRuns` that a phrase heard at the desk started.
    @ObservationIgnored private var deskRuns: Set<String> = []

    /// - Parameters:
    ///   - audio: Heron's voice. The app builds one on the shared audio engine; tests pass one with a fake engine.
    ///   - capture: what Talk listens with. Without one, Talk listens on the same engine Heron speaks on.
    ///   - link: Agent Link. Without one, the app builds it on the real camera, microphone and lock watcher, none of which
    ///     does anything until the switch is on.
    ///   - callDesk: what a call from Heron sees of this Mac and rings with. Without one it rings without a sound.
    public init(client: any CoreClientProtocol, preferences: DisplayPreferences? = nil,
                userFirstName: String? = nil, notifier: (any NotificationPosting)? = nil, showProbe: (any ShowProbe)? = nil, quickSource: (any QuickSource)? = nil,
                audio: AudioOut? = nil, capture: (any TalkCapture)? = nil, link: AgentLinkStore? = nil,
                callDesk: (any CallDesk)? = nil, questionGrace: Duration = .seconds(3), urlOpener: URLOpener = URLOpener(), keepWorkingSystem: (any KeepWorkingSystem)? = nil,
                voiceWatcher: (any SessionWatching)? = nil, now: @escaping () -> Date = Date.init) {
        self.client = client
        self.notifier = notifier
        let preferences = preferences ?? DisplayPreferences()
        self.preferences = preferences
        self.now = now
        avatar = AvatarModel()
        intelligence = IntelligenceStore(client: client)
        chat = ChatStore(client: client)
        approvals = ApprovalsStore(client: client)
        inbox = InboxStore(client: client, approvals: approvals)
        offers = OffersStore(client: client)
        watch = WatchStore(client: client)
        let chosenName = self.preferences.ownerName
        today = TodayStore(client: client, userFirstName: userFirstName ?? (chosenName.isEmpty ? TodayStore.systemFirstName() : chosenName))
        memory = MemoryStore(client: client)
        tasks = TasksStore(client: client, now: now)
        schedules = SchedulesStore(client: client)
        activity = ActivityStore(client: client)
        changes = ChangesStore(client: client)
        agents = AgentsStore(client: client)
        teams = TeamsStore(client: client)
        opinions = OpinionStore(client: client)
        desk = AgentDeskStore(client: client, agents: agents, teams: teams)
        calls = CallsStore(client: client)
        followUps = FollowUpsStore(client: client)
        standIn = StandInStore(client: client)
        bills = BillsStore(client: client)
        let looks = LooksStore(client: client)
        self.looks = looks
        office = OfficeStore(client: client, looks: looks)
        lake = LakeStore(client: client, now: now)
        recap = RecapStore(client: client, now: now)
        artifacts = ArtifactsStore(client: client)
        projects = ProjectsStore(client: client, defaults: preferences.defaults)
        inherit = InheritStore(client: client)
        show = ShowStore(client: client, probe: showProbe)
        jobs = JobsStore(client: client)
        copies = CopiesStore(client: client)
        moveBackup = MoveBackupStore(client: client)
        crashReports = CrashReportsStore(client: client)
        phones = PhonesStore(client: client)
        telegram = TelegramStore(client: client)
        localModels = LocalModelsStore(client: client)
        headsUps = HeadsUpsStore(client: client)
        incoming = IncomingCallStore(client: client, desk: callDesk ?? OpenDesk())
        askRules = AskRulesStore(client: client)
        memoryReview = MemoryReviewStore(client: client)
        recipes = RecipesStore(client: client)
        plugins = PluginsStore(client: client, open: { urlOpener.openWithoutRecording($0) })
        runs = RunsStore(client: client)
        evolution = EvolutionStore(client: client, poster: notifier)
        ownCode = OwnCodeStore { try await client.evolution($0) }
        debugger = DebuggerStore { try await client.debugger($0) }
        organism = OrganismStore()
        quick = QuickStore(client: client, preferences: self.preferences, source: quickSource)
        // One engine for Heron's voice and for Talk: the echo canceller needs to know what is playing.
        let shared = SharedAudioEngine()
        let voiceOut = audio ?? AudioOut(client: client, engine: SystemPlaybackEngine(shared: shared), system: SystemVoiceRenderer())
        self.audio = voiceOut
        self.link = link ?? AgentLinkStore.system(client: client, audio: voiceOut, shared: shared, defaults: preferences.defaults)
        voice = VoiceStore(capture: capture ?? SystemTalkCapture(shared: shared), watcher: voiceWatcher)
        call = CallStore(voice: voice, audio: voiceOut, client: client, now: now)
        let desk = self.link
        practice = PracticeStore(voice: MacPracticeVoice(voice: voice, audio: voiceOut), now: now, availability: { [weak voice, weak call] in
            guard voice?.canRehearse == true, call?.isOn == false, call?.isConnecting == false else {
                return "End Talk or your call before practicing."
            }
            return desk.isLocked ? "Unlock this Mac before practicing." : nil
        }, activityChanged: { [weak voice] room in
            voice?.watchPracticeStart(room)
            desk.talkOpened(room.isActive)
        }, shortcut: PracticeShortcut(settings: preferences.defaults, owner: "thisMac")) { try await client.practice($0) }
        self.urlOpener = urlOpener
        settings = SettingsStore(client: client)
        keepWorking = KeepWorkingStore(client: client, system: keepWorkingSystem)
        browserHandoff = BrowserHandoffStore(client: client)
        savedLogins = SavedLoginsStore(client: client)
        passwords = PasswordsStore(client: client)
        settings.installer.openURL = { [urlOpener] in urlOpener.open($0) }
        persona = PersonaStore(client: client)
        firstRun = FirstRunStore(client: client)
        firstJob = FirstJobStore(client: client, chat: chat)
        focus = FocusSessionStore(defaults: preferences.defaults)
        focus.join(lake)
        persona.onNameChange = { [weak self] name in
            self?.agents.updateMainName(name)
            self?.applyMainName(name)
        }
        agents.onRosterChange = { [weak self] rows in
            guard let self else { return }
            if let main = rows.first(where: \.isDefault) {
                self.persona.updateMainName(main.name)
                self.applyMainName(main.name)
            }
            self.chat.keepSelection(among: rows)
        }
        watch.onForgotten = { [weak self] in await self?.inbox.loadSuggestions() }
        settings.onAwarenessRefresh = { [weak self] revision in
            await self?.offers.reconcileAwarenessRevision(revision)
        }
        offers.onSave = { [weak self] in
            guard let self, settings.awarenessStatus != nil else { return }
            await settings.refreshAwareness()
        }
        chat.startInCopy = { [weak self] words in try await self?.copies.startIfAsked(for: words) }
        quick.excluded = { [weak self] in
            guard let watch = self?.watch else { return nil }
            guard !watch.saving else { return nil }
            guard watch.error == nil, let settings = watch.settings else {
                Task { await watch.load() }
                return nil
            }
            return settings.exclude
        }
        questions = QuestionNotices(notifier: notifier, grace: questionGrace) { [weak self] request in
            guard let self else { return true }
            return self.ownerSeesHeron() || (self.quick.isShown && self.quick.chat.liveApproval?.id == request.id)
        }
        approvals.onParkedEnded = { [weak self] in self?.questions?.parkedEnded($0) }
        quick.onSent = { [weak self] in await self?.chat.loadSessions() }
        chat.onOtherApproval = { [weak self] event in self?.addToFeed(event) }
        chat.onApprovalLeft = { [weak self] request in self?.approvals.add(request) }
        organism.onFollow = { [weak self] session in
            Task {
                await self?.chat.open(id: session)
                await self?.sortLiveApprovals()
            }
        }
        organism.onCommand = { [client] command in
            switch command {
            case .pause(let id): try await client.setOrganismPaused(id, true)
            case .resume(let id): try await client.setOrganismPaused(id, false)
            }
        }
        incoming.isTalking = { [weak self] in self.map { $0.voice.microphoneIsOn || $0.voice.isPracticing || $0.call.isOn || $0.call.isConnecting || $0.practice.isActive } ?? false }
        incoming.onAnswer = { [weak self] answered in await self?.pickedUp(answered) }
        voice.practiceActive = { [weak practice] in practice?.isActive == true }
        voice.playback = voiceOut
        chat.spokenEvidence = { [weak self] phrase in await self?.link.identity.evidence(for: phrase) }
        // A Talk press or a stop command ends Heron's speech at once.
        voice.onTalkPress = { [weak voiceOut] in voiceOut?.stop() }
        voice.onLocked = { [weak self] in self?.call.screenLocked() }
        voice.onStop = { [weak self, weak voiceOut] in
            voiceOut?.stop()
            self?.call.stopHeard()
        }
        voice.onReplyStarted = { [weak self] runID in
            guard let self else { return }
            if let verdict = self.voice.lastVerdict { self.call.answering(run: runID, session: verdict.sessionID, agent: verdict.agentID) }
            self.replyIsSpoken(runID: runID)
        }
        // Hands-free listening gives the microphone to Talk while it is open, and a "not now" heard in Talk mutes alerts too.
        voice.onOpenChanged = { [weak self] open in
            guard let self, !self.voice.isPracticing else { return }
            self.link.talkOpened(open)
            self.talkOpened(open)
            // Nobody listens any more, so what is still being written is not read out either.
            if !open, self.call.isOn {
                self.call.closed()
                self.spokenRuns = self.spokenRuns.intersection(self.deskRuns)
            }
        }
        voice.onWords = { [weak self] words in self?.call.hears(words) }
        voice.onProblem = { [weak self] reason in self?.call.failed(reason) }
        voiceOut.onVoice = { [weak self] agent, isSpeaking in
            guard let self else { return }
            self.report(agent, isSpeaking ? .speaking : agent == self.listeningAgent ? .listening : .idle)
        }
        voice.onMuted = { [weak self] untilMs in self?.link.muted(untilMs: untilMs) }
        // What the desk listener hears starts runs like Talk does: its replies are read aloud, and the risk notice comes first.
        self.link.listener.onReplyStarted = { [weak self] runID, agent in
            if let agent { self?.chat.remember(agent: agent, ofRun: runID) }
            self?.replyIsSpoken(runID: runID, fromDesk: true)
        }
        self.link.listener.onRiskNotice = { [weak self] in self?.chat.requestRiskNotice() }
        voice.onUtterance = { [weak self] phrase in
            guard let self else { return }
            guard self.call.isOn else {
                await self.voice.apply(phrase.words, chat: self.chat, approvalWaiting: !self.approvals.live.isEmpty, startedAtMs: phrase.startMs)
                return
            }
            guard self.call.takes(phrase, name: self.callName, waiting: self.waitingForClick) else { return }
            if self.waitingForClick, CallWords.isAssent(phrase.words) {
                self.audio.enqueue("That one needs a click on your screen.", agent: self.call.agentID)
                return
            }
            await self.call.inOrder {
                guard self.call.isOn else { return }
                await self.voice.apply(phrase.words, chat: self.chat, approvalWaiting: !self.approvals.live.isEmpty,
                                       startedAtMs: phrase.startMs, interrupted: self.call.takeCutIn())
            }
        }
    }

    // MARK: Derived

    private func applyMainName(_ name: String) {
        firstRun.updateSavedBotName(name)
        chat.mainAgentName = name
        quick.chat.mainAgentName = name
        if state?.name != name { state?.name = name }
    }

    public var agentName: String { persona.persona?.name ?? agents.agents.first(where: \.isDefault)?.name ?? state?.name ?? "Heron" }
    public var paused: Bool { state?.paused ?? today.summary?.paused ?? false }
    /// `client.endpoint` isn't observable and is only the real endpoint once the core has answered, so the banner waits for `hasBootstrapped`.
    public var showsAnotherHeronBanner: Bool { hasBootstrapped && !client.endpoint.backgroundOwner && !dismissedAnotherHeronBanner }

    /// Items waiting for the user: live approvals (including the open conversation's), parked ones, and unread suggestions are separate.
    public var waitingCount: Int { approvals.waitingCount + (chat.liveApproval == nil ? 0 : 1) }

    /// The sidebar's one-line status: "Ready", "Working on “Collect October receipts”", "Waiting for your approval".
    public var statusLine: String {
        switch avatar.state {
        case .thinking, .speaking:
            // A scheduled job or another bot may be the one at work: the open conversation is named only when it is.
            guard let id = chat.currentSessionID, avatar.machine.workingSessions.contains(id) else { return "Working…" }
            return "Working on “\(chat.title)”"
        default: return avatar.state.statusLine
        }
    }

    /// Whether the core has answered and has a model to ask. The footer's dot is green only then.
    public var isModelConnected: Bool {
        guard let state else { return false }
        return state.modelReady != false && !state.modelDisplayName.isEmpty
    }

    /// The sidebar footer's model name: the CLI provider's short name when one is active, else the model.
    public var footerModelName: String {
        guard let state else { return "Starting…" }
        return isModelConnected ? state.modelDisplayName : "No model connected"
    }

    /// "Sandbox on · Ask first", from `/api/state`. Empty before the core has answered: a safety setting that was
    /// not read is not stated.
    public var footerLine: String {
        guard let state else { return "" }
        if state.unrestricted { return "Unrestricted · No sandbox" }
        let sandbox = state.sandboxOn ? "Sandbox on" : "Sandbox off"
        return "\(sandbox) · \(state.mode.title)"
    }

    /// "Continue with 3.0.1": accepts that version, then sends the message again. The core is asked what is installed now, because
    /// the card can be old and Settings may never have been opened. Only the version on the card is accepted.
    public func continueUntested(provider: String, version: String, reply: ChatMessage.ID? = nil) async {
        do {
            guard let found = try await client.providers().first(where: { $0.displayName == provider || $0.id == provider }) else {
                actionError = "Heron couldn't find \(provider). Check it in Settings, under Model."
                return
            }
            guard found.version == version else {
                actionError = "\(provider) is now version \(found.version ?? "unknown"), not \(version). Check it in Settings, under Model."
                return
            }
            if !found.versionAccepted { try await client.acceptProviderVersion(id: found.id, version: version) }
            actionError = nil
        } catch {
            actionError = "Heron couldn't accept \(provider) \(version). \(describe(error))"
            return
        }
        if let reply { await chat.retry(under: reply) } else { await chat.retry() }
    }

    // MARK: Start

    /// A store for one sheet, so an error or an open plan in one sheet never shows in another.
    public func makeIntelligenceStore() -> IntelligenceStore { IntelligenceStore(client: client) }

    public func bootstrap() async {
        // First, so nothing the core publishes while the screens load is missed: its scheduler runs
        // due jobs as soon as it starts, and the stream carries only events after it opens.
        startEvents()
        async let loadedPersona: Void = persona.load()
        _ = await readState()
        startUnread = state == nil
        chooseFirstScreen()
        await loadedPersona
        applyMainName(agentName)
        hasBootstrapped = true
        await loadFirstScreen()
    }

    /// Setup on a new computer, the risk notice after an update that changed it, or else the main window. The main window
    /// too while the core has not answered: it shows what happened to the core.
    private func chooseFirstScreen() {
        needsFirstRun = !(state?.onboarded ?? true)
        showsRiskNoticeSheet = !needsFirstRun && !(state?.riskNoticeAccepted ?? true)
    }

    private func loadFirstScreen() async {
        await keepWorking.load()
        if state != nil, !needsFirstRun, !showsRiskNoticeSheet, !preferences.sawWayAround { showsWayAround = true }
        if needsFirstRun {
            firstRun.greet(today.userFirstName, known: false)
            firstRun.greetBot(agentName)
            await firstRun.load()
        } else {
            await loadAll()
        }
    }

    /// Starts the setup steps again: from the risk notice, with what the core already holds.
    public func runSetupAgain() async {
        firstRun.restart()
        firstJob.reset()
        firstRun.greet(today.userFirstName, known: true)
        firstRun.greetBot(agentName)
        isRerunningSetup = true
        await firstRun.load()
        await refreshState()
        // Already accepted: the box starts ticked, and "Accept and continue" just moves on.
        firstRun.accepted = state?.riskNoticeAccepted ?? false
        await settings.reloadConnections()
    }

    /// Leaves a re-run without finishing it. A job under way goes on in its conversation.
    public func cancelSetupAgain() {
        isRerunningSetup = false
        firstRun.restart()
        firstJob.reset()
    }

    /// What Heron calls the owner, on Today too.
    public func keepOwnerName() {
        let name = firstRun.ownerName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name != today.userFirstName else { return }
        preferences.ownerName = name
        today.userFirstName = name
    }

    /// Saves the name given to the main bot in the guide, through the same setting as Settings › Heron
    /// (`POST /api/persona`), so it shows everywhere the bot's name does, on the paired iPhone too.
    /// An empty field keeps the saved name. False, with the reason in the guide, when the name was not saved.
    public func keepBotName() async -> Bool {
        if let problem = firstRun.botNameValidation {
            firstRun.noteBotNameProblem(problem)
            return false
        }
        guard let name = firstRun.botNameToSave else {
            firstRun.noteBotNameProblem(nil)
            if firstRun.botName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { firstRun.botName = firstRun.savedBotName }
            return true
        }
        do {
            let saved = try await client.setPersona(name: name, text: nil)
            guard saved.name == name else {
                firstRun.noteBotNameProblem("That name wasn't saved. Try a different name.")
                return false
            }
            firstRun.noteBotNameSaved(saved.name)
            firstRun.noteBotNameProblem(nil)
            persona.receive(saved)
            await agents.refreshRoster()
            return true
        } catch {
            firstRun.noteBotNameProblem("Couldn't save that name. \(describe(error))")
            return false
        }
    }

    /// The optional steps still open, in the guide's order.
    public var openNextSteps: [NextStep] { NextStep.allCases.filter { !isDone($0) } }

    public func isDone(_ next: NextStep) -> Bool {
        switch next {
        case .sources:
            settings.oauthProviders.contains(where: \.connected)
                || ["email", "calendar", "mail_local", "calendar_local"].contains {
                    settings.reportedConnection($0)?.connected == true
                }
        case .phone: !(phones.listing?.phones.isEmpty ?? true)
        case .look: looks.look(of: NamedAgent.defaultID).map { $0 != AgentLook() } ?? false
        case .team: agents.agents.contains { !$0.isDefault }
        }
    }

    public func finishFirstRun(opening destination: Destination = .today) async {
        guard await firstRun.finish() else { return }
        preferences.setupLeftovers = openNextSteps
        needsFirstRun = false
        isRerunningSetup = false
        selection = destination
        showsWayAround = destination == .today && !preferences.sawWayAround
        await refreshState()
        await loadAll()
        if selection == destination {
            switch destination {
            case .today, .chat, .artifacts, .inbox, .memory, .tasks, .schedules, .runs: break
            default: await load(destination)
            }
        }
    }

    public func loadAll() async {
        await refreshState()
        async let a: Void = chat.loadSessions()
        async let b: Void = today.load()
        async let c: Void = inbox.load()
        async let d: Void = memory.load()
        async let e: Void = tasks.load()
        async let f: Void = schedules.load()
        async let g: Void = agents.load()
        async let h: Void = runs.load()
        async let i: Void = offers.load()
        async let j: Void = looks.load()
        async let k: Void = artifacts.load()
        _ = await (a, b, c, d, e, f, g, h, i, j, k)
        await carryVoiceToCore()
        await settings.loadVoice()
        await link.load()
        await watch.load()
        await settings.refreshLocalCalendarIfConnected()
        await settings.refreshLocalMailIfConnected()
    }

    /// Heron's voice used to be kept in `UserDefaults`. It lives in the core's settings now, so the core speaks with it:
    /// a choice an older build stored is sent there once, and the old keys are removed only after the core took it.
    public func carryVoiceToCore() async {
        guard preferences.hasLegacyVoice else { return }
        guard let legacy = preferences.legacyVoice() else {
            // Not a voice the core accepts any more: nothing to carry.
            preferences.removeLegacyVoice()
            return
        }
        do {
            try await client.setVoice(legacy)
            preferences.removeLegacyVoice()
        } catch {
            // The core may be busy starting. The keys stay, and the next launch tries again.
        }
    }

    /// A key was just connected, or Heron already thinks with one. A key connected beside an AI app stays an extra
    /// account, and Heron goes on with the app.
    var hasWorkingKey: Bool {
        if teams.keyNote != nil { return true }
        guard let s = settings.settings else { return false }
        return ["http", "anthropic"].contains(s.provider) && s.keySource != "none"
    }

    private func readState(checkingMode: Bool = false) async -> Bool {
        stateRequest += 1
        let request = stateRequest
        let fresh = try? await client.state()
        guard request == stateRequest, !Task.isCancelled else { return false }
        guard let fresh else {
            if checkingMode || state?.unrestrictedMode?.activeUntil.map({ $0 <= now() }) == true {
                unrestrictedCheckFailed = true
            }
            return false
        }
        receiveState(fresh)
        return true
    }

    func receiveState(_ fresh: CoreState) {
        let previous = state?.unrestrictedMode?.activeUntil
        state = fresh
        settings.updateUnrestricted(fresh.unrestricted, window: fresh.unrestrictedMode)

        let end = fresh.unrestrictedMode?.activeUntil
        let delay = end?.timeIntervalSince(now())
        unrestrictedCheckFailed = delay.map { $0 <= 0 } ?? false
        guard previous != end || unrestrictedAlarm == nil else { return }
        unrestrictedAlarm?.cancel()
        unrestrictedAlarm = nil
        // A still-active reply after the deadline needs a manual retry, never a zero-delay loop.
        guard let delay, delay > 0 else { return }
        unrestrictedAlarm = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            guard !Task.isCancelled else { return }
            await self?.refreshState()
        }
    }

    public func refreshState() async {
        guard await readState() else { return }
        guard startUnread else { return }
        // The first answer of a core that was not up when the app opened.
        startUnread = false
        chooseFirstScreen()
        await loadFirstScreen()
    }

    /// The core runs, or runs again. An app that opened without it now shows what it would have shown.
    public func coreAnswers() async {
        if startUnread { await refreshState() }
        if selection == .plugins { await plugins.refreshVisible() }
    }

    public func startEvents() {
        guard eventTask == nil else { return }
        // A wait that began before this window connected has no event on the way.
        Task { [weak self] in await self?.browserHandoff.refresh() }
        let stream = client.events(since: nil)
        gathersWords = true
        eventTask = Task { [weak self] in
            for await event in stream {
                guard let self else { return }
                self.route(event)
            }
        }
    }

    public func stopEvents() {
        showWords()
        gathersWords = false
        eventTask?.cancel()
        eventTask = nil
        unrestrictedAlarm?.cancel()
        unrestrictedAlarm = nil
    }

    // MARK: Words of a reply

    /// How often a growing reply is drawn anew. Each time the whole reply is laid out again, which takes longer the longer it
    /// is, and a model can send a hundred pieces a second: drawn one by one they leave no time for anything that moves.
    nonisolated static let wordsPace: Duration = .milliseconds(50)

    /// Keeps words back for a moment when some were shown just now. The first ones show at once, and everything else that
    /// happens in a reply shows the kept ones first, so the order never changes.
    private func gathered(_ chunk: String, of event: CoreEvent) -> Bool {
        // A team's transcript and a conversation that is being read count events one by one.
        guard gathersWords, !chat.hasTeamTranscript, !chat.isHoldingEvents else { return false }
        if let kept = words {
            guard kept.event.sessionID == event.sessionID, kept.event.runID == event.runID else { return false }
            words = (event, kept.text + chunk)
            return true
        }
        let now = ContinuousClock.now
        guard let shown = wordsShown, now - shown < Self.wordsPace else {
            wordsShown = now
            return false
        }
        words = (event, chunk)
        wordsTask = Task { [weak self] in
            try? await Task.sleep(until: shown + Self.wordsPace, clock: .continuous)
            guard !Task.isCancelled else { return }
            self?.showWords()
        }
        return true
    }

    private func showWords() {
        wordsTask?.cancel()
        wordsTask = nil
        guard let kept = words else { return }
        words = nil
        wordsShown = .now
        chat.handle(CoreEvent(seq: kept.event.seq, sessionID: kept.event.sessionID, runID: kept.event.runID, kind: .text(kept.text)))
    }

    /// Sends one event to the avatar and the stores. Public so tests and U4b's replay can drive it directly.
    public func route(_ event: CoreEvent) {
        if case .memoryChanged = event.kind {
            refreshVisibleMemory()
            return
        }
        activity.observe(event)
        office.handle(event)
        lake.handle(event)
        if case .unrestrictedChanged = event.kind {
            Task { _ = await readState(checkingMode: true) }
            return
        }
        if case .officeChanged = event.kind {
            Task { await refreshOffice() }
            return
        }
        if case .notification(let title, let body, let kind, _, let suggestion, let quiet, let parked) = event.kind {
            postNotification(seq: event.seq, title: title, body: body, suggestion: suggestion, quiet: quiet, parked: parked)
            if kind == "suggestion" { Task { await inbox.loadSuggestions(); await refreshState() } }
            if kind == "connector_month", selection == .plugins { Task { await plugins.refreshVisible() } }
            return
        }
        // What the core says about the desk, and what Heron should say unasked, belong to no conversation and no avatar state.
        if case .speak(_, _, let text, let line) = event.kind {
            // Never the spoken words: a notification stays on a screen that others may see.
            if !link.speak(text, seq: event.seq), let line {
                postNotification(seq: event.seq, title: agentName, body: line, suggestion: nil)
            }
            return
        }
        if incoming.handle(event) { return }
        if case .presence(let faces, let owner) = event.kind {
            link.presenceChanged(faces: faces, owner: owner)
            return
        }
        // "Look at this": one camera frame, once, only for an id the core just made (U11).
        if case .lookRequest(let id) = event.kind {
            let identity = link.identity
            Task { await identity.lookRequested(id: id) }
            return
        }
        if case .agentVoice(let agent, let state) = event.kind {
            agents.heard(agent, state)
            return
        }
        // The browser card belongs to no conversation and no avatar state. The core also sends a notification.
        if case .browserWaiting(let waiting) = event.kind {
            browserHandoff.apply(waiting)
            return
        }
        quick.handle(event)
        organism.apply(event, openSession: chat.currentSessionID)
        avatar.handle(event)
        switch event.kind {
        case .text(let chunk): replyGrew(event.runID, by: chunk)
        // The words before a step are said while it runs.
        case .toolStart: sayStream(event.runID, flush: true)
        case .approval:
            sayStream(event.runID, flush: true)
            call.asks(run: event.runID)
        case .runEnd:
            if let run = event.runID { call.ended(run: run) }
            if selection == .inbox {
                Task {
                    guard selection == .inbox else { return }
                    await inbox.refreshHabits()
                }
            }
        case .toolEnd(_, let name, true, _) where ["create_artifact", "update_artifact"].contains(name):
            Task { await artifacts.refresh() }
        case .artifactChanged: Task { await artifacts.refresh(); await refreshVisibleProjects() }
        case .teamSaid(_, let speaker, let text):
            if settings.readRepliesAloud, !link.isLocked, event.sessionID == chat.currentSessionID { audio.enqueue(text, agent: speaker) }
        case .done(let text, _, _): replyFinished(event, text: text)
        default: break
        }
        if case .text(let chunk) = event.kind, gathered(chunk, of: event) { return }
        showWords()
        switch event.kind {
        case .approval(let request): questions?.asked(request)
        case .approvalResolved(let id, _): questions?.ended(id)
        case .approvalParked(let id, let parked): questions?.parked(id, as: parked)
        default: break
        }
        switch event.kind {
        case .approval:
            // The guide's first job is asked about in the guide.
            if selection == .chat || showsSetup, chat.isHoldingEvents || event.sessionID == chat.currentSessionID {
                // A held approval that turns out not to be this conversation's comes back through `onOtherApproval`.
                chat.handle(event)
            } else {
                addToFeed(event)
            }
        case .resync:
            lastNotifiedSeq = 0
            notificationGeneration += 1
            refreshVisibleMemory()
            link.resynchronized()
            Task { await incoming.catchUp() }
            Task { await resynchronize() }
            if settings.folderWaiting != nil { Task { await settings.checkFolder(); await refreshState() } }
            if selection == .plugins { Task { await plugins.refreshVisible() } }
            Task { await refreshOffice() }
        case .runEnd, .approvalParked:
            chat.handle(event)
            approvals.handle(event)
            Task { await refreshState(); await today.load(); await artifacts.refresh(); await refreshVisibleProjects() }
        default:
            chat.handle(event)
            approvals.handle(event)
        }
    }

    private func refreshVisibleProjects() async {
        if selection == .projects { await projects.refresh() }
    }

    private func refreshVisibleMemory() {
        let page = selection
        guard page == .memory || page == .evolution else { return }
        Task {
            guard selection == page else { return }
            if page == .memory {
                async let review: Void = memoryReview.refreshIfOpen()
                await memory.load()
                await review
            } else {
                await evolution.load()
            }
        }
    }

    private func refreshOffice() async {
        await agents.refreshRoster()
        await looks.load()
    }

    // MARK: Calls

    private var waitingForClick: Bool { chat.liveApproval != nil || !approvals.live.isEmpty }

    /// The name of the agent on the call.
    public var callName: String {
        guard call.agentID != NamedAgent.defaultID else { return agentName }
        return agents.agents.first { $0.id == call.agentID }?.name ?? agentName
    }

    /// Calls `agent`, or whoever the composer is set to. Its answers land in the conversation the core keeps for what is said.
    public func startCall(with agent: NamedAgent? = nil) async {
        guard !practice.isActive else { return }
        if let agent { chat.select(agent) }
        if agents.agents.isEmpty { await agents.load() }
        if settings.voiceListing == nil { await settings.loadVoice() }
        if looks.look(of: chat.selectedAgentID) == nil { await looks.load() }
        let id = chat.selectedAgentID
        guard !practice.isActive else { return }
        await call.start(agent: id, name: id == NamedAgent.defaultID ? agentName : chat.selectedAgentName)
    }

    /// The owner took a call from Heron: the agent that called speaks first.
    private func pickedUp(_ answered: AnsweredCall) async {
        if agents.agents.isEmpty { await agents.load() }
        let agent = agents.agents.first { $0.id == answered.agent }
        if let agent { chat.select(agent) }
        if settings.voiceListing == nil { await settings.loadVoice() }
        if looks.look(of: answered.agent) == nil { await looks.load() }
        guard !practice.isActive else { return }
        await call.start(agent: agent?.id ?? NamedAgent.defaultID, name: agent?.name ?? agentName, opening: answered.text.isEmpty ? nil : answered.text)
    }

    /// How the agent on the call looks. nil for one that has no 3D character.
    var callLook: AgentLook? { looks.look(of: call.agentID) ?? (call.agentID == NamedAgent.defaultID ? looks.shown.heron : nil) }

    /// The voice the agent on the call speaks with.
    public var callVoice: AgentVoice {
        agents.agents.first { $0.id == call.agentID && !$0.isDefault }?.voice ?? settings.voice
    }

    /// Gives the agent on the call another voice, from its next words on.
    public func setCallVoice(_ voice: AgentVoice) async {
        if call.agentID == NamedAgent.defaultID {
            await settings.setVoice(voice)
            if let error = settings.voiceError { return call.failed(error) }
        } else if let reason = await agents.setVoice(voice, of: call.agentID) {
            return call.failed(reason)
        }
        await audio.preview(agentName: callName, agent: call.agentID)
    }

    // MARK: Speech

    /// A spoken turn started a run: its reply is read aloud, whichever conversation it lands in. `fromDesk` is a hands-free
    /// phrase heard at the desk, which Pause, a locked screen and switching Agent Link off all silence (agent-link.md §5).
    public func replyIsSpoken(runID: String, fromDesk: Bool = false) {
        guard !voice.isPracticing else { return }
        // The owner has moved on: what is still being said about the last question ends.
        if audio.isSpeaking { audio.stop() }
        spokenRuns.insert(runID)
        if listeningAgent != nil, let agent = chat.agent(ofRun: runID) { listen(for: agent) }
        if fromDesk {
            deskRuns.insert(runID)
            if deskRuns.count > 64 { deskRuns = [runID] }
        }
        if let done = finishedReplies.first(where: { $0.runID == runID }) {
            finishReading(runID: runID, text: done.text)
        } else {
            sayStream(runID)
        }
    }

    private func replyGrew(_ runID: String?, by chunk: String) {
        guard let runID, !runID.isEmpty, !readRuns.contains(runID) else { return }
        if let index = replyStreams.lastIndex(where: { $0.runID == runID }) {
            replyStreams[index].stream.add(chunk)
        } else {
            var stream = ReplyStream()
            stream.add(chunk)
            replyStreams.append((runID: runID, stream: stream))
            if replyStreams.count > 8 { replyStreams.removeFirst() }
        }
        sayStream(runID)
    }

    /// Says what has been written of a spoken turn's reply so far, up to its last whole sentence, or all of it.
    private func sayStream(_ runID: String?, flush: Bool = false) {
        guard let runID, spokenRuns.contains(runID), !readRuns.contains(runID), mayRead(runID: runID),
              let index = replyStreams.lastIndex(where: { $0.runID == runID }) else { return }
        // "Stop" is for the whole reply, also for what is not written yet.
        if let before = replyStreams[index].stream.stopsBefore, before != audio.stopCount { return }
        guard let piece = replyStreams[index].stream.next(flush: flush) else { return }
        if replyStreams[index].stream.stopsBefore == nil { replyStreams[index].stream.stopsBefore = audio.stopCount }
        audio.enqueue(piece, agent: chat.agent(ofRun: runID) ?? chat.selectedAgentID, ahead: true)
    }

    /// The end of a spoken turn's reply: the rest of what was being said, or all of it when it came in one piece.
    private func finishReading(runID: String, text: String) {
        guard replyStreams.contains(where: { $0.runID == runID && $0.stream.hasText }) else {
            read(runID: runID, text: text)
            return
        }
        sayStream(runID, flush: true)
        replyStreams.removeAll { $0.runID == runID }
        markRead(runID)
    }

    private func markRead(_ runID: String) {
        if readRuns.count > 64 { readRuns = [] }
        readRuns.insert(runID)
        spokenRuns.remove(runID)
        deskRuns.remove(runID)
    }

    // MARK: Who is talking

    private func talkOpened(_ open: Bool) {
        if open {
            listen(for: chat.selectedAgentID)
        } else if let agent = listeningAgent {
            listeningAgent = nil
            report(agent, .idle)
        }
    }

    private func listen(for agent: String) {
        guard listeningAgent != agent else { return }
        if let last = listeningAgent { report(last, .idle) }
        listeningAgent = agent
        report(agent, .listening)
    }

    /// Tells the core, which tells every window and the office.
    private func report(_ agent: String, _ state: AgentVoiceState) {
        voiceHeld[agent] = state == .idle ? nil : state
        tell(agent, state)
        if voiceHeld.isEmpty {
            voiceRenewal?.cancel()
            voiceRenewal = nil
        } else if voiceRenewal == nil {
            // The core drops a report after about half a minute, in case this app quit without a word.
            voiceRenewal = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(10))
                    guard !Task.isCancelled, let self else { return }
                    for (agent, state) in self.voiceHeld { self.tell(agent, state) }
                }
            }
        }
    }

    private func tell(_ agent: String, _ state: AgentVoiceState) {
        let previous = voiceReport
        voiceReport = Task { [client] in
            await previous?.value
            try? await client.reportVoice(agent: agent, state: state)
        }
    }

    /// A reply is complete. It is read aloud when a spoken turn asked for it, or when the owner turned on "Read replies
    /// aloud" and it belongs to the conversation that is open. Replies of conversations nobody is looking at (a Talk
    /// session, a scheduled job) are not read unless the owner spoke them.
    private func replyFinished(_ event: CoreEvent, text: String) {
        guard let runID = event.runID, !runID.isEmpty, !text.isEmpty else { return }
        finishedReplies.append((runID: runID, text: text))
        if finishedReplies.count > 8 { finishedReplies.removeFirst(finishedReplies.count - 8) }
        if spokenRuns.contains(runID) {
            finishReading(runID: runID, text: text)
        } else if settings.readRepliesAloud, let session = event.sessionID, session == chat.currentSessionID {
            read(runID: runID, text: text)
        }
    }

    /// Whether Agent Link's controls let this reply be spoken now (agent-link.md §5, "Controls"). A locked screen answers
    /// nothing. While Agent Link is paused or off, only what the owner said to Talk is answered: a phrase heard at the desk
    /// is dropped, as it may have been heard before the owner paused it.
    private func mayRead(runID: String) -> Bool {
        if link.isLocked || voice.isPracticing { return false }
        guard deskRuns.contains(runID) else { return true }
        return link.isOn && !link.isPaused
    }

    private func read(runID: String, text: String) {
        guard mayRead(runID: runID) else {
            spokenRuns.remove(runID)
            deskRuns.remove(runID)
            return
        }
        guard !readRuns.contains(runID) else { return }
        markRead(runID)
        audio.enqueue(text, agent: chat.agent(ofRun: runID) ?? chat.selectedAgentID)
    }

    /// A notification is not part of any conversation, so it skips the avatar and the stores.
    private func postNotification(seq: Int, title: String, body: String, suggestion: Int?, quiet: Bool = false, parked: Int? = nil) {
        if seq > 0 {
            guard seq > lastNotifiedSeq else { return }
            lastNotifiedSeq = seq
        }
        // A waiting step keeps one notification, however often its job asks, and loses it when it is answered.
        let question = parked.map(QuestionNotices.parkedQuestion)
        let identifier = question.map(QuestionNotices.identifier) ?? "heron.notification.\(notificationGeneration).\(seq)"
        notifier?.post(OwnerNote(title: title, body: body, identifier: identifier, suggestion: suggestion, question: question, quiet: quiet))
    }

    private func addToFeed(_ event: CoreEvent) {
        guard case .approval(var request) = event.kind else { return }
        request.sessionID = request.sessionID ?? event.sessionID
        approvals.add(request)
    }

    /// After `resync`: reloads the open conversation and the parked approvals, then the approvals runs are
    /// waiting on now, since the events that announced them are not replayed.
    public func resynchronize() async {
        if let id = chat.openOrOpeningID { await chat.open(id: id) }
        await approvals.load()
        await sortLiveApprovals()
        if quick.chat.currentSessionID != nil { await quick.resynchronize(live: try? await client.liveApprovals()) }
        await rebuildAvatar()
    }

    /// The avatar follows events, and a resync skips some: it is set again from what is going on now. The office
    /// answer names the conversations the core is working in, also scheduled jobs and other bots.
    private func rebuildAvatar() async {
        let rebuild = avatar.beginRebuild()
        let data = try? await client.office(.now)
        let office = data.flatMap { try? JSONDecoder().decode(OfficeNow.self, from: $0) }
        let approvals = try? await client.liveApprovals()
        var running: Set<String>?
        if let office {
            let busy: Set<OfficeNow.State> = [.working, .talking, .thinking, .listening]
            var sessions = Set(office.agents.filter { busy.contains($0.state) }.compactMap(\.sessionID))
            // The office shows one thing per agent, so the open conversation speaks for itself.
            if chat.isRunning, let id = chat.currentSessionID { sessions.insert(id) }
            running = sessions
        }
        avatar.finishRebuild(rebuild, running: running, approvals: approvals)
    }

    /// Shows what the open conversation waits on as its sheet, and the rest in the feed.
    @discardableResult
    private func sortLiveApprovals() async -> Int? {
        let known = questions?.live ?? []
        guard let live = try? await client.liveApprovals() else { return nil }
        questions?.catchUp(live, known: known)
        var others: [ApprovalRequest] = []
        for request in live where request.id != chat.liveApproval?.id {
            if selection == .chat, request.sessionID == chat.currentSessionID { chat.restore(liveApproval: request) } else { others.append(request) }
        }
        approvals.replaceLive(with: others)
        return live.count
    }

    // MARK: Actions

    @discardableResult
    public func requestPracticeShortcut() -> Bool {
        guard !link.isLocked, (!hasBootstrapped || !showsSetup), !showsRiskNoticeSheet, !incoming.isTalking(),
              incoming.ringing == nil, practice.requestShortcut() else { return false }
        selection = .practice
        return true
    }

    public func go(_ destination: Destination) {
        guard !practice.isActive else { return }
        selection = destination
        projects.leadsBack = nil
        Task {
            // The page itself is the cards. `openArtifact` is the way to one of them.
            if destination == .artifacts { await artifacts.close() }
            if destination == .projects { projects.close() }
            await load(destination)
        }
    }

    /// Opens the undo timeline, at one job when its run id is given.
    public func showChanges(run: String? = nil) {
        changes.run = run
        if run != nil { changes.onlyUndoable = false }
        activity.filter = .changes
        go(.activity)
    }

    public func load(_ destination: Destination) async {
        switch destination {
        case .today: await today.load()
        case .chat:
            // A request that came while another page was open waits in the feed.
            await sortLiveApprovals()
            await chat.loadSessions()
        case .projects:
            await projects.load()
            await looks.load()
            if agents.agents.isEmpty { await agents.load() }
        case .artifacts: await artifacts.refresh()
        case .inbox: await inbox.load()
        case .memory: await memory.load()
        case .tasks: await tasks.load()
        case .schedules: await schedules.load()
        case .followUps: await followUps.load()
        case .bills: await bills.load()
        case .activity: await activity.load()
        case .agents:
            await agents.load()
            await teams.load()
            await looks.load()
        case .office:
            // The page asks who is there itself. Requests that came before it opened are fetched here.
            await approvals.load()
            await sortLiveApprovals()
        case .sessions: await inherit.load()
        case .shown: await show.load()
        case .jobs: await jobs.load()
        case .runs: await runs.load()
        case .evolution:
            await ownCode.load()
            await evolution.load()
        case .debugger: await debugger.load()
        case .practice:
            if !practice.isActive { await practice.load() }
        case .calls:
            await calls.load()
            await followUps.load()
        case .passwords: await passwords.load()
        case .plugins: await plugins.load()
        }
    }

    public func newConversation() {
        guard !practice.isActive else { return }
        chat.startNewConversation()
        selection = .chat
    }

    /// Office props and the living-world bar. Every action lands on a real page or the Quick Ask panel.
    public func runOfficeProp(_ action: OfficePropAction) {
        guard !incoming.isTalking() else {
            actionError = "Finish the current conversation before using the Office."
            return
        }
        switch action {
        case .newChat:
            newConversation()
            chat.selectMainAgent()
        case .quickAsk:
            Task { await quick.open() }
        case .focusTimer:
            switch focus.phase {
            case .idle, .finished: focus.start()
            case .focusing, .breakTime: focus.pause()
            case .paused: focus.resume()
            }
            selection = .office
        case .takeBreak:
            focus.takeBreak()
            selection = .office
        case .inbox:
            selection = .inbox
            Task { await refreshOfficeInbox() }
        case .schedules:
            go(.schedules)
        case .morningBriefing:
            Task { await speakMorningBriefing() }
        case .lamp:
            break
        }
    }

    @discardableResult
    func refreshOfficeInbox() async -> String {
        let failure = "Couldn't check the Inbox. Try again."
        inbox.filter = .all
        await inbox.load()
        guard inbox.loadState == .loaded, approvals.loadState == .loaded, let live = await sortLiveApprovals() else {
            actionError = failure
            return failure
        }
        if actionError == failure { actionError = nil }
        let waiting = approvals.parked.count + live
        return waiting == 0 ? "Nothing needs your answer." : waiting == 1 ? "One thing needs your answer." : "\(waiting) things need your answer."
    }

    /// Speaks today's briefing. If the voice cannot play, the words stay on the Office page.
    @discardableResult
    public func speakMorningBriefing() async -> String {
        let busy = "Finish the current conversation before playing the briefing."
        guard !incoming.isTalking() else {
            briefingNote = busy
            return busy
        }
        selection = .office
        briefingNote = nil
        await today.load()
        let summary = today.summary
        guard today.loadState == .loaded, let summary, let live = await sortLiveApprovals() else {
            let failure = "Couldn't load your morning briefing. Try again."
            briefingNote = failure
            return failure
        }
        let briefing = MorningBriefing.compose(
            owner: preferences.ownerName.isEmpty ? today.userFirstName : preferences.ownerName,
            events: summary.events.map(\.title),
            tasks: summary.dueTasks.map(\.title),
            mail: summary.newMail,
            mailPending: !summary.mailProgress.isEmpty,
            waiting: summary.waiting + live
        )
        guard !incoming.isTalking() else {
            briefingNote = busy
            return busy
        }
        briefingNote = briefing.spoken
        await audio.speak(briefing.spoken)
        return briefing.spoken
    }

    /// "New schedule": the core creates schedules from a described request, so this opens a new
    /// conversation with a starter sentence in the composer (DESIGN-CHOICES.md).
    public func newSchedule() {
        chat.startNewConversation()
        chat.selectMainAgent()
        if chat.composer.isEmpty { chat.composer = "Every weekday at 7:30, brief me on my day." }
        selection = .chat
    }

    public func openConversation(_ id: String) async {
        guard !practice.isActive else { return }
        selection = .chat
        await chat.open(id: id)
        // What it may be waiting on: that event came before this chat was open.
        await sortLiveApprovals()
    }

    public func openArtifact(_ id: Int) async {
        projects.leadsBack = nil
        selection = .artifacts
        await artifacts.open(id)
    }

    // MARK: Projects

    public func openProject(_ id: Int) async {
        selection = .projects
        await projects.open(id)
        if looks.look(of: NamedAgent.defaultID) == nil { await looks.load() }
        if agents.agents.isEmpty { await agents.load() }
    }

    /// Opens something a project made. The reader then leads back to the project.
    public func openArtifact(_ id: Int, from project: ProjectInfo) async {
        projects.leadsBack = project
        selection = .artifacts
        await artifacts.open(id)
    }

    /// Closes what is open and goes back to the project it was opened from. Unsaved changes keep it open.
    public func backToProject() async {
        guard let project = projects.leadsBack else { return }
        await artifacts.close()
        guard artifacts.opened == nil else { return }
        await openProject(project.id)
    }

    /// Starts a new conversation in a project with the owner's words.
    public func start(_ words: String, in project: Int, with agent: NamedAgent?) async {
        newConversation()
        if let agent { chat.select(agent) } else { chat.selectMainAgent() }
        await intelligence.load()
        await chat.selectProject(project)
        // Without its project it would be another conversation than the one asked for, so the words wait in the box.
        guard chat.projectID == project, chat.projectError == nil else { chat.composer = words; return }
        await chat.send(words)
    }

    /// Writes the project's one page, or brings it up to date, in the conversation that keeps it.
    public func putTogether(_ project: Int) async {
        guard let start = await projects.together(project) else { return }
        await openConversation(start.sessionId)
        guard chat.currentSessionID == start.sessionId, !chat.isRunning else { return }
        await chat.send(start.message)
    }

    /// Needs you › Review.
    public func review(_ waiting: ProjectPage.Waiting) async {
        if let id = waiting.parked { review(parked: id) } else { await openConversation(waiting.sessionId) }
    }

    /// Opens the conversation that made it, with the start of a message. The number stands for it: its title is a bot's
    /// words, and what is in the box is sent as the owner's.
    public func askToChange(_ artifact: Artifact) async {
        if chat.sessions.contains(where: { $0.id == artifact.sessionID }) { await openConversation(artifact.sessionID) } else { newConversation() }
        if chat.composer.isEmpty { chat.composer = "Change artifact \(artifact.id): " }
    }

    /// Follow-ups › Start on it: works on it in a new conversation, or opens the one that already does.
    public func startFollowUp(_ item: FollowUp) async {
        guard let id = await followUps.start(item) else { return }
        await openConversation(id)
    }

    /// Opens a chat that has been working on its own (a team's, one in a copy).
    public func openTeam(_ id: String) async { await openConversation(id) }

    /// Unfinished sessions are ticked as a source of offers, but Heron may not look for them yet.
    public var offersNeedSessions: Bool {
        !offers.needsReload && offers.settings?.selectedSources.contains(.sessions) == true && offerSessionAccess == false
    }

    var offerSessionAccess: Bool? {
        guard inherit.error == nil else { return nil }
        switch inherit.loadState {
        case .idle: return offers.needsReload ? nil : offers.settings?.sessionsEnabled
        case .loaded: return inherit.found?.enabled
        case .loading, .failed: return nil
        }
    }

    private var offerAwareness: Bool? {
        guard settings.awarenessIssue == nil else { return nil }
        guard let status = settings.awarenessStatus else { return offers.settings?.awareness }
        return settings.awarenessIsStale(at: Date()) ? nil : status.enabled
    }

    var canShowOfferStatus: Bool {
        !offers.needsReload && (offers.settings?.usesLegacyWork != true || offerAwareness == true)
    }

    var offerSourceSummary: String? {
        offers.summary(agentName: agentName, awareness: offerAwareness, sessionsEnabled: offerSessionAccess)
    }

    /// AI sessions › Continue: goes on with the session in a new conversation and opens it.
    public func continueInherited(_ session: InheritedSession, account: String? = nil, copy: Bool = false) async {
        guard let id = await inherit.resume(session, account: account, copy: copy) else { return }
        if copy { await copies.load() }
        await openConversation(id)
    }

    /// Projects › Continue. The session is on that page, whether or not AI sessions has listed it.
    public func continueFound(_ session: InheritedSession) async {
        guard let id = await inherit.resume(session, isListed: true) else {
            if let problem = inherit.error { projects.report(problem) }
            return
        }
        await openConversation(id)
    }

    /// Show Heron › Try it while I watch: opens the conversation the practice run is in.
    public func practiseShown() async {
        guard let id = await show.practise() else { return }
        await openTeam(id)
    }

    /// The open conversation is the practice run of the steps being checked, and it has stopped.
    public var asksAboutPractice: Bool {
        selection == .chat && !chat.isRunning && chat.liveApproval == nil && show.recording?.practiceSession != nil
            && chat.currentSessionID == show.recording?.practiceSession
    }

    /// "It worked, save it", in the practice conversation or on the page. What came of it is on the page.
    public func saveShown() async {
        await show.load()
        _ = await show.save()
        selection = .shown
    }

    /// Show Heron › Do it again.
    public func repeatShown(_ task: LearnedTask, values: [String: String] = [:]) async {
        guard let id = await show.run(task, values: values) else { return }
        await openTeam(id)
    }

    /// Jobs › Start: opens the conversation the job is in. False when it did not start.
    public func startJob(_ row: SharedRow, values: [String: String], policy: JobModelPolicy? = nil) async -> Bool {
        guard let id = await jobs.run(row, values: values, policy: policy) else { return false }
        await openTeam(id)
        return true
    }

    /// Schedules › History › Open transcript. A run whose conversation was deleted has nothing to open.
    /// The transcript is read-only: a message typed here would mix into the job's history.
    public func openTranscript(of run: ScheduleRun) async {
        guard let id = run.sessionID else { return }
        selection = .chat
        await chat.open(id: id, readOnly: true)
    }

    /// Why the last Done on Today did nothing, for the row it was pressed on.
    public private(set) var dueProblem: (task: Int, text: String)?

    /// Today › Due › Done. Loads the tasks first when Tasks was never opened. False when the task is gone, already done,
    /// or the core did not save it.
    public func finishDueTask(_ id: Int) async -> Bool {
        if !tasks.tasks.contains(where: { $0.id == id }) { await tasks.load() }
        dueProblem = nil
        guard let task = tasks.tasks.first(where: { $0.id == id }) else {
            if let why = tasks.loadState.failureText { dueProblem = (id, "That task didn't change. \(why)") }
            return false
        }
        guard task.status != "done" else { return false }
        let saved = await tasks.toggle(task)
        if !saved { dueProblem = (id, tasks.actionError ?? "That task didn't change.") }
        return saved
    }

    /// What is typed on Today starts a conversation of its own. If it can't be sent, the words wait in Chat's box.
    public func ask(_ words: String) async {
        guard !practice.isActive else { return }
        newConversation()
        chat.selectMainAgent()
        await chat.send(ahead: words)
    }

    /// "Prep my day": a new conversation titled "Prep · Tue 18 Nov" that sends the D6 prompt.
    public func prepMyDay() async {
        guard !practice.isActive else { return }
        chat.startNewConversation()
        if selection != .chat { chat.selectMainAgent() }
        selection = .chat
        await chat.send(TodayStore.prepPrompt, title: TodayStore.prepTitle(now: now()))
    }

    /// An action that failed, shown as a banner until it is closed or the next try works.
    public private(set) var actionError: String?
    public func dismissActionError() { actionError = nil }

    @ObservationIgnored public var confirmResumeSharing: @MainActor () -> Bool = { false }
    @ObservationIgnored private var pauseRequest = 0

    public func setPaused(_ paused: Bool) async {
        pauseRequest += 1
        let request = pauseRequest
        do {
            if paused {
                try await client.setPaused(true)
            } else {
                let endpoint = client.endpoint
                let snapshot = try await client.awarenessStatus()
                guard request == pauseRequest, !Task.isCancelled else { return }
                guard endpoint == client.endpoint, let evidence = snapshot.evidence,
                      let revision = snapshot.settingsRevision, !revision.isEmpty,
                      abs(Date().timeIntervalSince1970 - Double(evidence.asOf)) <= 90 else {
                    actionError = "Check Awareness in Connections before resuming background work."
                    return
                }
                if evidence.paused {
                    if snapshot.enabled && evidence.reflectionEnabled && !confirmResumeSharing() { return }
                    guard request == pauseRequest, !Task.isCancelled else { return }
                    try await client.resumeBackgroundWork(expectedRevision: revision, endpoint: endpoint)
                }
            }
            guard request == pauseRequest else { return }
            actionError = nil
        } catch {
            guard request == pauseRequest else { return }
            actionError = paused ? "Heron couldn't be paused. \(describe(error))"
                : "Heron couldn't verify the resume. Check Awareness in Connections and try again."
        }
        await refreshState()
        await today.load()
    }

    public func setMode(_ mode: PermissionMode) async {
        do {
            try await client.setMode(mode)
            actionError = nil
        } catch { actionError = "The permission mode didn't change. \(describe(error))" }
        await refreshState()
        await settings.reloadSettings()
    }

    /// "Turn off", in the banner and in Settings. Turning it on is `SettingsStore.turnOnUnrestricted`, after the explanation.
    public func endUnrestricted() async {
        do {
            try await client.setUnrestricted(false)
            actionError = nil
        } catch { actionError = "Unrestricted mode is still on. \(describe(error))" }
        await refreshState()
        await settings.reloadSettings()
    }

    /// Nothing else has the owner's attention, so the recap may cover the window.
    public var recapMayOpen: Bool {
        preferences.opensRecap && hasBootstrapped && !showsSetup && !showsRiskNoticeSheet && !showsWayAround && !showsFeatureTour && !call.isOn && !call.isConnecting && !practice.isActive && incoming.ringing == nil
            && chat.liveApproval == nil && !chat.isRunning && chat.composer.isEmpty
    }

    /// "Review" in the menu bar: opens the Inbox on that item.
    public func review(parked id: Int) {
        selection = .inbox
        inbox.selection = .parked(id)
        Task { await inbox.load() }
    }

    public func review(suggestion id: Int) {
        selection = .inbox
        inbox.selection = .suggestion(id)
    }

    /// Do what a suggestion offers. `open` shows the conversation; otherwise the owner stays where they are and it is
    /// listed in `startedOffers`.
    public func approve(_ s: Suggestion, open: Bool) async {
        // A card's work starts in the conversation the core opens on approval: it already holds the card's brief, so
        // nothing is sent from here. A `direct` card only records the answer.
        if let cardClass = s.cardClass {
            let session = await inbox.answer(s, cardClass == "run" ? .approve : .accept)
            guard cardClass == "run", let session else { return }
            if open {
                await openConversation(session)
            } else {
                startedOffers.removeAll { $0.id == session }
                startedOffers.insert(StartedOffer(id: session, title: s.title), at: 0)
                if startedOffers.count > 3 { startedOffers.removeLast() }
            }
            return
        }
        // An older suggestion runs in the conversation the core opened for it, which is tainted: its prompt came from
        // what Heron noticed, not from the owner.
        guard let session = await inbox.answer(s, .accept) else { return }
        await openConversation(session)
        // Only into that conversation: if it failed to open, the prompt goes nowhere.
        guard chat.currentSessionID == session else { return }
        await chat.send(s.prompt, title: s.title)
    }

    /// The owner answered an offer from its notification.
    public func answerNotification(suggestion id: Int, _ answer: OfferNotificationAnswer) async {
        await inbox.loadSuggestions()
        guard let s = inbox.suggestions.first(where: { $0.id == id }) else {
            // Answered somewhere else, or it has expired: the Inbox shows what is left.
            if answer != .notNow { selection = .inbox }
            return
        }
        if s.isWaiting {
            if answer != .notNow { review(suggestion: id) }
            return
        }
        switch answer {
        case .approve: await approve(s, open: true)
        case .notNow: await inbox.answer(s, .snooze)
        case .show: review(suggestion: id)
        }
    }

    public func review(live request: ApprovalRequest) {
        selection = .inbox
        inbox.selection = .live(request.id)
    }

    /// The notification of a question was clicked.
    public func openQuestion(_ id: String) async {
        // The app is in front now, and both of these show the question themselves.
        guard !practice.isActive, !showsSetup else { return }
        if chat.liveApproval?.id == id { return go(.chat) }
        switch questions?.place(of: id) ?? .gone {
        case .live(let request): review(live: request)
        case .parked(let item): review(parked: item)
        case .gone:
            // Answered somewhere else: the Inbox shows what is left.
            go(.inbox)
            await approvals.load()
        }
    }

    public func openSettings(_ tab: SettingsTab) { settingsTab = tab }

    /// Accept from the sheet shown after an update raised the register's version.
    public func acceptUpdatedRiskNotice() async {
        await firstRun.accept()
        if firstRun.noticeUpdated == false && firstRun.step == .model {
            showsRiskNoticeSheet = false
            firstRun.step = .hello
            await refreshState()
        }
    }
}

/// An offer the owner approved, by its conversation's id.
public struct StartedOffer: Sendable, Equatable, Identifiable {
    public var id: String
    public var title: String
}
