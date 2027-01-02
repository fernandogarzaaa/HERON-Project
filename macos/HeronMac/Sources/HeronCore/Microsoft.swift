import Foundation

/// The owner's Microsoft apps (Teams, OneDrive and the others): the routes under `/api/microsoft`.
public enum MicrosoftRequest: Sendable, Equatable {
    case list
    /// Opens a sign-in for exactly `parts`. `account` is one that is already listed.
    case signIn(parts: [String], account: String?, personal: Bool = false)
    case attempt(String)
    case switches(account: String, look: Bool?, notice: Bool?)
    case disconnect(String)

    var wire: (method: String, path: String, body: IntelligenceJSON?) {
        func safe(_ id: String) -> String { id.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "" }
        switch self {
        case .list: return ("GET", "/microsoft", nil)
        case let .signIn(parts, account, personal):
            var body: [String: IntelligenceJSON] = ["parts": .array(parts.map { .string($0) })]
            if let account { body["account"] = .string(account) }
            if personal { body["personal"] = .bool(true) }
            return ("POST", "/microsoft/sign-in", .object(body))
        case .attempt(let id): return ("GET", "/microsoft/sign-ins/" + safe(id), nil)
        case let .switches(account, look, notice):
            var body: [String: IntelligenceJSON] = [:]
            if let look { body["look"] = .bool(look) }
            if let notice { body["notice"] = .bool(notice) }
            return ("POST", "/microsoft/accounts/" + safe(account), .object(body))
        case .disconnect(let id): return ("DELETE", "/microsoft/accounts/" + safe(id), nil)
        }
    }
}

/// One thing that can be connected, such as Teams chats.
public struct MicrosoftPart: Sendable, Equatable, Decodable, Identifiable {
    public var id: String
    public var title: String
    public var about: String
    /// Microsoft has no such access for a personal account.
    public var workOnly: Bool
    /// Whether an organization's administrator has to approve it: `always`, `usually` or `rarely`.
    public var approval: String
    /// The Microsoft Graph permissions it asks for.
    public var permissions: [String]

    /// What to expect with a work or school account.
    public var approvalText: String {
        switch approval {
        case "always": "Always needs your administrator's approval."
        case "usually": "Most organizations need an administrator's approval."
        default: "Some organizations let you allow this yourself."
        }
    }
}

public struct MicrosoftAccount: Sendable, Equatable, Decodable, Identifiable {
    public var id: String
    /// The address it signed in with.
    public var label: String
    public var personal: Bool
    public var parts: [String]
    /// Heron may use it in conversations.
    public var look: Bool
    /// A notice once a day about unread Teams chats.
    public var notice: Bool
    public var signedOut: Bool

    public var kind: String { personal ? "Personal" : "Work or school" }
}

public struct MicrosoftList: Sendable, Equatable, Decodable {
    /// There is an app registration to sign in with.
    public var clientReady = false
    public var parts: [MicrosoftPart] = []
    public var accounts: [MicrosoftAccount] = []
    public var maxAccounts = 5
    public init() {}
}

public struct MicrosoftStart: Sendable, Equatable, Decodable {
    public var attempt: String
    public var authorizationUrl: String
    /// What to send an organization's administrator. None for a personal account.
    public var adminMessage: String?
}

public struct MicrosoftAttempt: Sendable, Equatable, Decodable {
    /// `waiting`, `done`, `failed` or `expired`.
    public var status: String
    public var account: String?
    public var message: String?
    /// An administrator has to approve Heron, or may have to.
    public var needsAdmin: Bool?
}

public extension CoreClientProtocol {
    /// Any request that answers with the whole list: `list`, `switches` and `disconnect`.
    func microsoftList(_ request: MicrosoftRequest = .list) async throws -> MicrosoftList {
        try CoreWire.decoder().decode(MicrosoftList.self, from: try await microsoft(request))
    }
    func microsoftSignIn(parts: [String], account: String?, personal: Bool = false) async throws -> MicrosoftStart {
        try CoreWire.decoder().decode(MicrosoftStart.self, from: try await microsoft(.signIn(parts: parts, account: account, personal: personal)))
    }
    func microsoftAttempt(_ id: String) async throws -> MicrosoftAttempt {
        try CoreWire.decoder().decode(MicrosoftAttempt.self, from: try await microsoft(.attempt(id)))
    }
}
