import Foundation

public enum CloudFilesRequest: Sendable, Equatable {
    case begin(provider: OAuthProviderID, clientID: String, clientSecret: String = "", consent: Bool)
    case status(session: String)
    case search(session: String, revision: Int, query: String)
    case more(session: String, revision: Int, cursor: String)
    case open(session: String, revision: Int, item: String)
    case cancel(session: String, revision: Int)
    case disconnect(session: String)

    var body: [String: Any] {
        switch self {
        case let .begin(provider, clientID, clientSecret, consent):
            var body: [String: Any] = ["action": "begin", "provider": provider.rawValue, "client_id": clientID, "consent": consent]
            if !clientSecret.isEmpty { body["client_secret"] = clientSecret }
            return body
        case let .status(session): return ["action": "status", "session": session]
        case let .search(session, revision, query):
            return ["action": "search", "session": session, "revision": revision, "query": query]
        case let .more(session, revision, cursor):
            return ["action": "more", "session": session, "revision": revision, "cursor": cursor]
        case let .open(session, revision, item):
            return ["action": "open", "session": session, "revision": revision, "item": item]
        case let .cancel(session, revision): return ["action": "cancel", "session": session, "revision": revision]
        case let .disconnect(session): return ["action": "disconnect", "session": session]
        }
    }
}

public enum CloudFilesIssue: String, Error, Sendable {
    case registration, consent, expired, cancelled, permission, provider, throttled, unavailable
    case invalidQuery = "invalid_query"
    case restartSearch = "restart_search"
    case unfinishedAccount = "unfinished_account"
}

public struct CloudFile: Decodable, Sendable, Equatable, Identifiable {
    public let id: String
    public let name: String
    public let folder: Bool
    public let modified: Int64?
}

public enum CloudFilesResponse: Decodable, Sendable, Equatable {
    case authorize(session: String, url: URL)
    case waiting
    case ready(label: String?, expiresIn: Int)
    case page(files: [CloudFile], cursor: String?, incomplete: Bool)
    case original(URL, keyRemoved: Bool = false)
    case cancelled
    case closed

    private enum Key: String, CodingKey {
        case status, reason, session, url, label, expiresIn, files, cursor, incomplete, keyRemoved
    }

    public init(from decoder: Decoder) throws {
        let data = try decoder.container(keyedBy: Key.self)
        switch try data.decode(String.self, forKey: .status) {
        case "authorize":
            self = .authorize(session: try data.decode(String.self, forKey: .session), url: try data.decode(URL.self, forKey: .url))
        case "waiting": self = .waiting
        case "ready":
            self = .ready(label: try data.decodeIfPresent(String.self, forKey: .label), expiresIn: try data.decode(Int.self, forKey: .expiresIn))
        case "page":
            self = .page(files: try data.decode([CloudFile].self, forKey: .files),
                         cursor: try data.decodeIfPresent(String.self, forKey: .cursor),
                         incomplete: try data.decode(Bool.self, forKey: .incomplete))
        case "original":
            self = .original(try data.decode(URL.self, forKey: .url),
                             keyRemoved: try data.decodeIfPresent(Bool.self, forKey: .keyRemoved) ?? false)
        case "cancelled": self = .cancelled
        case "closed": self = .closed
        case "failed": throw CloudFilesIssue(rawValue: try data.decode(String.self, forKey: .reason)) ?? CloudFilesIssue.provider
        default: throw CloudFilesIssue.provider
        }
    }
}

public extension CoreClientProtocol {
    func cloudFiles(_ request: CloudFilesRequest) async throws -> CloudFilesResponse {
        try CoreWire.decode(CloudFilesResponse.self, await files(.cloud(request)))
    }
}
