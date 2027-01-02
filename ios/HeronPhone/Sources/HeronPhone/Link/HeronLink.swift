import Foundation
import OSLog
#if !HERON_SHARE_EXTENSION
import HeronAvatar
import HeronInspector
import HeronPlaces
import HeronPractice

/// Everything the phone asks of a computer.
#endif
public protocol HeronLink: Sendable {
    func hello() async throws -> Hello
    #if !HERON_SHARE_EXTENSION
    func today() async throws -> Today
    func workers() async throws -> [Worker]
    /// The same agents, with what the Mac's office shows besides.
    func office() async throws -> Office
    /// How the owner arranged the office, as JSON for `OfficePlanner`. Nil from a computer that doesn't tell a phone.
    func officeRoom() async throws -> Data?
    func conversations() async throws -> [Conversation]
    func transcript(_ id: String) async throws -> Transcript
    func citation(_ source: FileCitation, in session: String) async throws -> Data
    func needs() async throws -> [Need]
    func answer(_ need: Need, allow: Bool) async throws
    /// Offer the computer the key this phone will sign with. It counts once the six digits are typed there.
    /// Returns the salt for those digits.
    func offer(_ key: SigningKey) async throws -> Data
    /// The exact action behind a need, to show and to sign.
    func card(for need: Need) async throws -> ApprovalCard
    /// Send the signed yes. It works once.
    func allow(_ card: ApprovalCard, signature: Data) async throws
    /// What to sign so the computer knows that the owner holds the call about to start.
    func callCard() async throws -> CallProof
    /// Send it signed. Returns the pass that goes with each phrase of the call.
    func beginCall(_ proof: CallProof, signature: Data) async throws -> String
    /// The pass counts no longer: the call is over, or can't show who speaks.
    func endCall(_ pass: String) async throws
    func finished() async throws -> Finished
    /// How every agent looks, by id.
    func looks() async throws -> [String: AgentLook]
    func wear(_ look: AgentLook, agent: String) async throws
    func wearCreator(_ look: AgentLook, agent: String, expected: AgentLook) async throws -> AgentLook
    func describe(_ words: String, agent: String, from look: AgentLook) async throws -> Fitting
    /// Where everyone lives, as the computer keeps it.
    func place() async throws -> HeronPlace
    func settle(in place: HeronPlace) async throws
    /// Travel, Dress-Up finish, and feeding, as the computer keeps them.
    func visit() async throws -> VisitRecord
    func keepVisit(_ record: VisitRecord) async throws -> VisitRecord
    func replaceFinish(expected: PBRFinish, next: PBRFinish) async throws -> VisitRecord
    func keepVisit(_ record: VisitRecord, change: VisitChange) async throws -> VisitRecord
    func feed(_ treat: VisitTreat, at: Double) async throws -> VisitRecord
    func practice(_ request: PracticeRequest) async throws -> Data
    func practiceSpeech(_ text: String, as person: PracticePerson) async throws -> Data?
    /// A place made from the owner's words, to try. Nothing is saved.
    func imagine(_ words: String, from place: HeronPlace) async throws -> ImaginedPlace
    /// Ready-made helpers to start a new bot from.
    func starters() async throws -> [Starter]
    /// A new bot drawn up from the owner's words, or a draft changed by them. Nothing is saved.
    func drawUp(_ words: String, from draft: BotDraft?) async throws -> DrawnBot
    /// Add the bot, and return its id. It always asks first: what it may do is not the phone's to say.
    func add(_ bot: BotDraft) async throws -> String
    /// Chats where several bots work together, the one that changed last first.
    func teams() async throws -> [TeamChat]
    /// Put bots together on a job, by their ids. Returns their chat.
    func startTeam(_ job: String, bots: [String]) async throws -> String
    /// The models set up on the computer, and what each bot answers with.
    func models() async throws -> ModelMenu
    /// Every model one account offers. The computer asks for them.
    func models(of account: String) async throws -> [String]
    func switchModel(of bot: String, to pick: ModelPick) async throws
    /// A sentence in the agent's own voice: 16-bit little-endian samples, mono, 24,000 a second. Nil when the computer can't speak it.
    func speak(_ text: String, agent: String) async throws -> Data?
    /// The voices of the computer, and by agent the ones they speak with.
    func voices() async throws -> [Voice]
    func chosenVoices() async throws -> [String: Voice]
    func choose(_ voice: Voice, agent: String) async throws -> Voice
    /// A few words in a voice, as `speak` gives them.
    func sample(_ voice: Voice) async throws -> Data?
    func cloning() async throws -> Cloning
    func voicePacks() async throws -> VoicePacks
    /// Have the computer download voices, or an engine that copies them. One at a time.
    func download(_ want: VoicePacks.Want) async throws -> VoicePacks
    func cancelDownload() async throws
    func remove(_ want: VoicePacks.Want) async throws -> VoicePacks
    /// The texts to read aloud. `mine` says that it is the owner's own voice.
    func startClone(_ name: String, mine: Bool) async throws -> Reading
    /// One text as it was read. The last one gives the copy.
    func read(_ reading: Reading, page: Int, sound: Data) async throws -> Voice?
    func stopClone() async throws
    func deleteClone(_ id: String) async throws
    /// Say something to an agent on a call. The first event says who took it, the rest is the answer.
    func say(_ said: Said) async throws -> AsyncThrowingStream<HeronEvent, Error>
    /// Send a message and return the conversation it went to.
    #endif
    func send(_ message: Outgoing) async throws -> String
    /// Start a job at a place, as a conversation of its own.
    #if !HERON_SHARE_EXTENSION
    func start(_ job: PlaceJob) async throws
    func stop(_ session: String) async throws
    /// What Heron made and keeps, the last changed first.
    func pages() async throws -> [LittlePage]
    func page(_ id: Int) async throws -> PageReading
    /// An earlier version of it. The computer doesn't keep every one.
    func page(_ id: Int, version: Int) async throws -> PageReading
    /// Save the owner's change over the version it was made on, and get the new one's number.
    func change(page id: Int, base: Int, content: String) async throws -> Int
    /// Keep a page on the lake, or take it off.
    func keep(page id: Int, _ kept: Bool) async throws
    /// The call from an agent that rings now.
    func ringing() async throws -> Ringing?
    /// Take a call or put it away. Only the first device that does so gets through.
    func endRing(_ id: String, _ how: Ringing.End) async throws -> Opening
    func jobs() async throws -> Jobs
    /// Pause a job, or go on with one a phone paused.
    func turn(job: Int, on: Bool) async throws -> Jobs
    /// Run a job once now. What needs a yes at its usual time needs one now.
    func run(job: Int) async throws
    /// What the owner did with the focus timer here. Returns the timer as the computer has it then.
    func share(_ focus: SharedFocus) async throws -> SharedFocus
    func quietHours() async throws -> QuietHours
    /// Without times there are none.
    func setQuietHours(from: String?, to: String?) async throws -> QuietHours
    func askRules() async throws -> AskRules
    func add(_ rule: NewRule) async throws -> AskRules
    func computerSettings() async throws -> ComputerSettings
    func saveComputerSettings(_ patch: ComputerSettingsPatch) async throws -> ComputerSettings
    func debugger(_ request: DebuggerRequest) async throws -> Data
    /// Read-only Evolution and Memory studio. Approving, rejecting, and rolling back stay on the Mac.
    func evolutionTimeline() async throws -> [EvolutionTimelineItem]
    func evolutionProposals() async throws -> EvolutionProposalList
    func evolutionRevisions() async throws -> [SkillEvolutionRevision]
    func evolutionScorecards() async throws -> [SkillEvolutionScorecard]
    /// Sessions other AI tools keep on the computer. `all` includes finished ones.
    func inheritedSessions(all: Bool) async throws -> InheritedSessions
    /// Nil leaves that switch as it is.
    func setInherit(enabled: Bool?, onLimit: InheritedSessions.OnLimit?) async throws -> InheritSwitch
    /// Continues a session in a new conversation. `account` is a model account's id, or "settings".
    func continueInherited(key: String, account: String?, copy: Bool) async throws -> ContinuedSession
    func continueInherited(key: String, account: String?, copy: Bool, sessionRef: String?) async throws -> ContinuedSession
    /// Say how to notify this phone, or with nil that it takes no notifications.
    func notify(at address: PushAddress?) async throws
    /// Say how to keep this phone's Lock Screen card up to date, or with nil that there is none.
    func follow(card: CardAddress?) async throws
    /// The app goes out of sight: let go of what costs something to keep.
    #endif
    func rest() async
    /// Answer what an agent asked of this phone.
    #if !HERON_SHARE_EXTENSION
    func report(_ answer: PhoneAnswer) async throws
    /// Everything that happens on the computer from now on, or after `since`. It ends with an error
    /// when the computer can't be reached any more.
    func events(since: Int?) -> AsyncThrowingStream<HeronEvent, Error>
    #endif
}

public extension HeronLink {
    func rest() async {}
    #if !HERON_SHARE_EXTENSION
    func office() async throws -> Office { Office(agents: try await workers()) }
    func officeRoom() async throws -> Data? { nil }
    func wearCreator(_ look: AgentLook, agent: String, expected: AgentLook) async throws -> AgentLook { throw LinkError.tooOld }

    func citation(_ source: FileCitation, in session: String) async throws -> Data { throw LinkError.tooOld }
    func ringing() async throws -> Ringing? { nil }
    func endRing(_ id: String, _ how: Ringing.End) async throws -> Opening { throw LinkError.refused("This call is already over.") }
    func jobs() async throws -> Jobs { throw LinkError.tooOld }
    func turn(job: Int, on: Bool) async throws -> Jobs { throw LinkError.tooOld }
    func run(job: Int) async throws { throw LinkError.tooOld }
    func share(_ focus: SharedFocus) async throws -> SharedFocus { focus }
    func quietHours() async throws -> QuietHours { throw LinkError.tooOld }
    func setQuietHours(from: String?, to: String?) async throws -> QuietHours { throw LinkError.tooOld }
    func askRules() async throws -> AskRules { throw LinkError.tooOld }
    func add(_ rule: NewRule) async throws -> AskRules { throw LinkError.tooOld }
    func computerSettings() async throws -> ComputerSettings { throw LinkError.tooOld }
    func saveComputerSettings(_ patch: ComputerSettingsPatch) async throws -> ComputerSettings { throw LinkError.tooOld }
    func debugger(_ request: DebuggerRequest) async throws -> Data { throw LinkError.tooOld }
    func evolutionTimeline() async throws -> [EvolutionTimelineItem] { throw LinkError.tooOld }
    func evolutionProposals() async throws -> EvolutionProposalList { throw LinkError.tooOld }
    func evolutionRevisions() async throws -> [SkillEvolutionRevision] { throw LinkError.tooOld }
    func evolutionScorecards() async throws -> [SkillEvolutionScorecard] { throw LinkError.tooOld }
    func inheritedSessions(all: Bool) async throws -> InheritedSessions { throw LinkError.tooOld }
    func setInherit(enabled: Bool?, onLimit: InheritedSessions.OnLimit?) async throws -> InheritSwitch { throw LinkError.tooOld }
    func continueInherited(key: String, account: String?, copy: Bool) async throws -> ContinuedSession { throw LinkError.tooOld }
    func continueInherited(key: String, account: String?, copy: Bool, sessionRef: String?) async throws -> ContinuedSession {
        guard sessionRef == nil else { throw LinkError.tooOld }
        return try await continueInherited(key: key, account: account, copy: copy)
    }
    func follow(card: CardAddress?) async throws {}
    func report(_ answer: PhoneAnswer) async throws {}
    func practice(_ request: PracticeRequest) async throws -> Data { throw LinkError.tooOld }
    func practiceSpeech(_ text: String, as person: PracticePerson) async throws -> Data? { nil }
    func visit() async throws -> VisitRecord { throw LinkError.tooOld }
    /// Today's lake weather name, such as `rain` or `clouds`. Nil when the computer is too old to say.
    func keepVisit(_ record: VisitRecord) async throws -> VisitRecord { throw LinkError.tooOld }
    func replaceFinish(expected: PBRFinish, next: PBRFinish) async throws -> VisitRecord { throw LinkError.tooOld }
    func keepVisit(_ record: VisitRecord, change: VisitChange) async throws -> VisitRecord { try await keepVisit(record) }
    func feed(_ treat: VisitTreat, at: Double) async throws -> VisitRecord { throw LinkError.tooOld }
    func page(_ id: Int, version: Int) async throws -> PageReading { throw LinkError.tooOld }
    func start(_ job: PlaceJob) async throws { _ = try await send(Outgoing(job.words, agent: job.agent == "heron" ? nil : job.agent)) }
    #endif
}

struct PracticeViewOnly: LocalizedError {
    var errorDescription: String? { "This phone can only view practices. Check its access on your Mac." }
}

public enum LinkError: LocalizedError, Equatable {
    static func describe(_ error: Error) -> String {
        if let words = (error as? LocalizedError)?.errorDescription { return words }
        let what = error as NSError
        Logger(subsystem: "app.heron.phone", category: "problem").error("\(what.domain, privacy: .public) \(what.code)")
        return "Something went wrong. Try again."
    }

    case unreachable
    /// Something answered with another certificate than the one this phone was paired with.
    case anotherComputer
    /// The only way in from here is the relay, which carries nothing more before this moment.
    case relayFull(until: Date)
    /// The computer removed this phone.
    case notPaired(String)
    case busy
    /// A page was changed by Heron or on another device since it was read.
    case changed
    case refused(String)

    static let tooOld = LinkError.refused("Update Heron on your computer to do this from here.")

    public var errorDescription: String? {
        switch self {
        case .unreachable: "Your computer doesn't answer. Check that it is awake and online, and that Heron is open there."
        case .anotherComputer: "Something else answered at your computer's address. If Heron was set up again there, pair this phone with it again."
        case .relayFull(let until): "Heron's free connection is full for today. It works again at \(until.formatted(date: .omitted, time: .shortened)). On the same Wi-Fi as your computer, Heron still works."
        case .notPaired(let why), .refused(let why): why
        case .busy: "A reply is still coming in. Stop it first, or wait."
        case .changed: "This page changed while you wrote on it. Look at it again."
        }
    }
}

/// A paired computer over HTTPS that accepts only the certificate from the scanned code.
public actor ComputerLink: HeronLink {
    private let computer: Computer
    private let session: URLSession
    private let tunnel: RelayTunnel?
    /// The address that answered last.
    private var good: Address?

    struct Address: Equatable, Sendable { var host: String; var port: Int }

    public init(_ computer: Computer) {
        self.computer = computer
        session = Self.session(computer.fingerprint)
        tunnel = computer.relay.flatMap { $0.isUsable ? RelayTunnel($0) : nil }
    }

    deinit {
        session.invalidateAndCancel()
        tunnel?.close()
    }

    private static func session(_ fingerprint: String) -> URLSession {
        let settings = URLSessionConfiguration.ephemeral
        settings.timeoutIntervalForRequest = 30
        settings.waitsForConnectivity = false
        return URLSession(configuration: settings, delegate: PinnedTrust(fingerprint: fingerprint), delegateQueue: nil)
    }

    // MARK: Pairing

    private struct Paired: Decodable { var id: String; var key: String; var computer: String; var relay: Relay? }
    private struct Refusal: Decodable { var error: String? }

    /// Trade the scanned code for a key of this phone's own.
    #if !HERON_SHARE_EXTENSION
    public static func pair(_ link: PairLink, phoneName: String) async throws -> Computer {
        let session = session(link.fingerprint)
        defer { session.finishTasksAndInvalidate() }
        // The code works once, so it goes to one address that is known to answer.
        let tunnel = link.relay.map { RelayTunnel($0) }
        defer { tunnel?.close() }
        guard let host = await reach(link.hosts, port: link.port, tunnel: tunnel, session: session) else { throw silence(tunnel, session) }
        let body = try JSONEncoder().encode(["code": link.code, "name": phoneName])
        let data = try await fetch(request(host, "/pair", key: "", body: body), session)
        let made = try Wire.decode(Paired.self, data)
        return Computer(id: made.id, name: made.computer, hosts: link.hosts, port: link.port, fingerprint: link.fingerprint, key: made.key, relay: made.relay)
    }

    // MARK: Requests

    #endif
    static func request(_ address: Address, _ path: String, query: [URLQueryItem] = [], method: String? = nil, key: String, body: Data? = nil) -> URLRequest {
        var parts = URLComponents()
        parts.path = "/api" + path
        if !query.isEmpty {
            parts.queryItems = query
            // The server reads a literal plus in a query as a space.
            parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        }
        return request(address, parts, method: method, key: key, body: body)
    }

    #if !HERON_SHARE_EXTENSION
    static func request(_ address: Address, debugger: DebuggerRequest, key: String) -> URLRequest {
        let wire = debugger.wire
        var parts = URLComponents()
        parts.percentEncodedPath = "/api" + wire.path
        if !wire.query.isEmpty {
            parts.queryItems = wire.query
            // The server reads a literal plus in a query as a space.
            parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        }
        return request(address, parts, method: wire.method, key: key, body: debugger.body)
    }

    #endif
    private static func request(_ address: Address, _ target: URLComponents, method: String?, key: String, body: Data?) -> URLRequest {
        var parts = target
        (parts.scheme, parts.host, parts.port) = ("https", address.host, address.port)
        // Hosts are checked when a link is read and when the computer sends new ones.
        var request = URLRequest(url: parts.url ?? URL(string: "https://invalid.invalid")!)
        if !key.isEmpty { request.setValue(key, forHTTPHeaderField: "x-heron-token") }
        if let body {
            request.httpMethod = "POST"
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "content-type")
        }
        if let method { request.httpMethod = method }
        return request
    }

    /// The first address behind which the pinned certificate answers. Nothing secret is sent to find out.
    private static func firstToAnswer(_ addresses: [Address], session: URLSession) async -> Address? {
        await withTaskGroup(of: Address?.self) { group in
            for host in addresses {
                group.addTask {
                    var probe = request(host, "/phone", key: "")
                    probe.timeoutInterval = 8
                    return (try? await session.data(for: probe)) == nil ? nil : host
                }
            }
            for await host in group {
                if let host {
                    group.cancelAll()
                    return host
                }
            }
            return nil
        }
    }

    /// Straight to the computer when it can be reached, and through the relay when it can't.
    private static func reach(_ hosts: [String], port: Int, tunnel: RelayTunnel?, session: URLSession) async -> Address? {
        let trust = session.delegate as? PinnedTrust
        trust?.sawAnother = false
        let answered = await withTaskGroup(of: Address?.self) { (group) -> Address? in
            group.addTask { await firstToAnswer(hosts.map { Address(host: $0, port: port) }, session: session) }
            if let tunnel {
                group.addTask {
                    // At home the computer answers well within this. Elsewhere its addresses stay silent for long.
                    try? await Task.sleep(for: .seconds(1))
                    guard !Task.isCancelled, let port = try? await tunnel.open() else { return nil }
                    return await firstToAnswer([Address(host: "127.0.0.1", port: port)], session: session)
                }
            }
            for await found in group {
                if let found {
                    group.cancelAll()
                    return found
                }
            }
            return nil
        }
        // The computer answered, so an old address that now belongs to another one says nothing about it.
        if answered != nil { trust?.sawAnother = false }
        return answered
    }

    /// Why nothing answered.
    static func silence(_ tunnel: RelayTunnel?, _ session: URLSession) -> LinkError {
        if sawAnother(session) { return .anotherComputer }
        return tunnel?.fullUntil.map { .relayFull(until: $0) } ?? .unreachable
    }

    private static func sawAnother(_ session: URLSession) -> Bool { (session.delegate as? PinnedTrust)?.sawAnother == true }

    /// The app gave the request up. A wrong certificate ends one in the same way.
    static func isCancelled(_ error: URLError, _ session: URLSession) -> Bool { error.code == .cancelled && !sawAnother(session) }

    private func address() async throws -> Address {
        if let good { return good }
        guard let found = await Self.reach(computer.hosts, port: computer.port, tunnel: tunnel, session: session) else { throw Self.silence(tunnel, session) }
        good = found
        return found
    }

    static func check(_ response: URLResponse, _ body: Data) throws {
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard !(200..<300).contains(status) else { return }
        let why = (try? Wire.decode(Refusal.self, body))?.error
        switch status {
        case 400 where response.url?.path.hasPrefix("/api/looks/") == true && why == "Say which look.": throw LinkError.tooOld
        case 401: throw LinkError.notPaired(why ?? "This phone is not paired with this computer.")
        case 403 where response.url?.path == "/api/practice" || response.url?.path.hasPrefix("/api/practice/") == true:
            throw PracticeViewOnly()
        case 409 where response.url?.path == "/api/visit": throw LinkError.changed
        case 409 where response.url?.path.hasPrefix("/api/looks/") == true: throw LinkError.changed
        case 409 where response.url?.path.hasPrefix("/api/artifacts/") == true: throw LinkError.changed
        case 409: throw response.url?.path == "/api/chat" ? LinkError.busy : LinkError.refused(why ?? "This changed. Look at it again.")
        case 428: throw LinkError.refused("Open Heron on your computer and read its notice first.")
        case 404, 405:
            if let path = response.url?.path, path == "/api/visit" || path == "/api/visit/feed" { throw LinkError.tooOld }
            fallthrough
        default: throw LinkError.refused(why ?? "Your computer answered with an error (\(status)).")
        }
    }

    private static func fetch(_ request: URLRequest, _ session: URLSession) async throws -> Data {
        let (data, response): (Data, URLResponse)
        do { (data, response) = try await session.data(for: request) } catch let e as URLError {
            if isCancelled(e, session) { throw CancellationError() }
            throw LinkError.unreachable
        }
        try check(response, data)
        return data
    }

    func call(_ path: String, query: [URLQueryItem] = [], body: Data? = nil) async throws -> Data {
        let request = Self.request(try await address(), path, query: query, key: computer.key, body: body)
        do { return try await Self.fetch(request, session) } catch LinkError.unreachable {
            // The phone may have changed networks. Only a question is safe to ask twice.
            good = nil
            guard body == nil else { throw LinkError.unreachable }
            return try await Self.fetch(Self.request(try await address(), path, query: query, key: computer.key), session)
        }
    }

    #if !HERON_SHARE_EXTENSION
    public func debugger(_ request: DebuggerRequest) async throws -> Data {
        func send() async throws -> Data {
            let urlRequest = Self.request(try await address(), debugger: request, key: computer.key)
            return try await Self.fetch(urlRequest, session)
        }
        do { return try await send() } catch LinkError.unreachable {
            good = nil
            guard request.wire.method == "GET" else { throw LinkError.unreachable }
            return try await send()
        }
    }

    func delete(_ path: String) async throws {
        _ = try await Self.fetch(Self.request(try await address(), path, method: "DELETE", key: computer.key), session)
    }

    #endif
    func get<T: Decodable>(_ type: T.Type, _ path: String) async throws -> T { try Wire.decode(type, try await call(path)) }

    private struct Message: Encodable {
        struct Thing: Encodable { var name: String; var data: Data?; var text: String?; var link: URL? }
        var message: String; var session_id: String?; var agent: String?; var attachments: [Thing]?; var outside: Bool?
    }

    // MARK: HeronLink

    public func hello() async throws -> Hello { try await get(Hello.self, "/phone") }
    #if !HERON_SHARE_EXTENSION
    public func today() async throws -> Today { try await get(Today.self, "/today") }
    public func workers() async throws -> [Worker] { try await office().agents }

    public func office() async throws -> Office {
        let data = try await call("/office")
        var office = try Wire.decode(Office.self, data)
        office.now = try? JSONDecoder().decode(OfficeNow.self, from: data)
        return office
    }

    public func officeRoom() async throws -> Data? {
        let answer = try JSONSerialization.jsonObject(with: try await call("/office/room")) as? [String: Any]
        return try answer?["plan"].map { try JSONSerialization.data(withJSONObject: $0, options: .fragmentsAllowed) }
    }
    public func conversations() async throws -> [Conversation] { try await get([Conversation].self, "/sessions") }
    public func transcript(_ id: String) async throws -> Transcript { try await get(Transcript.self, "/sessions/\(id)") }

    public func citation(_ source: FileCitation, in session: String) async throws -> Data {
        try await call("/files/citation", body: source.request(in: session))
    }

    public func needs() async throws -> [Need] {
        async let live = get([Need].self, "/approvals/live")
        async let parked = get([Need].self, "/approvals")
        return try await live + parked
    }

    public func answer(_ need: Need, allow: Bool) async throws {
        switch need.kind {
        case .live(let id): _ = try await call("/approve", body: JSONEncoder().encode(["id": id, "decision": allow ? "once" : "deny"]))
        case .parked(let id): _ = try await call("/approvals/\(id)", body: JSONEncoder().encode(["action": allow ? "approve" : "dismiss", "card": need.card]))
        // A job is run with a signed yes or not at all.
        case .job: break
        }
    }

    public func start(_ job: PlaceJob) async throws {
        if job.outside { try await checkMark() }
        _ = try await send(try JSONEncoder().encode(Message(message: job.words, agent: job.agent == "heron" ? nil : job.agent, outside: job.outside ? true : nil)), name: job.run)
    }

    /// A computer that doesn't know the mark would take words from outside for the owner's own.
    #endif
    private func checkMark() async throws {
        if try await hello().marksOutside != true { throw LinkError.refused("Update Heron on your computer to start this job. It was written after Heron read something from outside, and this version can't mark that.") }
    }

    /// `Data` is base64 in JSON, which is what the computer reads.
    static func body(_ message: Outgoing) throws -> Data {
        let things = message.things.map { Message.Thing(name: $0.name, data: $0.isPicture ? $0.data : nil, text: $0.text, link: $0.link) }
        return try JSONEncoder().encode(Message(message: message.text, session_id: message.session, agent: message.agent, attachments: things.isEmpty ? nil : things, outside: message.outside))
    }

    public func send(_ message: Outgoing) async throws -> String {
        if message.outside == true { try await checkMark() }
        // Pictures take a while on a slow line.
        return try await send(try Self.body(message), name: message.id, patience: message.things.isEmpty ? nil : 90)
    }

    private func send(_ body: Data, name: String? = nil, patience: TimeInterval? = nil) async throws -> String {
        var request = Self.request(try await address(), "/chat", key: computer.key, body: body)
        if let name { request.setValue(name, forHTTPHeaderField: "idempotency-key") }
        if let patience { request.timeoutInterval = patience }
        // The answer is a stream of the reply. Its first event names the conversation; the rest comes
        // through `events`, and the reply goes on when this connection ends.
        for try await event in stream(request) {
            if let id = event.sessionId { return id }
        }
        throw LinkError.unreachable
    }

    #if !HERON_SHARE_EXTENSION
    private struct NewKey: Encodable { var `public`: Data; var proof: Data; var salted = true }
    private struct Offered: Decodable { var salt: Data? }

    public func offer(_ key: SigningKey) async throws -> Data {
        let answer = try await call("/phone/approve-key", body: JSONEncoder().encode(NewKey(public: key.publicKey, proof: key.proof)))
        guard let salt = try Wire.decode(Offered.self, answer).salt else { throw LinkError.refused("Update Heron on your computer first, then set this up.") }
        return salt
    }

    private struct LiveAsk: Encodable { var kind = "live"; var id: String }
    private struct ParkedAsk: Encodable { var kind = "parked"; var id: Int }
    private struct Answered: Decodable { var card: Data }

    public func card(for need: Need) async throws -> ApprovalCard {
        let body = switch need.kind {
        case .live(let id): try JSONEncoder().encode(LiveAsk(id: id))
        case .parked(let id): try JSONEncoder().encode(ParkedAsk(id: id))
        case .job(let id): try JSONEncoder().encode(ParkedAsk(kind: "job", id: id))
        }
        let bytes = try Wire.decode(Answered.self, try await call("/approvals/ask-yes", body: body)).card
        return try ApprovalCard(bytes, for: need, computer: computer.fingerprint, phone: computer.id)
    }

    public func allow(_ card: ApprovalCard, signature: Data) async throws {
        _ = try await call("/approvals/yes", body: JSONEncoder().encode(["nonce": card.nonce, "signature": signature.base64EncodedString()]))
    }

    private struct Passed: Decodable { var pass: String }

    public func callCard() async throws -> CallProof {
        let bytes = try Wire.decode(Answered.self, try await call("/voice/call/ask", body: Data("{}".utf8))).card
        return try CallProof(bytes, computer: computer.fingerprint, phone: computer.id)
    }

    public func beginCall(_ proof: CallProof, signature: Data) async throws -> String {
        try Wire.decode(Passed.self, try await call("/voice/call", body: JSONEncoder().encode(["nonce": proof.nonce, "signature": signature.base64EncodedString()]))).pass
    }

    public func endCall(_ pass: String) async throws { _ = try await call("/voice/call/end", body: JSONEncoder().encode(["pass": pass])) }

    public func report(_ answer: PhoneAnswer) async throws { _ = try await call("/phone/answer", body: JSONEncoder().encode(answer)) }

    public func finished() async throws -> Finished { try await get(Finished.self, "/jobs/finished") }

    static func request(_ address: Address, practice: PracticeRequest, key: String) throws -> URLRequest {
        let wire = try practice.wire
        var parts = URLComponents()
        parts.percentEncodedPath = "/api" + wire.path
        var result = request(address, parts, method: wire.method, key: key, body: wire.body)
        result.timeoutInterval = practice.timeout
        return result
    }

    public func practice(_ request: PracticeRequest) async throws -> Data {
        func send() async throws -> Data {
            let outgoing = try Self.request(await address(), practice: request, key: computer.key)
            try Task.checkCancellation()
            return try await Self.fetch(outgoing, session)
        }
        do { return try await send() } catch LinkError.unreachable {
            good = nil
            // A start or turn may already have reached the computer.
            guard try request.wire.method == "GET" else { throw LinkError.unreachable }
            return try await send()
        }
    }

    public func looks() async throws -> [String: AgentLook] {
        Dictionary(try await get(Wardrobe.self, "/looks").looks.map { ($0.id, $0.look) }) { first, _ in first }
    }

    public func wear(_ look: AgentLook, agent: String) async throws {
        _ = try await call("/looks/\(agent)", body: JSONEncoder().encode(["look": look.fields]))
    }

    static func creatorBody(_ look: AgentLook, expected: AgentLook) throws -> Data {
        try JSONEncoder().encode(["expected": expected.fields, "next": look.fields])
    }

    public func wearCreator(_ look: AgentLook, agent: String, expected: AgentLook) async throws -> AgentLook {
        let reply = try await call("/looks/\(agent)", body: Self.creatorBody(look, expected: expected))
        return try CreatorReceipt.read(reply, agent: agent, requested: look)
    }

    private struct Wish: Encodable { var words: String; var look: [String: String] }

    public func describe(_ words: String, agent: String, from look: AgentLook) async throws -> Fitting {
        try await think(Fitting.self, "/looks/\(agent)/describe", Wish(words: words, look: look.fields))
    }

    /// Ask for something a model thinks about first.
    private func think<T: Decodable>(_ type: T.Type, _ path: String, _ wish: some Encodable) async throws -> T {
        var request = Self.request(try await address(), path, key: computer.key, body: try JSONEncoder().encode(wish))
        request.timeoutInterval = 130
        return try Wire.decode(type, try await Self.fetch(request, session))
    }

    private struct Home: Codable { var place: HeronPlace }
    private struct PlaceWish: Encodable { var words: String; var place: HeronPlace }
    private struct BotWish: Encodable { var words: String; var draft: BotDraft? }
    private struct Added: Decodable { var id: String }
    private struct Offer: Decodable { var models: [String] }

    public func place() async throws -> HeronPlace { try await get(Home.self, "/place").place }
    public func settle(in place: HeronPlace) async throws { _ = try await call("/place", body: JSONEncoder().encode(Home(place: place))) }

    struct VisitHome: Codable {
        var visit: VisitRecord
        var change: VisitChange?
    }
    private struct TreatGift: Encodable { var treat: String; var at: Double }

    public func visit() async throws -> VisitRecord { try await get(VisitHome.self, "/visit").visit }
    public func keepVisit(_ record: VisitRecord) async throws -> VisitRecord {
        try await saveVisit(VisitHome(visit: VisitRecord.clean(record)))
    }
    public func keepVisit(_ record: VisitRecord, change: VisitChange) async throws -> VisitRecord {
        try await saveVisit(VisitHome(visit: VisitRecord.clean(record), change: change))
    }
    static func finishBody(expected: PBRFinish, next: PBRFinish) throws -> Data {
        try JSONEncoder().encode(["replaceFinish": ["expected": expected, "next": next]])
    }

    public func replaceFinish(expected: PBRFinish, next: PBRFinish) async throws -> VisitRecord {
        do {
            let reply = try await call("/visit", body: Self.finishBody(expected: expected, next: next))
            return try Wire.decode(VisitFinishReceipt.self, reply).visit
        } catch LinkError.refused("That visit is not one Heron can keep.") {
            throw LinkError.tooOld
        }
    }

    private func saveVisit(_ request: VisitHome) async throws -> VisitRecord {
        try Wire.decode(VisitHome.self, try await call("/visit", body: JSONEncoder().encode(request))).visit
    }
    public func feed(_ treat: VisitTreat, at: Double) async throws -> VisitRecord {
        try Wire.decode(VisitHome.self, try await call("/visit/feed", body: JSONEncoder().encode(TreatGift(treat: treat.rawValue, at: at)))).visit
    }
    public func imagine(_ words: String, from place: HeronPlace) async throws -> ImaginedPlace { try await think(ImaginedPlace.self, "/place/describe", PlaceWish(words: words, place: place)) }
    public func starters() async throws -> [Starter] { try await get([Starter].self, "/team/starters") }
    public func drawUp(_ words: String, from draft: BotDraft?) async throws -> DrawnBot { try await think(DrawnBot.self, "/team/bots/describe", BotWish(words: words, draft: draft)) }
    public func add(_ bot: BotDraft) async throws -> String { try Wire.decode(Added.self, try await call("/team/bots", body: JSONEncoder().encode(bot))).id }

    private struct TeamWish: Encodable { var goal: String; var agents: [String] }
    private struct TeamStarted: Decodable { var sessionId: String }

    public func teams() async throws -> [TeamChat] { try await get(TeamList.self, "/teams").teams }
    public func startTeam(_ job: String, bots: [String]) async throws -> String { try Wire.decode(TeamStarted.self, try await call("/teams", body: JSONEncoder().encode(TeamWish(goal: job, agents: bots)))).sessionId }

    public func models() async throws -> ModelMenu { try await get(ModelMenu.self, "/team/models") }
    public func models(of account: String) async throws -> [String] { try await get(Offer.self, "/team/models/\(account)").models }
    public func switchModel(of bot: String, to pick: ModelPick) async throws { _ = try await call("/team/bots/\(bot)/model", body: JSONEncoder().encode(pick)) }

    public func speak(_ text: String, agent: String) async throws -> Data? {
        try await sound([URLQueryItem(name: "text", value: text), URLQueryItem(name: "agent_id", value: agent)])
    }

    static func request(_ address: Address, practiceSpeech text: String, as person: PracticePerson, key: String) -> URLRequest {
        var parts = URLComponents()
        parts.path = "/api/voice/speak"
        parts.queryItems = [URLQueryItem(name: "text", value: text),
                            URLQueryItem(name: "engine", value: person.voiceEngine),
                            URLQueryItem(name: "voice_id", value: person.voiceID)]
        parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return request(address, parts, method: "GET", key: key, body: nil)
    }

    public func practiceSpeech(_ text: String, as person: PracticePerson) async throws -> Data? {
        let request = Self.request(try await address(), practiceSpeech: text, as: person, key: computer.key)
        try Task.checkCancellation()
        return try await sound(request)
    }

    func sound(_ query: [URLQueryItem]) async throws -> Data? {
        let request = Self.request(try await address(), "/voice/speak", query: query, key: computer.key)
        return try await sound(request)
    }

    private func sound(_ request: URLRequest) async throws -> Data? {
        let (data, response): (Data, URLResponse)
        do { (data, response) = try await session.data(for: request) } catch let e as URLError {
            if Self.isCancelled(e, session) { throw CancellationError() }
            good = nil
            throw LinkError.unreachable
        }
        if (response as? HTTPURLResponse)?.statusCode == 401 { try Self.check(response, data) }
        // 503: no voice is installed there, or the chosen one is the Mac's own.
        return (response as? HTTPURLResponse)?.statusCode == 200 ? data : nil
    }

    private struct Utterance: Encodable {
        struct Span: Encodable { var start_ms: Int64; var end_ms: Int64 }
        var text: String; var source = "talk"; var agent_id: String; var session_id: String?
        var utterance: Span; var heron_speaking = false; var call = true; var interrupted: Bool; var screen: String; var known_call: String?
    }

    public func say(_ said: Said) async throws -> AsyncThrowingStream<HeronEvent, Error> {
        let body = Utterance(text: said.text, agent_id: said.agent, session_id: said.session, utterance: .init(start_ms: said.start, end_ms: said.end), interrupted: said.interrupted, screen: said.inCar ? "car" : "phone", known_call: said.inCar ? nil : said.pass)
        var request = Self.request(try await address(), "/voice/utterance", key: computer.key, body: try JSONEncoder().encode(body))
        // An answer may take a while to begin. The computer keeps the connection alive meanwhile.
        request.timeoutInterval = 120
        return stream(request)
    }

    public func stop(_ session: String) async throws { _ = try await call("/cancel", body: JSONEncoder().encode(["session_id": session])) }

    private struct Shelf: Decodable { var artifacts: [LittlePage] }
    private struct Change: Encodable { var base: Int; var content: String }
    private struct Changed: Decodable { var version: Int }

    public func pages() async throws -> [LittlePage] { try await get(Shelf.self, "/artifacts").artifacts }
    public func page(_ id: Int) async throws -> PageReading { try await get(PageReading.self, "/artifacts/\(id)") }
    public func page(_ id: Int, version: Int) async throws -> PageReading { try Wire.decode(PageReading.self, try await call("/artifacts/\(id)", query: [URLQueryItem(name: "version", value: String(version))])) }

    public func change(page id: Int, base: Int, content: String) async throws -> Int {
        try Wire.decode(Changed.self, try await call("/artifacts/\(id)", body: JSONEncoder().encode(Change(base: base, content: content)))).version
    }

    public func keep(page id: Int, _ kept: Bool) async throws { _ = try await call("/artifacts/\(id)/pin", body: JSONEncoder().encode(["pinned": kept])) }

    public func ringing() async throws -> Ringing? { try await get(Ringing?.self, "/ring") }

    public func endRing(_ id: String, _ how: Ringing.End) async throws -> Opening {
        guard id.allSatisfy({ $0.isASCII && $0.isHexDigit }) else { throw LinkError.refused("This call is already over.") }
        return try Wire.decode(Opening.self, try await call("/ring/\(id)", body: JSONEncoder().encode(["how": how.rawValue])))
    }

    public func notify(at address: PushAddress?) async throws {
        if let address {
            _ = try await call("/phone/push", body: JSONEncoder().encode(address))
        } else {
            try await delete("/phone/push")
        }
    }

    public func follow(card: CardAddress?) async throws {
        if let card {
            _ = try await call("/phone/card", body: JSONEncoder().encode(card))
        } else {
            _ = try await Self.fetch(Self.request(try await address(), "/phone/card", method: "DELETE", key: computer.key), session)
        }
    }

    public nonisolated func events(since: Int?) -> AsyncThrowingStream<HeronEvent, Error> {
        AsyncThrowingStream { out in
            let task = Task {
                do {
                    let query = since.map { [URLQueryItem(name: "since", value: "\($0)")] } ?? []
                    var request = Self.request(try await address(), "/events", query: query, key: computer.key)
                    // The computer says something at least every 15 seconds.
                    request.timeoutInterval = 45
                    for try await event in await stream(request) { out.yield(event) }
                    throw LinkError.unreachable
                } catch { out.finish(throwing: error) }
            }
            out.onTermination = { _ in task.cancel() }
        }
    }

    #endif
    private func forgetAddress() { good = nil }

    public func rest() {
        guard good?.host == "127.0.0.1" else { return }
        tunnel?.close()
        good = nil
    }

    private func stream(_ request: URLRequest) -> AsyncThrowingStream<HeronEvent, Error> {
        AsyncThrowingStream { [session] out in
            let task = Task {
                do {
                    let (bytes, response) = try await session.bytes(for: request)
                    if (response as? HTTPURLResponse)?.statusCode != 200 {
                        var body = Data()
                        for try await byte in bytes.prefix(4096) { body.append(byte) }
                        try Self.check(response, body)
                    }
                    var lines = EventLines()
                    for try await byte in bytes { if let event = lines.feed(byte) { out.yield(event) } }
                    out.finish()
                } catch let e as URLError where !Self.isCancelled(e, session) {
                    forgetAddress()
                    out.finish(throwing: LinkError.unreachable)
                } catch { out.finish(throwing: error) }
            }
            out.onTermination = { _ in task.cancel() }
        }
    }
}

// MARK: Jobs, quiet hours and rules

#if !HERON_SHARE_EXTENSION
extension ComputerLink {
    private struct Hours: Encodable { var from: String?; var to: String? }

    public func jobs() async throws -> Jobs { try await get(Jobs.self, "/jobs") }
    public func turn(job: Int, on: Bool) async throws -> Jobs { try Wire.decode(Jobs.self, try await call("/jobs/\(job)", body: JSONEncoder().encode(["on": on]))) }
    public func run(job: Int) async throws { _ = try await call("/jobs/\(job)/run", body: Data("{}".utf8)) }

    public func share(_ focus: SharedFocus) async throws -> SharedFocus {
        try Wire.decode(SharedFocus.self, try await call("/focus", body: JSONEncoder().encode(focus)))
    }

    public func quietHours() async throws -> QuietHours { try await get(QuietHours.self, "/quiet-hours") }
    public func setQuietHours(from: String?, to: String?) async throws -> QuietHours {
        try Wire.decode(QuietHours.self, try await call("/quiet-hours", body: JSONEncoder().encode(Hours(from: from, to: to))))
    }

    public func askRules() async throws -> AskRules { try await get(AskRules.self, "/ask-rules") }
    public func add(_ rule: NewRule) async throws -> AskRules {
        let body = switch rule {
        case .offer(let id): ["id": id]
        case .mentions(let word): ["mentions": word]
        }
        return try Wire.decode(AskRules.self, try await call("/ask-rules", body: JSONEncoder().encode(body)))
    }
}

// MARK: Safe Mac settings mirror

extension ComputerLink {
    public func computerSettings() async throws -> ComputerSettings {
        try await get(ComputerSettings.self, "/computer-settings")
    }

    public func inheritedSessions(all: Bool) async throws -> InheritedSessions {
        let query = all ? [URLQueryItem(name: "all", value: "true")] : []
        return try Wire.decode(InheritedSessions.self, try await call("/inherit", query: query))
    }

    public func setInherit(enabled: Bool?, onLimit: InheritedSessions.OnLimit?) async throws -> InheritSwitch {
        var body: [String: Any] = [:]
        if let enabled { body["enabled"] = enabled }
        if let onLimit { body["on_limit"] = onLimit.rawValue }
        let data = try JSONSerialization.data(withJSONObject: body)
        return try Wire.decode(InheritSwitch.self, try await call("/inherit", body: data))
    }

    static func continueBody(key: String, account: String?, copy: Bool, sessionRef: String?) throws -> Data {
        var body: [String: Any] = ["key": key]
        if let sessionRef { body["session_ref"] = sessionRef }
        if let account { body["account"] = account }
        if copy { body["copy"] = true }
        return try JSONSerialization.data(withJSONObject: body)
    }

    public func continueInherited(key: String, account: String?, copy: Bool) async throws -> ContinuedSession {
        try await continueInherited(key: key, account: account, copy: copy, sessionRef: nil)
    }

    public func continueInherited(key: String, account: String?, copy: Bool, sessionRef: String?) async throws -> ContinuedSession {
        let data = try Self.continueBody(key: key, account: account, copy: copy, sessionRef: sessionRef)
        return try Wire.decode(ContinuedSession.self, try await call("/inherit/continue", body: data))
    }

    public func saveComputerSettings(_ patch: ComputerSettingsPatch) async throws -> ComputerSettings {
        try Wire.decode(ComputerSettings.self, try await call("/computer-settings", body: JSONEncoder().encode(patch)))
    }
}

// MARK: Evolution and Memory timeline (read-only)

extension ComputerLink {
    public func evolutionTimeline() async throws -> [EvolutionTimelineItem] {
        try EvolutionStudioWire.timeline(try await call(PhoneEvolutionRead.evolutionTimeline.rawValue))
    }

    public func evolutionProposals() async throws -> EvolutionProposalList {
        try EvolutionStudioWire.proposals(try await call(PhoneEvolutionRead.proposals.rawValue))
    }

    public func evolutionRevisions() async throws -> [SkillEvolutionRevision] {
        try EvolutionStudioWire.revisions(try await call(PhoneEvolutionRead.revisions.rawValue))
    }

    public func evolutionScorecards() async throws -> [SkillEvolutionScorecard] {
        try EvolutionStudioWire.scorecards(try await call(PhoneEvolutionRead.scorecards.rawValue))
    }
}
#endif
