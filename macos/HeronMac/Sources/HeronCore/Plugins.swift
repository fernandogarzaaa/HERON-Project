import Foundation

/// The Plugins page's requests: connected apps (`/api/apps`) and plugins (`/api/plugins`).
public enum PluginsRequest: Sendable, Equatable {
    case apps, app(String)
    /// `id` for an app Heron lists or one already connected, otherwise `name` and `url`. A key goes to the core once,
    /// which seals it in the keychain; nothing here keeps it. `signInAt` is the other site the owner agreed to sign in at.
    case connect(id: String, name: String, url: String, key: String, clientID: String, signInAt: String = "")
    case signIn(attempt: String)
    case appEnabled(String, Bool), appLookups(String, Bool)
    case appTool(String, tool: String, setting: String)
    case acceptTools(String, pin: String)
    case operation(String, id: String, action: AppOperationAction)
    case disconnect(String)
    case directory(String)
    case plugins
    case inspect(source: String, plugin: String)
    case install(source: String, plugin: String, check: String)
    case pluginEnabled(String, Bool)
    case removePlugin(String)

    var wire: (method: String, path: String, query: [URLQueryItem], body: [String: Any]?) {
        func segment(_ s: String) -> String { s.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "" }
        switch self {
        case .apps: return ("GET", "/apps", [], nil)
        case .app(let id): return ("GET", "/apps/\(segment(id))", [], nil)
        case let .connect(id, name, url, key, clientID, signInAt):
            return ("POST", "/apps/connect", [], ["id": id, "name": name, "url": url, "key": key, "client_id": clientID, "sign_in_at": signInAt])
        case .signIn(let attempt): return ("GET", "/apps/sign-ins/\(segment(attempt))", [], nil)
        case let .appEnabled(id, on): return ("POST", "/apps/\(segment(id))/settings", [], ["enabled": on])
        case let .appLookups(id, on): return ("POST", "/apps/\(segment(id))/settings", [], ["lookups": on])
        case let .appTool(id, tool, setting): return ("POST", "/apps/\(segment(id))/tools", [], ["tool": tool, "setting": setting])
        case let .acceptTools(id, pin): return ("POST", "/apps/\(segment(id))/accept", [], ["pin": pin])
        case let .operation(app, id, action):
            var fields: [String: Any] = ["id": id]
            switch action {
            case .poll: fields["action"] = "poll"
            case .cancel: fields["action"] = "cancel"
            case .decline: fields["action"] = "decline"
            case .month(let month):
                fields["action"] = "month"
                fields["month"] = month
            }
            return ("POST", "/apps/\(segment(app))/operations", [], fields)
        case .disconnect(let id): return ("DELETE", "/apps/\(segment(id))", [], nil)
        case .directory(let words): return ("GET", "/apps/directory", [URLQueryItem(name: "q", value: words)], nil)
        case .plugins: return ("GET", "/plugins", [], nil)
        case let .inspect(source, plugin): return ("POST", "/plugins/inspect", [], ["source": source, "plugin": plugin])
        case let .install(source, plugin, check): return ("POST", "/plugins/install", [], ["source": source, "plugin": plugin, "check": check])
        case let .pluginEnabled(id, on): return ("POST", "/plugins/\(segment(id))/enabled", [], ["enabled": on])
        case .removePlugin(let id): return ("DELETE", "/plugins/\(segment(id))", [], nil)
        }
    }
}

extension CoreClientProtocol {
    /// Send a request and read its answer.
    public func plugins<Answer: Decodable>(_ request: PluginsRequest, as type: Answer.Type) async throws -> Answer {
        try CoreWire.decoder().decode(type, from: try await plugins(request))
    }
}

/// One app: listed by Heron, or connected by the owner.
public struct AppCard: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var name: String
    public var about: String
    public var category: String
    public var url: String
    /// `browser`, `key` or `open`.
    public var signIn: String
    public var keyUrl: String
    /// `not_added`, `connected`, `off` or `sign_in`.
    public var state: String
    public var lookupsOffered: Bool
    public var lookups: Bool
    public var toolCount: Int
    public var lookupCount: Int
    public var permittedLookupCount: Int?
    public var changed: Bool
    public var operationCount: Int?
    public var needsMonth: Bool?

    public init(id: String, name: String, about: String = "", category: String = "", url: String, signIn: String = "browser", keyUrl: String = "",
                state: String = "not_added", lookupsOffered: Bool = false, lookups: Bool = false, toolCount: Int = 0, lookupCount: Int = 0,
                changed: Bool = false) {
        self.id = id
        self.name = name
        self.about = about
        self.category = category
        self.url = url
        self.signIn = signIn
        self.keyUrl = keyUrl
        self.state = state
        self.lookupsOffered = lookupsOffered
        self.lookups = lookups
        self.toolCount = toolCount
        self.lookupCount = lookupCount
        self.changed = changed
    }

    public var isAdded: Bool { state != "not_added" }
}

public struct AppList: Codable, Sendable, Equatable {
    public var apps: [AppCard]
    /// Whether this computer can keep a sign-in safely.
    public var vault: Bool

    public init(apps: [AppCard], vault: Bool) {
        self.apps = apps
        self.vault = vault
    }
}

/// One thing agents can do in an app.
public struct AppTool: Codable, Sendable, Equatable, Identifiable {
    public var name: String
    public var title: String
    public var about: String
    public var looksOnly: Bool
    /// `ask` or `never`.
    public var setting: String
    public var changed: Bool
    public var id: String { name }

    public init(name: String, title: String, about: String, looksOnly: Bool, setting: String = "ask", changed: Bool = false) {
        self.name = name
        self.title = title
        self.about = about
        self.looksOnly = looksOnly
        self.setting = setting
        self.changed = changed
    }
}

public enum AppOperationAction: Equatable, Sendable {
    case poll, cancel, decline, month(String)
}

public struct AppOperation: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var tool: String
    public var state: String
    public var message: String
    public var afterMs: Int

    public init(id: String, tool: String, state: String, message: String, afterMs: Int) {
        self.id = id
        self.tool = tool
        self.state = state
        self.message = message
        self.afterMs = afterMs
    }

    public var canPoll: Bool { state == "working" || state == "cancelling" || state == "cancel_unknown" || state == "cancel_unavailable" || state == "finishing" }
    public var canCancel: Bool { state == "working" }

    public var status: String {
        switch state {
        case "working": "In progress"
        case "month": "Choose the report month"
        case "resuming": "Month selected. Waiting for the lookup to continue."
        case "checking": "Waiting for the latest lookup status."
        case "cancelling": "Cancellation requested. Waiting for confirmation."
        case "finishing": "Check progress for the final result."
        case "cancel_unavailable": "This service doesn’t support cancellation. You can still check progress."
        case "cancel_unknown": "Cancellation unconfirmed. Check progress before trying again."
        case "completed": "Completed"
        case "failed": "The lookup failed"
        case "cancelled": "Cancellation confirmed"
        default: "Checks stopped. Check the service before repeating the lookup."
        }
    }
}

public struct AppDetail: Codable, Sendable, Equatable {
    public var app: AppCard
    public var tools: [AppTool]
    /// Names the changed tools shown here, for the owner to accept; empty when nothing changed.
    public var pin: String
    public var changes: [String]?
    public var operations: [AppOperation]?

    public init(app: AppCard, tools: [AppTool], pin: String = "", changes: [String]? = nil) {
        self.app = app
        self.tools = tools
        self.pin = pin
        self.changes = changes
    }
}

/// `POST /api/apps/connect`: `connected`, `sign_in`, `needs_key`, or `other_site` when the sign-in is at `site`, which is
/// not the app's own, and the owner is to be asked with `message` first.
public struct AppConnect: Codable, Sendable, Equatable {
    public var status: String
    public var app: AppCard?
    public var url: String
    public var attempt: String
    public var message: String
    public var site: String?

    public init(status: String, app: AppCard? = nil, url: String = "", attempt: String = "", message: String = "", site: String? = nil) {
        self.status = status
        self.app = app
        self.url = url
        self.attempt = attempt
        self.message = message
        self.site = site
    }
}

/// `GET /api/apps/sign-ins/{attempt}`: `waiting`, `connected`, `failed` or `expired`.
public struct AppSignIn: Codable, Sendable, Equatable {
    public var status: String
    public var id: String
    public var message: String

    public init(status: String, id: String = "", message: String = "") {
        self.status = status
        self.id = id
        self.message = message
    }
}

/// An entry of the public directory. Heron has not checked it.
public struct FoundApp: Codable, Sendable, Equatable, Identifiable {
    public var name: String
    public var about: String
    public var url: String
    public var publisher: String
    public var needsKey: Bool
    public var id: String { url }

    public init(name: String, about: String, url: String, publisher: String, needsKey: Bool) {
        self.name = name
        self.about = about
        self.url = url
        self.publisher = publisher
        self.needsKey = needsKey
    }
}

public struct FoundApps: Codable, Sendable, Equatable {
    public var found: [FoundApp]

    public init(found: [FoundApp]) { self.found = found }
}

public struct PluginFile: Codable, Sendable, Equatable {
    public var name: String
    public var text: String

    public init(name: String, text: String) {
        self.name = name
        self.text = text
    }
}

/// One way of working. The review also carries every word of it.
public struct PluginSkill: Codable, Sendable, Equatable, Identifiable {
    public var name: String
    public var about: String
    public var text: String?
    public var files: [PluginFile]?
    public var id: String { name }

    public init(name: String, about: String, text: String? = nil, files: [PluginFile]? = nil) {
        self.name = name
        self.about = about
        self.text = text
        self.files = files
    }
}

/// An app a plugin works with. `id` is empty when Heron does not list it.
public struct PluginApp: Codable, Sendable, Equatable {
    public var name: String
    public var url: String
    public var id: String

    public init(name: String, url: String, id: String) {
        self.name = name
        self.url = url
        self.id = id
    }
}

public struct PluginCard: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var name: String
    public var about: String
    public var version: String
    public var author: String
    /// Empty for one of Heron's own.
    public var source: String
    public var commit: String
    public var own: Bool
    public var enabled: Bool
    public var skills: [PluginSkill]
    public var apps: [PluginApp]
    /// What the plugin also holds and Heron does not use, one sentence each.
    public var skipped: [String]

    public init(id: String, name: String, about: String, version: String = "", author: String = "", source: String = "", commit: String = "",
                own: Bool = false, enabled: Bool = true, skills: [PluginSkill], apps: [PluginApp] = [], skipped: [String] = []) {
        self.id = id
        self.name = name
        self.about = about
        self.version = version
        self.author = author
        self.source = source
        self.commit = commit
        self.own = own
        self.enabled = enabled
        self.skills = skills
        self.apps = apps
        self.skipped = skipped
    }
}

public struct PluginSuggestion: Codable, Sendable, Equatable {
    public var name: String
    public var source: String

    public init(name: String, source: String) {
        self.name = name
        self.source = source
    }
}

public struct PluginList: Codable, Sendable, Equatable {
    public var installed: [PluginCard]
    public var offered: [PluginCard]
    public var suggested: [PluginSuggestion]

    public init(installed: [PluginCard], offered: [PluginCard], suggested: [PluginSuggestion]) {
        self.installed = installed
        self.offered = offered
        self.suggested = suggested
    }
}

public struct PluginListing: Codable, Sendable, Equatable, Identifiable {
    public var name: String
    public var about: String
    public var available: Bool
    public var id: String { name }

    public init(name: String, about: String, available: Bool) {
        self.name = name
        self.about = about
        self.available = available
    }
}

public struct PluginCollection: Codable, Sendable, Equatable {
    public var kind: String
    public var name: String
    public var plugins: [PluginListing]

    public init(name: String, plugins: [PluginListing]) {
        kind = "collection"
        self.name = name
        self.plugins = plugins
    }
}

/// What the review adds to a plugin's card. `check` names exactly what was shown; installing needs it.
public struct PluginCheck: Codable, Sendable, Equatable {
    public var kind: String
    public var check: String
    public var installed: Bool
    /// The installed one says the same already.
    public var same: Bool

    public init(check: String, installed: Bool = false, same: Bool = false) {
        kind = "plugin"
        self.check = check
        self.installed = installed
        self.same = same
    }
}

/// `POST /api/plugins/inspect`: a collection to choose from, or one plugin with everything it says.
public enum PluginLook: Decodable, Sendable, Equatable {
    case collection(PluginCollection)
    case plugin(PluginCard, PluginCheck)

    private enum Key: String, CodingKey { case kind }

    public init(from decoder: Decoder) throws {
        let kind = try decoder.container(keyedBy: Key.self).decode(String.self, forKey: .kind)
        if kind == "collection" {
            self = .collection(try PluginCollection(from: decoder))
        } else {
            self = .plugin(try PluginCard(from: decoder), try PluginCheck(from: decoder))
        }
    }
}
