import Foundation

/// Conversations that work in their own copy of a git project: the routes under `/api/copies`.
/// `tree` names the changes the owner looked at. The core does nothing if the copy changed since.
public enum CopyRequest: Sendable, Equatable {
    case list
    /// `folder`: any folder in the project. Nil is Heron's working folder.
    case start(folder: String?, name: String)
    case changes(id: String)
    case save(id: String, tree: String, message: String)
    case update(id: String)
    case bringIn(id: String, tree: String, message: String)
    case publish(id: String, tree: String, title: String)
    /// `sure`: also when the project lacks some of the work.
    case discard(id: String, sure: Bool)

    var wire: (method: String, path: String, query: [URLQueryItem], body: [String: Any]?) {
        func at(_ id: String, _ action: String = "") -> String { "/copies/" + (id.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "") + action }
        switch self {
        case .list: return ("GET", "/copies", [], nil)
        case let .start(folder, name):
            var body: [String: Any] = ["name": name]
            if let folder { body["folder"] = folder }
            return ("POST", "/copies", [], body)
        case .changes(let id): return ("GET", at(id), [], nil)
        case let .save(id, tree, message): return ("POST", at(id, "/save"), [], ["tree": tree, "message": message])
        case .update(let id): return ("POST", at(id, "/update"), [], nil)
        case let .bringIn(id, tree, message): return ("POST", at(id, "/bring-in"), [], ["tree": tree, "message": message])
        case let .publish(id, tree, title): return ("POST", at(id, "/publish"), [], ["tree": tree, "message": title])
        case let .discard(id, sure): return ("DELETE", at(id), sure ? [URLQueryItem(name: "sure", value: "true")] : [], nil)
        }
    }
}

/// Why the core did nothing. `message` is its own sentence for the owner.
public struct CopyRefusal: Error, Sendable, Equatable, LocalizedError {
    public enum Reason: String, Sendable {
        /// The copy is not as the owner last saw it.
        case changed
        /// The project changed the same lines in `files`.
        case conflicts
        /// Throwing it away would lose work that only the copy has.
        case hasWork = "has_work"
        case refused
    }

    public var reason: Reason
    public var message: String
    public var files: [String]
    public var errorDescription: String? { message }

    public init(reason: Reason, message: String, files: [String] = []) {
        self.reason = reason
        self.message = message
        self.files = files
    }

    /// Nil when `body` is another kind of failure.
    init?(body: Data) {
        guard let object = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any],
              let reason = (object["error"] as? String).flatMap(Reason.init(rawValue:)), let message = object["message"] as? String else { return nil }
        self.init(reason: reason, message: message, files: object["files"] as? [String] ?? [])
    }
}

/// One conversation's copy of a project.
public struct ProjectCopy: Sendable, Equatable, Decodable, Identifiable {
    public enum Doing: String, Sendable, Decodable { case waiting, working, idle }

    public var sessionId: String
    public var title: String
    /// The project's own folder.
    public var project: String
    /// The folder the conversation works in.
    public var path: String
    public var branch: String
    /// The project's branch when the copy was made. Empty when it was on none.
    public var fromBranch: String
    /// Files an update left with conflict marks, until the next save.
    public var conflicts: [String]
    public var createdAt: Int
    public var doing: Doing
    /// Files in the project that were not committed when the copy was made, so they are not in it. Only the answer to a start says.
    public var uncommitted: Int?

    public var id: String { sessionId }
    public var created: Date { CoreWire.date(createdAt) }
    public var projectName: String { (project as NSString).lastPathComponent }
}

/// What a copy has that the project does not.
public struct CopyChanges: Sendable, Equatable, Decodable {
    public struct File: Sendable, Equatable, Decodable {
        public var path: String
        /// `created`, `changed` or `deleted`.
        public var status: String
        /// Nil for a file that is not text.
        public var added: Int?
        public var removed: Int?
        public var lines: [String]
        public var truncated: Bool
    }

    public var tree: String
    public var files: [File]
    /// Some of this is not saved on the copy's branch yet.
    public var unsaved: Bool
    /// Commits the project's branch gained since the copy last had them.
    public var behind: Int
    /// Folders that are repositories of their own. They are left out.
    public var skipped: [String]

    public var added: Int { files.reduce(0) { $0 + ($1.added ?? 0) } }
    public var removed: Int { files.reduce(0) { $0 + ($1.removed ?? 0) } }

    /// The files as the diff card shows them.
    public var diffs: [RunFileDiff] {
        files.map { file in
            let note: String? = if file.added == nil {
                "This file is not text, so its changes can't be shown."
            } else if file.lines.isEmpty && !file.truncated && file.status == "changed" {
                "Only the file's permissions changed."
            } else {
                nil
            }
            return RunFileDiff(path: file.path, status: file.status, lines: file.lines, added: file.added ?? 0, removed: file.removed ?? 0,
                               truncated: file.truncated, note: note)
        }
    }
}

/// What publishing did. `url` is the pull request, when one could be opened; `note` says why not.
public struct PublishedCopy: Sendable, Equatable, Decodable {
    public var branch: String
    public var url: String?
    public var note: String?
}

// A protocol extension cannot hold types, so the answers' shapes are here.
private struct CopyList: Decodable { var copies: [ProjectCopy] }
private struct SavedCopy: Decodable { var commit: String? }
private struct UpdatedCopy: Decodable { var conflicts: [String] }
private struct BroughtInCopy: Decodable { var branch: String }

public extension CoreClientProtocol {
    func projectCopies() async throws -> [ProjectCopy] {
        try CoreWire.decode(CopyList.self, try await copies(.list)).copies
    }
    /// A new conversation with its own copy.
    func startCopy(folder: String?, name: String) async throws -> ProjectCopy {
        try CoreWire.decode(ProjectCopy.self, try await copies(.start(folder: folder, name: name)))
    }
    func copyChanges(id: String) async throws -> CopyChanges {
        try CoreWire.decode(CopyChanges.self, try await copies(.changes(id: id)))
    }
    /// False when there was nothing new to save.
    func saveCopy(id: String, tree: String, message: String) async throws -> Bool {
        try CoreWire.decode(SavedCopy.self, try await copies(.save(id: id, tree: tree, message: message))).commit != nil
    }
    /// The files that now carry conflict marks.
    func updateCopy(id: String) async throws -> [String] {
        try CoreWire.decode(UpdatedCopy.self, try await copies(.update(id: id))).conflicts
    }
    /// The project's branch that has the changes now.
    func bringInCopy(id: String, tree: String, message: String) async throws -> String {
        try CoreWire.decode(BroughtInCopy.self, try await copies(.bringIn(id: id, tree: tree, message: message))).branch
    }
    func publishCopy(id: String, tree: String, title: String) async throws -> PublishedCopy {
        try CoreWire.decode(PublishedCopy.self, try await copies(.publish(id: id, tree: tree, title: title)))
    }
    func discardCopy(id: String, sure: Bool) async throws { _ = try await copies(.discard(id: id, sure: sure)) }
}
