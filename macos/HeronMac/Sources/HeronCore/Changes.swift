import Foundation

/// What Heron changed, and taking it back: the routes under `/api/changes`.
public enum ChangeRequest: Sendable, Equatable {
    /// `before`: the `next` of the page before. `run`: only that job's changes.
    case list(before: Int?, run: String?, undoable: Bool)
    case preview(id: Int)
    case undo(ids: [Int])

    var wire: (method: String, path: String, query: [URLQueryItem], body: [String: Any]?) {
        switch self {
        case let .list(before, run, undoable):
            var query = [URLQueryItem(name: "limit", value: "100")]
            if let before { query.append(URLQueryItem(name: "before", value: String(before))) }
            if let run { query.append(URLQueryItem(name: "run", value: run)) }
            if undoable { query.append(URLQueryItem(name: "undoable", value: "true")) }
            return ("GET", "/changes", query, nil)
        case .preview(let id): return ("GET", "/changes/\(id)/preview", [], nil)
        case .undo(let ids): return ("POST", "/changes/undo", [], ["ids": ids])
        }
    }
}

/// One thing Heron changed.
public struct HeronChange: Sendable, Equatable, Decodable, Identifiable {
    public enum Undo: String, Sendable, Decodable {
        case available, undone
        /// Something is in the way now: it was changed since, or the job is still going.
        case blocked
        case never
    }

    public var id: Int
    public var ts: Int
    public var sessionId: String
    public var runId: String
    /// The conversation or job it was part of.
    public var job: String
    public var origin: String
    public var tool: String
    /// `file`, `memory`, `task`, `reminder`, `skill`, `character`, `notes`, `message`, `command`, `web`, `app`, `connected` or `other`.
    public var kind: String
    /// "Changed budget.md".
    public var title: String
    public var path: String?
    /// False when the call stopped part way, so some of it may have happened.
    public var finished: Bool
    /// Outside content was in the conversation.
    public var outside: Bool
    public var undo: Undo
    /// Why it can't be undone, for `blocked` and `never`.
    public var why: String?
    public var undoneAt: Int?

    public var date: Date { CoreWire.date(ts) }
}

public struct ChangePage: Sendable, Equatable, Decodable {
    public var changes: [HeronChange]
    /// Pass as `before` for older changes. Nil at the end.
    public var next: Int?
}

/// What an undo would do, before the owner decides.
public struct ChangePreview: Sendable, Equatable {
    public var files: [RunFileDiff]
    public var text: String
}

public struct ChangeUndoResult: Sendable, Equatable, Decodable, Identifiable {
    public var id: Int
    public var undone: Bool
    public var why: String?
}

// A protocol extension cannot hold types, so the answers' shapes are here.
private struct PreviewText: Decodable { var text: String }
private struct UndoResults: Decodable { var results: [ChangeUndoResult] }

public extension CoreClientProtocol {
    func heronChanges(before: Int? = nil, run: String? = nil, undoable: Bool = false) async throws -> ChangePage {
        try CoreWire.decode(ChangePage.self, try await changes(.list(before: before, run: run, undoable: undoable)))
    }
    func previewUndo(id: Int) async throws -> ChangePreview {
        let data = try await changes(.preview(id: id))
        return ChangePreview(files: try CoreWire.runDiff(data), text: try CoreWire.decode(PreviewText.self, data).text)
    }
    func undoChanges(ids: [Int]) async throws -> [ChangeUndoResult] {
        try CoreWire.decode(UndoResults.self, try await changes(.undo(ids: ids))).results
    }
}
