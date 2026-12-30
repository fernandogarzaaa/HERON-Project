import Foundation

/// The preview core's connected apps and plugins, answered as the core answers them.
final class PreviewPlugins: @unchecked Sendable {
    private let lock = NSLock()
    private var apps: [AppCard] = [
        AppCard(id: "notion", name: "Notion", about: "Search, read and write your pages and databases.", category: "Work",
                url: "https://mcp.notion.com/mcp", state: "connected", lookupsOffered: true, toolCount: 2, lookupCount: 1),
        AppCard(id: "linear", name: "Linear", about: "Find, create and update issues and projects.", category: "Work",
                url: "https://mcp.linear.app/mcp", lookupsOffered: true),
        AppCard(id: "github", name: "GitHub", about: "Read code, issues and pull requests, and act on them.", category: "Building",
                url: "https://api.githubcopilot.com/mcp/", signIn: "key", keyUrl: "https://github.com/settings/personal-access-tokens",
                lookupsOffered: true),
        AppCard(id: "deepwiki", name: "DeepWiki", about: "Ask questions about any public GitHub project.", category: "Research",
                url: "https://mcp.deepwiki.com/mcp", signIn: "open"),
    ]
    private var never: Set<String> = []
    private var installed: [PluginCard] = []
    private var seen: [PluginsRequest] = []

    /// Every request so far, in order (test hook).
    var requests: [PluginsRequest] { lock.withLock { seen } }

    private static let meetings = PluginCard(
        id: "meetings", name: "Meetings", about: "Walk in prepared, and leave with the follow-up written.", author: "HERON", own: true,
        skills: [PluginSkill(name: "prepare", about: "Prepare the user for a meeting: who, why, what was agreed last time."),
                 PluginSkill(name: "follow-up", about: "After a meeting: decisions, who does what, and a draft message.")],
        apps: [PluginApp(name: "Notion", url: "https://mcp.notion.com/mcp", id: "notion")])

    private static let sales = PluginCard(
        id: "sales", name: "sales", about: "Prepare for calls and keep deals moving.", version: "1.2.0", author: "Example",
        source: "https://github.com/example/plugins/tree/HEAD/sales", commit: "0123456789012345678901234567890123456789",
        skills: [PluginSkill(name: "call-prep", about: "Prepare for a sales call.", text: "Look up the company, then write one page.", files: [])],
        apps: [PluginApp(name: "Linear", url: "https://mcp.linear.app/mcp", id: "linear")],
        skipped: ["2 programs. Heron never runs a plugin's programs."])

    private func encode(_ value: some Encodable) throws -> Data {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        return try encoder.encode(value)
    }

    private func card(_ app: AppCard) -> AppCard {
        var updated = app
        updated.permittedLookupCount = never.contains("\(app.id)/search") ? 0 : app.lookupCount
        return updated
    }

    private func change(_ id: String, _ edit: (inout AppCard) -> Void) throws -> Data {
        guard let i = apps.firstIndex(where: { $0.id == id }) else { throw CoreError.failed("That app is not connected.") }
        edit(&apps[i])
        return try encode(card(apps[i]))
    }

    private func plugin(_ source: String, _ plugin: String) throws -> PluginCard? {
        switch source {
        case "heron:meetings": return Self.meetings
        case Self.sales.source: return Self.sales
        case "https://github.com/example/plugins": return plugin.isEmpty ? nil : Self.sales
        default: throw CoreError.failed("GitHub has no public repository at that address.")
        }
    }

    func answer(_ request: PluginsRequest) throws -> Data {
        try lock.withLock {
            seen.append(request)
            switch request {
            case .apps:
                return try encode(AppList(apps: (apps.filter(\.isAdded) + apps.filter { !$0.isAdded }).map(card), vault: true))
            case .app(let id):
                guard let app = apps.first(where: { $0.id == id && $0.isAdded }) else { throw CoreError.failed("That app is not connected.") }
                func setting(_ tool: String) -> String { never.contains("\(id)/\(tool)") ? "never" : "ask" }
                return try encode(AppDetail(app: card(app), tools: [
                    AppTool(name: "search", title: "Search", about: "Search your pages.", looksOnly: true, setting: setting("search")),
                    AppTool(name: "create_page", title: "Create a page", about: "Create a page.", looksOnly: false, setting: setting("create_page")),
                ]))
            case let .connect(id, name, url, key, _, signInAt):
                if let app = apps.first(where: { $0.id == id }) {
                    if app.signIn == "browser" { return try encode(AppConnect(status: "sign_in", url: "https://example.com/authorize", attempt: id)) }
                    if app.signIn == "key" && key != "good-key" { throw CoreError.failed("\(app.name) did not accept that key.") }
                    _ = try change(id) { $0.state = "connected"; $0.toolCount = 2; $0.lookupCount = 1 }
                    return try encode(AppConnect(status: "connected", app: apps.first { $0.id == id }))
                }
                if url.contains("elsewhere") {
                    let site = "login.example.net"
                    if signInAt == site { return try encode(AppConnect(status: "sign_in", url: "https://\(site)/authorize", attempt: "notion")) }
                    return try encode(AppConnect(status: "other_site", message: "\(name) wants you to sign in at \(site).", site: site))
                }
                if key.isEmpty { return try encode(AppConnect(status: "needs_key", message: "\(name) needs a key.")) }
                let app = AppCard(id: "custom", name: name, category: "Yours", url: url, state: "connected", toolCount: 2, lookupCount: 1)
                apps.append(app)
                return try encode(AppConnect(status: "connected", app: app))
            case .signIn(let attempt):
                _ = try change(attempt) { $0.state = "connected"; $0.toolCount = 2; $0.lookupCount = 1 }
                return try encode(AppSignIn(status: "connected", id: attempt))
            case let .appEnabled(id, on): return try change(id) { $0.state = on ? "connected" : "off" }
            case let .appLookups(id, on): return try change(id) { $0.lookups = on }
            case let .appTool(id, tool, setting):
                if setting == "never" { never.insert("\(id)/\(tool)") } else { never.remove("\(id)/\(tool)") }
                return try encode(["tool": tool, "setting": setting])
            case .acceptTools(let id, _): return try change(id) { $0.changed = false }
            case .operation: throw CoreError.failed("This lookup is no longer active.")
            case .disconnect(let id): return try change(id) { $0.state = "not_added"; $0.lookups = false }
            case .directory(let words):
                return try encode(FoundApps(found: [FoundApp(name: words.capitalized, about: "A public service.", url: "https://mcp.example.com/mcp",
                                                             publisher: "com.example/server", needsKey: false)]))
            case .plugins:
                let offered = installed.contains { $0.id == Self.meetings.id } ? [] : [Self.meetings]
                return try encode(PluginList(installed: installed, offered: offered,
                                             suggested: [PluginSuggestion(name: "Example plugins", source: "https://github.com/example/plugins")]))
            case let .inspect(source, wanted):
                guard let found = try plugin(source, wanted) else {
                    return try encode(PluginCollection(name: "Example plugins", plugins: [
                        PluginListing(name: "sales", about: "Prepare for calls.", available: true),
                        PluginListing(name: "elsewhere", about: "Kept on another site.", available: false),
                    ]))
                }
                let have = installed.first { $0.id == found.id }
                var fields = try JSONSerialization.jsonObject(with: encode(found)) as? [String: Any] ?? [:]
                let check = try JSONSerialization.jsonObject(with: encode(PluginCheck(check: "check-\(found.id)", installed: have != nil, same: have != nil)))
                fields.merge(check as? [String: Any] ?? [:]) { _, new in new }
                return try JSONSerialization.data(withJSONObject: fields)
            case let .install(source, wanted, check):
                guard let found = try plugin(source, wanted), check == "check-\(found.id)" else {
                    throw CoreError.failed("The plugin changed since you looked at it. Look at it again before you add it.")
                }
                installed.removeAll { $0.id == found.id }
                installed.append(found)
                return try encode(found)
            case let .pluginEnabled(id, on):
                guard let i = installed.firstIndex(where: { $0.id == id }) else { throw CoreError.failed("That plugin is not installed.") }
                installed[i].enabled = on
                return try encode(installed[i])
            case .removePlugin(let id):
                installed.removeAll { $0.id == id }
                return try encode(["id": id])
            }
        }
    }
}

extension PreviewCoreClient {
    public func plugins(_ request: PluginsRequest) async throws -> Data { try pluginsState.answer(request) }

    /// Every Plugins request so far, in order (test hook).
    public var pluginsRequests: [PluginsRequest] { pluginsState.requests }
}
