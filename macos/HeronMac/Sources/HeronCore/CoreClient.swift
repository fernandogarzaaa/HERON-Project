import HeronInspector
import Foundation
import HeronPractice

/// The app's runtime client: `URLSession` over the core's loopback API, with the `x-heron-token` header on
/// every request (heron-v1.md §3 and §4). One instance talks to one core process (one endpoint); see
/// `ManagedCoreClient` for the one that follows the core across a restart.
public final class CoreClient: CoreClientProtocol, Sendable {
    public let endpoint: CoreEndpoint
    private let urlSession: URLSession
    private let base: URL

    /// A session suited to the core: no cache, no cookies, and an idle timeout longer than the core's 15-second keep-alive.
    public static func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 60
        configuration.timeoutIntervalForResource = 24 * 3600
        configuration.waitsForConnectivity = false
        return URLSession(configuration: configuration)
    }

    public init(endpoint: CoreEndpoint, session: URLSession = CoreClient.makeSession()) {
        self.endpoint = endpoint
        self.urlSession = session
        self.base = URL(string: "http://127.0.0.1:\(endpoint.port)")!
    }

    /// Looking at a plugin downloads it, and connecting an app waits for the service, so both get longer than a local answer.
    public func plugins(_ request: PluginsRequest) async throws -> Data {
        let wire = request.wire
        return try await send(wire.method, wire.path, query: wire.query, body: wire.body, timeout: 180)
    }

    /// Removing a folder waits for a reading that is under way, so this gets longer than a local answer.
    public func files(_ request: FilesRequest) async throws -> Data {
        let wire = request.wire
        return try await send(wire.method, wire.path, body: wire.body, timeout: 180)
    }

    public func intelligence(_ request: IntelligenceRequest) async throws -> Data {
        let wire = request.wire
        let body = try wire.body.map { try JSONSerialization.jsonObject(with: JSONEncoder().encode($0)) as? [String: Any] } ?? nil
        let query: [URLQueryItem]
        if case .executions(let project) = request, let project { query = [URLQueryItem(name: "project_id", value: String(project))] }
        else if case .taskExecutions(let task) = request { query = [URLQueryItem(name: "task_id", value: String(task))] }
        else { query = [] }
        return try await send(wire.method, wire.path, query: query, body: body, timeout: request.timeout)
    }

    public func teams(_ request: TeamRequest) async throws -> Data {
        let wire = request.wire
        let body = try wire.body.map { try JSONSerialization.jsonObject(with: JSONEncoder().encode($0)) as? [String: Any] } ?? nil
        return try await send(wire.method, wire.path, body: body, timeout: request.timeout)
    }

    /// The Keychain may ask the owner first, so an answer can take a while.
    public func passwords(_ request: PasswordRequest) async throws -> Data {
        let wire = request.wire
        var message = try urlRequest(wire.method, wire.path, timeout: 600)
        if let body = wire.body {
            message.setValue(wire.type, forHTTPHeaderField: "Content-Type")
            message.httpBody = body
        }
        let (data, response) = try await transport(message)
        guard (200..<300).contains(response.statusCode) else { throw Self.error(status: response.statusCode, body: data) }
        return data
    }

    public func practice(_ request: PracticeRequest) async throws -> Data {
        let wire = try request.wire
        var http = try urlRequest(wire.method, wire.path, timeout: request.timeout)
        if let body = wire.body {
            http.httpBody = body
            http.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, response) = try await transport(http)
        guard (200..<300).contains(response.statusCode) else { throw Self.error(status: response.statusCode, body: data) }
        return data
    }

    public func calls(_ request: CallRequest) async throws -> Data {
        let wire = request.wire
        let body = try wire.body.map { try JSONSerialization.jsonObject(with: JSONEncoder().encode($0)) as? [String: Any] } ?? nil
        return try await send(wire.method, wire.path, body: body)
    }

    public func artifacts(_ request: ArtifactRequest) async throws -> Data {
        let wire = request.wire
        let body = try wire.body.map { try JSONSerialization.jsonObject(with: JSONEncoder().encode($0)) as? [String: Any] } ?? nil
        return try await send(wire.method, wire.path, query: wire.query, body: body, conflict: .artifactChanged)
    }

    public func standIn(_ request: StandInRequest) async throws -> Data {
        let wire = request.wire
        let body = try wire.body.map { try JSONSerialization.jsonObject(with: JSONEncoder().encode($0)) as? [String: Any] } ?? nil
        return try await send(wire.method, wire.path, body: body, timeout: 180)
    }

    public func followUps(_ request: FollowUpRequest) async throws -> Data {
        let wire = request.wire
        let body = try wire.body.map { try JSONSerialization.jsonObject(with: JSONEncoder().encode($0)) as? [String: Any] } ?? nil
        return try await send(wire.method, wire.path, body: body)
    }

    public func bills(_ request: BillRequest) async throws -> Data {
        let wire = request.wire
        let body = try wire.body.map { try JSONSerialization.jsonObject(with: JSONEncoder().encode($0)) as? [String: Any] } ?? nil
        return try await send(wire.method, wire.path, body: body)
    }

    public func crypto(_ request: CryptoRequest) async throws -> Data {
        let wire = request.wire
        let body = try wire.body.map { try JSONSerialization.jsonObject(with: JSONEncoder().encode($0)) as? [String: Any] } ?? nil
        return try await send(wire.method, wire.path, body: body)
    }

    public func inherit(_ request: InheritRequest) async throws -> Data {
        let wire = request.wire
        let body = try wire.body.map { try JSONSerialization.jsonObject(with: JSONEncoder().encode($0)) as? [String: Any] } ?? nil
        return try await send(wire.method, wire.path, query: wire.query, body: body)
    }

    public func shared(_ request: SharedRequest) async throws -> Data {
        let wire = request.wire
        let body = try wire.body.map { try JSONSerialization.jsonObject(with: JSONEncoder().encode($0)) as? [String: Any] } ?? nil
        let (data, response) = try await transport(try urlRequest(wire.method, wire.path, query: request.query, body: body))
        guard (200..<300).contains(response.statusCode) else {
            let refusal = Self.error(status: response.statusCode, body: data)
            if response.statusCode == 409, case .add = request { throw CoreError.nameTaken(refusal.localizedDescription) }
            throw refusal
        }
        return data
    }

    /// Writing the steps waits for the model.
    public func show(_ request: ShowRequest) async throws -> Data {
        let wire = request.wire
        let body = try wire.body.map { try JSONSerialization.jsonObject(with: JSONEncoder().encode($0)) as? [String: Any] } ?? nil
        let (data, response) = try await transport(try urlRequest(wire.method, wire.path, query: request.query, body: body, timeout: 300))
        guard (200..<300).contains(response.statusCode) else { throw Self.error(status: response.statusCode, body: data) }
        return data
    }

    public func changes(_ request: ChangeRequest) async throws -> Data {
        let wire = request.wire
        return try await send(wire.method, wire.path, query: wire.query, body: wire.body)
    }

    public func work(_ request: WorkRequest) async throws -> Data {
        let wire = request.wire
        return try await send(wire.method, wire.path, body: wire.body)
    }

    /// git can take minutes on a large project or a slow network.
    public func copies(_ request: CopyRequest) async throws -> Data {
        let wire = request.wire
        let (data, response) = try await transport(try urlRequest(wire.method, wire.path, query: wire.query, body: wire.body, timeout: 600))
        guard (200..<300).contains(response.statusCode) else {
            if let refusal = CopyRefusal(body: data) { throw refusal }
            throw Self.error(status: response.statusCode, body: data)
        }
        return data
    }

    /// Reading a large backup takes minutes, so this waits longer than other requests.
    public func moveBackup(_ request: MoveBackupRequest) async throws -> Data {
        let wire = request.wire
        return try await send(wire.method, wire.path, body: wire.body, timeout: 3600)
    }

    public func crashReports(_ request: CrashReportRequest) async throws -> Data {
        let wire = request.wire
        return try await send(wire.method, wire.path, body: wire.body)
    }

    public func phones(_ request: PhoneRequest) async throws -> Data {
        let wire = request.wire
        return try await send(wire.method, wire.path, body: wire.body?.mapValues(\.json))
    }

    public func incomingCalls(_ request: IncomingCallRequest) async throws -> Data {
        let wire = request.wire
        return try await send(wire.method, wire.path, body: wire.body?.mapValues(\.json))
    }

    public func recap(_ request: RecapRequest) async throws -> Data {
        let wire = request.wire
        return try await send(wire.method, wire.path, query: wire.query, body: wire.body)
    }

    public func office(_ request: OfficeRequest) async throws -> Data {
        let wire = request.wire
        let body = try wire.body.map { try JSONSerialization.jsonObject(with: JSONEncoder().encode($0)) as? [String: Any] } ?? nil
        let conflict: CoreError? = switch request {
        case .replaceLook: .lookChanged
        case .replaceFinish: .finishChanged
        default: nil
        }
        return try await send(wire.method, wire.path, body: body, conflict: conflict, timeout: request.timeout)
    }

    public func lake(_ request: LakeRequest) async throws -> LakeDay {
        let wire = request.wire
        let body = try wire.body.map { try JSONSerialization.jsonObject(with: JSONEncoder().encode($0)) as? [String: Any] } ?? nil
        return try JSONDecoder().decode(LakeDay.self, from: try await send(wire.method, wire.path, body: body))
    }

    public func evolution(_ request: EvolutionRequest) async throws -> Data {
        let wire = request.wire
        let body: [String: Any]?
        if let data = wire.body {
            body = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        } else {
            body = nil
        }
        return try await send(wire.method, wire.path, body: body)
    }

    public func modelTrial(_ request: ModelTrialRequest) async throws -> Data {
        let wire = request.wire
        return try await send(wire.method, wire.path, body: wire.body, timeout: 1800)
    }

    public func debugger(_ request: DebuggerRequest) async throws -> Data {
        let wire = request.wire
        let body = try request.body.map { data in
            guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw CoreError.failed("Expected a set of labelled examples.")
            }
            return object
        }
        return try await send(wire.method, wire.path, query: wire.query, body: body)
    }

    // MARK: Transport

    /// Longer than any approved action may run in the core (its tool timeout).
    static let approvedActionTimeout: TimeInterval = 30 * 60

    private func urlRequest(_ method: String, _ path: String, query: [URLQueryItem] = [], body: [String: Any]? = nil,
                            timeout: TimeInterval? = nil) throws -> URLRequest {
        var components = URLComponents(url: base, resolvingAgainstBaseURL: false)!
        components.percentEncodedPath = "/api" + path // segments are already percent-encoded by `segment`
        if !query.isEmpty {
            // Encoded by hand: `URLComponents.queryItems` leaves `&` and `+` in a value as they are.
            let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
            components.percentEncodedQuery = query
                .map { "\($0.name)=\(($0.value ?? "").addingPercentEncoding(withAllowedCharacters: allowed) ?? "")" }
                .joined(separator: "&")
        }
        var request = URLRequest(url: components.url!)
        request.httpMethod = method
        if let timeout { request.timeoutInterval = timeout }
        request.setValue(endpoint.token, forHTTPHeaderField: "x-heron-token")
        if let body {
            // axum's `Json` extractor rejects a body without this header.
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        return request
    }

    private func segment(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))) ?? value
    }

    /// Sends the request and returns the body of a 2xx answer; any other status becomes a `CoreError`.
    @discardableResult
    private func send(_ method: String, _ path: String, query: [URLQueryItem] = [], body: [String: Any]? = nil,
                      conflict: CoreError? = nil, timeout: TimeInterval? = nil) async throws -> Data {
        let (data, response) = try await transport(try urlRequest(method, path, query: query, body: body, timeout: timeout))
        guard (200..<300).contains(response.statusCode) else { throw Self.error(status: response.statusCode, body: data, conflict: conflict) }
        return data
    }

    private func transport(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        do {
            let (data, response) = try await urlSession.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw CoreError.failed("The core sent something that isn't HTTP.") }
            return (data, http)
        } catch let error as CoreError {
            throw error
        } catch {
            throw Self.unreachable(error)
        }
    }

    /// A request the app itself called off is a cancellation, not a core that can't be reached.
    static func unreachable(_ error: Error) -> Error {
        if Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled { return CancellationError() }
        return CoreError.failed("Can't reach Heron's core: \(error.localizedDescription)")
    }

    /// Starts a streaming request and returns once the response headers are in.
    private func open(_ request: URLRequest) async throws -> (URLSession.AsyncBytes, HTTPURLResponse) {
        do {
            let (bytes, response) = try await urlSession.bytes(for: request)
            guard let http = response as? HTTPURLResponse else { throw CoreError.failed("The core sent something that isn't HTTP.") }
            return (bytes, http)
        } catch let error as CoreError {
            throw error
        } catch {
            throw Self.unreachable(error)
        }
    }

    /// Maps a failed answer: `409 session_busy` and `428` are the two a screen reacts to, `404` is "not found",
    /// and everything else carries the core's own message (`{"error": "…"}`).
    static func error(status: Int, body: Data, conflict: CoreError? = nil) -> CoreError {
        let object = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
        let code = object?["error"] as? String
        let message = (object?["message"] as? String) ?? code
        switch status {
        case 409:
            if code == "session_busy" { return .sessionBusy }
            return conflict ?? .failed(message ?? "That changed while you were working. Reload and try again.")
        case 428: return .riskNoticeNotAccepted
        case 404: return .notFound
        default: return .failed(message ?? "The core answered \(status).")
        }
    }

    private func object(_ data: Data) throws -> [String: Any] {
        guard let o = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "expected a JSON object"))
        }
        return o
    }

    // MARK: State and conversations

    public func state() async throws -> CoreState { try CoreWire.state(try await send("GET", "/state")) }
    public func sessions(includeScheduled: Bool) async throws -> [SessionSummary] {
        let query = includeScheduled ? [URLQueryItem(name: "include_scheduled", value: "true")] : []
        return try CoreWire.sessions(try await send("GET", "/sessions", query: query))
    }
    public func session(id: String) async throws -> SessionDetail { try CoreWire.session(try await send("GET", "/sessions/\(segment(id))")) }
    /// A 409 is a reply still running.
    public func deleteSession(id: String) async throws { try await send("DELETE", "/sessions/\(segment(id))", conflict: .sessionBusy) }

    public func archivedSessions() async throws -> [SessionSummary] {
        try CoreWire.sessions(try await send("GET", "/sessions", query: [URLQueryItem(name: "archived", value: "true")]))
    }

    public func updateSession(id: String, title: String?, pinned: Bool?, archived: Bool?) async throws {
        var body: [String: Any] = [:]
        if let title { body["title"] = title }
        if let pinned { body["pinned"] = pinned }
        if let archived { body["archived"] = archived }
        try await send("POST", "/sessions/\(segment(id))", body: body)
    }

    /// `POST /api/chat` answers with the run's events as SSE. This reads only up to its `session` event and then
    /// drops the response: the run goes on without it (heron-v1.md §3), and its events reach the app once, on `events(since:)`.
    /// The core has no title field on `/api/chat`: `title` is accepted for the protocol and not sent (DESIGN-CHOICES.md).
    public func paidText(_ request: PaidTextRequest) async throws -> Data {
        let wire = request.wire
        return try await send(wire.method, wire.path, query: wire.query, body: wire.body, timeout: 640)
    }

    public func sendMessage(sessionID: String?, message: String, title: String?, agent: String?, attachments: [SharedItem]) async throws -> ChatStart {
        var body: [String: Any] = ["message": message]
        if let sessionID { body["session_id"] = sessionID }
        if let agent = agent?.trimmingCharacters(in: .whitespacesAndNewlines), !agent.isEmpty { body["agent"] = agent }
        if !attachments.isEmpty { body["attachments"] = attachments.map(\.wire) }
        guard case .started(let start) = try await postChat(body) else { throw CoreError.sessionBusy }
        return start
    }

    public func sendWhileBusy(sessionID: String, message: String, when: WaitingMessage.When) async throws -> BusySend {
        try await postChat(["session_id": sessionID, "message": message, "while_busy": when.rawValue])
    }

    public func releaseWaiting(sessionID: String, id: String, when: WaitingMessage.When) async throws {
        try await send("POST", "/sessions/\(segment(sessionID))/waiting/\(segment(id))", body: ["when": when.rawValue])
    }

    public func removeWaiting(sessionID: String, id: String) async throws -> String {
        struct Body: Decodable { var removed: WaitingMessage }
        return try CoreWire.decode(Body.self, try await send("DELETE", "/sessions/\(segment(sessionID))/waiting/\(segment(id))")).removed.text
    }

    /// `202` is a message that waits; anything else that worked is the stream of a new run.
    private func postChat(_ body: [String: Any]) async throws -> BusySend {
        let (bytes, http) = try await open(try urlRequest("POST", "/chat", body: body))
        if http.statusCode == 202 {
            struct Kept: Decodable { var waiting: WaitingMessage }
            var data = Data()
            for try await byte in bytes { data.append(byte) }
            return .waiting(try CoreWire.decode(Kept.self, data).waiting)
        }
        guard (200..<300).contains(http.statusCode) else {
            var data = Data()
            for try await byte in bytes { data.append(byte); if data.count > 64 * 1024 { break } }
            throw Self.error(status: http.statusCode, body: data)
        }
        var parser = SSEParser()
        var line = Data()
        for try await byte in bytes {
            line.append(byte)
            guard byte == 0x0A else { continue }
            let messages = parser.feed(line)
            line.removeAll(keepingCapacity: true)
            for sse in messages {
                guard let event = try? CoreWire.envelope(Data(sse.data.utf8)).event else { continue }
                switch event.kind {
                case .session(let id, let runID): return .started(ChatStart(sessionID: id, runID: runID))
                case .error(let text, _, _, _, _, _): throw CoreError.failed(text)
                default: continue
                }
            }
        }
        throw CoreError.failed("The core ended the reply before it started.")
    }

    /// `POST /api/voice/utterance` answers like `/api/chat`, with a `verdict` event ahead of the run's own: this reads
    /// up to the `session` event and drops the response, as `sendMessage` does. A phrase that starts no run (a
    /// hands-free one that was not addressed, or a stop command) answers a small JSON object instead.
    public func sendUtterance(_ utterance: SpokenUtterance, sessionID: String?, agent: String?) async throws -> UtteranceOutcome {
        let body = CoreWire.utteranceBody(utterance, sessionID: sessionID, agent: agent)
        let (bytes, http) = try await open(try urlRequest("POST", "/voice/utterance", body: body))
        guard (200..<300).contains(http.statusCode) else {
            var data = Data()
            for try await byte in bytes { data.append(byte); if data.count > 64 * 1024 { break } }
            throw Self.error(status: http.statusCode, body: data)
        }
        guard http.value(forHTTPHeaderField: "Content-Type")?.contains("text/event-stream") == true else {
            var data = Data()
            for try await byte in bytes { data.append(byte); if data.count > 64 * 1024 { break } }
            return try CoreWire.utteranceAnswer(data)
        }
        var parser = SSEParser()
        var line = Data()
        var ruling: (isOwner: Bool, reason: String, sessionID: String?, agentID: String?)?
        for try await byte in bytes {
            line.append(byte)
            guard byte == 0x0A else { continue }
            let messages = parser.feed(line)
            line.removeAll(keepingCapacity: true)
            for sse in messages {
                guard let event = try? CoreWire.envelope(Data(sse.data.utf8)).event else { continue }
                switch event.kind {
                case .verdict(let isOwner, let reason, let agentID): ruling = (isOwner, reason, event.sessionID, agentID)
                case .session(let id, let runID):
                    let verdict = SpokenVerdict(isOwner: ruling?.isOwner ?? false, reason: ruling?.reason ?? "", sessionID: ruling?.sessionID ?? id, agentID: ruling?.agentID)
                    return .started(verdict: verdict, runID: runID)
                case .error(let text, _, _, _, _, _): throw CoreError.failed(text)
                default: continue
                }
            }
        }
        throw CoreError.failed("The core ended the reply before it started.")
    }

    public func cancel(sessionID: String) async throws -> Bool {
        let data = try await send("POST", "/cancel", body: ["session_id": sessionID])
        return try object(data)["cancelled"] as? Bool ?? false
    }

    public func events(since: Int?) -> AsyncStream<CoreEvent> {
        EventStream(connect: { [self] since in try await openEventConnection(since: since) }).events(since: since)
    }

    /// `GET /api/events`, as raw SSE bytes grouped by line. Throws when the core refuses or isn't there.
    public func openEventConnection(since: Int?) async throws -> AsyncThrowingStream<Data, Error> {
        let query = since.map { [URLQueryItem(name: "since", value: String($0))] } ?? []
        var request = try urlRequest("GET", "/events", query: query)
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        let (bytes, http) = try await open(request)
        guard (200..<300).contains(http.statusCode) else { throw CoreError.failed("The core refused the event stream.") }
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    var line = Data()
                    for try await byte in bytes {
                        line.append(byte)
                        if byte == 0x0A { continuation.yield(line); line.removeAll(keepingCapacity: true) }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    // MARK: Approvals

    public func approve(id: String, decision: ApprovalDecision) async throws {
        try await send("POST", "/approve", body: ["id": id, "decision": decision.rawValue])
    }

    public func approvals() async throws -> [ParkedApproval] { try CoreWire.parkedApprovals(try await send("GET", "/approvals")) }

    public func liveApprovals() async throws -> [ApprovalRequest] { try CoreWire.liveApprovals(try await send("GET", "/approvals/live")) }

    @discardableResult
    public func answerParked(id: Int, card: String, action: ParkedAction) async throws -> String? {
        // The core answers once the approved action has run, and a build or a test run takes minutes.
        let answer = try await send("POST", "/approvals/\(id)", body: ["action": action.rawValue, "card": card], timeout: Self.approvedActionTimeout)
        // It is done by now, so an answer that can't be read is no failure.
        return (try? object(answer))?["notice"] as? String
    }

    // MARK: Mode and pause

    public func setMode(_ mode: PermissionMode) async throws { try await send("POST", "/mode", body: ["mode": mode.rawValue]) }
    public func setUnrestricted(_ on: Bool) async throws { try await send("POST", "/unrestricted", body: ["on": on, "understood": on]) }
    public func setPaused(_ paused: Bool) async throws { try await send("POST", "/pause", body: ["paused": paused]) }

    public func resumeBackgroundWork(expectedRevision: String, endpoint: CoreEndpoint) async throws {
        guard self.endpoint == endpoint else { throw CoreError.failed("The core changed. Review your settings and try again.") }
        struct Reply: Decodable { let paused: Bool }
        let data = try await send("POST", "/pause", body: ["paused": false, "expected_revision": expectedRevision])
        let reply = try CoreWire.decode(Reply.self, data)
        guard !reply.paused else { throw CoreError.failed("Background work is still paused.") }
    }

    public func setOrganismPaused(_ id: String, _ paused: Bool) async throws {
        let path = paused ? "/organism/runs/\(id)/pause" : "/organism/runs/\(id)/resume"
        _ = try await send("POST", path, body: [:])
    }

    // MARK: Today and inbox

    public func today() async throws -> TodaySummary { try CoreWire.today(try await send("GET", "/today")) }
    public func inbox() async throws -> [InboxItem] { try CoreWire.inbox(try await send("GET", "/inbox")) }
    public func markInboxRead() async throws { try await send("POST", "/inbox/read", body: [:]) }

    public func habits() async throws -> [HabitProposal] {
        do { return try HabitProposal.open(try await send("GET", "/habits")) }
        catch CoreError.notFound { return [] }
    }

    public func answerHabit(_ proposal: HabitProposal, _ answer: HabitAnswer) async throws -> Int? {
        let data = try await send("POST", "/habits/\(segment(proposal.id))/\(answer.rawValue)", body: [:])
        return try proposal.receipt(data, for: answer)
    }

    /// The older list and the suggestion cards, which the core lists only for `catalog=1`. A core that predates
    /// cards answers both with the older list, so ids are not repeated.
    /// Each list loads on its own: one that fails does not hide the other, and only both failing throws.
    public func suggestions() async throws -> [Suggestion] {
        var olderError: Error?
        var older: [Suggestion] = []
        var cards: [Suggestion] = []
        do { older = try CoreWire.suggestions(try await send("GET", "/suggestions")) } catch { olderError = error }
        do { cards = try CoreWire.suggestions(try await send("GET", "/suggestions", query: [URLQueryItem(name: "catalog", value: "1")])) } catch {
            if let olderError { throw olderError }
        }
        let known = Set(cards.map(\.id))
        return (cards + older.filter { !known.contains($0.id) }).sorted { $0.timestamp > $1.timestamp }
    }

    @discardableResult
    public func answerSuggestion(id: Int, answer: SuggestionAnswer) async throws -> String? {
        let data = try await send("POST", "/suggestions/\(id)", body: answer.body)
        return (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["session_id"] as? String
    }

    // MARK: Memory, tasks, schedules, audit

    public func memoryRequest(_ request: MemoryRequest) async throws -> Data {
        switch request {
        case .expired:
            return try await send("GET", "/memories/expired")
        case let .impact(id):
            return try await send("GET", "/memories/\(id)/impact")
        case let .change(id, revision, action):
            var body = ["revision": revision]
            switch action {
            case let .validThrough(day):
                body["action"] = "valid_through"
                body["date"] = MemoryChange.localDay(day)
            case .noEndDate:
                body["action"] = "no_end_date"
            case .forget:
                body["action"] = "forget"
            }
            return try await send("POST", "/memories/\(id)/impact", body: body)
        case let .inspect(session, position, answer):
            var body: [String: Any] = ["action": "inspect", "answer": answer]
            if let position { body["position"] = position }
            return try await send("POST", "/sessions/\(segment(session))/answer-context", body: body)
        case let .omit(session, ticket, id):
            return try await send("POST", "/sessions/\(segment(session))/answer-context",
                                  body: ["action": "omit", "ticket": ticket, "memory_id": id], timeout: 310)
        }
    }

    public func memories(query: String?) async throws -> [Memory] {
        let q = query?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return try CoreWire.memories(try await send("GET", "/memories", query: q.isEmpty ? [] : [URLQueryItem(name: "q", value: q)]))
    }

    public func addMemory(content: String, kind: String, source: String, confirmed: Bool) async throws -> Int {
        try identifier(try await send("POST", "/memories", body: ["content": content, "kind": kind, "source": source, "confirmed": confirmed]))
    }

    public func confirmMemory(id: Int, content: String) async throws {
        let result = try CoreWire.decode(SavedMemoryChange.self, try await send("POST", "/memories/\(id)/confirm", body: ["content": content]))
        guard result.confirmed == true else { throw CoreError.failed("This memory changed. Refresh before confirming it.") }
    }

    public func deleteMemory(id: Int) async throws {
        let result = try CoreWire.decode(SavedMemoryChange.self, try await send("DELETE", "/memories/\(id)"))
        guard result.deleted == true else { throw CoreError.failed("This memory changed. Refresh before forgetting it.") }
    }

    public func restoreMemory(id: Int) async throws {
        let result = try CoreWire.decode(SavedMemoryChange.self, try await send("POST", "/memories/\(id)/restore", body: [:]))
        guard result.id == id else { throw CoreError.failed("Couldn’t verify which memory was restored. Refresh the list.") }
    }

    public func reviseMemory(id: Int, content: String) async throws -> Int {
        try identifier(try await send("POST", "/memories/\(id)/revise", body: ["content": content]))
    }
    public func memoryHistory(id: Int) async throws -> [String] { try CoreWire.memoryHistory(try await send("GET", "/memories/\(id)/history")) }

    public func tasks() async throws -> [TaskItem] { try CoreWire.tasks(try await send("GET", "/tasks")) }

    public func runs() async throws -> [RunSummary] { try CoreWire.runs(try await send("GET", "/runs")) }

    public func backgroundService() async throws -> Bool {
        struct DTO: Decodable { var installed: Bool }
        let dto = try JSONDecoder().decode(DTO.self, from: try await send("GET", "/service"))
        return dto.installed
    }

    public func setBackgroundService(_ on: Bool) async throws {
        struct DTO: Decodable { var installed: Bool }
        _ = try JSONDecoder().decode(DTO.self, from: try await send("POST", "/service", body: ["on": on]))
    }

    public func undoRunFiles(id: String, restoreAnyway: String?) async throws -> RunUndoResult {
        var body: [String: Any] = [:]
        if let restoreAnyway { body["restore_anyway"] = restoreAnyway }
        return try CoreWire.runUndo(try await send("POST", "/runs/\(segment(id))/undo-files", body: body))
    }

    public func runDiff(id: String) async throws -> [RunFileDiff] {
        try CoreWire.runDiff(try await send("GET", "/runs/\(segment(id))/diff"))
    }

    public func addSlackTask(title: String, permalink: String) async throws -> Int {
        try identifier(try await send("POST", "/tasks/slack", body: ["title": title, "permalink": permalink]))
    }

    public func slackTaskLink(id: Int) async throws -> URL {
        try CoreWire.slackTaskLink(try await send("POST", "/tasks/\(id)/slack", body: [:]))
    }

    public func addTask(title: String, due: String?) async throws -> Int {
        var body: [String: Any] = ["title": title]
        if let due, !due.isEmpty { body["due"] = due }
        return try identifier(try await send("POST", "/tasks", body: body))
    }

    public func setTaskDone(id: Int, done: Bool) async throws {
        try await send("POST", "/tasks/\(id)", body: ["status": done ? "done" : "open"])
    }

    public func deleteTask(id: Int) async throws { try await send("DELETE", "/tasks/\(id)") }

    public func schedules() async throws -> [ScheduleItem] { try CoreWire.schedules(try await send("GET", "/schedules")) }
    public func scheduleRuns(id: Int, limit: Int) async throws -> [ScheduleRun] {
        try CoreWire.scheduleRuns(try await send("GET", "/schedules/\(id)/runs", query: [URLQueryItem(name: "limit", value: String(limit))]))
    }
    public func dryRunSchedule(id: Int) async throws -> ScheduleDryRun { try CoreWire.scheduleDryRun(try await send("GET", "/schedules/\(id)/dry-run")) }
    public func runSchedule(id: Int) async throws { try await send("POST", "/schedules/\(id)/run", body: [:]) }

    public func setScheduleEnabled(id: Int, enabled: Bool) async throws { try await send("POST", "/schedules/\(id)", body: ["enabled": enabled]) }
    public func deleteSchedule(id: Int) async throws { try await send("DELETE", "/schedules/\(id)") }
    /// The core may wait 30 seconds for the site, so this waits a little longer.
    public func lookAtPage(url: String) async throws -> PagePreview {
        try CoreWire.pagePreview(try await send("POST", "/page-watches/look", body: ["url": url], timeout: 45))
    }
    public func addPageWatch(_ draft: PageWatchDraft) async throws { try await send("POST", "/page-watches", body: draft.body) }

    public func audit() async throws -> AuditLog { try CoreWire.audit(try await send("GET", "/audit")) }
    public func egress() async throws -> [EgressEntry] { try CoreWire.egress(try await send("GET", "/egress")) }

    public func agents() async throws -> [NamedAgent] { try CoreWire.agents(try await send("GET", "/agents")) }

    public func agentStarters() async throws -> [AgentStarter] {
        try CoreWire.decoder().decode([AgentStarter].self, from: try await send("GET", "/agent-starters"))
    }

    public func addAgent(name: String) async throws -> NamedAgent {
        try await addAgent(name: name, instructions: nil, modeCeiling: nil, identity: nil, look: nil)
    }

    public func addAgent(name: String, instructions: String?, modeCeiling: PermissionMode?, identity: AgentIdentity?, look: AgentLook?, starter: String?) async throws -> NamedAgent {
        var body: [String: Any] = ["name": name]
        if let starter { body["starter"] = starter }
        if let instructions { body["instructions"] = instructions }
        if let modeCeiling { body["mode_ceiling"] = modeCeiling.rawValue }
        if let identity {
            body["identity"] = ["title": identity.title, "personality": identity.personality, "expertise": identity.expertise] as [String: Any]
        }
        if let look {
            body["look"] = ["body": look.body, "color": look.color, "outfit": look.outfit, "skin": look.skin, "hair": look.hair,
                            "hat": look.hat, "glasses": look.glasses, "face": look.face, "wear": look.wear, "mark": look.mark,
                            "build": look.build, "desk": look.desk] as [String: Any]
        }
        return try CoreWire.agent(try await send("POST", "/agents", body: body))
    }

    public func editAgent(id: String, instructions: String, ceiling: PermissionMode, voice: AgentVoice?, model: String?, account: String?, identity: AgentIdentity?) async throws -> NamedAgent {
        var body: [String: Any] = ["instructions": instructions, "mode_ceiling": ceiling.rawValue]
        if let model { body["model"] = model }
        if let account { body["account"] = account }
        if let identity {
            body["identity"] = ["title": identity.title, "personality": identity.personality, "expertise": identity.expertise] as [String: Any]
        }
        if let voice {
            body["voice_engine"] = voice.engine
            body["voice_id"] = voice.voiceID
        }
        return try CoreWire.agent(try await send("POST", "/agents/\(segment(id))", body: body))
    }

    public func archiveAgent(id: String) async throws {
        try await send("DELETE", "/agents/\(segment(id))")
    }

    public func agentDesk(_ request: AgentDeskRequest) async throws -> Data {
        let wire = request.wire
        let body = try wire.body.map { try JSONSerialization.jsonObject(with: JSONEncoder().encode($0)) as? [String: Any] } ?? nil
        return try await send(wire.method, wire.path, body: body, timeout: request.timeout)
    }

    private func identifier(_ data: Data) throws -> Int {
        guard let id = try object(data)["id"] as? Int else {
            throw DecodingError.keyNotFound(CodingKeyName("id"), .init(codingPath: [], debugDescription: "the core's answer has no id"))
        }
        return id
    }

    // MARK: Persona and first run

    public func persona() async throws -> Persona { try CoreWire.persona(try await send("GET", "/persona")) }

    public func setPersona(name: String?, text: String?) async throws -> Persona {
        var body: [String: Any] = [:]
        if let name { body["name"] = name }
        if let text { body["text"] = text }
        return try CoreWire.persona(try await send("POST", "/persona", body: body))
    }

    public func riskNotice() async throws -> RiskNotice { try CoreWire.riskNotice(try await send("GET", "/risk-notice")) }

    /// `POST /api/risk-notice` answers `204 No Content`, or `409` when the register has a newer version.
    public func acceptRiskNotice(version: Int) async throws {
        try await send("POST", "/risk-notice", body: ["version": version], conflict: .riskNoticeOutdated)
    }

    /// `GET /api/providers` (installed, version, login) joined with `GET /api/settings` (login command, auth kind, which is in use).
    public func providers() async throws -> [ProviderStatus] {
        async let list = send("GET", "/providers")
        async let settings = try? send("GET", "/settings")
        return try CoreWire.providers(try await list, settings: await settings)
    }

    public func acceptProviderVersion(id: String, version: String) async throws {
        try await send("POST", "/providers/\(segment(id))/accept-version", body: ["version": version])
    }

    public func startInstall(providerID: String) async throws { try await send("POST", "/providers/\(segment(providerID))/install") }

    public func installStatus(providerID: String, from: Int) async throws -> InstallJobStatus {
        try CoreWire.installStatus(try await send("GET", "/providers/\(segment(providerID))/install", query: [URLQueryItem(name: "from", value: String(from))]))
    }

    public func cancelInstall(providerID: String) async throws { try await send("DELETE", "/providers/\(segment(providerID))/install") }

    public func selectProvider(id: String) async throws { try await send("POST", "/settings", body: ["provider": id]) }
    public func setOnboarded() async throws { try await send("POST", "/onboarded", body: [:]) }

    // MARK: Settings

    /// `GET /api/settings`, with the Connections tab's three routes beside it. If one of those fails, the page still loads.
    public func settings() async throws -> CoreSettings {
        async let main = send("GET", "/settings")
        async let sources = try? send("GET", "/sources")
        async let awareness = try? send("GET", "/awareness", query: Self.awarenessQuery)
        async let telegram = try? send("GET", "/telegram")
        return try CoreWire.settings(try await main, sources: await sources, awareness: await awareness, telegram: await telegram)
    }

    public func setCLIModel(_ model: String) async throws {
        try await send("POST", "/settings", body: ["cli_model": model])
    }

    public func saveAPIKeyModel(baseURL: String, model: String, apiKey: String?, use: Bool, resetEndpointModels: Bool) async throws {
        try await send("POST", "/settings", body: Self.apiKeyModelBody(baseURL: baseURL, model: model, apiKey: apiKey, use: use, resetEndpointModels: resetEndpointModels))
    }

    /// The `POST /api/settings` body of `saveAPIKeyModel`. A blank key is left out, so the saved one stays.
    static func apiKeyModelBody(baseURL: String, model: String, apiKey: String?, use: Bool, resetEndpointModels: Bool) -> [String: Any] {
        var body: [String: Any] = ["base_url": baseURL, "model": model]
        if let key = apiKey?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty { body["api_key"] = key }
        if use { body["provider"] = "http" }
        if resetEndpointModels { body["fast_model"] = ""; body["fallback_models"] = "" }
        return body
    }

    public func removeAPIKey() async throws { try await send("POST", "/settings", body: ["remove_api_key": true]) }

    public func setUnattendedSubscription(_ allowed: Bool) async throws {
        try await send("POST", "/settings", body: ["allow_unattended_subscription": allowed])
    }

    public func setSwitchAccounts(_ on: Bool) async throws {
        try await send("POST", "/settings", body: ["switch_accounts": on])
    }

    public func watching() async throws -> WatchSettings { try CoreWire.watching(try await send("GET", "/observe")) }

    public func setWatching(_ change: WatchChange) async throws -> WatchSettings {
        try CoreWire.watching(try await send("POST", "/observe", body: change.body))
    }

    public func forgetWatched() async throws -> WatchSettings { try CoreWire.watching(try await send("DELETE", "/observe")) }

    public func sendVisits(_ visits: [WatchVisit]) async throws {
        try await send("POST", "/observe/visits", body: ["visits": visits.map(\.body)])
    }

    public func proactivity() async throws -> ProactivitySettings { try CoreWire.proactivity(try await send("GET", "/awareness")) }

    public func setProactivity(level: String, sources: [OfferSource], expectedRevision: String? = nil) async throws -> ProactivitySettings {
        var body: [String: Any] = ["proactive": level, "sources": sources.map(\.rawValue)]
        body["expected_revision"] = expectedRevision
        return try CoreWire.proactivity(try await send("POST", "/awareness", body: body))
    }

    private static let awarenessQuery = [URLQueryItem(name: "evidence", value: "true")]

    public func awarenessStatus() async throws -> AwarenessStatus {
        try CoreWire.awarenessStatus(try await send("GET", "/awareness", query: Self.awarenessQuery, timeout: 10))
    }

    public func setAwareness(_ enabled: Bool, expectedRevision: String? = nil) async throws {
        var body: [String: Any] = ["enabled": enabled]
        body["expected_revision"] = expectedRevision
        try await send("POST", "/awareness", query: Self.awarenessQuery, body: body)
    }

    public func setReflection(_ enabled: Bool, expectedRevision: String) async throws {
        try await send("POST", "/awareness", query: Self.awarenessQuery,
                       body: ["reflect": enabled, "expected_revision": expectedRevision])
    }

    public func clearAwareness() async throws {
        try CoreWire.verifyAwarenessClear(try await send("DELETE", "/awareness"))
    }

    public func browserWaiting() async throws -> BrowserWaiting? { try CoreWire.browserWaiting(try await send("GET", "/browser/waiting")) }
    public func handBrowserBack() async throws { try await send("POST", "/browser/release", body: [:]) }
    @discardableResult
    public func forgetBrowserSite(_ site: String) async throws -> Int {
        let o = try object(try await send("POST", "/browser/forget", body: ["site": site]))
        return o["cookies_removed"] as? Int ?? 0
    }
    public func savedLogins() async throws -> [SavedLogin] { try CoreWire.savedLogins(try await send("GET", "/logins")) }
    public func saveLogin(_ login: SavedLogin) async throws -> [SavedLogin] {
        try CoreWire.savedLogins(try await send("POST", "/logins", body: CoreWire.savedLoginBody(login)))
    }
    public func deleteLogin(id: String) async throws -> [SavedLogin] {
        try CoreWire.savedLogins(try await send("DELETE", "/logins/\(segment(id))"))
    }
    public func grants() async throws -> [Grant] { try CoreWire.grants(try await send("GET", "/grants")) }
    public func revokeGrant(rule: String) async throws { try await send("DELETE", "/grants", body: ["rule": rule]) }
    public func recipes() async throws -> [RecipeSummary] { try CoreWire.recipes(try await send("GET", "/recipes")) }
    public func previewRecipe(_ source: RecipeSource, values: [String: String]) async throws -> RecipePreview {
        var body = source.body
        body["values"] = values
        return try CoreWire.recipePreview(try await send("POST", "/recipes/preview", body: body))
    }
    public func dryRunRecipe(_ source: RecipeSource, values: [String: String]) async throws -> RecipeDryRun {
        var body = source.body
        body["values"] = values
        return try CoreWire.recipeDryRun(try await send("POST", "/recipes/dry-run", body: body))
    }
    public func importRecipe(_ source: RecipeSource, values: [String: String], check: String) async throws -> Int {
        var body = source.body
        body["values"] = values
        body["check"] = check
        return try identifier(try await send("POST", "/recipes/import", body: body))
    }
    public func exportRecipe(scheduleID: Int) async throws -> String {
        let o = try object(try await send("GET", "/recipes/export/\(scheduleID)"))
        guard let text = o["text"] as? String else { throw CoreError.failed("The core sent no recipe.") }
        return text
    }
    public func nevers() async throws -> [NeverRule] { try CoreWire.nevers(try await send("GET", "/nevers")) }
    public func removeNever(rule: String) async throws { try await send("DELETE", "/nevers", body: ["rule": rule]) }
    public func askRules() async throws -> [AskRule] { try CoreWire.askRules(try await send("GET", "/ask-rules")) }
    public func addAskRule(rule: String) async throws -> [AskRule] { try CoreWire.askRules(try await send("POST", "/ask-rules", body: ["rule": rule])) }
    public func removeAskRule(rule: String) async throws -> [AskRule] { try CoreWire.askRules(try await send("DELETE", "/ask-rules", body: ["rule": rule])) }
    public func connectSource(_ source: SourceConnection) async throws {
        var body: [String: Any] = [:]
        switch source {
        case .documents(let path): body["path"] = path
        case .calendar(let url): body["url"] = url
        case .email(let host, let username, let password, let port, let tls):
            body = ["host": host, "username": username, "password": password]
            if let port { body["port"] = port }
            if let tls { body["tls"] = tls }
        case .computer: break
        case .localCalendar(let events, let revision):
            if let revision { body["refresh_revision"] = revision }
            body["events"] = events.map { e -> [String: Any] in
                var o: [String: Any] = ["uid": e.uid, "title": e.title, "start": e.start, "all_day": e.allDay, "location": e.location]
                if let end = e.end { o["end"] = end }
                if !e.reply.isEmpty { o["reply"] = e.reply }
                return o
            }
        case .localMail(let messages, let revision):
            if let revision { body["refresh_revision"] = revision }
            body["messages"] = messages.map { m -> [String: Any] in
                ["id": m.id, "from": m.from, "subject": m.subject, "date": m.date, "account": m.account, "body": m.body]
            }
        }
        try await send("POST", "/sources/\(segment(source.sourceID))", body: body)
    }

    public func oauthProviders() async throws -> [OAuthProviderStatus] { try CoreWire.oauthProviders(try await send("GET", "/oauth")) }

    /// `account_id` is sent only for Sign in again; an Add sends an empty body.
    public func startOAuth(provider: OAuthProviderID, accountID: String?) async throws -> SignInStart {
        var body: [String: Any] = [:]
        if let accountID { body["account_id"] = accountID }
        return try CoreWire.oauthStart(try await send("POST", "/oauth/\(provider.rawValue)/start", body: body))
    }

    public func saveSignInApp(_ provider: OAuthProviderID, clientID: String, clientSecret: String) async throws {
        try await send("PUT", "/oauth/\(provider.rawValue)/client", body: ["client_id": clientID, "client_secret": clientSecret])
    }

    public func removeSignInApp(_ provider: OAuthProviderID) async throws {
        try await send("DELETE", "/oauth/\(provider.rawValue)/client")
    }

    public func signInStatus(attempt: String) async throws -> SignInStatus {
        try CoreWire.signInStatus(try await send("GET", "/oauth/sign-ins/\(segment(attempt))"))
    }

    public func refreshOAuth(provider: OAuthProviderID, accountID: String) async throws {
        try await send("POST", "/oauth/\(provider.rawValue)/accounts/\(segment(accountID))/sync", body: [:], timeout: 120)
    }

    public func disconnectOAuth(provider: OAuthProviderID, accountID: String) async throws -> DisconnectResult {
        try CoreWire.disconnectResult(try await send("DELETE", "/oauth/\(provider.rawValue)/accounts/\(segment(accountID))"))
    }

    public func disconnectSource(id: String) async throws { try await send("DELETE", "/sources/\(segment(id))") }

    public func usage() async throws -> UsageReport { try CoreWire.usage(try await send("GET", "/usage")) }
    public func setAxiom(_ enabled: Bool) async throws -> UsageReport { try CoreWire.usage(try await send("POST", "/usage", body: ["axiom": enabled])) }
    public func setSpending(_ change: SpendingChange) async throws -> UsageReport { try CoreWire.usage(try await send("POST", "/usage/spending", body: change.body)) }

    // MARK: Sandbox

    public func toolchain() async throws -> ToolchainStatus { try CoreWire.toolchain(try await send("GET", "/toolchain")) }

    public func trustToolchain(since: Int?) async throws -> ToolchainStatus {
        let body: [String: Any] = ["since": since.map { $0 as Any } ?? NSNull()]
        return try CoreWire.toolchain(try await send("POST", "/toolchain/trust", body: body))
    }

    public func setWorkspace(_ path: String) async throws { try await send("POST", "/settings", body: ["workspace": path]) }
    public func setWorkFolders(_ folders: [String]) async throws { try await send("POST", "/settings", body: ["work_folders": folders]) }
    public func setAskOutsideSandbox(_ on: Bool) async throws { try await send("POST", "/settings", body: ["ask_outside_sandbox": on]) }
    public func setSandbox(egress: String, hosts: [String], denyPorts: [Int], maxRepeats: Int) async throws {
        try await send("POST", "/settings", body: ["egress": egress, "egress_allow": hosts, "deny_local_ports": denyPorts, "max_repeats": maxRepeats])
    }

    // MARK: Speech

    public func voices() async throws -> VoiceListing { try CoreWire.voices(try await send("GET", "/voices")) }

    public func voicePacks() async throws -> VoicePackListing { try CoreWire.voicePacks(try await send("GET", "/voices/packs")) }
    public func downloadVoices(_ want: VoiceWant) async throws -> VoicePackListing {
        try CoreWire.voicePacks(try await send("POST", "/voices/packs", body: want.body))
    }
    public func removeVoices(_ want: VoiceWant) async throws -> VoicePackListing {
        try CoreWire.voicePacks(try await send("POST", "/voices/packs/remove", body: want.body))
    }
    public func cancelVoiceDownload() async throws { try await send("DELETE", "/voices/packs") }

    /// Starts the request and returns once the headers are in, so a `503 {"reason"}` is thrown here as
    /// `SpeechUnavailable` and the caller can speak with the Mac's voice. The body is read as it arrives.
    public func speak(text: String, agent: String?, voice: AgentVoice?) async throws -> AsyncThrowingStream<Data, Error> {
        var query = [URLQueryItem(name: "text", value: text)]
        if let agent = agent?.trimmingCharacters(in: .whitespacesAndNewlines), !agent.isEmpty { query.append(URLQueryItem(name: "agent_id", value: agent)) }
        if let voice { query += [URLQueryItem(name: "engine", value: voice.engine), URLQueryItem(name: "voice_id", value: voice.voiceID)] }
        let (bytes, http) = try await open(try urlRequest("GET", "/voice/speak", query: query))
        guard (200..<300).contains(http.statusCode) else {
            var data = Data()
            for try await byte in bytes { data.append(byte); if data.count > 64 * 1024 { break } }
            // `CoreClient.error` reads `error` and `message`; the speak route says why in `reason`.
            if http.statusCode == 503, let reason = CoreWire.speechReason(data) { throw SpeechUnavailable(reason: reason) }
            throw Self.error(status: http.statusCode, body: data)
        }
        return AsyncThrowingStream { continuation in
            let reader = Task {
                do {
                    var chunk = Data()
                    for try await byte in bytes {
                        chunk.append(byte)
                        if chunk.count >= 4096 {
                            continuation.yield(chunk)
                            chunk.removeAll(keepingCapacity: true)
                        }
                    }
                    if !chunk.isEmpty { continuation.yield(chunk) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            // Whoever stops listening closes the connection, and the core stops making sound nobody will hear.
            continuation.onTermination = { _ in reader.cancel() }
        }
    }

    public func reportPlayed(text: String, startMs: Int64, endMs: Int64) async throws {
        try await send("POST", "/voice/played", body: ["text": text, "start_ms": startMs, "end_ms": endMs])
    }

    public func reportVoice(agent: String, state: AgentVoiceState) async throws {
        try await send("POST", "/voice/activity", body: ["agent_id": agent, "state": state.rawValue])
    }

    public func setVoice(_ voice: AgentVoice) async throws {
        try await send("POST", "/settings", body: ["voice_engine": voice.engine, "voice_id": voice.voiceID])
    }

    public func setAutomaticMemory(_ on: Bool) async throws { try await send("POST", "/settings", body: ["auto_memory": on]) }
    public func setKeepWorking(_ on: Bool) async throws { try await send("POST", "/settings", body: ["keep_working": on]) }

    public func setConversationsExpireAfterDays(_ days: Int) async throws {
        try await send("POST", "/settings", body: ["conversations_expire_after_days": days])
    }
    public func setReadRepliesAloud(_ on: Bool) async throws { try await send("POST", "/settings", body: ["read_replies_aloud": on]) }
    public func setEspeakPath(_ path: String) async throws { try await send("POST", "/settings", body: ["espeak_path": path]) }

    // MARK: Agent Link

    public func setAgentLink(_ on: Bool) async throws { try await send("POST", "/settings", body: ["agent_link": on]) }
    public func setUrgentSenders(_ addresses: [String]) async throws { try await send("POST", "/settings", body: ["urgent_senders": addresses]) }

    public func postPresence(faces: Int, faceScore: Double?, enrollmentVersion: String?) async throws {
        try await send("POST", "/presence", body: CoreWire.presenceBody(faces: faces, faceScore: faceScore, enrollmentVersion: enrollmentVersion))
    }

    public func setLinkPaused(_ paused: Bool) async throws { try await send("POST", "/link/pause", body: ["paused": paused]) }

    public func linkEnrollment() async throws -> (enrollment: LinkEnrollment?, trustVerifiedVoice: Bool) {
        try CoreWire.enrollment(try await send("GET", "/link/enrollment"))
    }

    public func enroll(face: [Float], voice: [Float], pins: IdentityModelPins) async throws -> String {
        let data = try await send("POST", "/link/enrollment", body: CoreWire.enrollmentBody(face: face, voice: voice, pins: pins))
        guard let o = try JSONSerialization.jsonObject(with: data) as? [String: Any], let version = o["enrollment_version"] as? String else {
            throw CoreError.failed("The core did not return an enrollment version.")
        }
        return version
    }

    public func deleteEnrollment() async throws { try await send("DELETE", "/link/enrollment") }

    public func setTrustVerifiedVoice(_ on: Bool) async throws { try await send("POST", "/settings", body: ["link_owner_verdict": on]) }

    public func postLookFrame(id: String, jpeg: Data) async throws {
        var request = try urlRequest("POST", "/voice/look/\(segment(id))")
        request.setValue("image/jpeg", forHTTPHeaderField: "Content-Type")
        request.httpBody = jpeg
        let (data, response) = try await transport(request)
        guard (200..<300).contains(response.statusCode) else { throw Self.error(status: response.statusCode, body: data) }
    }

    @discardableResult
    public func muteSpokenAlerts(minutes: Int) async throws -> Int64? {
        try CoreWire.muteAnswer(try await send("POST", "/link/mute", body: ["minutes": minutes]))
    }
}

private struct CodingKeyName: CodingKey {
    var stringValue: String
    var intValue: Int? { nil }
    init(_ s: String) { stringValue = s }
    init?(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { nil }
}
