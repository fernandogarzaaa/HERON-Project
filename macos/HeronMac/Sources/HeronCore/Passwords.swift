import Foundation

/// A login typed on the Passwords page. In a change, a nil part stays as it is.
public struct PasswordDraft: Sendable, Equatable {
    public var label: String?
    public var site: String?
    public var username: String?
    public var password: String?

    public init(label: String? = nil, site: String? = nil, username: String? = nil, password: String? = nil) {
        self.label = label
        self.site = site
        self.username = username
        self.password = password
    }

    var body: Data? {
        var parts: [String: String] = [:]
        parts["label"] = label
        parts["site"] = site
        parts["username"] = username
        parts["password"] = password
        return try? JSONEncoder().encode(parts)
    }
}

/// The routes behind the Passwords page.
public enum PasswordRequest: Sendable, Equatable {
    case list
    case add(PasswordDraft), change(String, PasswordDraft), remove(String)
    /// The bytes of an export. The core answers what is in it, without the passwords, and saves nothing yet.
    case readExport(Data)
    /// Save the ticked rows of the export the core read.
    case saveImport(String, rows: [Int])
    case cancelImport(String)

    var wire: (method: String, path: String, body: Data?, type: String) {
        func at(_ base: String, _ id: String) -> String {
            base + "/" + (id.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "")
        }
        let json = "application/json"
        switch self {
        case .list: return ("GET", "/logins", nil, json)
        case .add(let draft): return ("POST", "/passwords", draft.body, json)
        case let .change(id, draft): return ("POST", at("/passwords", id), draft.body, json)
        case .remove(let id): return ("DELETE", at("/logins", id), nil, json)
        case .readExport(let data): return ("POST", "/password-imports", data, "application/octet-stream")
        case let .saveImport(id, rows): return ("POST", at("/password-imports", id), try? JSONEncoder().encode(["rows": rows]), json)
        case .cancelImport(let id): return ("DELETE", at("/password-imports", id), nil, json)
        }
    }
}

// Drafts and exports hold passwords, so printing one says only what it is.
extension PasswordDraft: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String { "PasswordDraft" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: []) }
}

extension PasswordRequest: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String { "PasswordRequest" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: []) }
}

/// One login Heron can sign in with. The password never comes to the app.
public struct StoredLogin: Sendable, Equatable, Identifiable, Decodable {
    public struct Site: Sendable, Equatable, Decodable { public var origin: String }
    public struct Vault: Sendable, Equatable, Decodable {
        /// `heron` for Heron's own vault. Others are links to an item kept elsewhere.
        public var kind: String
        public var username: String?
        /// Whether the vault's key opens it on this Mac.
        public var opens: Bool?
    }

    public var id: String
    public var label: String
    public var site: Site
    public var vault: Vault

    public init(id: String, label: String, site: String, username: String?, opens: Bool = true) {
        self.id = id
        self.label = label
        self.site = Site(origin: site)
        self.vault = Vault(kind: "heron", username: username, opens: opens)
    }

    public var isInHeronsVault: Bool { vault.kind == "heron" }
    public var opens: Bool { vault.opens ?? true }
    /// The site without `https://`.
    public var host: String { site.origin.replacingOccurrences(of: "https://", with: "") }
}

public struct PasswordList: Sendable, Equatable, Decodable {
    public struct State: Sendable, Equatable, Decodable {
        /// Whether this computer can keep a vault.
        public var available: Bool
        /// Why the saved logins don't open, when they don't.
        public var problem: String?
    }
    public struct Saved: Sendable, Equatable, Decodable { public var added: Int; public var updated: Int }

    public var logins: [StoredLogin]
    public var vault: State
    /// Present in the answer to saving an import.
    public var saved: Saved?

    public init(logins: [StoredLogin] = [], available: Bool = true, problem: String? = nil) {
        self.logins = logins
        self.vault = State(available: available, problem: problem)
    }
}

/// What is in an export, before anything is saved.
public struct PasswordImport: Sendable, Equatable, Decodable {
    public struct Row: Sendable, Equatable, Identifiable, Decodable {
        public var row: Int
        public var title: String
        public var site: String
        public var username: String
        /// `new`, `changed` (another password than the saved one), `saved` or `skipped`.
        public var state: String
        public var note: String?

        public var id: Int { row }
        public var canSave: Bool { state == "new" || state == "changed" }
    }

    public var id: String
    /// The app the export looks like it came from.
    public var source: String
    public var rows: [Row]
    /// Notes, cards and the like, which were left alone.
    public var others: Int
}

public extension CoreClientProtocol {
    private func passwords<T: Decodable>(_ request: PasswordRequest, as type: T.Type) async throws -> T {
        try CoreWire.decoder().decode(type, from: try await passwords(request))
    }

    func passwordList() async throws -> PasswordList { try await passwords(.list, as: PasswordList.self) }
    func addPassword(_ draft: PasswordDraft) async throws -> PasswordList { try await passwords(.add(draft), as: PasswordList.self) }
    func changePassword(id: String, _ draft: PasswordDraft) async throws -> PasswordList {
        try await passwords(.change(id, draft), as: PasswordList.self)
    }
    func removePassword(id: String) async throws -> PasswordList { try await passwords(.remove(id), as: PasswordList.self) }
    func readPasswordExport(_ data: Data) async throws -> PasswordImport {
        try await passwords(.readExport(data), as: PasswordImport.self)
    }
    func savePasswordImport(id: String, rows: [Int]) async throws -> PasswordList {
        try await passwords(.saveImport(id, rows: rows), as: PasswordList.self)
    }
    func cancelPasswordImport(id: String) async throws { _ = try await passwords(.cancelImport(id)) }
}
