import Foundation

public enum LibrarySource: String, CaseIterable, Sendable {
    case all, mac, email, calendar, documents, history, chats
}

public struct LibraryQuery: Sendable, Equatable {
    public let text: String
    public let scopeRevision: String?

    public init?(_ input: String, scopeRevision: String? = nil) {
        if let scopeRevision, scopeRevision.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return nil }
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.unicodeScalars.count <= 256, text.rangeOfCharacter(from: .alphanumerics) != nil,
              text.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
        self.text = text
        self.scopeRevision = scopeRevision
    }
}

public enum LibraryCommand: String, Sendable {
    case enable, refresh, stop, disable
}

public enum LibraryRequest: Sendable, Equatable {
    case status
    case change(LibraryCommand)
    case search(query: LibraryQuery, source: LibrarySource)

    var wire: (method: String, path: String, body: [String: Any]?) {
        switch self {
        case .status:
            return ("GET", "/library", nil)
        case let .change(command):
            var body: [String: Any] = ["action": command.rawValue]
            if command == .enable { body["consent"] = true }
            return ("POST", "/library", body)
        case let .search(query, source):
            var body: [String: Any] = ["query": query.text, "source": source.rawValue, "limit": 20]
            body["scope_revision"] = query.scopeRevision
            return ("POST", "/library/search", body)
        }
    }
}

public struct LibraryStatus: Codable, Sendable, Equatable {
    public enum State: String, Codable, Sendable {
        case off, scanning, complete, partial, stopped, paused, failed
    }

    public let enabled: Bool
    public internal(set) var backgroundPaused: Bool?
    public let scopeRevision: String?
    public let state: State
    public let startedAt: Int?
    public let finishedAt: Int?
    public let files: Int
    public let folders: Int
    public let content: Int
    public let unreadable: Int
    public let omitted: Int
    public let cloudOnly: Int
    public let roots: Int
    public let sources: [LibrarySourceStatus]
    public let message: String?
}

public struct LibrarySourceStatus: Codable, Sendable, Equatable, Identifiable {
    public enum State: String, Sendable {
        case indexed, off, partial, unavailable, ready, unknown
        case needsSignIn = "needs_sign_in"
        case onRequest = "on_request"
    }

    public let id: String
    public let name: String
    public let status: String
    public let count: Int?
    public let updatedAt: Int?
    public let detail: String
    public var state: State { State(rawValue: status) ?? .unknown }
}

public struct LibraryMatch: Codable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable {
        case file, folder, email, calendar, history, chat, document
    }

    public let kind: Kind
    public let title: String
    public let location: String
    public let excerpt: String
    public let updatedAt: Int?
    public internal(set) var sessionRef: String?
}

public struct LibraryResults: Codable, Sendable, Equatable {
    public let scopeRevision: String
    public let matches: [LibraryMatch]
    public let issues: [String]
    public let limited: Bool
    public let macScanInProgress: Bool?
}

public enum LibraryResponse: Sendable, Equatable {
    case status(LibraryStatus)
    case results(LibraryResults)
}

public extension CoreWire {
    static func libraryStatus(_ data: Data) throws -> LibraryStatus {
        let status = try decode(LibraryStatus.self, data)
        let counts = [status.files, status.folders, status.content, status.unreadable, status.omitted, status.cloudOnly, status.roots]
        let hasRevision = status.scopeRevision?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
        guard counts.allSatisfy({ $0 >= 0 }), status.content <= status.files,
              status.sources.allSatisfy({ ($0.count ?? 0) >= 0 }),
              status.enabled ? hasRevision : status.scopeRevision == nil,
              status.enabled == (status.state != .off) || status.state == .failed else {
            throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "Invalid library status"))
        }
        return status
    }

    static func libraryResults(_ data: Data) throws -> LibraryResults {
        let results = try decode(LibraryResults.self, data)
        guard !results.scopeRevision.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "Missing search scope"))
        }
        return results
    }
}

public extension CoreClientProtocol {
    func library(_ request: LibraryRequest) async throws -> LibraryResponse {
        let data = try await files(.library(request))
        switch request {
        case .status, .change:
            return .status(try CoreWire.libraryStatus(data))
        case .search:
            return .results(try CoreWire.libraryResults(data))
        }
    }
}
