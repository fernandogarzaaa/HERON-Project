import Foundation
import Observation
import HeronCore

/// The app a connect step is about: one Heron lists, or one the owner gave the address of.
public struct AppTarget: Equatable, Sendable {
    /// Empty for an app added by its address.
    public var id = ""
    public var name: String
    public var about: String
    public var url: String
    public var signIn = "browser"
    public var keyUrl = ""

    public init(name: String, url: String, needsKey: Bool = false) {
        self.name = name
        self.url = url
        about = url
        signIn = needsKey ? "key" : "browser"
    }

    public init(_ app: AppCard) {
        id = app.id
        name = app.name
        about = app.about
        url = app.url
        signIn = app.signIn
        keyUrl = app.keyUrl
    }
}

/// The Plugins page: the apps agents can use, and the ways of working they know. Connecting, reviewing and adding all
/// happen in one sheet that moves from step to step.
@MainActor
@Observable
public final class PluginsStore {
    public enum Step: Equatable, Sendable {
        case connect(AppTarget, needsKey: Bool)
        case address(name: String, url: String)
        /// The sign-in is at `site`, which is not the app's own. The owner decides whether to go there.
        case otherSite(AppTarget, site: String, message: String, clientID: String)
        case signIn(AppTarget, URL)
        case app(AppDetail, fresh: Bool)
        case looking(String)
        case collection(PluginCollection, source: String)
        case review(PluginCard, PluginCheck, source: String, plugin: String)
        case plugin(PluginCard, fresh: Bool)
    }

    public let client: any CoreClientProtocol
    public private(set) var loadState: LoadState = .idle
    public private(set) var apps: [AppCard] = []
    public private(set) var hasVault = true
    public private(set) var installed: [PluginCard] = []
    public private(set) var offered: [PluginCard] = []
    public private(set) var suggested: [PluginSuggestion] = []
    public private(set) var step: Step?
    public private(set) var error: String?
    /// What went wrong with something on the page itself, with no sheet open to say it in.
    public private(set) var notice: String?
    public private(set) var isWorking = false
    /// What the public directory answered for the words in `search`; nil until it is asked.
    public private(set) var found: [FoundApp]?
    public private(set) var directoryError: String?
    public private(set) var isSearching = false
    /// The words in the search field. Changing them drops what the directory found for the old ones.
    public var search = "" { didSet { if search != oldValue { found = nil; directoryError = nil } } }
    /// Where a plugin is: a GitHub address, a folder or a zip file.
    public var source = ""
    public var pollInterval: Duration = .milliseconds(1500)

    @ObservationIgnored private let open: @MainActor (URL) -> Bool
    /// Each step has a number, so an answer that comes after the sheet moved on is dropped.
    @ObservationIgnored private var turn = 0
    @ObservationIgnored private var waiting: Task<Void, Never>?

    public init(client: any CoreClientProtocol, open: @escaping @MainActor (URL) -> Bool) {
        self.client = client
        self.open = open
    }

    // MARK: The page

    public var connected: [AppCard] { apps.filter(\.isAdded) }

    /// The apps left to connect that match the search, by category in the core's order.
    public var available: [(category: String, apps: [AppCard])] {
        let words = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let left = apps.filter { !$0.isAdded && (words.isEmpty || "\($0.name) \($0.about) \($0.category)".localizedCaseInsensitiveContains(words)) }
        var out: [(category: String, apps: [AppCard])] = []
        for app in left {
            if let i = out.firstIndex(where: { $0.category == app.category }) { out[i].apps.append(app) } else { out.append((app.category, [app])) }
        }
        return out
    }

    public func load() async {
        if loadState != .loaded { loadState = .loading }
        do {
            let list = try await client.plugins(.apps, as: AppList.self)
            let plugins = try await client.plugins(.plugins, as: PluginList.self)
            apps = list.apps
            hasVault = list.vault
            installed = plugins.installed
            offered = plugins.offered
            suggested = plugins.suggested
            loadState = .loaded
            notice = nil
        } catch {
            // A page that is already there stays, so there is something to try again from.
            if loadState == .loaded { notice = describe(error) } else { loadState = .failed(describe(error)) }
        }
    }

    public func searchDirectory() async {
        let words = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty, !isSearching else { return }
        isSearching = true
        defer { isSearching = false }
        directoryError = nil
        do {
            let answer = try await client.plugins(.directory(words), as: FoundApps.self)
            if words == search.trimmingCharacters(in: .whitespacesAndNewlines) { found = answer.found }
        } catch {
            directoryError = describe(error)
        }
    }

    // MARK: The sheet

    private func show(_ next: Step?) {
        turn += 1
        waiting?.cancel()
        waiting = nil
        error = nil
        // What the last step asked for may still be under way. It no longer holds this one up.
        isWorking = false
        step = next
    }

    public func close() {
        show(nil)
        Task { await load() }
    }

    /// Run one request for the step on screen. What fails is said in that step.
    private func work(_ body: @MainActor (_ isCurrent: @MainActor () -> Bool) async throws -> Void) async {
        guard !isWorking else { return }
        let mine = turn
        isWorking = true
        error = nil
        do { try await body { self.turn == mine } } catch { if turn == mine { self.error = describe(error) } }
        if turn == mine { isWorking = false } else if step == nil {
            // The sheet was closed before the answer came. What it changed still shows on the page.
            await load()
        }
    }

    // MARK: Apps

    public func startConnecting(_ app: AppCard) { show(.connect(AppTarget(app), needsKey: false)) }

    public func startAddress(name: String = "", url: String = "") { show(.address(name: name, url: url)) }

    public func useAddress(name: String, url: String, needsKey: Bool = false) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines), url = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !url.isEmpty else { error = "Give it a name and its address."; return }
        show(.connect(AppTarget(name: name, url: url, needsKey: needsKey), needsKey: false))
    }

    public func connect(_ target: AppTarget, key: String = "", clientID: String = "", signInAt: String = "") async {
        await work { isCurrent in
            let custom = target.id.isEmpty
            let answer = try await client.plugins(.connect(id: target.id, name: custom ? target.name : "", url: custom ? target.url : "",
                                                           key: key.trimmingCharacters(in: .whitespacesAndNewlines),
                                                           clientID: clientID.trimmingCharacters(in: .whitespacesAndNewlines),
                                                           signInAt: signInAt), as: AppConnect.self)
            guard isCurrent() else { return }
            switch answer.status {
            case "connected":
                guard let app = answer.app else { throw CoreError.failed("The core did not say what it connected.") }
                try await showApp(app.id, fresh: true, isCurrent)
            case "needs_key":
                show(.connect(target, needsKey: true))
            case "other_site":
                show(.otherSite(target, site: answer.site ?? "", message: answer.message, clientID: clientID))
            default:
                guard let url = URL(string: answer.url), Self.mayOpen(url) else { throw CoreError.failed(PluginsCopy.badSignInAddress(target.name)) }
                show(.signIn(target, url))
                if !open(url) { error = SourceCopy.browserWouldNotOpen }
                let attempt = answer.attempt
                waiting = Task { [weak self] in await self?.waitForSignIn(target, attempt) }
            }
        }
    }

    /// A sign-in page is on the web, or on this computer for an app that runs here.
    static func mayOpen(_ url: URL) -> Bool {
        url.scheme == "https" || (url.scheme == "http" && ["127.0.0.1", "localhost", "::1"].contains(url.host() ?? ""))
    }

    public func openSignInAgain() {
        if case .signIn(_, let url) = step, open(url), waiting != nil { error = nil }
    }

    private func waitForSignIn(_ target: AppTarget, _ attempt: String) async {
        let mine = turn
        while !Task.isCancelled, turn == mine {
            do { try await Task.sleep(for: pollInterval) } catch { return }
            guard turn == mine, let now = try? await client.plugins(.signIn(attempt: attempt), as: AppSignIn.self), turn == mine else { continue }
            switch now.status {
            case "waiting": continue
            case "connected":
                do { try await showApp(now.id, fresh: true) { self.turn == mine } } catch { self.error = describe(error) }
            default:
                error = now.message
                waiting = nil
            }
            return
        }
    }

    private func showApp(_ id: String, fresh: Bool, _ isCurrent: @MainActor () -> Bool) async throws {
        let detail = try await client.plugins(.app(id), as: AppDetail.self)
        if isCurrent() { show(.app(detail, fresh: fresh)) }
    }

    public func openApp(_ id: String) async {
        await work { try await showApp(id, fresh: false, $0) }
        if step == nil, let message = error {
            error = nil
            await load()
            notice = message
        }
    }

    /// Change one setting of the app on screen, then show it as the core now has it.
    private func change(_ id: String, _ request: PluginsRequest) async {
        await work { isCurrent in
            _ = try await client.plugins(request)
            let detail = try await client.plugins(.app(id), as: AppDetail.self)
            guard isCurrent(), case .app(_, let fresh) = step else { return }
            step = .app(detail, fresh: fresh)
        }
    }

    public func setEnabled(_ id: String, _ on: Bool) async { await change(id, .appEnabled(id, on)) }
    public func setLookups(_ id: String, _ on: Bool) async { await change(id, .appLookups(id, on)) }
    public func setTool(_ id: String, _ tool: String, _ setting: String) async { await change(id, .appTool(id, tool: tool, setting: setting)) }
    public func acceptTools(_ id: String, pin: String) async { await change(id, .acceptTools(id, pin: pin)) }

    public func disconnect(_ id: String) async {
        await work { isCurrent in
            _ = try await client.plugins(.disconnect(id))
            if isCurrent() { close() }
        }
    }

    // MARK: Plugins

    /// Look at what is at `source`. Nothing is added by looking.
    public func look(at source: String, plugin: String = "") async {
        let source = source.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !source.isEmpty, !isWorking else { return }
        show(.looking(source))
        await work { isCurrent in
            let answer = try await client.plugins(.inspect(source: source, plugin: plugin), as: PluginLook.self)
            guard isCurrent() else { return }
            switch answer {
            case .collection(let collection): show(.collection(collection, source: source))
            case .plugin(let card, let check): show(.review(card, check, source: source, plugin: plugin))
            }
        }
    }

    /// Add the plugin under review, and only as it was shown.
    public func install() async {
        guard case .review(_, let check, let source, let plugin) = step else { return }
        await work { isCurrent in
            let card = try await client.plugins(.install(source: source, plugin: plugin, check: check.check), as: PluginCard.self)
            if isCurrent() { show(.plugin(card, fresh: true)) }
        }
    }

    public func openPlugin(_ plugin: PluginCard) { show(.plugin(plugin, fresh: false)) }

    public func setPluginEnabled(_ id: String, _ on: Bool) async {
        await work { isCurrent in
            let card = try await client.plugins(.pluginEnabled(id, on), as: PluginCard.self)
            if isCurrent() { step = .plugin(card, fresh: false) }
        }
    }

    public func removePlugin(_ id: String) async {
        await work { isCurrent in
            _ = try await client.plugins(.removePlugin(id))
            if isCurrent() { close() }
        }
    }

    /// Connect an app a plugin works with.
    public func connect(_ app: PluginApp) {
        if let known = apps.first(where: { !app.id.isEmpty && $0.id == app.id }) { startConnecting(known) } else { startAddress(name: app.name, url: app.url) }
    }

    public func isConnected(_ app: PluginApp) -> Bool {
        apps.contains { $0.isAdded && (app.id.isEmpty ? $0.url == app.url : $0.id == app.id) }
    }
}

/// The Plugins page's words. Public so tests check them directly.
public enum PluginsCopy {
    public static let intro = "Connect the apps you use, and add ready-made ways of working. Every agent and team in Heron can then use them, and still asks you before it sends or changes anything."
    public static let noVault = "This computer has no keychain Heron can use, so only apps without a sign-in can be connected here."
    public static let directory = "From the public directory. Anyone can publish there, and Heron has not checked these."
    public static let address = "For an app or service that offers an MCP address, such as one your team runs. Heron does not know who runs it, so connect only what you trust."
    public static let eachUseAsks = "Agents can then use it when a task calls for it. Each use asks you first."
    public static let adding = "Adding the plugin connects none of these. You choose each one afterwards."

    public static func how(_ target: AppTarget, needsKey: Bool) -> String {
        if needsKey || target.signIn == "key" {
            return "Heron needs a key you make in \(target.name). It is kept in this Mac's keychain, and no agent ever sees it."
        }
        if target.signIn == "open" { return "There is nothing to sign in to. What agents look up there is sent to that service." }
        return "\(target.name) opens in your browser and asks you to allow Heron. The sign-in is kept in this Mac's keychain, and no agent ever sees it."
    }

    public static func status(_ app: AppCard) -> String {
        switch app.state {
        case "off": "Switched off"
        case "sign_in": "Sign in again"
        case "connected": app.changed ? "Its tools changed" : app.lookups ? "Looks things up without asking" : "Asks before every use"
        default: app.about
        }
    }

    public static let otherSiteLead = "Go on only if you know why these two belong together."

    public static func finish(_ name: String) -> String {
        "Allow Heron in the \(name) page that opened. This window goes on by itself. If the page that asks you belongs to another service, close it instead."
    }

    public static func badSignInAddress(_ name: String) -> String { "\(name) sent a sign-in address Heron will not open." }

    public static func origin(_ plugin: PluginCard) -> String {
        let author = plugin.author.isEmpty ? "" : "By \(plugin.author). "
        let version = plugin.commit.isEmpty ? "" : ", version \(plugin.commit.prefix(7))"
        return "\(author)From \(plugin.source)\(version). Heron did not write or check it. Read what it tells your agents to do."
    }
}
