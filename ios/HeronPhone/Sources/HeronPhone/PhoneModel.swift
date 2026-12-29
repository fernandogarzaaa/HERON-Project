import Foundation
import OSLog
import HeronAvatar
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
    }

    /// A job that has just really finished.
    public struct Catch: Equatable, Sendable {
        public var job: Finished.Job
        /// The hat its agent earned with it.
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
    public private(set) var chosen: String?
    public private(set) var status = Status.connecting

    public private(set) var today = Today()
    public private(set) var workers: [Worker] = []
    public private(set) var conversations: [Conversation] = []
    public private(set) var needs: [Need] = []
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
    /// The needs being answered right now.
    public private(set) var answering: Set<String> = []

    /// The open conversation. Nil is a new one.
    public private(set) var openID: String?
    public private(set) var transcript: Transcript?
    /// What was just typed, until the computer has it.
    public private(set) var sending: String?
    public private(set) var live: [String: Live] = [:]
    /// The call that rings on this screen.
    public private(set) var ringing: Ringing?
    @ObservationIgnored private var pendingPickup: (ring: String, request: UUID)?
    @ObservationIgnored var callBusy: @MainActor () -> Bool = { false }
    var canPickUp: Bool { !usesVoices && !callBusy() }
    @ObservationIgnored private var ringsUntil: Task<Void, Never>?
    /// Every job at the chosen computer. Nil until it said so, and from one too old to say.
    var jobs: Jobs?
    var quietHours: QuietHours?
    var askRules: AskRules?
    var computerSettings: ComputerSettings?
    /// Read-only Evolution and Memory studio from the paired computer.
    var evolutionTimeline: [EvolutionTimelineItem] = []
    var memoryTimeline: [EvolutionTimelineItem] = []
    var evolutionProposals = EvolutionProposalList()
    var evolutionRevisions: [SkillEvolutionRevision] = []
    var evolutionScorecards: [SkillEvolutionScorecard] = []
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
    public private(set) var approving = Approving.off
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
    private(set) var linkSelection = UUID()
    @ObservationIgnored private var link: (any HeronLink)? {
        didSet {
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
    public private(set) var pushRelay: URL?
    /// This phone's push token, once the owner allowed notifications.
    public var pushToken: String? { didSet { Task { await enrol() } } }
    @ObservationIgnored private let pushKeys: any PushKeys
    @ObservationIgnored private let register: @Sendable (URL, String) async throws -> String
    @ObservationIgnored private let registerCard: @Sendable (URL, String, String) async throws -> String
    /// This phone's address for notifications at the relay, which vouches for the address of a card.
    private(set) var address: String?
    /// The computers that know how to notify this phone, since the app started.
    @ObservationIgnored private var enrolled: Set<String> = []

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

    public var isDemo: Bool { chosen == Self.demoID }
    public var computerName: String { isDemo ? "Demo computer" : computers.first { $0.id == chosen }.map(label) ?? "" }
    public var busy: Bool { workers.contains(where: \.isBusy) }

    /// What went wrong, in words for the owner.
    static func describe(_ error: Error) -> String {
        if let words = (error as? LocalizedError)?.errorDescription { return words }
        let what = error as NSError
        Logger(subsystem: "app.heron.phone", category: "problem").error("\(what.domain, privacy: .public) \(what.code)")
        return "Something went wrong. Try again."
    }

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
        for old in computers where old.fingerprint == made.fingerprint && old.id != made.id {
            signer.forget(old.id)
            outbox.move(from: old.id, to: made.id)
        }
        let list = [made] + computers.filter { $0.fingerprint != made.fingerprint }
        try save(list)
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
        link = id == Self.demoID ? DemoLink() : computers.first { $0.id == id }.map(connect)
        (status, today, workers, conversations, needs, answering) = (.connecting, Today(), [], [], [], [])
        lakeWeather = nil
        (openID, transcript, sending, live, lastSeq, pushRelay) = (nil, nil, nil, [:], nil, nil)
        (finished, knowsFinished, looks, steps, catches, reply, given) = (Finished(), false, [:], [:], [], nil, [:])
        (teams, teamSaid) = (nil, nil)
        (approving, digits) = (.off, nil)
        pages.follow(link)
        (voices, chosenVoices, cloning, packs) = ([], [:], nil, nil)
        (jobs, quietHours, askRules, ruleOffer, computerSettings) = (nil, nil, nil, nil, nil)
        (unrestricted, unrestrictedUntil) = (false, nil)
        (evolutionTimeline, memoryTimeline, evolutionProposals, evolutionRevisions, evolutionScorecards) = ([], [], EvolutionProposalList(), [], [])
        (evolutionLoaded, evolutionProblem) = (false, nil)
        ring(nil)
        (heardAt, askedFor, address) = (nil, nil, nil)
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
        guard chosen == id else { return }
        if let next = left.first { choose(next.id); resume() } else {
            pause()
            (chosen, link, kept, callable) = (nil, nil, [], Self.onlyHeron)
            (unrestricted, unrestrictedUntil) = (false, nil)
            pages.follow(nil)
        }
    }

    // MARK: Staying in touch

    /// Follow the computer while the app is open.
    public func resume() {
        try? read()
        reach.places.reread()
        guard listening == nil, let link else { return }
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
        debugger?.invalidate()
        notificationSession = UUID()
        debugger = nil
        linkSelection = UUID()
        stopClone()
        listening?.cancel()
        pendingPickup = nil
        clearPractice()
        status = .notPaired(why)
    }

    /// One connection, from hello to its end. True when the computer answered.
    private func follow(_ link: any HeronLink) async -> Bool {
        var reached = false
        do {
            let hello = try await link.hello()
            guard !Task.isCancelled else { return true }
            reached = true
            note(hello)
            // A different computer may own the next timeout while this one loads.
            let fading = self.fading
            // Listening first, so nothing that happens while the rest loads is missed.
            let events = link.events(since: lastSeq)
            await refresh()
            fading?.cancel()
            try Task.checkCancellation()
            status = .awake
            pushRelay = hello.pushRelay
            follow(hello)
            ai = Self.readers(hello)
            // The share sheet may have asked meanwhile.
            if let chosen { allowedAI = Self.allowed(chosen, settings) }
            if !aiToAllow.isEmpty {
                practice?.suspend()
                asksAI = true
            }
            Task { await enrol() }
            Task { await sendKept() }
            for try await event in events { await take(event) }
        } catch {
            if Task.isCancelled { return reached }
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
        guard let id = chosen, let link, let relay = pushRelay, let token = pushToken, enrolled.insert(id).inserted else { return }
        do {
            let key = try pushKeys.key(for: id)
            let address = try await register(relay, token)
            if isCurrent(link) { self.address = address }
            try await link.notify(at: PushAddress(address: address, key: key))
        } catch { enrolled.remove(id) }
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
        guard let link else { return }
        async let today = try? link.today()
        async let workers = try? link.workers()
        providerCheck = UUID()
        async let conversations = try? link.conversations()
        async let needs = try? link.needs()
        async let looks = try? link.looks()
        async let place = try? link.place()
        async let chosenVoices = try? link.chosenVoices()
        async let lakeWeather = try? link.lakeWeather()
        async let hello = try? link.hello()
        let got = await (today, workers, conversations, needs, looks, place, chosenVoices, lakeWeather, hello)
        guard isCurrent(link) else { return }
        if let v = got.0 { self.today = v }
        if let v = got.1 { meet(v) }
        if let v = got.2 { self.conversations = v }
        if let v = got.3 { self.needs = v }
        if let v = got.4 { self.looks = v }
        if let v = got.5 { live(in: v) }
        if let v = got.6 { self.chosenVoices = v }
        if let v = got.7 { self.lakeWeather = v }
        if let v = got.8 { follow(v) }
        await pullVisit()
        await loadRinging()
        await loadFinished()
        await refreshProvidersIfNeeded(over: link)
        await pages.load()
        await loadJobs()
        if got.1 != nil, got.3 != nil, isCurrent(link) { heardAt = .now }
        await loadTeams()
        if let openID { await load(openID) }
    }

    /// The answer to a question is dropped when another computer was chosen meanwhile.
    func isCurrent(_ asked: any HeronLink) -> Bool { link.map { ObjectIdentifier($0 as AnyObject) } == ObjectIdentifier(asked as AnyObject) }

    private func load(_ id: String) async {
        guard let link, !Task.isCancelled else { return }
        let selected = notificationSession
        do {
            let read = try await link.transcript(id)
            guard selected == notificationSession, !Task.isCancelled, isCurrent(link), openID == id else { return }
            transcript = read
            if !read.busy { live[id] = nil }
        } catch {
            if selected == notificationSession, !Task.isCancelled, openID == id, isCurrent(link) { problem = Self.describe(error) }
        }
    }

    private func loadNeeds() async {
        guard let link, let now = try? await link.needs(), isCurrent(link) else { return }
        (needs, heardAt) = (now, .now)
    }

    private func loadWorkers() async {
        guard let link, let now = try? await link.workers(), isCurrent(link) else { return }
        meet(now)
        heardAt = .now
    }

    /// The main bot before the computer has said its name. "Heron" is the name it starts with.
    static func defaultCallable(named name: String = "Heron") -> [Callable] {
        [Callable(id: "heron", name: name.isEmpty ? "Heron" : name)]
    }
    private static let onlyHeron = defaultCallable()
    private static func namesKey(_ computer: String) -> String { "names-\(computer)" }

    private func meet(_ now: [Worker]) {
        workers = now
        let names = now.filter { $0.id == "heron" || $0.saved }.map { Callable(id: $0.id, name: $0.name) }
        guard !names.isEmpty, names != callable, let chosen else { return }
        callable = names
        settings.set(try? JSONEncoder().encode(names), forKey: Self.namesKey(chosen))
    }

    /// Keep the main bot's chosen name on the callable list, even before the office list arrives.
    func rememberMainBot(_ name: String) {
        let named = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !named.isEmpty else { return }
        if let i = callable.firstIndex(where: { $0.id == "heron" }) {
            guard callable[i].name != named else { return }
            callable[i].name = named
        } else {
            callable.insert(Callable(id: "heron", name: named), at: 0)
        }
        if let chosen { settings.set(try? JSONEncoder().encode(callable), forKey: Self.namesKey(chosen)) }
    }

    private func loadTeams() async {
        guard let link, let now = try? await link.teams(), isCurrent(link) else { return }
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
            if let what { steps[id, default: []].append(Step(text: what)) }
            await loadWorkers()
        case "tool_end":
            live[id]?.doing = nil
            if let i = steps[id]?.firstIndex(where: { $0.state == .doing }) { steps[id]?[i].state = event.ok == false ? .failed : .done }
        case "approval", "approval_resolved", "approval_parked":
            await loadNeeds()
            await loadWorkers()
        case "ring", "ring_end": await loadRinging()
        case "phone_ask":
            guard let ask = event.ask, let link, let chosen else { return }
            reach.take(ask, from: chosen, readers: readers, mayTalk: aiToAllow.isEmpty) { _ = try? await link.report($0) }
        case "phone_ask_over":
            if let ask = event.ask { reach.takeBack(ask.id) }
        case "phone_approving":
            follow(event.approving ?? .off)
            // The answer to the offer brings the digits. If it got lost, the computer says them again. It also says which key is on.
            if approving == .on || (approving == .waiting && digits == nil), let link, let hello = try? await link.hello(), isCurrent(link) { follow(hello) }
            await loadNeeds()
        case "error":
            if id == openID { problem = event.message ?? "Heron could not finish this reply." }
        case "team_turn":
            // A turn's words stand by themselves: those before it are saved.
            live[id] = Live()
            if var now = teams, let i = now.firstIndex(where: { $0.id == id }), let who = now[i].members.firstIndex(where: { $0.name == event.bot }) {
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
        case "visit_changed":
            if let link, let looks = try? await link.looks(), isCurrent(link) { self.looks = looks }
            await pullVisit()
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
        guard let link, let now = try? await link.ringing(), isCurrent(link) else { return ring(nil) }
        ring(now)
    }

    private func ring(_ call: Ringing?) {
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

    public func open(_ id: String?) async {
        (openID, transcript, sending) = (id, nil, nil)
        if let id { await load(id) }
    }

    /// Send what was typed to the open conversation, or start a new one with it. False when it did not go out.
    @discardableResult
    public func send(_ words: String) async -> Bool {
        let asked = chosen
        do { return try await deliver(words, [], to: nil) != nil } catch {
            if chosen == asked { problem = Self.describe(error) }
            return false
        }
    }

    /// The conversation it went to, or nil when it did not go out.
    private func deliver(_ words: String, _ things: [SharedThing], to agent: String?, outside: Bool = false) async throws -> String? {
        let text = words.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, sending == nil, let link, mayTalk() else { return nil }
        let from = openID
        sending = text
        defer { sending = nil }
        let id = try await link.send(Outgoing(text, session: from, agent: agent, things: things, outside: outside))
        if isCurrent(link), openID == from {
            openID = id
            await load(id)
        }
        return id
    }

    /// Give an agent something to do in a conversation of its own. The lake shows how it goes. `outside`: the words may
    /// not be the owner's.
    @discardableResult
    public func give(_ job: String, with things: [SharedThing] = [], to agent: String, outside: Bool = false) async -> Bool {
        let asked = chosen
        reply = nil
        await open(nil)
        do {
            guard let id = try await deliver(job, things, to: agent == "heron" ? nil : agent, outside: outside) else { return false }
            if chosen == asked {
                given[id] = agent
                // A quick answer may be over already.
                if openID == id, transcript?.busy == false { await ended(id) }
            }
            return true
        } catch {
            if chosen == asked { problem = Self.describe(error) }
            return false
        }
    }

    /// What the share sheet could not send a moment ago goes out now. What has waited longer is the owner's to send.
    /// Each has a name, so one that did arrive is not done twice.
    func sendKept() async {
        guard !emptying, let chosen, let link, !isDemo, aiToAllow.isEmpty else { return }
        emptying = true
        for file in outbox.waiting(for: chosen) where isCurrent(link) {
            let age = outbox.age(file)
            if age > Outbox.longest {
                outbox.remove(file)
                problem = "Something you shared more than a week ago was never sent, and is gone now. Share it again if you still need it."
            } else if age <= Outbox.soon, await !post(file, over: link) { break }
        }
        emptying = false
        await lookAtKept()
    }

    /// The owner sends one that waited.
    func send(_ one: Outbox.Kept) async {
        guard !emptying, let link, !isDemo, mayTalk() else { return }
        emptying = true
        if await !post(one.id, over: link), isCurrent(link) { problem = "Your computer doesn't answer. It still waits here." }
        emptying = false
        await lookAtKept()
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
        if chosen == asked { kept = found }
    }

    /// Jobs of the chosen computer that should have started at a place while it didn't answer.
    public var missedJob: PlaceJob? { status == .awake ? chosen.flatMap { reach.places.missed(for: $0).first } : nil }

    /// Start one now, because the owner tapped it.
    public func start(_ job: PlaceJob) async {
        guard let link, chosen == job.computer, mayTalk() else { return }
        // Taken off first, so a second tap doesn't start it twice.
        reach.places.settle(job.id)
        do { try await link.start(job) } catch {
            reach.places.miss(job)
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

    private nonisolated static func aiKey(_ computer: String) -> String { "ai-allowed-\(computer)" }
    /// For a computer too old to name its AI.
    nonisolated static let unnamedAI = "the AI your computer uses"
    private static func readers(_ hello: Hello) -> [String] { hello.ai ?? [unnamedAI] }
    private static func allowed(_ computer: String, _ settings: UserDefaults) -> Set<String> { Set(settings.stringArray(forKey: aiKey(computer)) ?? []) }

    /// Whether the owner agreed to every one of these, also while the app is closed.
    nonisolated static func agreed(to readers: [String], computer: String, settings: UserDefaults) -> Bool {
        computer == demoID || Set(readers).isSubset(of: settings.stringArray(forKey: aiKey(computer)) ?? [])
    }

    /// The companies the owner has not said yes to, for the share sheet, which has no model of the whole app.
    static func newAI(_ hello: Hello, computer: String, _ settings: UserDefaults) -> [String] { readers(hello).filter { !allowed(computer, settings).contains($0) } }
    static func allowAI(_ names: [String], computer: String, _ settings: UserDefaults) {
        settings.set(allowed(computer, settings).union(names).sorted(), forKey: aiKey(computer))
    }

    /// Who reads what goes to the chosen computer. Nobody in the demo.
    var readers: [String] { isDemo ? [] : ai ?? [Self.unnamedAI] }

    /// The companies the owner has not been asked about, or has not said yes to.
    public var aiToAllow: [String] { isDemo ? [] : (ai ?? []).filter { !allowedAI.contains($0) } }

    /// Those the owner has said yes to.
    public var aiAllowed: [String] { (ai ?? []).filter(allowedAI.contains) }

    public func allowAI() {
        guard let chosen else { return }
        Self.allowAI(ai ?? [], computer: chosen, settings)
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
        return PracticeStore(voice: voice, paired: true) { [weak self] request in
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
        case .say, .finish: .turn
        case .one, .room: practice?.isConnecting == true ? .setup : .history
        case .delete, .discardEmpty: .history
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
        } catch LinkError.unreachable {
            if practice === room, isCurrent(link), !room.isConnecting { room.suspend() }
            throw LinkError.unreachable
        }
    }

    // MARK: Looks and calls

    public func look(of agent: String) -> AgentLook { looks[agent] ?? AgentLook() }

    /// True when the computer kept it.
    @discardableResult
    public func wear(_ look: AgentLook, agent: String) async -> Bool {
        guard let link else { return false }
        do {
            try await link.wear(look, agent: agent)
            if isCurrent(link) { looks[agent] = look }
            return true
        } catch {
            if isCurrent(link) { problem = Self.describe(error) }
            return false
        }
    }

    /// `look` is the one being tried on, when it isn't the saved one.
    public func describe(_ words: String, agent: String, from look: AgentLook? = nil) async -> Fitting? {
        guard let link, mayTalk() else { return nil }
        do { return try await link.describe(words, agent: agent, from: look ?? self.look(of: agent)) } catch {
            if isCurrent(link) { problem = Self.describe(error) }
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

    /// Load Travel, finish, and feeding from the computer. Offline and older computers keep the phone's copy.
    public func pullVisit() async {
        guard let chosen else { return }
        let local = VisitStore.loadRecord(computer: chosen, settings: settings)
        visitRecord = local
        guard let link else { return }
        do {
            let remote = try await link.visit()
            guard isCurrent(link) else { return }
            visitRecord = VisitSync.fallback(local: local, remote: remote, failed: false)
            VisitStore.saveRecord(visitRecord, computer: chosen, settings: settings)
        } catch {
            visitRecord = VisitSync.fallback(local: local, remote: nil, failed: true)
            if (error as? LinkError) == .tooOld { return }
            if isCurrent(link), !isDemo { problem = Self.describe(error) }
        }
    }

    /// Keep Travel, finish, and feeding. True when the computer kept it, or when this phone is offline or in demo.
    @discardableResult
    public func keepVisit(_ record: VisitRecord) async -> Bool {
        guard let chosen else { return false }
        let clean = VisitRecord.clean(record)
        visitRecord = clean
        VisitStore.saveRecord(clean, computer: chosen, settings: settings)
        guard let link else { return true }
        do {
            let saved = try await link.keepVisit(clean)
            guard isCurrent(link) else { return true }
            visitRecord = VisitRecord.clean(saved)
            VisitStore.saveRecord(visitRecord, computer: chosen, settings: settings)
            return true
        } catch {
            if (error as? LinkError) == .tooOld { return true }
            if isCurrent(link) { problem = Self.describe(error) }
            return false
        }
    }

    /// Give Heron a treat. True when the count is kept.
    @discardableResult
    public func feedHeron(_ treat: VisitTreat, at: Double = Date().timeIntervalSince1970) async -> Bool {
        guard let chosen else { return false }
        var next = visitRecord
        next.care = next.care.fed(treat, at: at)
        visitRecord = next
        VisitStore.saveRecord(next, computer: chosen, settings: settings)
        guard let link else { return true }
        do {
            let saved = try await link.feed(treat, at: at)
            guard isCurrent(link) else { return true }
            visitRecord = VisitRecord.clean(saved)
            VisitStore.saveRecord(visitRecord, computer: chosen, settings: settings)
            return true
        } catch {
            if (error as? LinkError) == .tooOld {
                _ = await keepVisit(next)
                return true
            }
            if isCurrent(link) { problem = Self.describe(error) }
            return false
        }
    }

    public func starters() async -> [Starter] {
        guard let link else {
            problem = "This phone is not paired with a computer."
            return []
        }
        do { return try await link.starters() } catch {
            if isCurrent(link) { problem = Self.describe(error) }
            return []
        }
    }

    public func drawUp(_ words: String, from draft: BotDraft?) async -> DrawnBot? {
        guard let link, mayTalk() else { return nil }
        do { return try await link.drawUp(words, from: draft) } catch {
            if isCurrent(link) { problem = Self.describe(error) }
            return nil
        }
    }

    /// Add a bot to the team. Its id, or nil when the computer did not take it.
    public func add(_ bot: BotDraft) async -> String? {
        guard let link else { return nil }
        do {
            let id = try await link.add(bot)
            guard isCurrent(link) else { return nil }
            looks[id] = bot.look
            await loadWorkers()
            return id
        } catch {
            if isCurrent(link) { problem = Self.describe(error) }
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
            return id
        } catch {
            if isCurrent(link) { problem = Self.describe(error) }
            return nil
        }
    }

    /// Write in a team's chat, also while they work. `name` is whom it is for, or nil for everyone.
    @discardableResult
    public func write(_ words: String, in session: String, to name: String? = nil) async -> Bool {
        if openID != session { await open(session) }
        return await send(name.map { "@\($0) \(words)" } ?? words)
    }

    /// The models set up on the computer. An older Heron there has no such list, which `quietly` keeps to itself.
    public func models(quietly: Bool = false) async -> ModelMenu? {
        guard let link else { return nil }
        do { return try await link.models() } catch {
            if !quietly, isCurrent(link) { problem = Self.describe(error) }
            return nil
        }
    }

    /// Every model one account offers, or nil when it could not be asked.
    public func models(of account: String) async -> [String]? {
        guard let link else { return nil }
        do { return try await link.models(of: account) } catch {
            if isCurrent(link), !(error is CancellationError) { problem = Self.describe(error) }
            return nil
        }
    }

    /// Let a bot answer with another model. True when the computer changed it.
    @discardableResult
    public func switchModel(of bot: String, to pick: ModelPick) async -> Bool {
        guard let link else { return false }
        do {
            try await link.switchModel(of: bot, to: pick)
            return true
        } catch {
            if isCurrent(link) { problem = Self.describe(error) }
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

    // MARK: Answering

    private func follow(_ now: Approving) {
        approving = now
        if now != .waiting { digits = nil }
    }

    private func follow(_ hello: Hello) {
        if let mode = hello.unrestrictedMode {
            unrestricted = mode.active && mode.expired != true
        } else {
            unrestricted = hello.unrestricted == true
        }
        unrestrictedUntil = hello.unrestrictedUntil.map { Date(timeIntervalSince1970: $0) }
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
        do {
            guard let key = try await signer.make(for: computer) else { return }
            // Those on screen were for the key before this one.
            if isCurrent(link) { digits = nil }
            let salt = try await link.offer(key)
            guard isCurrent(link) else { return }
            (approving, digits) = (.waiting, SigningKey.digits(publicKey: key.publicKey, computer: computer, salt: salt))
        } catch { if isCurrent(link) { problem = Self.describe(error) } }
    }

    /// The exact action behind a need, as the computer will run it. What is shown before a signed yes is this and nothing else.
    public func card(for need: Need) async -> ApprovalCard? {
        guard let link else { return nil }
        do { return try await link.card(for: need) } catch {
            if isCurrent(link) { problem = Self.describe(error) }
            await loadNeeds()
            return nil
        }
    }

    /// Say yes to exactly what a card shows. The signature itself brings up Face ID. True when the computer took it.
    public func allow(_ need: Need, _ card: ApprovalCard) async -> Bool {
        guard let link, let chosen, !answering.contains(need.id) else { return false }
        answering.insert(need.id)
        defer { answering.remove(need.id) }
        var taken = false
        do {
            guard let signature = try await signer.sign(card.message, for: chosen, why: card.reason) else { return false }
            try await link.allow(card, signature: signature)
            taken = true
            if isCurrent(link) { needs.removeAll { $0.id == need.id } }
        } catch { if isCurrent(link) { problem = Self.describe(error) } }
        await loadNeeds()
        return taken
    }

    /// Say no, or yes to a small thing the computer lets a phone allow as it is. A yes asks for the owner first; `confirm` does that.
    public func answer(_ need: Need, allow: Bool, confirm: () async -> Bool = { true }) async {
        guard let link, !answering.contains(need.id), !allow || need.phoneMayAllow else { return }
        answering.insert(need.id)
        defer { answering.remove(need.id) }
        if allow {
            guard await confirm() else { return }
        }
        do {
            try await link.answer(need, allow: allow)
            if isCurrent(link) {
                needs.removeAll { $0.id == need.id }
                if !allow { offerRule(after: need) }
            }
        } catch { if isCurrent(link) { problem = Self.describe(error) } }
        await loadNeeds()
    }

    public func name(of agent: String) -> String {
        workers.first { $0.id == agent }?.name
            ?? callable.first { $0.id == agent }?.name
            ?? (agent == "heron" ? computerSettings?.persona.name : nil)
            ?? "Heron"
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
    public func who(_ need: Need) -> String { need.bot ?? asker(need)?.name ?? name(of: "heron") }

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
