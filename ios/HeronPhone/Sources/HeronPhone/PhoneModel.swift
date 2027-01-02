import Foundation
import HeronAvatar
import HeronGlance
import HeronInspector
import HeronPlaces
import HeronPractice
import HeronPush
import Observation

/// What the screens show: the paired computers, and what is going on at the chosen one.
@MainActor
@Observable
public final class PhoneModel {
    public enum Status: Equatable, Sendable { case connecting, awake, away(String), notPaired(String) }

    /// A reply as it comes in, before the computer has saved it.
    public struct Live: Equatable, Sendable { public var text = ""; public var doing: String? }

    /// One thing an agent did or is doing in a job, as the computer told it.
    public struct Step: Equatable, Sendable {
        public enum State: Equatable, Sendable { case doing, done, failed }
        public var text: String
        public var state = State.doing
        /// The computer's name for this call. Several can run at once.
        var call: String?
    }

    /// A job that has just really finished.
    public struct Catch: Equatable, Sendable {
        public var job: Finished.Job
        /// The hat its agent would like for this milestone.
        public var hat: Hat?
    }

    /// An answer to something given from the lake that was no job: a plain reply.
    public struct Reply: Equatable, Sendable { public var agent: String; public var session: String; public var text: String }

    /// An agent that can be called, for what stands outside the app's screens: Siri, the Action button and the car.
    public struct Callable: Codable, Equatable, Identifiable, Sendable {
        public var id: String
        public var name: String

        public init(id: String, name: String) { (self.id, self.name) = (id, name) }
    }

    /// What a bot just said to the others in a team's chat.
    public struct TeamSaid: Equatable, Sendable { public var session: String; public var character: String; public var text: String; var number: Int }

    /// The id of the made-up computer.
    public nonisolated static let demoID = "demo"

    public private(set) var computers: [Computer] = []
    /// The chosen computer's id. Nil before anything is paired.
    public private(set) var chosen: String? {
        didSet {
            if let oldValue, oldValue != chosen { focus?.clear() }
        }
    }
    @ObservationIgnored var focus: PhoneFocus? {
        didSet {
            focus?.publish(briefing: "", waiting: focusWaiting)
            focus?.onAct = { [weak self] in Task { await self?.shareFocus() } }
        }
    }

    /// One timer for the computer and this phone.
    private func shareFocus() async {
        guard let focus, let link else { return }
        await focus.send(over: link) { [weak self] in self?.isCurrent(link) == true }
    }

    /// Something was done with the timer on the computer.
    private func hearFocus() async {
        guard let focus, let link, let now = try? await link.today().timer, isCurrent(link) else { return }
        focus.hear(now)
    }
    @ObservationIgnored private var knowsNeeds = false
    var focusWaiting: Int { knowsNeeds && status == .awake ? needs.count : 0 }
    public private(set) var status = Status.connecting {
        didSet {
            if status == .awake {
                focus?.publish(waiting: focusWaiting)
                return
            }
            knowsNeeds = false
            if case .notPaired = status {
                focus?.clear()
            } else {
                focus?.publish(briefing: "", waiting: 0)
            }
        }
    }

    public private(set) var today = Today()
    public private(set) var workers: [Worker] = []
    /// What the Mac's office shows besides who works: the board, small talk and titles.
    public private(set) var office: OfficeNow?
    /// How the owner arranged the office. Nil until this computer has said it once.
    var officePlan: OfficePlan?
    public private(set) var conversations: [Conversation] = []
    public private(set) var needs: [Need] = [] {
        didSet {
            if status == .awake { focus?.publish(waiting: focusWaiting) }
        }
    }
    /// Jobs that really finished, counted by the computer.
    public private(set) var finished = Finished()
    /// How each agent looks, by id.
    public private(set) var looks: [String: AgentLook] = [:]
    /// Where everyone lives.
    public private(set) var place = HeronPlace()
    /// Today's lake weather, when the computer said it. Nil keeps the golden-hour fallback.
    public private(set) var lakeWeather: String?
    /// Travel, finish, and feeding for the visit stage. Kept on the phone, and on the computer when it can.
    public private(set) var visitRecord = VisitRecord()
    private var visitSession = VisitSession()
    var visitSelection: UUID { visitSession.id }
    private(set) var visitFeedTick = 0
    private(set) var visitsLocalOnly = false
    private(set) var visitRetry = VisitRetry() {
        didSet { if let chosen, oldValue != visitRetry { visitRetry.save(chosen, settings: settings) } }
    }
    var visitWardrobe: StageWardrobe { StageWardrobe(look: look(of: "heron"), finish: visitRecord.finish) }
    /// Chats of several bots. Nil from a computer too old to have them here.
    public private(set) var teams: [TeamChat]?
    public private(set) var teamSaid: TeamSaid?
    /// What each running conversation has done since the phone listens.
    public private(set) var steps: [String: [Step]] = [:]
    /// Jobs that finished while the owner could see it, for the lake to show, the oldest first.
    public private(set) var catches: [Catch] = []
    public var reply: Reply?
    /// What Heron made and keeps.
    public let pages = PagesModel()
    private(set) var practice: PracticeStore?
    private(set) var practiceUsesPhoneVoice = false
    var isPracticing: Bool { practice?.isActive == true }
    @ObservationIgnored var practiceBusy: @MainActor () -> Bool = { false }
    #if os(iOS)
    @ObservationIgnored var makePracticeAudio: @MainActor () -> any PhonePracticeAudio = { PracticeMicrophone() }
    #endif
    /// Heron and the bots of the chosen computer. Only their names are remembered, so they are known before it answers.
    public private(set) var callable = PhoneModel.onlyHeron
    /// True while unrestricted mode is on at the chosen computer.
    public private(set) var unrestricted = false
    /// When unrestricted mode ends, if the computer said so.
    public private(set) var unrestrictedUntil: Date?
    private(set) var noticeUnavailable = false
    private(set) var noticeWindow: UnrestrictedNotice.Window?
    var showsNotice: Bool { noticeUnavailable || UnrestrictedNotice.isVisible(unrestricted) }

    // A status-only read must not supersede an approval reply, or the other way around.
    private struct Reads {
        let session = UUID()
        var connected = false
        var notice, approval, needs, ringing, teams: UUID?
        var approvalCycle = UUID()
    }
    @ObservationIgnored private var reads = Reads() {
        didSet { if oldValue.session != reads.session { answering.removeAll() } }
    }
    /// The needs being answered right now.
    public private(set) var answering: Set<String> = []

    /// The open conversation. Nil is a new one.
    public private(set) var openID: String?
    public private(set) var transcript: Transcript?
    /// What was just typed, until the computer has it.
    public private(set) var sending: String?
    @ObservationIgnored private var pendingSend: UUID?
    /// Messages a computer did not answer, with the computer they went to.
    @ObservationIgnored private var unanswered: [(message: Outgoing, computer: String?, at: Date, said: Int)] = []
    public private(set) var live: [String: Live] = [:]
    /// The call that rings on this screen.
    public private(set) var ringing: Ringing?
    @ObservationIgnored private var pendingPickup: (ring: String, request: UUID)?
    @ObservationIgnored var callBusy: @MainActor () -> Bool = { false }
    var canPickUp: Bool { !usesVoices && !callBusy() }
    @ObservationIgnored private var ringsUntil: Task<Void, Never>?
    /// Every job at the chosen computer. Nil until it said so, and from one too old to say.
    @ObservationIgnored var jobsRequest = 0
    var jobs: Jobs?
    var quietHours: QuietHours?
    var quietPhase = QuietPhase.idle
    var askRules: AskRules?
    /// Why the rules could not be read, while there are none to show.
    var rulesProblem: String?
    var computerSettings: ComputerSettings?
    var computerSettingsProblem: String?
    private(set) var startersProblem: String?
    @ObservationIgnored private var officeRequest = 0
    @ObservationIgnored private var startersRequest = 0
    @ObservationIgnored private var teamWriteProblem: String?
    @ObservationIgnored var settingsRequest = 0
    /// Read-only Evolution and Memory studio from the paired computer.
    var evolutionTimeline: [EvolutionTimelineItem] = []
    var memoryTimeline: [EvolutionTimelineItem] = []
    var evolutionProposals = EvolutionProposalList()
    var evolutionRevisions: [SkillEvolutionRevision] = []
    var evolutionScorecards: [SkillEvolutionScorecard] = []
    @ObservationIgnored var evolutionExpiry: Task<Void, Never>?
    @ObservationIgnored var evolutionLoadID = UUID()
    var evolutionRefreshID = UUID()
    var evolutionLoaded = false
    var evolutionProblem: String?
    private(set) var debugger: DebuggerStore?
    /// A rule to offer, because the owner has just said no to something.
    var ruleOffer: RuleOffer?
    /// What went wrong last, for the screen to say.
    public var problem: String?

    /// When the chosen computer last said who works and what waits.
    public private(set) var heardAt: Date?
    /// The need to show first, asked for on the Watch.
    var askedFor: String?

    /// Whether this phone's signed yes counts at the chosen computer.
    public private(set) var approving = Approving.off {
        didSet { if oldValue != approving { reads.approvalCycle = UUID() } }
    }
    /// The six digits to type at the computer, while it waits for them.
    public private(set) var digits: String?
    /// The companies whose AI reads along at the chosen computer. Nil until it said so.
    private var ai: [String]?
    private var allowedAI: Set<String> = []
    /// The question whether that is all right is on screen.
    public var asksAI = false

    /// Why the paired computers can't be read yet. They are still there, so this is not a phone without a computer.
    public private(set) var unread: String?
    @ObservationIgnored private var hasRead = false
    @ObservationIgnored private let vault: any ComputerVault
    @ObservationIgnored private let signer: any Signer
    @ObservationIgnored let settings: UserDefaults
    @ObservationIgnored private let outbox: Outbox
    /// What the share sheet left here because the computer didn't answer.
    public private(set) var kept: [Outbox.Kept] = []
    /// Some of it is on its way.
    public private(set) var emptying = false
    @ObservationIgnored private var knowsFinished = false
    /// Conversations started from the lake, and who works in them.
    @ObservationIgnored private var given: [String: String] = [:]
    @ObservationIgnored private let connect: @Sendable (Computer) -> any HeronLink
    private(set) var linkSelection = UUID() {
        didSet {
            jobsRequest += 1
            jobs = nil
            quietHours = nil
            quietPhase = .idle
        }
    }
    @ObservationIgnored private var link: (any HeronLink)? {
        didSet {
            officeRequest += 1
            settingsRequest += 1
            startersRequest += 1
            // A detail screen or pending export may outlive the connection it belongs to.
            clearPractice()
            linkSelection = UUID()
            stopClone()
            if let link, !isDemo { practice = practiceStore(over: link) }
            debugger?.invalidate()
            debugger = link.map { link in
                DebuggerStore { [weak self] request in
                    guard let self else { throw CancellationError() }
                    return try await self.inspect(request, over: link)
                }
            }
        }
    }
    @ObservationIgnored private var listening: Task<Void, Never>?
    @ObservationIgnored private var fading: Task<Void, Never>?
    @ObservationIgnored private var lastSeq: Int?

    /// Where the chosen computer's notifications go through. Nil when it sends none.
    public private(set) var pushRelay: URL? {
        didSet { if oldValue != pushRelay { clearPushRoute() } }
    }
    /// This phone's push token, once the owner allowed notifications.
    public var pushToken: String? {
        didSet {
            if oldValue != pushToken { clearPushRoute() }
            Task { await enrol() }
        }
    }
    /// Whether iOS lets Heron notify. Nil until the owner was asked.
    public var mayNotify: Bool? {
        didSet {
            guard oldValue != mayNotify else { return }
            if mayNotify == true { enrolled = [] }
            hushed = []
            Task { await enrol() }
        }
    }
    /// Apple would not take this phone for notifications, for now.
    public var appleRefused = false
    /// The last try to give the computer this phone's address failed.
    private(set) var enrolFailed = false
    /// The computers that were told to send nothing here, since iOS would not show it.
    @ObservationIgnored private var hushed: Set<String> = []

    /// How notifications from the computer on screen stand.
    enum Notices: Equatable {
        /// iOS doesn't allow them.
        case off
        /// Something failed on the way. It is tried again.
        case failed
        /// The computer sends none.
        case unused
        case waiting, on
    }
    var notices: Notices {
        if mayNotify == false { return .off }
        if status == .awake, pushRelay == nil { return .unused }
        if appleRefused || enrolFailed { return .failed }
        return address == nil ? .waiting : .on
    }
    @ObservationIgnored private let pushKeys: any PushKeys
    @ObservationIgnored private let register: @Sendable (URL, String) async throws -> String
    @ObservationIgnored private let registerCard: @Sendable (URL, String, String) async throws -> String
    /// This phone's address for notifications at the relay, which vouches for the address of a card.
    private(set) var address: String?
    /// The computers that know how to notify this phone, since the app started.
    @ObservationIgnored private var enrolled: Set<String> = []
    @ObservationIgnored private var enrolling = false

    /// What agents may ask of this phone.
    public let reach: PhoneReach

    public init(vault: any ComputerVault = KeychainVault(), pushKeys: any PushKeys = KeychainPushKeys(), signer: any Signer = EnclaveSigner(), settings: UserDefaults = AppGroup.settings, outbox: Outbox = Outbox(), reach: PhoneReach? = nil,
                register: @escaping @Sendable (URL, String) async throws -> String = PushRelay.register,
                registerCard: @escaping @Sendable (URL, String, String) async throws -> String = PushRelay.registerCard, connect: @escaping @Sendable (Computer) -> any HeronLink = { ComputerLink($0) }) {
        (self.vault, self.pushKeys, self.signer, self.settings, self.outbox) = (vault, pushKeys, signer, settings, outbox)
        (self.register, self.registerCard, self.connect) = (register, registerCard, connect)
        self.reach = reach ?? .live(settings)
        try? read()
    }

    var practiceDeckOwner: String {
        guard let chosen else { return "unpaired" }
        return computers.first { $0.id == chosen }?.practiceDeckID ?? chosen
    }

    public var isDemo: Bool { chosen == Self.demoID }
    public var computerName: String { isDemo ? "Demo computer" : computers.first { $0.id == chosen }.map(label) ?? "" }
    public var busy: Bool { workers.contains(where: \.isBusy) }

    /// What went wrong, in words for the owner.
    static func describe(_ error: Error) -> String { LinkError.describe(error) }

    // MARK: Computers

    /// Read the paired computers, unless that worked before. Right after the phone starts it can't be done until the owner has unlocked it.
    private func read() throws {
        guard !hasRead else { return }
        do { computers = try vault.load() } catch {
            unread = Self.describe(error)
            throw error
        }
        (hasRead, unread) = (true, nil)
        if chosen == nil, let first = computers.first { choose(first.id) }
    }

    /// Never over a list that was not read, which would lose the computers in it.
    private func save(_ list: [Computer]) throws {
        try read()
        try vault.save(list)
    }

    public func pair(_ code: PairLink, phoneName: String) async throws {
        // First, because a code works only once.
        try read()
        try keep(try await ComputerLink.pair(code, phoneName: phoneName))
    }

    /// Save a newly paired computer and switch to it. One paired again replaces its old self.
    func keep(_ made: Computer) throws {
        try read()
        var paired = made
        let previous = computers.first { !$0.fingerprint.isEmpty && $0.fingerprint == made.fingerprint }
        paired.practiceDeckID = previous.map { $0.practiceDeckID ?? $0.id }
        let list = [paired] + computers.filter { $0.fingerprint != made.fingerprint }
        try save(list)
        for old in computers where old.fingerprint == made.fingerprint && old.id != made.id {
            // Only the old pairing's own link can end its notifications. Nothing waits for it, so pairing goes on when nobody answers.
            let before = connect(old)
            Task { try? await before.notify(at: nil) }
            pushKeys.forget(old.id)
            signer.forget(old.id)
            outbox.pageEdits(for: old.id).map(pages.letGo)
            outbox.move(from: old.id, to: made.id)
            reach.move(from: old.id, to: made.id)
        }
        computers = list
        choose(made.id)
    }

    public func choose(_ id: String) {
        if let i = computers.firstIndex(where: { $0.id == id }), i > 0 {
            var list = computers
            let selected = list.remove(at: i)
            list.insert(selected, at: 0)
            do { try save(list) } catch {
                problem = "Couldn’t switch computers. " + Self.describe(error)
                return
            }
            computers = list
        }
        pause()
        // The chosen computer goes first, because the app opens the first one next time.
        chosen = id
        (problem, computerSettingsProblem, startersProblem, teamWriteProblem) = (nil, nil, nil, nil)
        visitSession = VisitSession()
        visitRecord = VisitStore.loadRecord(computer: id, settings: settings)
        visitRetry = VisitRetry.load(id, settings: settings)
        visitsLocalOnly = id == Self.demoID
        let outfit = VisitStore.loadWardrobe(computer: id, settings: settings).look
        link = id == Self.demoID ? DemoLink(visit: visitRecord, look: outfit) : computers.first { $0.id == id }.map(connect)
        (status, today, workers, conversations, needs, answering) = (.connecting, Today(), [], [], [], [])
        lakeWeather = nil
        (office, officePlan) = (nil, TeamRoom.load(computer: id, settings: settings))
        pendingSend = nil
        (openID, transcript, sending, live, lastSeq, pushRelay) = (nil, nil, nil, [:], nil, nil)
        (finished, knowsFinished, looks, steps, catches, reply, given) = (Finished(), false, [:], [:], [], nil, [:])
        if outfit != AgentLook() { looks["heron"] = outfit }
        (teams, teamSaid) = (nil, nil)
        (approving, digits) = (.off, nil)
        pages.follow(link, edits: id == Self.demoID ? nil : outbox.pageEdits(for: id))
        (voices, chosenVoices, cloning, packs) = ([], [:], nil, nil)
        (askRules, rulesProblem, ruleOffer, computerSettings) = (nil, nil, nil, nil)
        (unrestricted, unrestrictedUntil, noticeUnavailable) = (false, nil, false)
        clearEvolutionStudio()
        ring(nil)
        (heardAt, askedFor, address, enrolFailed) = (nil, nil, nil, false)
        // Kept here too, so the place is right before the computer answers.
        place = settings.data(forKey: Self.placeKey(id)).flatMap { try? JSONDecoder().decode(HeronPlace.self, from: $0) } ?? HeronPlace()
        (ai, asksAI, allowedAI, kept) = (nil, false, Self.allowed(id, settings), [])
        callable = settings.data(forKey: Self.namesKey(id)).flatMap { try? JSONDecoder().decode([Callable].self, from: $0) } ?? Self.onlyHeron
    }

    /// Forget a computer here. The computer still lists this phone until it is removed there too.
    public func forget(_ id: String) {
        try? read()
        let left = computers.filter { $0.id != id }
        let old = computers.first { $0.id == id }.map(connect)
        if id != Self.demoID {
            do { try save(left) } catch {
                problem = Self.describe(error)
                return
            }
            computers = left
            pushKeys.forget(id)
            signer.forget(id)
            outbox.pageEdits(for: id).map(pages.letGo)
            outbox.forget(id)
            settings.removeObject(forKey: Self.aiKey(id))
            Self.forgetRules(id, in: settings)
            settings.removeObject(forKey: Self.namesKey(id))
            reach.forget(id)
            settings.removeObject(forKey: Self.placeKey(id))
            enrolled.remove(id)
            // Without this it would go on sending what this phone can no longer read.
            Task { try? await old?.notify(at: nil) }
        }
        PracticeShortcut(settings: settings, owner: id).forget()
        VisitStore.forget(computer: id, settings: settings)
        TeamRoom.forget(computer: id, settings: settings)
        settings.removeObject(forKey: VisitRetry.key(id))
        guard chosen == id else { return }
        if let next = left.first { choose(next.id); resume() } else {
            pause()
            (chosen, link, kept, callable) = (nil, nil, [], Self.onlyHeron)
            (pendingSend, sending, openID, transcript) = (nil, nil, nil, nil)
            if let problem, visitSession.issues.values.contains(problem) { self.problem = nil }
            (visitSession, visitRecord, looks) = (VisitSession(), VisitRecord(), [:])
            (visitRetry, visitsLocalOnly) = (VisitRetry(), false)
            (workers, computerSettings, computerSettingsProblem, startersProblem) = ([], nil, nil, nil)
            (office, officePlan) = (nil, nil)
            clearEvolutionStudio()
            (unrestricted, unrestrictedUntil, noticeUnavailable) = (false, nil, false)
            (approving, digits, needs) = (.off, nil, [])
            ring(nil)
            pages.follow(nil)
        }
    }

    // MARK: Staying in touch

    /// Follow the computer while the app is open.
    public func resume() { resume(foreground: false) }

    func resume(foreground: Bool) {
        try? read()
        reach.places.reread()
        // An empty list may be one that could not be made out, so it takes nothing away.
        if hasRead, !computers.isEmpty { reach.places.keep(only: Set(computers.map(\.id) + [Self.demoID])) }
        guard let link else { return }
        if foreground { focus?.publish(waiting: focusWaiting) }
        if listening != nil {
            // A call can keep the connection alive while the app is in the background.
            if foreground, status == .awake {
                Task { [weak self, session = reads.session] in
                    guard let self, session == self.reads.session else { return }
                    await self.refreshNotice()
                }
            }
            return
        }
        Task { await lookAtKept() }
        listening = Task { [weak self] in
            var wait = 1.0
            while !Task.isCancelled {
                guard let self else { return }
                if await self.follow(link) {
                    guard !Task.isCancelled, self.isCurrent(link) else { return }
                    self.practice?.suspend()
                    wait = 1
                }
                if case .notPaired = self.status { return }
                try? await Task.sleep(for: .seconds(wait))
                wait = min(wait * 2, 30)
            }
        }
    }

    /// The app is out of sight: hang up. The computer goes on working.
    public func pause() {
        reads = Reads()
        noticeWindow = nil
        fading?.cancel()
        notificationSession = UUID()
        listening?.cancel()
        listening = nil
        pendingPickup = nil
        practice?.suspend()
        reach.hangUp()
        // The relay's addresses end after some weeks, so each time the app opens a new one is sent.
        if let chosen { enrolled.remove(chosen) }
        if let link { Task { await link.rest() } }
    }

    /// Whether the computer answers within some seconds. It goes on trying after that.
    func wakes(within seconds: Double) async -> Bool {
        let end = Date.now.addingTimeInterval(seconds)
        while status != .awake, chosen != nil, Date.now < end, !Task.isCancelled {
            if case .notPaired = status { return false }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return status == .awake
    }

    public func retry() {
        pause()
        status = .connecting
        resume()
    }

    private func inspect(_ request: DebuggerRequest, over link: any HeronLink) async throws -> Data {
        guard let store = debugger, isCurrent(link) else { throw CancellationError() }
        do { return try await link.debugger(request) }
        catch LinkError.notPaired(let why) {
            if store === debugger { noLongerPaired(why) }
            throw CancellationError()
        }
    }

    private func noLongerPaired(_ why: String) {
        reads = Reads()
        (unrestricted, unrestrictedUntil, noticeUnavailable, noticeWindow) = (false, nil, false, nil)
        (approving, digits, needs) = (.off, nil, [])
        ring(nil)
        debugger?.invalidate()
        notificationSession = UUID()
        debugger = nil
        linkSelection = UUID()
        (openID, transcript, sending, pendingSend) = (nil, nil, nil, nil)
        stopClone()
        listening?.cancel()
        pendingPickup = nil
        clearPractice()
        status = .notPaired(why)
    }

    /// One connection, from hello to its end. True when the computer answered.
    private func follow(_ link: any HeronLink) async -> Bool {
        var reached = false
        reads = Reads()
        let session = reads.session
        defer { if reads.session == session { reads.connected = false } }
        do {
            let hello = try await readHello(link, for: .all)
            guard !Task.isCancelled, session == reads.session else { return true }
            reached = true
            note(hello)
            // A different computer may own the next timeout while this one loads.
            let fading = self.fading
            // Listening first, so nothing that happens while the rest loads is missed.
            let events = link.events(since: lastSeq ?? hello.eventsSince)
            let filled = await refreshLake(includingHello: false)
            guard !Task.isCancelled, session == reads.session else { return reached }
            if case .notPaired = status { return reached }
            fading?.cancel()
            try Task.checkCancellation()
            reads.connected = true
            status = .awake
            pushRelay = hello.pushRelay
            ai = Self.readers(hello)
            // The share sheet may have asked meanwhile.
            if let chosen { allowedAI = Self.allowed(chosen, settings) }
            if !aiToAllow.isEmpty {
                practice?.suspend()
                asksAI = true
            }
            // The owner can write already while these come in.
            if let filled { await refreshRest(over: link, heard: filled) }
            guard !Task.isCancelled, session == reads.session else { return reached }
            Task { await enrol() }
            Task { await sendKept() }
            for try await event in events {
                guard !Task.isCancelled, session == reads.session else { return reached }
                await take(event)
            }
        } catch {
            if Task.isCancelled || session != reads.session { return reached }
            if case LinkError.notPaired(let why) = error { noLongerPaired(why) } else { fade(Self.describe(error)) }
        }
        return reached
    }

    /// A line that breaks for a moment is mostly back in the next. Only after that the lake shows that nobody answers.
    private func fade(_ why: String) {
        practice?.suspend()
        guard status == .awake else { return status = .away(why) }
        fading?.cancel()
        fading = Task { [weak self, chosen] in
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled, let self, self.chosen == chosen, self.status == .awake else { return }
            self.practice?.suspend()
            self.status = .away(why)
        }
    }

    /// The computer's name and addresses may have changed.
    private func note(_ hello: Hello) {
        guard let i = computers.firstIndex(where: { $0.id == chosen }) else { return }
        var list = computers
        list[i].name = hello.computer
        let hosts = hello.hosts.filter(PairLink.isHost)
        // Old addresses stay behind the new ones: one of them may be the way in from another network.
        list[i].hosts = Array((hosts + list[i].hosts.filter { !hosts.contains($0) }).prefix(12))
        if let relay = hello.relay, relay.isUsable { list[i].relay = relay }
        guard list != computers else { return }
        do { try save(list); computers = list } catch { problem = Self.describe(error) }
    }

    /// Tell the chosen computer how to notify this phone. When it fails, the next connection tries again.
    private func enrol() async {
        guard !enrolling else { return }
        enrolling = true
        defer { enrolling = false }
        if mayNotify == false {
            // Otherwise the computer goes on believing that its questions are seen here.
            guard reads.connected, let id = chosen, let link, !hushed.contains(id) else { return }
            hushed.insert(id)
            address = nil
            do { try await link.notify(at: nil) } catch { hushed.remove(id) }
            return
        }
        while reads.connected, let id = chosen, let link, let relay = pushRelay,
              let token = pushToken, !enrolled.contains(id) {
            let session = notificationSession, selection = linkSelection, connection = reads.session
            @MainActor func current() -> Bool {
                session == notificationSession && selection == linkSelection && relay == pushRelay && token == pushToken
            }
            do {
                let key = try pushKeys.key(for: id)
                let address = try await register(relay, token)
                guard current(), reads.connected else { continue }
                try await link.notify(at: PushAddress(address: address, key: key))
                guard current() else { continue }
                self.address = address
                enrolFailed = false
                enrolled.insert(id)
            } catch {
                if current(), connection == reads.session { return enrolFailed = true }
            }
        }
    }

    private func clearPushRoute() {
        address = nil
        if let chosen { enrolled.remove(chosen) }
    }

    /// Have the computer keep the card on the Lock Screen up to date. False when it doesn't; the next change tries again.
    func followCard(token: String, key: Data, names: Bool) async -> (any HeronLink)? {
        guard let link, let relay = pushRelay, let address else { return nil }
        do {
            try await link.follow(card: CardAddress(address: try await registerCard(relay, token, address), key: key, names: names))
            return link
        } catch { return nil }
    }

    /// Go to what a tapped notification is about. False when its computer is no longer paired.
    @ObservationIgnored private(set) var notificationSession = UUID()
    @ObservationIgnored private var transcriptRequest = UUID()

    public func open(_ target: PushTarget) async -> Bool {
        guard !Task.isCancelled else { return false }
        if target.kind == .call || target.kind == .missed {
            guard canPickUp else {
                problem = "End the call or voice preview before answering."
                return false
            }
        }
        guard computers.contains(where: { $0.id == target.computer }) else { return false }
        if chosen != target.computer {
            choose(target.computer)
            guard chosen == target.computer else { return false }
        }
        resume()
        let selected = notificationSession
        if let session = target.session { await open(session) }
        return !Task.isCancelled && selected == notificationSession && chosen == target.computer &&
            (target.session == nil || openID == target.session)
    }

    public func refresh() async {
        guard let link, let heard = await refreshLake(includingHello: true) else { return }
        await refreshRest(over: link, heard: heard)
    }

    /// What the lake shows first. Nil when another connection has begun meanwhile, else whether the computer said who works
    /// and what waits.
    private func refreshLake(includingHello: Bool) async -> Bool? {
        guard let link else { return nil }
        officeRequest += 1
        let request = officeRequest, nameAtStart = mainName
        let session = reads.session, needsRequest = UUID()
        reads.needs = needsRequest
        async let today = try? link.today()
        async let workers = try? link.office()
        providerCheck = UUID()
        async let conversations = try? link.conversations()
        async let needs = try? link.needs()
        let selection = visitSession
        async let looks: Void = pullLooks(selection, reportFailure: false)
        async let place = try? link.place()
        async let chosenVoices = try? link.chosenVoices()
        if includingHello { _ = try? await readHello(link, for: .all) }
        let got = await (today, workers, conversations, needs, place, chosenVoices)
        await looks
        guard session == reads.session, selection === visitSession, !Task.isCancelled else { return nil }
        if let v = got.0 {
            self.today = v
            if let now = v.timer { focus?.hear(now) }
        }
        await shareFocus()
        guard session == reads.session, selection === visitSession, !Task.isCancelled else { return nil }
        if request == officeRequest, let v = got.1 { meet(v, nameAtStart: nameAtStart) }
        if let v = got.2 { self.conversations = v }
        if needsRequest == reads.needs {
            knowsNeeds = got.3 != nil
            if let v = got.3 { self.needs = v }
            else { focus?.publish(waiting: 0) }
        }
        if let v = got.4 { live(in: v) }
        if let v = got.5 { self.chosenVoices = v }
        if request == officeRequest { self.lakeWeather = got.0?.lakeWeather }
        return got.1 != nil && got.3 != nil
    }

    private func refreshRest(over link: any HeronLink, heard: Bool) async {
        let session = reads.session
        await pullVisit()
        guard session == reads.session, !Task.isCancelled else { return }
        await loadRinging()
        await loadFinished()
        await refreshProvidersIfNeeded(over: link)
        await pages.load()
        await loadJobs()
        if heard, isCurrent(link) { heardAt = .now }
        await loadTeams()
        if let openID { await load(openID) }
    }

    /// The answer to a question is dropped when another computer was chosen meanwhile.
    func isCurrent(_ asked: any HeronLink) -> Bool { link.map { ObjectIdentifier($0 as AnyObject) } == ObjectIdentifier(asked as AnyObject) }

    func canShowCitation(_ source: FileCitation, in session: String, selection: UUID) -> Bool {
        status == .awake && selection == linkSelection && session == openID && transcript?.id == session &&
            transcript?.lines.contains(where: { $0.sources.contains(source) }) == true
    }

    func citation(_ source: FileCitation, in session: String, selection: UUID) async throws -> Data {
        guard let link, canShowCitation(source, in: session, selection: selection) else { throw LinkError.unreachable }
        do {
            let result = try await link.citation(source, in: session)
            guard canShowCitation(source, in: session, selection: selection) else { throw LinkError.unreachable }
            return result
        } catch LinkError.notPaired(let why) {
            if selection == linkSelection, isCurrent(link) { noLongerPaired(why) }
            throw LinkError.notPaired(why)
        }
    }

    private func load(_ id: String) async {
        guard let link, !Task.isCancelled else { return }
        let selected = notificationSession, request = UUID()
        transcriptRequest = request
        @MainActor func current() -> Bool {
            selected == notificationSession && isCurrent(link) && !Task.isCancelled && request == transcriptRequest && openID == id
        }
        do {
            let read = try await link.transcript(id)
            guard current() else { return }
            guard read.id == id else {
                transcript = nil
                problem = "The computer returned a different conversation. Open this one again."
                return
            }
            transcript = read
            // Words that arrived after all and were answered may be said again.
            unanswered.removeAll { one in
                guard one.message.session == id, let last = read.lines.lastIndex(where: { $0.mine && $0.text == one.message.text }) else { return false }
                return read.lines.count { $0.mine && $0.text == one.message.text } > one.said && read.lines[last...].contains { !$0.mine }
            }
            if !read.busy { live[id] = nil }
        } catch {
            guard current() else { return }
            if case LinkError.notPaired(let why) = error { noLongerPaired(why) }
            else { problem = Self.describe(error) }
        }
    }

    @discardableResult
    func loadNeeds() async -> Bool {
        guard let link else { return false }
        let request = UUID()
        reads.needs = request
        let next = try? await link.needs()
        guard reads.needs == request, !Task.isCancelled else { return false }
        knowsNeeds = next != nil
        guard let next else {
            focus?.publish(waiting: 0)
            return false
        }
        (needs, heardAt) = (next, .now)
        return true
    }

    func selectWatchQuestion(_ request: GlanceWire.Question) async -> Bool {
        guard !usesVoices else { return false }
        guard request.isCurrent(on: chosen) else {
            problem = "That Watch question expired or belongs to another computer."
            return false
        }
        let selection = visitSelection
        let loaded = await loadNeeds()
        guard selection == visitSelection, !usesVoices, !Task.isCancelled else { return false }
        guard loaded else {
            problem = "Couldn’t check what’s waiting. Try again."
            return false
        }
        guard let id = request.target(on: chosen, waiting: needs.map(\.id)) else {
            problem = "That question is no longer in this computer’s list."
            return false
        }
        if let index = needs.firstIndex(where: { $0.id == id }), index != 0 {
            var ordered = needs
            let first = ordered.remove(at: index)
            ordered.insert(first, at: 0)
            needs = ordered
        }
        askedFor = id
        return true
    }

    func freshBriefing() async -> String? {
        let session = reads.session
        guard let link, status == .awake, !usesVoices,
              let day = try? await link.today(), reads.session == session,
              status == .awake, !usesVoices, await loadNeeds(),
              reads.session == session, status == .awake, !usesVoices else { return nil }
        return PhoneBriefing.compose(today: day, waiting: needs.count)
    }

    private func loadWorkers() async {
        officeRequest += 1
        let request = officeRequest, nameAtStart = mainName
        guard let link, let now = try? await link.office(), isCurrent(link), request == officeRequest, !Task.isCancelled else { return }
        meet(now, nameAtStart: nameAtStart)
        heardAt = .now
    }

    /// Small talk and the board change without an event of their own, and the owner may move furniture on the Mac.
    func refreshOffice() async {
        guard status == .awake else { return }
        await loadWorkers()
        await loadOfficePlan()
    }

    /// The main bot before the computer has said its name. "Heron" is the name it starts with.
    static func defaultCallable(named name: String = "Heron") -> [Callable] {
        [Callable(id: "heron", name: name.isEmpty ? "Heron" : name)]
    }
    private static let onlyHeron = defaultCallable()
    private static func namesKey(_ computer: String) -> String { "names-\(computer)" }

    private func meet(_ answer: Office, nameAtStart: String) {
        office = answer.now
        let now = answer.agents
        workers = now
        guard !now.isEmpty else { return }
        let teammates = now.filter { $0.saved && $0.id != "heron" }
        for worker in teammates where looks[worker.id] == nil {
            if let look = worker.look { looks[worker.id] = look }
        }
        // A settings reply can rename the main bot while the rest of the roster is loading.
        let received = now.first { $0.id == "heron" }?.name
        let name = nameAtStart == mainName ? received ?? mainName : mainName
        rememberMainBot(name, teammates: teammates.map { Callable(id: $0.id, name: $0.name) })
    }

    func rememberMainBot(_ name: String, teammates: [Callable]? = nil) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let current = trimmed.isEmpty ? mainName : trimmed
        if let i = workers.firstIndex(where: { $0.id == "heron" }), workers[i].name != current {
            workers[i].name = current
        }
        if computerSettings?.persona.name != current { computerSettings?.persona.name = current }
        let others = teammates ?? callable.filter { $0.id != "heron" }
        remember(Self.defaultCallable(named: current) + others)
    }

    private func remember(_ names: [Callable]) {
        guard names != callable else { return }
        callable = names
        if let chosen { settings.set(try? JSONEncoder().encode(names), forKey: Self.namesKey(chosen)) }
    }

    private func loadTeams() async {
        guard let link, !Task.isCancelled else { return }
        let request = UUID()
        reads.teams = request
        guard let now = try? await link.teams(), reads.teams == request, isCurrent(link), !Task.isCancelled else { return }
        teams = now
    }

    /// Reads the count again. What was added since the last time are jobs that just finished.
    private func loadFinished() async {
        guard let link, let now = try? await link.finished(), isCurrent(link) else { return }
        let before = finished, knew = knowsFinished
        (finished, knowsFinished) = (now, true)
        guard knew, now.total > before.total else { return }
        // After a long time away only the last one is shown. All of them are in the book.
        let new = now.latest.prefix(now.total - before.total)
        for job in (new.count > 3 ? new.prefix(1) : new).reversed() {
            let hat = Hats.of(job.agent).last { $0.jobs > before.byAgent[job.agent] ?? 0 && $0.jobs <= now.byAgent[job.agent] ?? 0 }
            catches.append(Catch(job: job, hat: hat))
        }
    }

    /// The lake has shown it.
    public func shown(_ done: Catch) { catches.removeAll { $0 == done } }

    /// The run in a conversation from the lake is over. When it was no job, its answer is said there.
    private func ended(_ id: String) async {
        steps[id] = nil
        let total = finished.total
        await loadFinished()
        guard let agent = given.removeValue(forKey: id), let link else { return }
        if finished.total > total, finished.latest.contains(where: { $0.sessionId == id }) { return }
        guard let read = try? await link.transcript(id), isCurrent(link), let last = read.lines.last(where: { $0.card == nil }), !last.mine else { return }
        reply = Reply(agent: agent, session: id, text: last.text)
    }

    func take(_ event: HeronEvent) async {
        if let seq = event.seq { lastSeq = seq }
        let approvalLink = event.type == "phone_approving" ? link : nil
        if approvalLink != nil {
            providerCheck = UUID()
            if practice?.isActive == true { needsProviderRefresh = true }
        }
        let id = event.sessionId ?? ""
        switch event.type {
        case "session":
            live[id] = Live()
            steps[id] = []
            if transcript?.id == id { transcript?.busy = true }
            await loadWorkers()
            await loadJobs()
        case "text":
            live[id, default: Live()].text += event.text ?? ""
            live[id]?.doing = nil
        case "tool_start":
            let what = event.summary.flatMap { $0.isEmpty ? nil : $0 } ?? event.name
            live[id, default: Live()].doing = what
            if let what { steps[id, default: []].append(Step(text: what, call: event.call)) }
            await loadWorkers()
        case "tool_end":
            if let i = steps[id]?.firstIndex(where: { $0.state == .doing && $0.call == event.call }) { steps[id]?[i].state = event.ok == false ? .failed : .done }
            live[id]?.doing = steps[id]?.last { $0.state == .doing }?.text
        case "approval", "approval_resolved", "approval_parked":
            await loadNeeds()
            await loadWorkers()
        case "ring", "ring_end": await loadRinging()
        case "phone_ask":
            guard let ask = event.ask, let link, let chosen else { return }
            reach.take(ask, from: chosen, readers: readers, mayTalk: aiToAllow.isEmpty) { _ = try? await link.report($0) }
        case "phone_ask_over":
            if let ask = event.ask { reach.takeBack(ask.id) }
        case "unrestricted_changed":
            await refreshNotice()
        case "phone_approving":
            let session = reads.session
            reads.approval = nil
            let announced = event.approving ?? .off
            // An event can be replayed. Only the current computer can confirm that this key is on.
            if announced != .on { follow(announced) }
            // The answer to the offer brings the digits. If it got lost, the computer says them again. It also says which key is on.
            if announced == .on || (announced == .waiting && digits == nil), let link {
                _ = try? await readHello(link, for: .approval)
            }
            if session == reads.session { await loadNeeds() }
        case "error":
            if id == openID {
                let name = workers.first { $0.sessionId == id }?.name ?? mainName
                problem = event.message ?? "\(name) could not finish this reply."
            }
        case "team_turn":
            // A turn's words stand by themselves: those before it are saved.
            live[id] = Live()
            if var now = teams, let i = now.firstIndex(where: { $0.id == id }), let who = now[i].members.firstIndex(where: { $0.name == event.bot }) {
                reads.teams = nil
                (now[i].turn, now[i].busy, now[i].status) = (who, true, .working)
                teams = now
            } else { await loadTeams() }
            await loadWorkers()
        case "team_said":
            live[id] = Live()
            if let text = event.text {
                teamSaid = TeamSaid(session: id, character: team(id)?.members.first { $0.name == event.bot }?.character ?? "heron", text: text, number: (teamSaid?.number ?? 0) + 1)
            }
            if id == openID { await load(id) }
        case "team_message":
            if id == openID { await load(id) }
        case "team_tasks":
            await loadTeams()
        case "memory_changed", "learned":
            invalidateEvolutionStudio()
        case "office_changed":
            await loadWorkers()
        case "focus_changed":
            await hearFocus()
        case "visit_changed":
            await refreshVisit()
            await loadTeams()
        case "run_end":
            if id == openID { await load(id) }
            if team(id) != nil { await loadTeams() }
            live[id] = nil
            await ended(id)
            if let link, let list = try? await link.conversations(), isCurrent(link) { conversations = list }
            await loadNeeds()
            await loadWorkers()
            await loadJobs()
            // The computer writes down what a job said just after its run ended.
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(2))
                await self?.loadJobs()
            }
        case "resync":
            invalidateEvolutionStudio()
            // The phone missed something, so what it was following is read again.
            live = [:]
            lastSeq = nil
            await refresh()
        default: break
        }
        if let approvalLink { await refreshProvidersIfNeeded(over: approvalLink) }
        await pages.take(event)
    }

    // MARK: Calls from an agent

    /// Looks whether it rings, or still rings, at the computer.
    func loadRinging() async {
        guard let link else { return }
        let request = UUID()
        reads.ringing = request
        let now = try? await link.ringing()
        guard reads.ringing == request, !Task.isCancelled else { return }
        ring(now)
    }

    private func ring(_ call: Ringing?) {
        reads.ringing = nil
        guard call?.id != ringing?.id else { return }
        ringsUntil?.cancel()
        ringing = call
        // The computer says when it is over. This is for one that went away meanwhile.
        ringsUntil = call.map { call in
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(call.secs + 5))
                if !Task.isCancelled, self?.ringing?.id == call.id { self?.ringing = nil }
            }
        }
    }

    /// Takes the call that rings. Nil when another device was faster, or the owner has to agree to something first.
    func answerRing(_ expected: String? = nil) async -> Opening? {
        guard !Task.isCancelled, canPickUp, let call = ringing, expected == nil || expected == call.id, mayTalk() else { return nil }
        return await take(call.id)
    }

    /// Declines the call that rings, or puts it off.
    func endRing(_ how: Ringing.End) async {
        guard let link, let call = ringing else { return }
        ring(nil)
        do { _ = try await link.endRing(call.id, how) } catch { if isCurrent(link) { problem = Self.describe(error) } }
    }

    /// Takes the call of a tapped notification. A missed one is called back, also when it is too late for what it was about.
    func answer(_ target: PushTarget) async -> Opening? {
        guard !Task.isCancelled, target.computer == chosen, canPickUp, let id = target.ring, mayTalk() else { return nil }
        return await take(id, missed: target.kind == .missed)
    }

    private func take(_ id: String, missed: Bool = false) async -> Opening? {
        guard let link, pendingPickup?.ring != id else { return nil }
        let request = UUID()
        pendingPickup = (id, request)
        defer { if pendingPickup?.request == request { pendingPickup = nil } }
        if !missed, ringing == nil || ringing?.id == id { ring(nil) }
        do {
            let opening = try await link.endRing(id, .answered)
            guard request == pendingPickup?.request, !Task.isCancelled, canPickUp else { return nil }
            return opening
        } catch {
            guard request == pendingPickup?.request, !Task.isCancelled, canPickUp else { return nil }
            if missed, case LinkError.refused = error { return Opening(agent: "heron", text: "") }
            problem = Self.describe(error)
            return nil
        }
    }

    // MARK: Talking

    func startOfficeChat() async -> Bool {
        guard sending == nil, !usesVoices else { return false }
        await open(nil)
        return true
    }

    public func open(_ id: String?) async {
        pendingSend = nil
        (openID, transcript, sending) = (id, nil, nil)
        if let id { await load(id) }
    }

    /// Send what was typed to the open conversation, or start a new one with it. False when it did not go out.
    @discardableResult
    public func send(_ words: String) async -> Bool {
        let selected = visitSelection, conversation = openID
        do { return try await deliver(words, [], to: nil) != nil } catch {
            if visitSelection == selected, openID == conversation { problem = Self.describe(error) }
            return false
        }
    }

    /// The conversation it went to, or nil when it did not go out.
    private func deliver(_ words: String, _ things: [SharedThing], to agent: String?, outside: Bool = false) async throws -> String? {
        let text = words.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, sending == nil, let link, mayTalk() else { return nil }
        let from = openID
        let request = UUID()
        (pendingSend, sending) = (request, text)
        defer {
            if pendingSend == request { (pendingSend, sending) = (nil, nil) }
        }
        var message = Outgoing(text, session: from, agent: agent, things: things, outside: outside)
        let computer = chosen
        unanswered.removeAll { $0.at.timeIntervalSinceNow < -600 }
        // Nobody knows if words without an answer arrived. Sent again, they keep their name, so they are done once.
        if let before = unanswered.first(where: { var same = $0.message; same.id = message.id; return $0.computer == computer && same == message }) { message.id = before.message.id }
        unanswered.removeAll { $0.message.id == message.id }
        let said = transcript?.lines.count { $0.mine && $0.text == text } ?? 0
        let id: String
        do { id = try await link.send(message) } catch {
            unanswered.append((message, computer, .now, said))
            throw error
        }
        if pendingSend == request, isCurrent(link), openID == from {
            openID = id
            await load(id)
        }
        return id
    }

    /// Give an agent something to do in a conversation of its own. The lake shows how it goes. `outside`: the words may
    /// not be the owner's.
    @discardableResult
    public func give(_ job: String, with things: [SharedThing] = [], to agent: String, outside: Bool = false) async -> Bool {
        await begin(job, with: things, to: agent, outside: outside) != nil
    }

    /// The conversation it is done in, or nil when it did not go out.
    func begin(_ job: String, with things: [SharedThing] = [], to agent: String, outside: Bool = false) async -> String? {
        let asked = chosen
        reply = nil
        await open(nil)
        do {
            guard let id = try await deliver(job, things, to: agent == "heron" ? nil : agent, outside: outside) else { return nil }
            if chosen == asked {
                given[id] = agent
                // A quick answer may be over already.
                if openID == id, transcript?.busy == false { await ended(id) }
            }
            return id
        } catch {
            if chosen == asked { problem = Self.describe(error) }
            return nil
        }
    }

    /// What the share sheet could not send a moment ago goes out now. What has waited longer is the owner's to send.
    /// Each has a name, so one that did arrive is not done twice.
    func sendKept() async {
        guard !emptying else { return }
        while reads.connected, let chosen, let link, !isDemo, aiToAllow.isEmpty {
            let session = reads.session
            emptying = true
            for file in outbox.pending(for: chosen) {
                guard reads.connected, session == reads.session, aiToAllow.isEmpty else { break }
                if outbox.age(file) <= Outbox.soon, await !post(file, over: link) { break }
            }
            emptying = false
            if session == reads.session { break }
        }
        await lookAtKept()
    }

    /// The owner sends one that waited.
    func send(_ one: Outbox.Kept) async {
        guard !emptying, let chosen, let link, !isDemo, mayTalk() else { return }
        guard outbox.pending(for: chosen).contains(one.id) else {
            await lookAtKept()
            return
        }
        guard !one.isDamaged else { return problem = "What you shared can't be opened any more. Share it again, then remove this one." }
        guard ai != nil else { return }
        let session = reads.session
        emptying = true
        if await !post(one.id, over: link), session == reads.session { problem = "Your computer doesn't answer. It still waits here." }
        emptying = false
        if session == reads.session { await lookAtKept() } else { await sendKept() }
    }

    func remove(_ one: Outbox.Kept) async {
        outbox.remove(one.id)
        await lookAtKept()
    }

    /// False when the computer didn't answer. One it refused stays, because the owner may do something about it there.
    private func post(_ file: URL, over link: any HeronLink) async -> Bool {
        guard let message = outbox.read(file) else { return true }
        do {
            _ = try await link.send(message)
            outbox.remove(file)
        } catch LinkError.refused(let why) {
            if isCurrent(link) { problem = "Something you shared is still waiting. \(why)" }
        } catch { return false }
        return true
    }

    /// See again what waits.
    func lookAtKept() async {
        guard let asked = chosen, !isDemo else { return }
        // They hold pictures, so reading them takes a moment.
        let found = await Task.detached { [outbox] in outbox.list(for: asked) }.value
        guard chosen == asked else { return }
        kept = found
        if problem == nil, outbox.takeExpiryNotice(for: asked) {
            problem = "Something you shared more than a week ago was never sent, and is gone now. Share it again if you still need it."
        }
    }

    /// Jobs of the chosen computer that should have started at a place while it didn't answer.
    public var missedJob: PlaceJob? { status == .awake ? chosen.flatMap { reach.places.missed(for: $0).first } : nil }

    /// Start one now, because the owner tapped it.
    public func start(_ job: PlaceJob) async {
        guard let link, chosen == job.computer, mayTalk() else { return }
        // Taken off first, so a second tap doesn't start it twice.
        reach.places.settle(job.id)
        do { try await link.start(job) } catch {
            reach.places.miss(job, unconfirmed: job.unconfirmed == true || PlaceStart.mayHaveArrived(error))
            if isCurrent(link) { problem = Self.describe(error) }
        }
    }

    public func stop() async {
        if let openID { await stop(openID) }
    }

    public func stop(_ session: String) async {
        guard let link else { return }
        do { try await link.stop(session) } catch { problem = Self.describe(error) }
    }

    // MARK: Whose AI reads along

    /// For a computer too old to name its AI.
    nonisolated static let unnamedAI = AIConsent.unnamedAI
    private nonisolated static func aiKey(_ computer: String) -> String { AIConsent.aiKey(computer) }
    private static func readers(_ hello: Hello) -> [String] { AIConsent.readers(hello) }
    private static func allowed(_ computer: String, _ settings: UserDefaults) -> Set<String> {
        AIConsent.allowed(computer, settings)
    }

    /// Whether the owner agreed to every one of these, also while the app is closed.
    nonisolated static func agreed(to readers: [String], computer: String, settings: UserDefaults) -> Bool {
        computer == demoID || Set(readers).isSubset(of: settings.stringArray(forKey: Self.aiKey(computer)) ?? [])
    }

    /// The companies the owner has not said yes to, for the share sheet, which has no model of the whole app.

    /// Who reads what goes to the chosen computer. Nobody in the demo.
    var readers: [String] { isDemo ? [] : ai ?? [Self.unnamedAI] }

    /// The companies the owner has not been asked about, or has not said yes to.
    public var aiToAllow: [String] { isDemo ? [] : (ai ?? []).filter { !allowedAI.contains($0) } }

    /// Those the owner has said yes to.
    public var aiAllowed: [String] { (ai ?? []).filter(allowedAI.contains) }

    public func allowAI() {
        guard let chosen else { return }
        AIConsent.allowAI(ai ?? [], computer: chosen, settings)
        allowedAI = Self.allowed(chosen, settings)
        asksAI = false
        Task { await sendKept() }
    }

    /// Take the yes back. The next words ask again before they go anywhere.
    public func stopAI() {
        guard let chosen else { return }
        allowedAI = []
        practice?.requireAIConsent()
        settings.removeObject(forKey: Self.aiKey(chosen))
    }

    /// Whether words may go to the computer's AI. Asks when the owner has not said so.
    func mayTalk() -> Bool {
        if aiToAllow.isEmpty { return true }
        asksAI = true
        return false
    }

    // MARK: Practice

    @ObservationIgnored private var providerCheck: UUID?
    @ObservationIgnored private var needsProviderRefresh = false

    private func refreshProvidersIfNeeded(over link: any HeronLink) async {
        guard needsProviderRefresh, let practice else { return }
        try? await refreshPracticeProviders(link, room: practice)
    }

    private func refreshPracticeProviders(_ link: any HeronLink, room: PracticeStore) async throws {
        guard !Task.isCancelled, isCurrent(link), practice === room else { throw CancellationError() }
        let check = UUID()
        providerCheck = check
        let hello = try await link.hello()
        guard !Task.isCancelled, isCurrent(link), practice === room else { throw CancellationError() }
        let readers = Self.readers(hello)
        guard check == providerCheck else {
            if providerCheck == nil, ai == readers { return }
            throw LinkError.refused("Your computer's AI settings are updating. Try again.")
        }
        providerCheck = nil
        needsProviderRefresh = false
        guard ai != readers else { return }
        ai = readers
        if let chosen { allowedAI = Self.allowed(chosen, settings) }
        asksAI = !aiToAllow.isEmpty
        if asksAI { room.requireAIConsent() }
    }

    private func clearPractice() {
        practice?.invalidate()
        practice = nil
    }

    private enum PracticeAccess { case history, setup, start, turn }

    private func practiceStore(over link: any HeronLink) -> PracticeStore {
        #if os(iOS)
        let voice = PhonePracticeVoice(check: { [weak self] in
            guard let self else { throw CancellationError() }
            try self.checkPractice(.start, over: link)
        }, authorize: { [weak self] in
            guard let self, self.isCurrent(link), let practice = self.practice else { throw CancellationError() }
            try await practice.checkPairedAccess()
        }, render: { [weak self] text, person in
            guard let self else { throw CancellationError() }
            return try await self.withPractice(.turn, over: link) { try await link.practiceSpeech(text, as: person) }
        }, fallback: { [weak self] in self?.practiceUsesPhoneVoice = $0 },
           makeAudio: { [weak self] in self?.makePracticeAudio() ?? PracticeMicrophone() })
        #else
        let voice: (any PracticeVoice)? = nil
        #endif
        let shortcut = chosen.map { PracticeShortcut(settings: settings, owner: $0) }
        return PracticeStore(voice: voice, paired: true, shortcut: shortcut) { [weak self] request in
            guard let self else { throw CancellationError() }
            return try await self.sendPractice(request, over: link)
        }
    }

    private func checkPractice(_ access: PracticeAccess, over link: any HeronLink) throws {
        guard isCurrent(link), practice != nil else { throw CancellationError() }
        guard status == .awake else { throw LinkError.unreachable }
        if access != .history, !mayTalk() { throw LinkError.refused("Choose which AI may read your words before practicing.") }
        if access == .start || access == .setup, voicePickerBusy || practiceBusy() {
            throw LinkError.refused("End the call or voice preview, then try again.")
        }
    }

    private func sendPractice(_ request: PracticeRequest, over link: any HeronLink) async throws -> Data {
        let access: PracticeAccess = switch request {
        case .start: .start
        case .say, .finish, .cardReply: .turn
        case .one, .room: practice?.isConnecting == true ? .setup : .history
        case .prep, .compare, .delete, .discardEmpty: .history
        }
        return try await withPractice(access, over: link) { try await link.practice(request) }
    }

    private func withPractice<T: Sendable>(_ access: PracticeAccess, over link: any HeronLink, _ work: () async throws -> T) async throws -> T {
        guard let room = practice, !Task.isCancelled else { throw CancellationError() }
        try checkPractice(.history, over: link)
        do {
            if access == .start || access == .turn || (access == .setup && !aiToAllow.isEmpty) {
                try await refreshPracticeProviders(link, room: room)
            }
            try checkPractice(access, over: link)
            let data = try await work()
            guard practice === room, isCurrent(link) else { throw CancellationError() }
            if Task.isCancelled && access == .start { return data }
            try Task.checkCancellation()
            if access == .setup { try await refreshPracticeProviders(link, room: room) }
            try checkPractice(access, over: link)
            return data
        } catch let denial as PracticeViewOnly {
            if !Task.isCancelled, practice === room, isCurrent(link) { room.restrictToViewing() }
            throw denial
        } catch LinkError.notPaired(let why) {
            if practice === room, isCurrent(link) {
                noLongerPaired(why)
                pause()
            }
            throw CancellationError()
        } catch let error as LinkError where error == .unreachable || error == .anotherComputer {
            if practice === room, isCurrent(link), !room.isConnecting { room.suspend() }
            throw error
        }
    }


    func refreshCreator() async {
        await pullLooks(visitSession, reportFailure: true)
    }

    func saveCreator(_ next: AgentLook, agent: String, expected: AgentLook, selection: UUID) async -> CreatorSave {
        let moved = CreatorSave.failed("The selected computer changed. Open the look again.")
        guard selection == visitSelection, let link, let chosen else { return moved }
        var outcome = CreatorSave.failed("Couldn’t confirm the save. Check the connection and try again.")
        _ = await writeVisit { [self] in
            guard selection == visitSelection, isCurrent(link) else { return false }
            visitSession.looksRequest += 1
            do {
                let current = try await link.looks()
                guard selection == visitSelection, isCurrent(link) else { return false }
                guard let remote = current[agent] else {
                    outcome = .failed("This character is no longer on the computer.")
                    return false
                }
                guard remote == expected else {
                    looks[agent] = remote
                    if agent == "heron" {
                        VisitStore.saveWardrobe(visitWardrobe, computer: chosen, settings: settings)
                    }
                    outcome = .changed(remote)
                    return false
                }
                let actual = try await link.wearCreator(next, agent: agent, expected: expected)
                guard selection == visitSelection, isCurrent(link), actual == next else { return false }
                looks[agent] = actual
                if agent == "heron" {
                    visitRetry.outfit = nil
                    VisitStore.saveWardrobe(visitWardrobe, computer: chosen, settings: settings)
                }
                visitProblem(.wear(agent), nil)
                outcome = .saved(actual)
                return true
            } catch LinkError.changed {
                guard selection == visitSelection, isCurrent(link),
                      let remote = try? await link.looks()[agent],
                      selection == visitSelection, isCurrent(link) else { return false }
                looks[agent] = remote
                if agent == "heron" {
                    VisitStore.saveWardrobe(visitWardrobe, computer: chosen, settings: settings)
                }
                outcome = .changed(remote)
                return false
            } catch {
                if selection == visitSelection {
                    visitSession.needsRefresh = true
                    if let problem = error as? LinkError, problem == .tooOld {
                        outcome = .failed(Self.describe(problem))
                    }
                }
                return false
            }
        }
        guard selection == visitSelection, isCurrent(link) else { return moved }
        return outcome.checked(against: looks[agent])
    }

    // MARK: Looks and calls
    public func look(of agent: String) -> AgentLook { looks[agent] ?? AgentLook() }

    func wearHat(_ draft: VisitDraft<AgentLook>, agent: String) async -> Bool {
        guard draft.selection == visitSelection else { return false }
        var next = draft.original
        next.hat = draft.choice.hat
        let changed = "The character changed on your computer. Review the new look before putting on the hat."
        guard draft.preview(on: visitSelection, saved: look(of: agent)) == next else {
            visitProblem(.wear(agent), changed)
            return false
        }
        let result = await saveCreator(next, agent: agent, expected: draft.original, selection: draft.selection)
        guard draft.selection == visitSelection else { return false }
        switch result {
        case .saved where looks[agent] == next: return true
        case .changed, .saved: visitProblem(.wear(agent), changed)
        case .failed(let message): visitProblem(.wear(agent), message)
        }
        return false
    }

    @discardableResult
    public func wear(_ look: AgentLook, agent: String) async -> Bool {
        await writeVisit { [self] in
            var base = visitWardrobe
            base.look = self.look(of: agent)
            return await saveLook(look, agent: agent, replacing: base)
        }
    }

    /// `look` is the one being tried on, when it isn't the saved one.
    public func describe(_ words: String, agent: String, from look: AgentLook? = nil) async -> Fitting? {
        guard let link, mayTalk() else { return nil }
        let selection = visitSession
        do {
            let made = try await link.describe(words, agent: agent, from: look ?? self.look(of: agent))
            return selection === visitSession ? made : nil
        } catch {
            if selection === visitSession { problem = Self.describe(error) }
            return nil
        }
    }

    // MARK: Voices

    /// What this computer can speak with, the copies first and then what is already there.
    public private(set) var voices: [Voice] = []
    /// What each agent speaks with, by id.
    private var chosenVoices: [String: Voice] = [:]
    public private(set) var cloning: Cloning?
    public private(set) var packs: VoicePacks?
    /// A voice is played or recorded, or a sheet about voices is open.
    var voicePickerBusy = false
    var usesVoices: Bool { voicePickerBusy || isPracticing }
    /// The owner's Personal Voices on this phone, once iOS lets the app see them.
    public internal(set) var personalVoices: [Voice] = []

    private func personalKey(_ agent: String) -> String { "personal-voice-\(chosen ?? "")-\(agent)" }

    /// The Personal Voice this phone speaks with for an agent. The computer knows nothing of it.
    func personal(_ agent: String) -> String? {
        _ = voiceChanges
        return settings.string(forKey: personalKey(agent))
    }

    public func voice(of agent: String) -> Voice? {
        if let id = personal(agent) { return personalVoices.first { $0.id == id } ?? Voice(engine: Voice.personal, id: id, name: "Personal Voice") }
        return chosenVoices[agent]
    }

    @discardableResult
    func voiceAction(for selection: UUID, _ action: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
        Task {
            guard selection == linkSelection, !Task.isCancelled else { return }
            if case .notPaired = status { return }
            await action()
        }
    }

    var canUseVoiceAudio: Bool { !isPracticing && !callBusy() }

    public func loadVoices() async {
        guard let link else { return }
        let selection = linkSelection
        async let all = link.voices()
        async let chosen = link.chosenVoices()
        async let cloning = link.cloning()
        async let packs = link.voicePacks()
        do {
            let got = try await (all, chosen, cloning, packs)
            guard selection == linkSelection, !Task.isCancelled else { return }
            let offered = got.0.filter(\.isOffered)
            voices = offered.filter(\.isClone) + offered.filter { !$0.isClone && $0.isHere } + (got.3.available ? offered.filter { !$0.isHere } : [])
            (chosenVoices, self.cloning, self.packs) = (got.1, got.2, got.3)
        } catch { if selection == linkSelection, !Task.isCancelled { problem = Self.describe(error) } }
    }

    /// True when it was kept.
    @discardableResult
    public func speak(with voice: Voice, agent: String) async -> Bool {
        if voice.isPersonal {
            settings.set(voice.id, forKey: personalKey(agent))
        } else {
            guard let kept = await ask({ try await $0.choose(voice, agent: agent) }) else { return false }
            settings.removeObject(forKey: personalKey(agent))
            chosenVoices[agent] = kept
        }
        voiceChanges += 1
        return true
    }

    /// Settings are not watched, so this tells the screens to look again.
    private var voiceChanges = 0

    /// A few words in this voice.
    public func sample(_ voice: Voice) async -> Data? {
        guard let heard = await ask({ try await $0.sample(voice) }) else { return nil }
        if heard == nil { problem = "This voice can't speak on your computer right now." }
        return heard
    }

    public func download(_ want: VoicePacks.Want) async {
        guard packs?.job?.isRunning != true, let now = await ask({ try await $0.download(want) }) else { return }
        packs = now
        await followDownload()
    }

    /// Until the download ends. It goes on when nobody follows it.
    public func followDownload() async {
        let selection = linkSelection
        while packs?.job?.isRunning == true, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(700))
            guard !Task.isCancelled, selection == linkSelection, let now = await ask({ try await $0.voicePacks() }) else { return }
            packs = now
        }
        if !Task.isCancelled, selection == linkSelection { await loadVoices() }
    }

    public func cancelDownload() async { if await ask({ try await $0.cancelDownload() }) != nil { await loadVoices() } }

    public func remove(_ want: VoicePacks.Want) async {
        guard let now = await ask({ try await $0.remove(want) }) else { return }
        packs = now
        await loadVoices()
    }

    private struct CloneSession {
        let id: UUID
        let computer: String
        let selection: UUID
        let link: any HeronLink
        var reading: Reading?
    }

    @ObservationIgnored private var activeClone: CloneSession?
    @ObservationIgnored private var endingClones: Set<String> = []

    public func startClone(_ name: String, mine: Bool) async -> Reading? {
        await startClone(name, mine: mine, session: UUID())
    }

    func startClone(_ name: String, mine: Bool, session: UUID) async -> Reading? {
        guard let link, let chosen, !Task.isCancelled else { return nil }
        if case .notPaired = status { return nil }
        guard activeClone == nil, !endingClones.contains(chosen) else {
            problem = "Finish the previous reading first. Then try again."
            return nil
        }
        let clone = CloneSession(id: session, computer: chosen, selection: linkSelection, link: link)
        activeClone = clone
        do {
            var reading = try await link.startClone(name, mine: mine)
            guard activeClone?.id == session else {
                finishStopping(clone)
                return nil
            }
            reading.session = session
            activeClone?.reading = reading
            guard !Task.isCancelled, !reading.pages.isEmpty else {
                stopClone(session)
                return nil
            }
            return reading
        } catch {
            guard activeClone?.id == session else {
                endingClones.remove(chosen)
                return nil
            }
            activeClone = nil
            if !Task.isCancelled, !(error is CancellationError) { problem = Self.describe(error) }
            return nil
        }
    }

    /// Give one read text to the computer. Throws in words for the reader when it has to be read again.
    func read(_ reading: Reading, page: Int, sound: Data) async throws -> Voice? {
        guard let clone = activeClone, clone.reading == reading, !Task.isCancelled else { throw CancellationError() }
        let voice: Voice?
        do {
            voice = try await clone.link.read(reading, page: page, sound: sound)
        } catch {
            guard activeClone?.id == clone.id, !Task.isCancelled else { throw CancellationError() }
            throw error
        }
        guard activeClone?.id == clone.id, !Task.isCancelled else { throw CancellationError() }
        if voice != nil || page == reading.pages.count - 1 { activeClone = nil }
        return voice
    }

    /// The texts are not read to the end.
    public func stopClone() { if let clone = activeClone { stopClone(clone.id) } }

    func stopClone(_ session: UUID) {
        guard let clone = activeClone, clone.id == session else { return }
        activeClone = nil
        endingClones.insert(clone.computer)
        if clone.reading != nil { finishStopping(clone) }
    }

    private func finishStopping(_ clone: CloneSession) {
        Task {
            defer { endingClones.remove(clone.computer) }
            do {
                try await clone.link.stopClone()
            } catch {
                guard clone.selection == linkSelection, !(error is CancellationError) else { return }
                problem = "Could not confirm that recording stopped on this computer. Check its connection."
            }
        }
    }

    public func deleteClone(_ id: String) async {
        if await ask({ try await $0.deleteClone(id) }) != nil { await loadVoices() }
    }

    /// Ask the computer. What goes wrong is shown, and what another computer answers late is dropped.
    private func ask<T>(_ what: (any HeronLink) async throws -> T) async -> T? {
        guard let link else { return nil }
        let selection = linkSelection
        do {
            let answer = try await what(link)
            return selection == linkSelection ? answer : nil
        } catch {
            if selection == linkSelection, !(error is CancellationError) { problem = Self.describe(error) }
            return nil
        }
    }

    // MARK: The place and the team

    private static func placeKey(_ computer: String) -> String { "place-\(computer)" }

    private func live(in new: HeronPlace) {
        guard new != place else { return }
        place = new
        if let chosen, !isDemo { settings.set(try? JSONEncoder().encode(new), forKey: Self.placeKey(chosen)) }
    }

    /// Move everyone to another place. True when the computer kept it.
    @discardableResult
    public func settle(in place: HeronPlace) async -> Bool {
        guard let link else { return false }
        do {
            try await link.settle(in: place)
            if isCurrent(link) { live(in: place) }
            return true
        } catch {
            if isCurrent(link) { problem = Self.describe(error) }
            return false
        }
    }

    public func imagine(_ words: String, from place: HeronPlace) async -> ImaginedPlace? {
        guard let link, mayTalk() else { return nil }
        do { return try await link.imagine(words, from: place) } catch {
            if isCurrent(link) { problem = Self.describe(error) }
            return nil
        }
    }

    // MARK: Visits

    private func visitProblem(_ issue: VisitSession.Issue, _ message: String?) {
        if let previous = visitSession.issues.removeValue(forKey: issue), problem == previous { problem = nil }
        if let message {
            visitSession.issues[issue] = message
            problem = message
        }
    }

    private func refreshVisit() async {
        let selection = visitSession
        async let looks: Void = pullLooks(selection, reportFailure: true)
        await pullVisit(live: true)
        await looks
    }

    private func pullLooks(_ selection: VisitSession, reportFailure: Bool) async {
        guard let link, let chosen, selection === visitSession else { return }
        guard !selection.isWriting else { selection.needsRefresh = true; return }
        selection.looksRequest += 1
        let request = selection.looksRequest
        do {
            let current = try await link.looks()
            guard selection === visitSession, request == selection.looksRequest, !Task.isCancelled else { return }
            looks = current
            if let pending = visitRetry.outfit, pending.look == current["heron"] {
                visitRetry.outfit = nil
                visitProblem(.wear("heron"), nil)
            }
            VisitStore.saveWardrobe(visitWardrobe, computer: chosen, settings: settings)
            visitProblem(.readLooks, nil)
        } catch {
            guard selection === visitSession, request == selection.looksRequest, !Task.isCancelled, reportFailure else { return }
            visitProblem(.readLooks, Self.describe(error))
        }
    }

    public func pullVisit() async { await pullVisit(live: false) }

    private func pullVisit(live: Bool) async {
        guard let chosen, let link else { return }
        let selection = visitSession
        guard !selection.isWriting else { selection.needsRefresh = true; return }
        selection.visitRequest += 1
        let request = selection.visitRequest
        do {
            let remote = try await link.visit()
            guard selection === visitSession, request == selection.visitRequest, !Task.isCancelled else { return }
            if live, !visitRetry.careIsLocal, VisitSync.newTreat(since: visitRecord, in: remote) != nil {
                visitFeedTick += 1
            }
            confirmVisit(remote, computer: chosen)
        } catch {
            guard selection === visitSession, request == selection.visitRequest, !Task.isCancelled else { return }
            if (error as? LinkError) == .tooOld { visitsLocalOnly = true }
            visitProblem(.readVisit, (error as? LinkError) == .tooOld ? nil : Self.describe(error))
        }
    }

    private func confirmVisit(_ record: VisitRecord, computer: String) {
        visitsLocalOnly = isDemo
        visitProblem(.readVisit, nil)
        if record.visit == visitRetry.travel {
            visitRetry.travel = nil
            visitProblem(.travel, nil)
        }
        if record.finish == visitRetry.finish {
            visitRetry.finish = nil
            visitProblem(.finish, nil)
        }
        var current = record
        if visitRetry.careIsLocal { current.care = visitRecord.care }
        storeVisit(current, computer: computer)
    }

    private func storeVisit(_ record: VisitRecord, computer: String) {
        visitRecord = VisitRecord.clean(record)
        VisitStore.saveRecord(visitRecord, computer: computer, settings: settings)
    }

    private func writeVisit(_ action: @escaping @MainActor () async -> Bool) async -> Bool {
        guard chosen != nil else { return false }
        let selection = visitSession
        let saved = await selection.write { [self] in
            guard selection === visitSession else { return false }
            return await action()
        }
        guard selection === visitSession else { return false }
        if !selection.isWriting, selection.needsRefresh {
            selection.needsRefresh = false
            await refreshVisit()
        }
        return saved && selection === visitSession
    }

    private func saveLook(_ look: AgentLook, agent: String, replacing base: StageWardrobe, pendingFinish: PBRFinish? = nil) async -> Bool {
        guard let link, let chosen else { return false }
        let selection = visitSession
        let original = visitWardrobe
        selection.looksRequest += 1
        do {
            let saved = try await link.wearCreator(look, agent: agent, expected: base.look)
            guard saved == look else { throw LinkError.refused("The computer didn't confirm the outfit.") }
        } catch LinkError.changed {
            guard selection === visitSession else { return false }
            let current = try? await link.looks()[agent]
            guard selection === visitSession else { return false }
            guard current == look else {
                if let current {
                    looks[agent] = current
                    if agent == "heron" {
                        if visitRetry.outfit?.look == current {
                            visitRetry.outfit = nil
                        } else if visitRetry.outfit != nil {
                            visitRetry.outfitBase = visitWardrobe
                        }
                        VisitStore.saveWardrobe(visitWardrobe, computer: chosen, settings: settings)
                    }
                }
                visitProblem(.wear(agent), "The outfit changed on your computer. Review it and try again.")
                return false
            }
        } catch {
            guard selection === visitSession else { return false }
            if agent == "heron", let reason = error as? LinkError, reason.isOffline {
                looks[agent] = look
                if let pendingFinish {
                    selection.visitRequest += 1
                    visitRetry.keepFinish(pendingFinish, from: original.finish)
                    visitRecord.finish = pendingFinish
                }
                visitRetry.keepOutfit(visitWardrobe, from: base)
                VisitStore.saveWardrobe(visitWardrobe, computer: chosen, settings: settings)
                visitProblem(.wear(agent), "Kept the outfit on this phone. Try Dress-Up again when connected.")
            } else {
                visitProblem(.wear(agent), Self.describe(error))
            }
            return false
        }
        guard selection === visitSession else { return false }
        looks[agent] = look
        if agent == "heron" {
            visitRetry.outfit = nil
            VisitStore.saveWardrobe(visitWardrobe, computer: chosen, settings: settings)
        }
        visitProblem(.wear(agent), nil)
        return true
    }

    /// Keep a phone copy even if the computer is too old or the reply is lost. Never resend a treat.
    private func sendVisit(_ next: VisitRecord, issue: VisitSession.Issue,
                           send: (any HeronLink) async throws -> VisitRecord) async -> Bool {
        guard let chosen else { return false }
        let selection = visitSession
        selection.visitRequest += 1
        storeVisit(next, computer: chosen)
        guard let link else { visitsLocalOnly = true; return true }
        do {
            let saved = try await send(link)
            guard selection === visitSession else { return false }
            if issue == .feed { visitRetry.careIsLocal = false }
            confirmVisit(saved, computer: chosen)
            visitProblem(issue, nil)
            return true
        } catch {
            guard selection === visitSession else { return false }
            if (error as? LinkError) == .tooOld {
                if issue == .feed { visitRetry.careIsLocal = true } else { visitsLocalOnly = true }
                visitProblem(issue, nil)
                return true
            }
            if issue == .travel { visitRetry.travel = next.visit }
            let note = issue == .feed ? "Counted on this phone. Check the count on your computer before feeding again." : "Kept on this phone. Couldn't confirm the change on your computer."
            visitProblem(issue, "\(note) \(Self.describe(error))")
            return false
        }
    }

    @discardableResult
    public func keepVisit(_ record: VisitRecord) async -> Bool {
        let next = VisitRecord.clean(record)
        return await writeVisit { [self] in
            await sendVisit(next, issue: .save) { try await $0.keepVisit(next) }
        }
    }

    func travel(to place: VisitPlace) async -> Bool {
        await writeVisit { [self] in
            var next = visitRecord
            next.visit = VisitCatalog.clean(place)
            let retry = visitRetry.travel == next.visit
            visitRetry.travel = nil
            guard next.visit != visitRecord.visit || retry else {
                visitProblem(.travel, nil)
                return true
            }
            return await sendVisit(next, issue: .travel) { try await $0.keepVisit(next, change: .travel) }
        }
    }

    private func saveFinish(_ next: PBRFinish, from shown: PBRFinish) async -> Bool {
        guard let chosen, let link else { return false }
        let selection = visitSession
        selection.visitRequest += 1
        do {
            let saved: VisitRecord
            if let expected = visitRetry.expectedFinish(for: next, from: shown) {
                do {
                    saved = try await link.replaceFinish(expected: expected, next: next)
                } catch LinkError.changed {
                    guard selection === visitSession else { return false }
                    saved = try await link.visit()
                }
            } else {
                saved = try await link.visit()
            }
            guard selection === visitSession else { return false }
            confirmVisit(saved, computer: chosen)
            visitRetry.finish = nil
            guard saved.finish == next else {
                visitProblem(.finish, "The finish changed on your computer. Review it and try again.")
                return false
            }
            visitProblem(.finish, nil)
            return true
        } catch {
            guard selection === visitSession else { return false }
            if let reason = error as? LinkError, reason.isOffline {
                visitRetry.keepFinish(next, from: shown)
                var local = visitRecord
                local.finish = next
                storeVisit(local, computer: chosen)
                visitProblem(.finish, "Kept the finish on this phone. Try Dress-Up again when connected.")
            } else {
                visitProblem(.finish, Self.describe(error))
            }
            return false
        }
    }

    func keepWardrobe(_ draft: StageWardrobe, from original: StageWardrobe) async -> Bool {
        let outfit = StageWardrobe.clean(draft)
        return await writeVisit { [self] in
            let retry = visitRetry.wardrobe(over: original) == outfit
            let changedLook = original.look != outfit.look || retry && visitRetry.outfit != nil
            let changedFinish = original.finish != outfit.finish || retry && visitRetry.finish != nil
            guard !changedLook || original.look == visitWardrobe.look,
                  !changedFinish || original.finish == visitRecord.finish else {
                problem = "The outfit changed on your computer. Review it and try again."
                return false
            }
            if !changedLook, !changedFinish {
                visitRetry.outfit = nil
                visitRetry.finish = nil
                visitProblem(.wear("heron"), nil)
                visitProblem(.finish, nil)
                return true
            }
            if changedLook {
                let base = visitRetry.base(for: outfit, from: original)
                guard await saveLook(outfit.look, agent: "heron", replacing: base, pendingFinish: changedFinish ? outfit.finish : nil) else { return false }
            }
            guard changedFinish else { return true }
            guard original.finish == visitRecord.finish else {
                problem = "The finish changed on your computer. Review it and try again."
                return false
            }
            return await saveFinish(outfit.finish, from: original.finish)
        }
    }

    @discardableResult
    public func feedHeron(_ treat: VisitTreat, at: Double = Date().timeIntervalSince1970) async -> Bool {
        await writeVisit { [self] in
            var next = visitRecord
            next.care = next.care.fed(treat, at: at)
            visitFeedTick += 1
            return await sendVisit(next, issue: .feed) { try await $0.feed(treat, at: at) }
        }
    }

    func starterName(current: String, userEdited: Bool, defaultName: String?, fallback: String) -> String {
        guard !userEdited else { return current }
        let preferred = Starter.prefilledName(current: current, userEdited: userEdited, defaultName: defaultName, fallback: fallback)
        var taken = Set(workers.map { $0.name.lowercased() })
        taken.formUnion(callable.map { $0.name.lowercased() })
        taken.insert("heron")
        var name = preferred, suffix = 2
        while taken.contains(name.lowercased()) {
            name = "\(preferred) \(suffix)"
            suffix += 1
        }
        return name
    }

    public func starters(quietly: Bool = false) async -> [Starter] {
        startersRequest += 1
        let request = startersRequest
        if let startersProblem, problem == startersProblem { problem = nil }
        startersProblem = nil
        guard let link else {
            startersProblem = "This phone is not paired with a computer."
            if !quietly { problem = startersProblem }
            return []
        }
        do {
            let found = try await link.starters()
            return isCurrent(link) && request == startersRequest && !Task.isCancelled ? found : []
        } catch {
            if isCurrent(link), request == startersRequest, !Task.isCancelled, !(error is CancellationError) {
                startersProblem = Self.describe(error)
                if !quietly { problem = startersProblem }
            }
            return []
        }
    }

    public func drawUp(_ words: String, from draft: BotDraft?) async -> DrawnBot? {
        guard link != nil, mayTalk() else { return nil }
        return await ask { try await $0.drawUp(words, from: draft) }
    }

    private func teamWriteError(_ error: Error?) {
        if let teamWriteProblem, problem == teamWriteProblem { problem = nil }
        teamWriteProblem = error.map(Self.describe)
        if let teamWriteProblem { problem = teamWriteProblem }
    }

    /// Add a bot to the team. Its id, or nil when the computer did not take it.
    public func add(_ bot: BotDraft) async -> String? {
        guard let link else { return nil }
        teamWriteError(nil)
        do {
            let id = try await link.add(bot)
            guard isCurrent(link) else { return nil }
            visitSession.looksRequest += 1
            looks[id] = bot.look
            if !callable.contains(where: { $0.id == id }) {
                remember(callable + [Callable(id: id, name: bot.name)])
            }
            await loadWorkers()
            return isCurrent(link) ? id : nil
        } catch {
            if isCurrent(link) { teamWriteError(error) }
            return nil
        }
    }

    // MARK: Several bots in one chat

    public func team(_ session: String?) -> TeamChat? { teams?.first { $0.id == session } }

    /// Bots that can be brought together: Heron and the saved ones.
    public var friends: [Worker] { workers.filter(\.saved) }

    /// Put bots together on a job. Their chat, or nil when the computer did not start it.
    public func startTeam(_ job: String, bots: [String]) async -> String? {
        guard let link, mayTalk() else { return nil }
        do {
            let id = try await link.startTeam(job, bots: bots)
            guard isCurrent(link) else { return nil }
            await loadTeams()
            await loadWorkers()
            // Another computer may have been chosen meanwhile, and the team is not on that one.
            return isCurrent(link) ? id : nil
        } catch {
            if isCurrent(link) { problem = Self.describe(error) }
            return nil
        }
    }

    /// Write in a team's chat, also while they work. `name` is whom it is for, or nil for everyone.
    @discardableResult
    public func write(_ words: String, in session: String, to name: String? = nil) async -> Bool {
        let selected = visitSelection
        if openID != session { await open(session) }
        guard selected == visitSelection, openID == session else { return false }
        return await send(name.map { "@\($0) \(words)" } ?? words)
    }

    /// The models set up on the computer. An older Heron there has no such list, which `quietly` keeps to itself.
    public func models(quietly: Bool = false) async -> ModelMenu? {
        guard let link else { return nil }
        do {
            let menu = try await link.models()
            return isCurrent(link) ? menu : nil
        } catch {
            if !quietly, isCurrent(link), !(error is CancellationError) { problem = Self.describe(error) }
            return nil
        }
    }

    /// Every model one account offers, or nil when it could not be asked.
    public func models(of account: String) async -> [String]? {
        await ask { try await $0.models(of: account) }
    }

    /// Let a bot answer with another model. True when the computer changed it.
    @discardableResult
    public func switchModel(of bot: String, to pick: ModelPick) async -> Bool {
        guard let link else { return false }
        teamWriteError(nil)
        do {
            try await link.switchModel(of: bot, to: pick)
            return isCurrent(link)
        } catch {
            if isCurrent(link) { teamWriteError(error) }
            return false
        }
    }

    /// What a call talks to.
    var line: (any HeronLink)? { link }

    /// The last thing an agent wrote in a conversation.
    public func lastWords(in session: String) async -> String? {
        guard let link, let read = try? await link.transcript(session) else { return nil }
        return read.lines.last { !$0.mine && $0.card == nil }?.text
    }

    // MARK: Computer status

    private enum HelloFields { case all, notice, approval }

    private func readHello(_ link: any HeronLink, for fields: HelloFields, expired: Date? = nil) async throws -> Hello {
        let request = UUID(), session = reads.session
        if fields != .approval { reads.notice = request }
        if fields != .notice { reads.approval = request }
        let hello: Hello
        do {
            hello = try await link.hello()
        } catch {
            guard !Task.isCancelled, reads.session == session else { throw CancellationError() }
            if case LinkError.notPaired(let why) = error {
                noLongerPaired(why)
            } else if reads.notice == request, unrestricted || fields == .notice {
                noticeUnavailable = true
                noticeWindow = nil
            }
            throw error
        }
        guard !Task.isCancelled, reads.session == session else { throw CancellationError() }
        if reads.notice == request {
            if let mode = hello.unrestrictedMode {
                unrestricted = mode.active && mode.expired != true
            } else {
                unrestricted = hello.unrestricted == true
            }
            let end = hello.unrestrictedUntil.flatMap { seconds -> Date? in
                guard unrestricted, seconds > 0, seconds < Date.distantFuture.timeIntervalSince1970 else { return nil }
                return Date(timeIntervalSince1970: seconds)
            }
            unrestrictedUntil = end
            // If the clocks disagree, keep the warning and wait for a new event or a manual retry.
            if let end, end <= max(expired ?? .distantPast, .now), expired != nil || noticeUnavailable {
                noticeUnavailable = true
                noticeWindow = nil
            } else {
                noticeUnavailable = false
                noticeWindow = end.map { UnrestrictedNotice.Window(until: $0, request: request) }
            }
        }
        if reads.approval == request { followApproval(hello) }
        return hello
    }

    func refreshNotice(expired: Date? = nil) async {
        guard let link else { return }
        _ = try? await readHello(link, for: .notice, expired: expired)
    }

    func checkNotice(_ window: UnrestrictedNotice.Window, now: Date = .now) async {
        guard window.request == reads.notice else { return }
        let delay = window.until.timeIntervalSince(now)
        if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
        guard !Task.isCancelled, window.request == reads.notice else { return }
        await refreshNotice(expired: window.until)
    }

    // MARK: Answering

    private func follow(_ now: Approving) {
        approving = now
        if now != .waiting { digits = nil }
    }

    private func followApproval(_ hello: Hello) {
        follow(hello.approving ?? .off)
        if ai != nil && ai != Self.readers(hello) {
            providerCheck = UUID()
            needsProviderRefresh = true
        }
        // A computer too old to say which key it means has the only one there is.
        guard let key = hello.approveKey, let computer = computers.first(where: { $0.id == chosen }) else { return }
        switch approving {
        case .off: break
        case .waiting: digits = signer.has(key, for: computer.id) ? hello.approveSalt.map { SigningKey.digits(publicKey: key, computer: computer, salt: $0) } : nil
        case .on:
            // With a key this phone doesn't have it can sign nothing, so it is set up again.
            // While the phone is locked it can't tell, and asks again the next time.
            if (try? signer.use(key, for: computer.id)) == false { approving = .off }
        }
    }

    /// Whether this phone can sign with a face or a finger at all.
    public var canSign: Bool { !isDemo && signer.isAvailable }

    /// Make a key that only the owner's face can use, and offer it to the computer. The owner then types `digits` there.
    public func startApproving() async {
        guard let link, let computer = computers.first(where: { $0.id == chosen }) else { return }
        let session = reads.session
        do {
            guard let key = try await signer.make(for: computer) else { return }
            // Those on screen were for the key before this one.
            guard session == reads.session else { return }
            reads.approval = nil
            digits = nil
            let salt = try await link.offer(key)
            guard session == reads.session else { return }
            reads.approval = nil
            (approving, digits) = (.waiting, SigningKey.digits(publicKey: key.publicKey, computer: computer, salt: salt))
        } catch { if session == reads.session { problem = Self.describe(error) } }
    }

    /// The exact action behind a need, as the computer will run it. What is shown before a signed yes is this and nothing else.
    func approvalCycle(for need: Need) -> UUID? {
        guard approving == .on, need.phoneMaySign else { return nil }
        if case .job = need.kind { return reads.approvalCycle }
        return needs.contains(need) ? reads.approvalCycle : nil
    }

    public func card(for need: Need) async -> ApprovalCard? {
        guard let link else { return nil }
        let session = reads.session
        do {
            let card = try await link.card(for: need)
            return session == reads.session ? card : nil
        } catch {
            guard session == reads.session else { return nil }
            problem = Self.describe(error)
            await loadNeeds()
            return nil
        }
    }

    /// Say yes to exactly what a card shows. The signature itself brings up Face ID. True when the computer took it.
    public func allow(_ need: Need, _ card: ApprovalCard) async -> Bool {
        guard let link, let chosen, !answering.contains(need.id), !Task.isCancelled,
              let cycle = approvalCycle(for: need),
              let computer = computers.first(where: { $0.id == chosen }),
              (try? ApprovalCard(card.bytes, for: need, computer: computer.fingerprint, phone: chosen)) != nil else { return false }
        let session = reads.session
        answering.insert(need.id)
        defer { if session == reads.session { answering.remove(need.id) } }
        var taken = false
        do {
            guard let signature = try await signer.sign(card.message, for: chosen, why: card.reason) else { return false }
            guard !Task.isCancelled, cycle == approvalCycle(for: need) else { return false }
            try await link.allow(card, signature: signature)
            guard session == reads.session else { return false }
            taken = true
            needs.removeAll { $0.id == need.id }
        } catch {
            guard session == reads.session else { return false }
            problem = Self.describe(error)
        }
        await loadNeeds()
        return taken && session == reads.session
    }

    /// Whether a call can show the computer that its owner holds it.
    var canProveCalls: Bool { canSign && approving == .on && status == .awake }

    /// Look at the owner's face, and get the pass for the call about to start. Nil when that is not set up, the owner
    /// stopped it, or the computer can't tell. The call then goes on without it.
    func proveCall() async -> String? {
        guard canProveCalls, let link, let chosen else { return nil }
        let session = reads.session
        do {
            let proof = try await link.callCard()
            guard session == reads.session, !Task.isCancelled,
                  let signature = try await signer.sign(proof.message, for: chosen, why: "Show \(mainName) that it's you on this call"),
                  session == reads.session, !Task.isCancelled else { return nil }
            return try await link.beginCall(proof, signature: signature)
        } catch { return nil }
    }

    /// Say no, or yes to a small thing the computer lets a phone allow as it is. A yes asks for the owner first; `confirm` does that.
    public func answer(_ need: Need, allow: Bool, confirm: () async -> Bool = { true }) async {
        guard let link, !answering.contains(need.id), !allow || (need.phoneMayAllow && !need.phoneMaySign) else { return }
        let session = reads.session
        answering.insert(need.id)
        defer { if session == reads.session { answering.remove(need.id) } }
        if allow {
            guard await confirm(), session == reads.session else { return }
        }
        do {
            try await link.answer(need, allow: allow)
            guard session == reads.session else { return }
            needs.removeAll { $0.id == need.id }
            if !allow { offerRule(after: need) }
        } catch {
            guard session == reads.session else { return }
            problem = Self.describe(error)
        }
        await loadNeeds()
    }

    var mainName: String {
        callable.first { $0.id == "heron" }?.name ?? computerSettings?.persona.name ?? "Heron"
    }

    public func name(of agent: String) -> String {
        if agent == "heron" { return mainName }
        return workers.first { $0.id == agent }?.name ?? callable.first { $0.id == agent }?.name ?? mainName
    }

    /// What the lake says while the main bot is working.
    public static func onIt(_ name: String) -> String { "\(name) is on it" }

    /// What a page says after the owner asks for a change.
    public static func pageChanging(_ name: String) -> String { "\(onIt(name)). The page changes here when it's done." }

    /// Two computers with one name are told apart by where they are.
    public func label(_ computer: Computer) -> String {
        let twins = computers.filter { $0.name == computer.name }
        guard twins.count > 1 else { return computer.name }
        let host = computer.hosts.first { host in twins.allSatisfy { $0.id == computer.id || !$0.hosts.contains(host) } } ?? computer.hosts.first
        return host.map { "\(computer.name) (\($0))" } ?? computer.name
    }

    /// The agent behind a need, by name.
    public func who(_ need: Need) -> String { need.bot ?? asker(need)?.name ?? mainName }

    func asker(_ need: Need) -> Worker? {
        // A team's bots share one chat, so there the name says who it is.
        if let bot = need.bot {
            let id = team(need.sessionId)?.members.first { $0.name == bot }?.character
            if let worker = workers.first(where: { $0.id == id }) ?? workers.first(where: { $0.name == bot }) { return worker }
        }
        return workers.first { $0.sessionId == need.sessionId }
    }

    /// What an agent waits for. Anything whose agent is not known is Heron's.
    public func needs(of agent: String) -> [Need] { needs.filter { (asker($0)?.id ?? "heron") == agent } }

    /// The part of the reply coming in that isn't in the open conversation yet. The computer saves a
    /// reply step by step, so a conversation opened halfway already holds the first of it.
    public var incoming: String? {
        guard let openID, var text = live[openID]?.text else { return nil }
        let saved = transcript?.messages ?? []
        let since = saved.lastIndex { $0.role == "user" }.map { $0 + 1 } ?? 0
        for message in saved[since...] where message.role == "assistant" {
            if let said = message.content, !said.isEmpty, let there = text.range(of: said) { text.removeSubrange(there) }
        }
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    public func title(of session: String?) -> String? {
        conversations.first { $0.id == session }.map { PageWish.short($0.title) }.flatMap { $0.isEmpty ? nil : $0 }
    }
}
