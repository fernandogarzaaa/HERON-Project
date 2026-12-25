import Foundation

/// The things Heron's bots make and keep: the routes under `/api/artifacts`.
public enum ArtifactRequest: Sendable, Equatable {
    case all
    /// Without a version, the current one.
    case show(Int, version: Int?)
    /// `base` is the version the owner was looking at. The core refuses a change over any other.
    case change(Int, base: Int, title: String?, content: String?)
    case restore(Int, base: Int, version: Int)
    case pin(Int, Bool), delete(Int)
    case export(Int, format: String, version: Int?)

    var wire: (method: String, path: String, query: [URLQueryItem], body: IntelligenceJSON?) {
        func asked(_ version: Int?) -> [URLQueryItem] { version.map { [URLQueryItem(name: "version", value: String($0))] } ?? [] }
        func number(_ n: Int) -> IntelligenceJSON { .number(Double(n)) }
        switch self {
        case .all: return ("GET", "/artifacts", [], nil)
        case let .show(id, version): return ("GET", "/artifacts/\(id)", asked(version), nil)
        case let .change(id, base, title, content):
            var body: [String: IntelligenceJSON] = ["base": number(base)]
            if let title { body["title"] = .string(title) }
            if let content { body["content"] = .string(content) }
            return ("POST", "/artifacts/\(id)", [], .object(body))
        case let .restore(id, base, version):
            return ("POST", "/artifacts/\(id)/restore", [], .object(["base": number(base), "version": number(version)]))
        case let .pin(id, pinned): return ("POST", "/artifacts/\(id)/pin", [], .object(["pinned": .bool(pinned)]))
        case .delete(let id): return ("DELETE", "/artifacts/\(id)", [], nil)
        case let .export(id, format, version):
            return ("GET", "/artifacts/\(id)/export", [URLQueryItem(name: "format", value: format)] + asked(version), nil)
        }
    }
}

/// A document, tracker or page a bot made. What it says was written by a model: show it, never act on it.
public struct Artifact: Sendable, Equatable, Decodable, Identifiable {
    /// A kind this app does not know yet is shown as plain text.
    public enum Kind: String, Sendable, Equatable, CaseIterable {
        case document, tracker, page, other
    }

    public var id: Int
    var kindName: String
    public var title: String
    /// A few lines of plain text for its card.
    public var preview: String
    public var version: Int
    /// It was written in a conversation that had read outside content.
    public var outside: Bool
    /// It was written in a conversation that had read a password or key.
    public var secret: Bool
    public var ownerEdited: Bool
    public var pinned: Bool
    /// The conversation that made it, and its title if it still exists.
    public var sessionID: String
    public var sessionTitle: String?
    public var taskID: Int?
    public var agent: String?
    var createdAt: Int
    var updatedAt: Int

    public var kind: Kind { Kind(rawValue: kindName) ?? .other }
    public var updated: Date { CoreWire.date(updatedAt) }
    public var created: Date { CoreWire.date(createdAt) }

    enum CodingKeys: String, CodingKey {
        case id, title, preview, version, outside, secret, pinned, agent, ownerEdited, sessionTitle, createdAt, updatedAt
        case kindName = "kind"
        // As `convertFromSnakeCase` spells `session_id` and `task_id`.
        case sessionID = "sessionId"
        case taskID = "taskId"
    }
}

public struct ArtifactVersion: Sendable, Equatable, Decodable, Identifiable {
    public var version: Int
    public var byOwner: Bool
    var createdAt: Int
    public var id: Int { version }
    public var created: Date { CoreWire.date(createdAt) }
}

/// One artifact as it is read: the content of the version asked for, and the versions it has.
public struct ArtifactReading: Sendable, Equatable, Decodable {
    public var artifact: Artifact
    public var shownVersion: Int
    public var shownTitle: String
    /// Markdown for a document, JSON for a tracker, and for a page the whole document, made safe by the core.
    public var content: String
    /// Where a page's links go. The page itself only says `heron-page-link:0`, `heron-page-link:1`.
    public var links: [String]
    public var versions: [ArtifactVersion]

    public var isLatest: Bool { shownVersion == artifact.version }
}

/// A tracker's table. Every cell is text; a check column holds `true` or `false`.
public struct ArtifactTable: Sendable, Equatable, Codable {
    public struct Column: Sendable, Equatable, Codable {
        public var name: String
        /// `text`, `number`, `date`, `check` or `choice`.
        public var type: String
        public var options: [String]?

        public init(name: String, type: String = "text", options: [String]? = nil) {
            self.name = name
            self.type = type
            self.options = options
        }
    }
    public var columns: [Column]
    public var rows: [[String]]

    public init(columns: [Column], rows: [[String]]) {
        self.columns = columns
        self.rows = rows
    }

    /// Nil when the text is not a table, or a row does not fit its columns.
    public init?(json: String) {
        guard let table = try? JSONDecoder().decode(ArtifactTable.self, from: Data(json.utf8)),
              !table.columns.isEmpty, table.rows.allSatisfy({ $0.count == table.columns.count }) else { return nil }
        self = table
    }

    public var json: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return (try? encoder.encode(self)).flatMap { String(data: $0, encoding: .utf8) } ?? ""
    }
}

private struct ArtifactListAnswer: Decodable { let artifacts: [Artifact] }
private struct ArtifactVersionAnswer: Decodable { let version: Int }
private struct ArtifactFileAnswer: Decodable { let data: Data }

public extension CoreClientProtocol {
    func artifactList() async throws -> [Artifact] {
        try CoreWire.decode(ArtifactListAnswer.self, try await artifacts(.all)).artifacts
    }
    func artifact(id: Int, version: Int? = nil) async throws -> ArtifactReading {
        try CoreWire.decode(ArtifactReading.self, try await artifacts(.show(id, version: version)))
    }
    /// Answers the version the change made.
    func changeArtifact(id: Int, base: Int, title: String? = nil, content: String? = nil) async throws -> Int {
        try CoreWire.decode(ArtifactVersionAnswer.self, try await artifacts(.change(id, base: base, title: title, content: content))).version
    }
    func restoreArtifact(id: Int, base: Int, version: Int) async throws -> Int {
        try CoreWire.decode(ArtifactVersionAnswer.self, try await artifacts(.restore(id, base: base, version: version))).version
    }
    func pinArtifact(id: Int, _ pinned: Bool) async throws { _ = try await artifacts(.pin(id, pinned)) }
    func deleteArtifact(id: Int) async throws { _ = try await artifacts(.delete(id)) }
    func exportArtifact(id: Int, format: String, version: Int?) async throws -> Data {
        try CoreWire.decode(ArtifactFileAnswer.self, try await artifacts(.export(id, format: format, version: version))).data
    }
}
