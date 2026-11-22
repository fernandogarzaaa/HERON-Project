import Foundation

/// A file the undo left alone, and why (`skipped` in `POST /api/runs/{id}/undo-files`).
public struct UndoSkipped: Sendable, Equatable {
    public var path: String
    public var why: String
    public init(path: String, why: String) {
        self.path = path
        self.why = why
    }
}

/// The file the undo stopped at: it was changed after the run. `confirm` is the string to send back as
/// `restore_anyway` to restore that one file anyway (heron-v1-features.md, F4).
public struct UndoConflict: Sendable, Equatable {
    public var path: String
    public var why: String
    public var confirm: String
    public init(path: String, why: String, confirm: String) {
        self.path = path
        self.why = why
        self.confirm = confirm
    }
}

/// One tool call a run made, as the undo lists it (`also_changed` and `cannot_undo`). Nothing in either list is reverted.
public struct RunChange: Sendable, Equatable, Identifiable {
    public var auditID: Int
    public var tool: String
    public var summary: String
    public var ts: Date
    public var id: Int { auditID }
    public init(auditID: Int, tool: String, summary: String, ts: Date) {
        self.auditID = auditID
        self.tool = tool
        self.summary = summary
        self.ts = ts
    }
}

/// The answer of one `POST /api/runs/{run_id}/undo-files`.
public struct UndoRunResult: Sendable, Equatable {
    /// Paths restored by this call, newest change first.
    public var undone: [String]
    public var skipped: [UndoSkipped]
    /// Non-nil when the undo stopped at a file that changed after the run.
    public var conflict: UndoConflict?
    public var alsoChanged: [RunChange]
    public var cannotUndo: [RunChange]

    public init(undone: [String] = [], skipped: [UndoSkipped] = [], conflict: UndoConflict? = nil,
                alsoChanged: [RunChange] = [], cannotUndo: [RunChange] = []) {
        self.undone = undone
        self.skipped = skipped
        self.conflict = conflict
        self.alsoChanged = alsoChanged
        self.cannotUndo = cannotUndo
    }
}

/// The one route F4 adds that the app calls. Kept apart from `CoreClientProtocol`, as `RunsClientProtocol` is.
public protocol UndoRunClientProtocol: Sendable {
    /// `POST /api/runs/{run_id}/undo-files` with `{}`, or `{"restore_anyway": confirm}`. Throws `CoreError.notFound`
    /// for an unknown run and `CoreError.failed` for a run that is still going (409 `run_active`).
    func undoFiles(runID: String, restoreAnyway confirm: String?) async throws -> UndoRunResult
}

/// Decoding of the route's body. Required fields throw, as in `CoreWire`; `conflict` is null when every file was restored.
public enum UndoRunWire {
    public static func result(_ data: Data) throws -> UndoRunResult {
        struct Skipped: Decodable { var path: String; var why: String }
        struct Conflict: Decodable { var path: String; var why: String; var confirm: String }
        struct Change: Decodable { var auditId: Int; var tool: String; var summary: String; var ts: Int }
        struct DTO: Decodable {
            var undone: [String]
            var skipped: [Skipped]
            var conflict: Conflict?
            var alsoChanged: [Change]
            var cannotUndo: [Change]
        }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let dto = try decoder.decode(DTO.self, from: data)
        func change(_ c: Change) -> RunChange {
            RunChange(auditID: c.auditId, tool: c.tool, summary: c.summary, ts: Date(timeIntervalSince1970: TimeInterval(c.ts)))
        }
        return UndoRunResult(undone: dto.undone,
                             skipped: dto.skipped.map { UndoSkipped(path: $0.path, why: $0.why) },
                             conflict: dto.conflict.map { UndoConflict(path: $0.path, why: $0.why, confirm: $0.confirm) },
                             alsoChanged: dto.alsoChanged.map(change),
                             cannotUndo: dto.cannotUndo.map(change))
    }
}

/// `URLSession` over the core's loopback API for `POST /api/runs/{id}/undo-files`, with the `x-heron-token` header.
/// The endpoint is read for each request, so the client follows the core across a restart.
public final class UndoRunClient: UndoRunClientProtocol, Sendable {
    private let endpoint: @Sendable () -> CoreEndpoint
    private let urlSession: URLSession

    public init(endpoint: @escaping @Sendable () -> CoreEndpoint, session: URLSession = CoreClient.makeSession()) {
        self.endpoint = endpoint
        self.urlSession = session
    }

    public convenience init(endpoint: CoreEndpoint, session: URLSession = CoreClient.makeSession()) {
        self.init(endpoint: { endpoint }, session: session)
    }

    public func undoFiles(runID: String, restoreAnyway confirm: String?) async throws -> UndoRunResult {
        let endpoint = endpoint()
        var components = URLComponents()
        components.scheme = "http"
        components.host = "127.0.0.1"
        components.port = endpoint.port
        let segment = runID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))) ?? runID
        components.percentEncodedPath = "/api/runs/\(segment)/undo-files"
        guard let url = components.url else { throw CoreError.failed("Can't build the undo request.") }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue(endpoint.token, forHTTPHeaderField: "x-heron-token")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var body: [String: Any] = [:]
        if let confirm { body["restore_anyway"] = confirm }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let result: (Data, URLResponse)
        do {
            result = try await urlSession.data(for: request)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw CoreError.failed("Can't reach Heron's core: \(error.localizedDescription)")
        }
        let (data, response) = result
        guard let http = response as? HTTPURLResponse else { throw CoreError.failed("The core sent something that isn't HTTP.") }
        guard (200..<300).contains(http.statusCode) else { throw CoreClient.error(status: http.statusCode, body: data) }
        return try UndoRunWire.result(data)
    }
}

/// An in-memory undo for previews and tests that need no core. It answers from a queue of results, one per call, and
/// records what it was asked.
public final class PreviewUndoRunClient: UndoRunClientProtocol, @unchecked Sendable {
    public struct Call: Sendable, Equatable {
        public var runID: String
        public var restoreAnyway: String?
        public init(runID: String, restoreAnyway: String?) {
            self.runID = runID
            self.restoreAnyway = restoreAnyway
        }
    }

    private let lock = NSLock()
    private var queue: [Result<UndoRunResult, CoreError>]
    private var _calls: [Call] = []

    public init(results: [Result<UndoRunResult, CoreError>] = []) { self.queue = results }

    public var calls: [Call] { lock.withLock { _calls } }

    public func enqueue(_ result: Result<UndoRunResult, CoreError>) { lock.withLock { queue.append(result) } }

    public func undoFiles(runID: String, restoreAnyway confirm: String?) async throws -> UndoRunResult {
        let next: Result<UndoRunResult, CoreError> = lock.withLock {
            _calls.append(Call(runID: runID, restoreAnyway: confirm))
            return queue.isEmpty ? .success(UndoRunResult()) : queue.removeFirst()
        }
        return try next.get()
    }
}
