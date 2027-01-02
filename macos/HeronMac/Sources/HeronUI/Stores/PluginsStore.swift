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
    @ObservationIgnored private var listRequest = 0
    @ObservationIgnored private var appliedList = 0
    @ObservationIgnored private var locked = false
    /// The lists could not be read again, so the open step may show old settings. Nothing is changed from it meanwhile.
    @ObservationIgnored private var isStale = false
    @ObservationIgnored private var waiting: Task<Void, Never>?
    @ObservationIgnored private weak var directoryOwner: PluginsStore?
    @ObservationIgnored private let directories = NSHashTable<PluginsStore>.weakObjects()
    private(set) var accessRevision = 0

    let appsOnly: Bool

    public init(client: any CoreClientProtocol, appsOnly: Bool = false, open: @escaping @MainActor (URL) -> Bool) {
        self.appsOnly = appsOnly
        self.client = client
        self.open = open
    }

    // MARK: The page

    func connectionsDirectory() -> PluginsStore {
        let directory = PluginsStore(client: client, appsOnly: true, open: open)
        directory.directoryOwner = self
        directories.add(directory)
        return directory
    }

    func directoryDismissed() {
        accessRevision &+= 1
    }

    private func accessChanged() async {
        let owner = directoryOwner ?? self
        owner.accessRevision &+= 1
        for peer in [owner] + owner.directories.allObjects where peer !== self && peer.loadState != .idle {
            await peer.load()
            if case .app = peer.step { await peer.refreshVisible() }
        }
    }

    static func matches(_ app: AppCard, words: [String]) -> Bool {
        let fields = "\(app.name) \(app.category) \(app.about) \(app.id) \(app.url)"
        return words.allSatisfy { fields.localizedCaseInsensitiveContains($0) }
    }

    private var matchingApps: [AppCard] {
        let words = search.split(whereSeparator: \.isWhitespace).map(String.init)
        return words.isEmpty ? apps : apps.filter { Self.matches($0, words: words) }
    }

    public var connected: [AppCard] { matchingApps.filter(\.isAdded) }

    /// The apps left to connect that match the search, by category in the core's order.
    public var available: [(category: String, apps: [AppCard])] {
        let left = matchingApps.filter { !$0.isAdded }
        var out: [(category: String, apps: [AppCard])] = []
        for app in left {
            if let i = out.firstIndex(where: { $0.category == app.category }) { out[i].apps.append(app) } else { out.append((app.category, [app])) }
        }
        return out
    }

    public func load() async {
        guard !locked else { return }
        listRequest += 1
        let request = listRequest
        if loadState != .loaded { loadState = .loading }
        do {
            let list = try await client.plugins(.apps, as: AppList.self)
            guard request == listRequest else { return }
            if !appsOnly {
                let plugins = try await client.plugins(.plugins, as: PluginList.self)
                guard request == listRequest else { return }
                installed = plugins.installed
                offered = plugins.offered
                suggested = plugins.suggested
            }
            appliedList = request
            apps = list.apps
            hasVault = list.vault
            loadState = .loaded
            notice = nil
            let wasStale = isStale
            isStale = false
            if wasStale, !appsOnly, case .plugin(let open, _) = step, !isWorking,
               !installed.contains(where: { $0.id == open.id && $0.enabled == open.enabled && $0.version == open.version && $0.commit == open.commit }) {
                show(nil)
                notice = "This plugin changed. Reopen it to review it."
            }
            if case .app(let detail, _) = step, !isWorking {
                let current = apps.first { $0.id == detail.app.id }
                if current?.state != detail.app.state || current?.changed != detail.app.changed || current?.url != detail.app.url {
                    show(nil)
                    notice = "This connection changed. Reopen the app to review its current settings."
                }
            }
        } catch {
            // A page that is already there stays, so there is something to try again from.
            guard request == listRequest else { return }
            if step == nil { show(nil) }
            clearLists()
            isStale = true
            loadState = .after(error)
        }
    }

    func refreshVisible() async {
        if step == nil || isStale { await load() }
        if !isStale, case .app(let detail, _) = step { await openApp(detail.app.id) }
    }

    /// False after a failed read. The step is read again, and the owner looks at it before trying once more.
    private func isUpToDate() async -> Bool {
        guard isStale else { return true }
        await refreshVisible()
        if step != nil { error = "Heron could not check these settings, so nothing changed. Look at them and try again." }
        return false
    }

    func setLocked(_ locked: Bool) {
        self.locked = locked
        if locked { invalidate() }
    }

    private func clearLists() {
        apps = []
        installed = []
        offered = []
        suggested = []
        found = nil
        directoryError = nil
        notice = nil
        hasVault = false
    }

    func invalidate() {
        show(nil)
        clearLists()
        isStale = false
        listRequest += 1
        loadState = .idle
        search = ""
        source = ""
    }

    public func searchDirectory() async {
        let words = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !locked, !words.isEmpty, !isSearching else { return }
        let mine = turn
        isSearching = true
        defer { isSearching = false }
        directoryError = nil
        do {
            let answer = try await client.plugins(.directory(words), as: FoundApps.self)
            if turn == mine, words == search.trimmingCharacters(in: .whitespacesAndNewlines) { found = answer.found }
        } catch {
            if turn == mine, !calledOff(error) { directoryError = describe(error) }
        }
    }

    // MARK: The sheet

    private func show(_ next: Step?) {
        guard !locked || next == nil else { return }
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
    private func work(changesAccess: Bool = false, _ body: @MainActor (_ isCurrent: @MainActor () -> Bool) async throws -> Void) async {
        guard !locked, !isWorking else { return }
        let mine = turn
        isWorking = true
        error = nil
        do { try await body { self.turn == mine } } catch { if turn == mine { self.error = describe(error) } }
        if changesAccess { await accessChanged() }
        if turn == mine { isWorking = false } else if step == nil, loadState == .loaded || loadState == .loading {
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
        await work(changesAccess: true) { isCurrent in
            let custom = target.id.isEmpty
            let answer = try await client.plugins(.connect(id: target.id, name: custom ? target.name : "", url: custom ? target.url : "",
                                                           key: key.trimmingCharacters(in: .whitespacesAndNewlines),
                                                           clientID: clientID.trimmingCharacters(in: .whitespacesAndNewlines),
                                                           signInAt: signInAt), as: AppConnect.self)
            guard isCurrent() else { return }
            guard target.signIn != "open" || answer.status == "connected" else {
                throw CoreError.failed("This service unexpectedly asked for sign-in. Check the address before trying again.")
            }
            switch answer.status {
            case "connected":
                guard let app = answer.app, !app.id.isEmpty, custom || app.id == target.id else {
                    throw CoreError.failed("Heron could not verify the connected app.")
                }
                try await showApp(app.id, fresh: true, isCurrent)
            case "needs_key":
                show(.connect(target, needsKey: true))
            case "other_site":
                show(.otherSite(target, site: answer.site ?? "", message: answer.message, clientID: clientID))
            case "sign_in":
                guard key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !answer.attempt.isEmpty,
                      let url = URL(string: answer.url), Self.mayOpen(url) else {
                    throw CoreError.failed(PluginsCopy.badSignInAddress(target.name))
                }
                show(.signIn(target, url))
                if !open(url) { error = SourceCopy.browserWouldNotOpen }
                let attempt = answer.attempt
                waiting = Task { [weak self] in await self?.waitForSignIn(target, attempt) }
            default:
                throw CoreError.failed("The service sent an unexpected sign-in response.")
            }
        }
    }

    /// A sign-in page is on the web, or on this computer for an app that runs here.
    static func mayOpen(_ url: URL) -> Bool {
        guard let host = url.host(), !host.isEmpty, url.user() == nil, url.password() == nil else { return false }
        return url.scheme == "https" || (url.scheme == "http" && ["127.0.0.1", "localhost", "[::1]", "::1"].contains(host))
    }

    var canReopenSignIn: Bool { waiting != nil }

    public func openSignInAgain() {
        if canReopenSignIn, case .signIn(_, let url) = step, open(url) { error = nil }
    }

    private func waitForSignIn(_ target: AppTarget, _ attempt: String) async {
        let mine = turn
        let deadline = ContinuousClock.now + .seconds(600)
        var failures = 0
        defer { if turn == mine { waiting = nil } }
        while !Task.isCancelled, turn == mine {
            do { try await Task.sleep(for: pollInterval) } catch { return }
            guard turn == mine, !Task.isCancelled else { return }
            guard ContinuousClock.now < deadline else {
                error = "Sign-in timed out. Check your connected apps or start over."
                return
            }
            let now: AppSignIn
            do {
                now = try await client.plugins(.signIn(attempt: attempt), as: AppSignIn.self)
                if now.status == "connected" { await accessChanged() }
                failures = 0
            } catch {
                guard turn == mine, !Task.isCancelled else { return }
                failures += 1
                if failures < 3 { continue }
                self.error = "Couldn’t check sign-in. Check your connected apps or start over."
                return
            }
            guard turn == mine, !Task.isCancelled else { return }
            switch now.status {
            case "waiting": continue
            case "connected" where !now.id.isEmpty && (target.id.isEmpty || target.id == now.id):
                do {
                    try await showApp(now.id, fresh: true) { self.turn == mine }
                } catch {
                    if turn == mine { self.error = describe(error) }
                }
            default:
                error = now.message.isEmpty ? "Couldn’t confirm this sign-in. Start over." : now.message
            }
            return
        }
    }

    private func readDetail(_ id: String) async throws -> AppDetail {
        let request = listRequest
        let mine = turn
        let detail = try await client.plugins(.app(id), as: AppDetail.self)
        guard detail.app.id == id, detail.app.isAdded else {
            throw CoreError.failed("Couldn’t verify this app. Check the list and try again.")
        }
        guard appliedList <= request || apps.contains(detail.app) else {
            throw CoreError.failed("This connection changed. Reopen the app to review its current settings.")
        }
        if turn == mine, request == listRequest, loadState == .loaded {
            listRequest += 1
        }
        return detail
    }

    private func updateCard(_ app: AppCard) {
        if let index = apps.firstIndex(where: { $0.id == app.id }) { apps[index] = app }
    }

    private func showApp(_ id: String, fresh: Bool, _ isCurrent: @MainActor () -> Bool) async throws {
        let detail = try await readDetail(id)
        if isCurrent() {
            notice = nil
            updateCard(detail.app)
            show(.app(detail, fresh: fresh))
            followLookup(detail)
        }
    }

    private func followLookup(_ detail: AppDetail) {
        waiting?.cancel()
        waiting = nil
        func needsUpdate(_ detail: AppDetail) -> Bool {
            detail.pin.isEmpty && detail.app.state == "connected" &&
                detail.operations?.contains(where: { $0.state == "resuming" || $0.state == "checking" }) == true
        }
        guard needsUpdate(detail) else { return }
        let mine = turn
        let id = detail.app.id
        waiting = Task { [weak self, pollInterval] in
            for _ in 0..<8 {
                do { try await Task.sleep(for: pollInterval) } catch { return }
                guard let self, self.turn == mine, !self.locked, !Task.isCancelled else { return }
                guard !self.isWorking else { continue }
                let update: AppDetail
                do { update = try await self.readDetail(id) }
                catch { continue }
                guard !Task.isCancelled, self.turn == mine, !self.isWorking,
                      case .app(let active, let fresh) = self.step,
                      active.app.id == id, update.app.id == id else { return }
                self.updateCard(update.app)
                self.step = .app(update, fresh: fresh)
                if !needsUpdate(update) { return }
            }
            if let self, !Task.isCancelled, self.turn == mine, !self.isWorking, self.error == nil {
                self.error = "Still waiting for the lookup. Reopen this app in Apps and plugins to check its status."
            }
        }
    }

    public func openApp(_ id: String) async {
        let mine = turn
        await work { try await showApp(id, fresh: false, $0) }
        guard turn == mine, !isWorking, let message = error else { return }
        switch step {
        case nil, .app: break
        default: return
        }
        let current = turn
        await load()
        // Nothing could be read, not only this app. The step waits for the next try.
        if isStale, step != nil { return }
        if turn == current { show(nil) }
        if step == nil, loadState == .loaded { notice = message }
    }

    /// Change one setting of the app on screen, then show it as the core now has it.
    private func change(_ id: String, _ request: PluginsRequest) async {
        guard case .app(let selected, _) = step, selected.app.id == id, await isUpToDate() else { return }
        var recoveryTurn: Int?
        await work(changesAccess: true) { isCurrent in
            do {
                _ = try await client.plugins(request)
            } catch {
                guard isCurrent() else { return }
                switch request {
                case .operation, .acceptTools: self.error = describe(error)
                default: throw error
                }
            }
            guard isCurrent() else { return }
            let detail: AppDetail
            do {
                detail = try await readDetail(id)
            } catch {
                guard isCurrent() else { return }
                guard case .operation(_, let operationID, _) = request,
                      case .app(var pending, _) = step, pending.app.id == id,
                      let index = pending.operations?.firstIndex(where: { $0.id == operationID }) else {
                    show(nil)
                    recoveryTurn = turn
                    return
                }
                pending.operations?[index].state = "checking"
                pending.operations?[index].message = ""
                detail = pending
            }
            guard isCurrent(), case .app(_, let fresh) = step else { return }
            updateCard(detail.app)
            step = .app(detail, fresh: fresh)
            followLookup(detail)
            if error != nil, case .operation(_, let operationID, .cancel) = request,
               detail.operations?.contains(where: { $0.id == operationID && $0.canCancel }) == true {
                error = "Cancellation was not confirmed. You can try again or check progress."
            }
        }
        guard let recoveryTurn, turn == recoveryTurn else { return }
        if loadState == .idle { await load() }
        if turn == recoveryTurn, loadState == .loaded {
            notice = "Couldn’t confirm the latest settings. Reopen the app to check them before making another change."
        }
    }

    public func setEnabled(_ id: String, _ on: Bool) async { await change(id, .appEnabled(id, on)) }

    public func setLookups(_ id: String, _ on: Bool) async {
        guard case .app(let detail, _) = step, detail.app.id == id, detail.showsLookupChoice else { return }
        await change(id, .appLookups(id, on))
    }

    public func setTool(_ id: String, _ tool: String, _ setting: String) async {
        guard case .app(let detail, _) = step, detail.app.id == id, !detail.toolsPaused,
              detail.tools.contains(where: { $0.name == tool }) else { return }
        await change(id, .appTool(id, tool: tool, setting: setting))
    }

    public func acceptTools(_ id: String, pin: String) async {
        guard case .app(let detail, _) = step, detail.app.state == "connected",
              !pin.isEmpty, detail.pin.utf8.elementsEqual(pin.utf8) else { return }
        await change(id, .acceptTools(id, pin: pin))
    }

    public func advance(_ app: String, _ item: AppOperation, _ action: AppOperationAction) async {
        guard case .app(let detail, _) = step, detail.app.id == app, detail.pin.isEmpty,
              detail.app.state == "connected", detail.operations?.contains(item) == true else { return }
        switch action {
        case .poll: guard item.canPoll else { return }
        case .cancel: guard item.canCancel else { return }
        case .decline: guard item.state == "month" else { return }
        case .month(let value):
            guard item.state == "month", let year = Int(value.prefix(4)), let month = Int(value.suffix(2)),
                  LookupMonth.value(year: year, month: month) == value else { return }
        }
        await change(app, .operation(app, id: item.id, action: action))
    }

    public func disconnect(_ id: String) async {
        guard case .app(let detail, _) = step, detail.app.id == id, await isUpToDate() else { return }
        await work(changesAccess: true) { isCurrent in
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
        guard await isUpToDate() else { return }
        await work { isCurrent in
            let card = try await client.plugins(.pluginEnabled(id, on), as: PluginCard.self)
            if isCurrent() { step = .plugin(card, fresh: false) }
        }
    }

    public func removePlugin(_ id: String) async {
        guard await isUpToDate() else { return }
        await work { isCurrent in
            _ = try await client.plugins(.removePlugin(id))
            if isCurrent() { close() }
        }
    }

    /// Connect an app a plugin works with.
    public func connect(_ app: PluginApp) {
        if app.id.isEmpty {
            startAddress(name: app.name, url: app.url)
        } else if let known = matchingApp(app) {
            startConnecting(known)
        } else {
            error = "The saved service and the plugin address do not match. Check both addresses in Apps and plugins before connecting."
        }
    }

    public func isConnected(_ app: PluginApp) -> Bool {
        guard let saved = matchingApp(app) else { return false }
        return saved.state == "connected" && !saved.changed && saved.toolCount > 0
    }

    func matchingApp(_ app: PluginApp) -> AppCard? {
        apps.first { $0.url == app.url && (app.id.isEmpty || $0.id == app.id) }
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
        if target.id == "helpscout" {
            return "Your Help Scout account needs API access. Sign in through your browser. Leave the app ID and secret in Help Scout."
        }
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
        case "connected" where app.changed: "Its tools changed"
        case "connected" where app.needsMonth == true: "Choose a report month"
        case "connected" where app.toolCount == 0: "No tools available"
        case "connected" where (app.operationCount ?? 0) > 0: "Open to review recent lookups"
        case "connected" where app.offersActiveLookups && app.permittedLookupCount == 0: "All lookups set to Never"
        case "connected" where app.offersActiveLookups && app.lookups:
            (app.permittedLookupCount ?? 0) > 0 ? "Looks things up without asking" : "Check lookup permissions"
        case "connected": "Asks before every use"
        default: app.about
        }
    }

    static func connectionSummary(_ app: AppCard) -> String {
        if app.state != "connected" { return status(app) }
        if app.changed { return "Review the tool changes before using this connection." }
        if app.toolCount == 0 {
            return "The service offered no supported tools. Check your permissions or try connecting again."
        }
        guard app.offersActiveLookups else { return eachUseAsks }
        if app.permittedLookupCount == 0 {
            return "All lookup tools are set to Never. Sending or changing anything still asks you."
        }
        guard app.lookups else { return eachUseAsks }
        guard let count = app.permittedLookupCount, count > 0 else {
            return "Check each lookup tool below. Sending or changing anything still asks you."
        }
        return "Approved lookups can run without asking. Other actions still ask."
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

enum LookupMonth {
    static let years = 1900...2100

    static func value(year: Int, month: Int) -> String? {
        guard years.contains(year), (1...12).contains(month) else { return nil }
        return String(format: "%04d-%02d", year, month)
    }
}
