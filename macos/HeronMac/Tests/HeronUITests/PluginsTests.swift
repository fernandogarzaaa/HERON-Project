import XCTest
import SwiftUI
import os
@testable import HeronCore
@testable import HeronUI

/// The Plugins page: connecting an app, its switches, and adding a plugin only after it was shown.
private final class MissingSignInStatus: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let url = request.url, url.path.hasSuffix("/apps/connect") else {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
        let data = Data(#"{"status":"sign_in","url":"https://example.com/authorize","attempt":"one","message":""}"#.utf8)
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

private final class ConnectorReplies: URLProtocol, @unchecked Sendable {
    static let attempts = OSAllocatedUnfairLock(initialState: 0)
    static let monthRequests = OSAllocatedUnfairLock(initialState: [String]())
    static let pending = OSAllocatedUnfairLock<ConnectorReplies?>(initialState: nil)
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        if request.url?.path == "/api/apps/previous" {
            Self.pending.withLock { $0 = self }
        } else {
            reply()
        }
    }
    func reply() {
        guard let url = request.url else { return }
        let accepting = request.httpMethod == "POST" && url.path == "/api/apps/notes/accept"
        let count = Self.attempts.withLock { attempts in
            if accepting { attempts += 1 }
            return attempts
        }
        let data: Data
        if url.path.hasPrefix("/api/apps/reports") {
            let count = Self.monthRequests.withLock { requests in
                requests.append("\(request.httpMethod ?? "") \(url.path)")
                return requests.count
            }
            if count == 3 && url.lastPathComponent == "reportsInterrupted" {
                client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
                return
            }
            if request.httpMethod == "POST" {
                data = Data(#"{"ok":true}"#.utf8)
            } else {
                let app = AppCard(id: url.lastPathComponent, name: "Reports", url: "https://reports.example", state: "connected")
                var detail = AppDetail(app: app, tools: [])
                let state = count == 1 ? "month" : (count < 5 || url.lastPathComponent == "reportsPending") ? "resuming" : "working"
                detail.operations = [AppOperation(id: state == "working" ? "task" : "form", tool: "search",
                                                  state: state, message: "", afterMs: 90000)]
                let encoder = JSONEncoder()
                encoder.keyEncodingStrategy = .convertToSnakeCase
                do { data = try encoder.encode(detail) } catch { client?.urlProtocol(self, didFailWithError: error); return }
            }
        } else if accepting {
            data = Data(#"{"message":"The tools changed again."}"#.utf8)
        } else {
            let app = AppCard(id: url.lastPathComponent, name: "Notes", url: "https://notes.example", state: "connected", changed: true)
            var detail = AppDetail(app: app, tools: [], pin: count == 0 ? "old" : "new",
                                   changes: [count == 0 ? "Removed search" : "Removed export"])
            if app.id == "previous" {
                detail.operations = [AppOperation(id: "local", tool: "search", state: "completed", message: "Old account", afterMs: 0)]
            }
            let encoder = JSONEncoder()
            encoder.keyEncodingStrategy = .convertToSnakeCase
            do { data = try encoder.encode(detail) } catch { client?.urlProtocol(self, didFailWithError: error); return }
        }
        let response = HTTPURLResponse(url: url, statusCode: accepting ? 409 : 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@MainActor
final class PluginsTests: XCTestCase {
    private func loaded() async -> (PluginsStore, PreviewCoreClient, URLOpener) {
        let client = PreviewCoreClient(), opener = URLOpener()
        let store = PluginsStore(client: client, open: { opener.open($0) })
        store.pollInterval = .milliseconds(5)
        await store.load()
        return (store, client, opener)
    }

    private func detail(_ store: PluginsStore) throws -> AppDetail {
        var open: AppDetail?
        if case .app(let detail, _) = store.step { open = detail }
        return try XCTUnwrap(open, "no app is open: \(String(describing: store.step))")
    }

    func testCatalogSearchIncludesConnectedAppsAndClearsWithTheSameWordsAsAvailableApps() async throws {
        let (store, client, opener) = await loaded()
        let initial = client.pluginsRequests
        store.search = "   LINEAR  issues "
        XCTAssertTrue(store.connected.isEmpty)
        XCTAssertEqual(store.available.flatMap(\.apps).map(\.id), ["linear"])
        store.search = "work databases"
        XCTAssertEqual(store.connected.map(\.id), ["notion"])
        XCTAssertTrue(store.available.isEmpty)
        store.search = "   "
        XCTAssertEqual(store.connected.map(\.id), ["notion"])
        XCTAssertEqual(client.pluginsRequests, initial)
        XCTAssertTrue(opener.recorded.isEmpty)
    }

    func testLocalSearchCombinesServiceTaskAndCategoryWithoutOpeningTheBrowser() async throws {
        let (store, _, opener) = await loaded()
        store.search = "  ISSUES   Work  "
        XCTAssertEqual(store.available.flatMap(\.apps).map(\.id), ["linear"])
        store.search = "issues developer"
        XCTAssertTrue(store.available.isEmpty)
        store.search = "   "
        XCTAssertFalse(store.available.isEmpty)
        XCTAssertTrue(opener.recorded.isEmpty)
        XCTAssertNil(store.found)
    }

    func testPublicDocsShowTheEndpointAndExplainWhereTheQueryGoesBeforeConnecting() async throws {
        let (store, _, opener) = await loaded()
        let card = AppCard(id: "openai-docs", name: "OpenAI Docs", category: "Developer docs",
                           url: "https://developers.openai.com/mcp", signIn: "open")
        XCTAssertTrue(PluginsStore.matches(card, words: ["developer", "OPENAI.COM"]))
        store.startConnecting(card)
        guard case .connect(let target, let needsKey) = store.step else { return XCTFail("Missing connection sheet") }
        XCTAssertEqual(target.url, card.url)
        XCTAssertFalse(needsKey)
        XCTAssertTrue(PluginsCopy.how(target, needsKey: needsKey).contains("sent to that service"))
        XCTAssertTrue(opener.recorded.isEmpty)
        XCTAssertFalse(store.connected.contains { $0.id == card.id })
    }

    func testSavedConnectionMustMatchThePluginDestination() async throws {
        let (store, _, opener) = await loaded()
        let saved = try XCTUnwrap(store.connected.first)
        var app = PluginApp(name: saved.name, url: saved.url, id: saved.id)
        XCTAssertTrue(store.isConnected(app))
        app.url += "/other"
        XCTAssertFalse(store.isConnected(app))
        store.connect(app)
        XCTAssertNotNil(store.error)
        XCTAssertNil(store.step)
        XCTAssertTrue(opener.recorded.isEmpty)
        app.id = ""
        store.connect(app)
        XCTAssertEqual(store.step, .address(name: app.name, url: app.url))
    }

    func testAPluginCannotUseASwitchedOffConnection() async throws {
        let (store, _, _) = await loaded()
        let saved = try XCTUnwrap(store.connected.first)
        let app = PluginApp(name: saved.name, url: saved.url, id: saved.id)
        XCTAssertTrue(store.isConnected(app))
        await store.openApp(saved.id)
        await store.setEnabled(saved.id, false)
        await store.load()
        XCTAssertFalse(store.isConnected(app))
        XCTAssertEqual(try XCTUnwrap(store.connected.first).state, "off")
    }

    func testAServiceListedAsPublicCannotTriggerSignIn() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MissingSignInStatus.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let client = CoreClient(endpoint: .init(port: 9, token: "test", backgroundOwner: true, version: "test"), session: session)
        let opener = URLOpener(handler: { _ in true })
        let store = PluginsStore(client: client, open: { opener.open($0) })
        let target = AppCard(id: "manual", name: "Manuals", url: "https://docs.example/tools", signIn: "open")
        store.startConnecting(target)
        await store.connect(AppTarget(target))
        XCTAssertTrue(opener.recorded.isEmpty)
        XCTAssertFalse(store.canReopenSignIn)
        XCTAssertNotNil(store.error)
        guard case .connect(_, needsKey: false) = store.step else { return XCTFail("Unexpected setup step") }
    }

    func testASignInAddressNeedsAHostAndNoEmbeddedAccount() {
        var page = URLComponents(string: "https://example.com/authorize")!
        page.user = "staff"
        XCTAssertFalse(PluginsStore.mayOpen(page.url!))
        XCTAssertFalse(PluginsStore.mayOpen(URL(string: "https:account")!))
    }

    func testAStoppedPollCanStartOverWithoutRetainingTheLoginAddress() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MissingSignInStatus.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let client = CoreClient(endpoint: .init(port: 9, token: "test", backgroundOwner: true, version: "test"), session: session)
        let opener = URLOpener(handler: { _ in true })
        let store = PluginsStore(client: client, open: { opener.openWithoutRecording($0) })
        store.pollInterval = .milliseconds(5)
        let target = AppTarget(name: "Calendar", url: "https://example.com/mcp")
        await store.connect(target)
        guard case .signIn = store.step else { return XCTFail("Expected browser step") }
        for _ in 0..<200 {
            if !store.canReopenSignIn { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertFalse(store.canReopenSignIn)
        XCTAssertTrue(store.error?.contains("start over") == true)
        XCTAssertTrue(opener.recorded.isEmpty)
        await store.connect(target)
        XCTAssertTrue(store.canReopenSignIn)
        XCTAssertNil(store.error)
        store.startAddress()
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertNil(store.error)
        XCTAssertFalse(store.canReopenSignIn)
    }

    func testConnectionSummaryReflectsWhetherToolsCanActuallyRun() {
        var app = AppCard(id: "review", name: "Review", url: "https://example.com/mcp", state: "connected")
        XCTAssertEqual(PluginsCopy.status(app), "No tools available")
        XCTAssertTrue(PluginsCopy.connectionSummary(app).contains("no supported tools"))
        app.toolCount = 3
        app.changed = true
        XCTAssertTrue(PluginsCopy.connectionSummary(app).contains("Review"))
        app.state = "off"
        XCTAssertEqual(PluginsCopy.connectionSummary(app), "Switched off")
        app.state = "connected"
        app.changed = false
        XCTAssertEqual(PluginsCopy.connectionSummary(app), PluginsCopy.eachUseAsks)
        app.operationCount = 2
        app.needsMonth = true
        XCTAssertEqual(PluginsCopy.status(app), "Choose a report month")
    }

    func testHelpScoutExplainsTheBrowserAndAccountRequirement() {
        let app = AppCard(id: "helpscout", name: "Help Scout", category: "Customers",
                          url: "https://mcp.helpscout.net/mcp", signIn: "browser")
        let note = PluginsCopy.how(AppTarget(app), needsKey: false)
        XCTAssertTrue(note.contains("API access"))
        XCTAssertTrue(note.contains("browser"))
    }

    func testAnAppIsConnectedThroughItsOwnSignInPage() async throws {
        let (store, _, opener) = await loaded()
        XCTAssertEqual(store.connected.map(\.id), ["notion"])
        XCTAssertEqual(store.available.map(\.category), ["Work", "Building", "Research"])
        let linear = try XCTUnwrap(store.apps.first { $0.id == "linear" })
        store.startConnecting(linear)
        XCTAssertTrue(opener.recorded.isEmpty, "nothing opens before Connect")
        await store.connect(AppTarget(linear))
        XCTAssertEqual(opener.recorded.map(\.absoluteString), ["https://example.com/authorize"])
        for _ in 0..<200 {
            if case .app = store.step { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        guard case .app(let detail, fresh: true) = store.step else { return XCTFail("\(String(describing: store.step))") }
        XCTAssertEqual(detail.app.id, "linear")
        XCTAssertFalse(detail.app.lookups, "look-ups ask until the owner switches them on")
    }

    func testASignInFinishesEvenWhenTheBrowserDidNotOpenAtFirst() async throws {
        let store = PluginsStore(client: PreviewCoreClient(), open: { _ in false })
        store.pollInterval = .milliseconds(5)
        await store.load()
        await store.connect(AppTarget(try XCTUnwrap(store.apps.first { $0.id == "linear" })))
        XCTAssertNotNil(store.error, "the owner is told, and can open the page again")
        for _ in 0..<200 {
            if case .app = store.step { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(try detail(store).app.id, "linear")
    }

    func testAnAppThatIsGoneLeavesThePageUsable() async throws {
        let (store, _, _) = await loaded()
        await store.openApp("gone")
        XCTAssertEqual(store.loadState, .loaded)
        XCTAssertEqual(store.notice, "That app is not connected.")
        await store.openApp("notion")
        XCTAssertEqual(try detail(store).app.id, "notion")
    }

    func testRefreshingAForgottenAppClosesItsOldSheet() async throws {
        let (store, client, _) = await loaded()
        await store.openApp("notion")
        _ = try await client.plugins(.disconnect("notion"))
        await store.refreshVisible()
        XCTAssertNil(store.step)
        XCTAssertTrue(store.connected.isEmpty)
        XCTAssertEqual(store.notice, "That app is not connected.")
    }

    func testAKeyIsSentOnceAndAWrongOneIsExplained() async throws {
        let (store, _, _) = await loaded()
        let github = AppTarget(try XCTUnwrap(store.apps.first { $0.id == "github" }))
        store.startConnecting(store.apps.first { $0.id == "github" }!)
        await store.connect(github, key: "bad")
        XCTAssertEqual(store.error, "GitHub did not accept that key.")
        await store.connect(github, key: " good-key ")
        XCTAssertNil(store.error)
        XCTAssertEqual(try detail(store).app.state, "connected")
    }

    func testAnUnknownServiceWithoutASignInAsksForAKey() async {
        let (store, _, _) = await loaded()
        store.startAddress()
        store.useAddress(name: " ", url: "")
        XCTAssertNotNil(store.error)
        store.useAddress(name: "Team wiki", url: "https://wiki.example.com/mcp")
        guard case .connect(let target, needsKey: false) = store.step else { return XCTFail() }
        await store.connect(target)
        XCTAssertEqual(store.step, .connect(target, needsKey: true))
    }

    func testASignInAtAnotherSiteIsAskedAboutFirst() async throws {
        let (store, client, opener) = await loaded()
        let target = AppTarget(name: "Team wiki", url: "https://elsewhere.example.com/mcp")
        await store.connect(target)
        guard case let .otherSite(asked, site, message, _) = store.step else { return XCTFail("\(String(describing: store.step))") }
        XCTAssertEqual(asked, target)
        XCTAssertTrue(message.contains(site))
        XCTAssertTrue(opener.recorded.isEmpty, "nothing opens before the owner agrees")
        await store.connect(target, signInAt: site)
        XCTAssertEqual(opener.recorded.map { $0.host() }, [site])
        XCTAssertTrue(client.pluginsRequests.contains(.connect(id: "", name: "Team wiki", url: target.url, key: "", clientID: "", signInAt: site)))
        store.close()
    }

    func testTheSwitchesShowWhatTheCoreSaved() async throws {
        let (store, client, _) = await loaded()
        await store.openApp("notion")
        await store.setLookups("notion", true)
        XCTAssertTrue(try detail(store).app.lookups)
        await store.setTool("notion", "create_page", "never")
        XCTAssertEqual(try detail(store).tools.map(\.setting), ["ask", "never"])
        await store.setEnabled("notion", false)
        XCTAssertEqual(try detail(store).app.state, "off")
        XCTAssertTrue(client.pluginsRequests.contains(.appLookups("notion", true)))
        await store.disconnect("notion")
        XCTAssertNil(store.step)
        await store.load()
        XCTAssertTrue(store.connected.isEmpty)
    }

    func testAPluginIsShownBeforeItIsAdded() async throws {
        let (store, client, _) = await loaded()
        await store.look(at: "https://github.com/example/plugins")
        guard case .collection(let collection, let source) = store.step else { return XCTFail() }
        XCTAssertEqual(collection.plugins.map(\.available), [true, false])
        await store.look(at: source, plugin: "sales")
        guard case .review(let plugin, let check, _, _) = store.step else { return XCTFail() }
        XCTAssertEqual(plugin.skills.first?.text, "Look up the company, then write one page.")
        XCTAssertFalse(check.installed)
        XCTAssertFalse(client.pluginsRequests.contains { if case .install = $0 { true } else { false } })
        await store.install()
        XCTAssertEqual(client.pluginsRequests.last, .install(source: source, plugin: "sales", check: check.check))
        XCTAssertFalse(store.isConnected(plugin.apps[0]), "adding a plugin connects nothing")
        await store.load()
        XCTAssertEqual(store.installed.map(\.id), ["sales"])
        await store.look(at: "https://github.com/nobody/nothing")
        XCTAssertEqual(store.error, "GitHub has no public repository at that address.")
    }

    func testOnlyASafeSignInPageIsOpened() {
        for good in ["https://example.com/a", "http://127.0.0.1:3000/a", "http://localhost/a"] { XCTAssertTrue(PluginsStore.mayOpen(URL(string: good)!), good) }
        for bad in ["http://example.com/a", "file:///etc/passwd", "x-apple.systempreferences:a"] { XCTAssertFalse(PluginsStore.mayOpen(URL(string: bad)!), bad) }
    }

    func testRequestsAreTheCoresOwnRoutes() {
        let wire = PluginsRequest.connect(id: "github", name: "", url: "", key: "k", clientID: "").wire
        XCTAssertEqual(wire.method, "POST")
        XCTAssertEqual(wire.path, "/apps/connect")
        XCTAssertEqual(wire.body?["key"] as? String, "k")
        XCTAssertEqual(wire.body?["sign_in_at"] as? String, "")
        XCTAssertEqual(PluginsRequest.app("a/b").wire.path, "/apps/a%2Fb")
        XCTAssertEqual(PluginsRequest.directory("a b").wire.query, [URLQueryItem(name: "q", value: "a b")])
    }

    func testThePageAndTheSheetRender() async throws {
        let model = AppModel(client: PreviewCoreClient(), preferences: DisplayPreferences(defaults: TestDefaults.make()), userFirstName: "Sam")
        defer { TestDefaults.removeAll() }
        await model.plugins.load()
        for dark in [false, true] { try render(PluginsView(model: model), CGSize(width: 900, height: 900), dark) }
        await model.plugins.openApp("notion")
        try render(PluginsSheet(store: model.plugins), CGSize(width: 620, height: 640), false)
        await model.plugins.look(at: "heron:meetings")
        try render(PluginsSheet(store: model.plugins), CGSize(width: 620, height: 640), true)
    }

    private func render(_ view: some View, _ size: CGSize, _ dark: Bool) throws {
        let theme = HeronTheme.resolve(theme: .dusk, accent: .system, isDark: dark)
        let themed = view.environment(\.colorScheme, dark ? .dark : .light).environment(\.heronTheme, theme)
            .environment(\.heronSnapshotMode, true).environment(\.heronFlatScroll, true)
            .frame(width: size.width, height: size.height, alignment: .topLeading).background(theme.window)
        let image = try Snapshot.render(themed, width: size.width, height: size.height)
        XCTAssertGreaterThan(image.width, 0)
    }
}

extension PluginsTests {
    private func connectorSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ConnectorReplies.self]
        return URLSession(configuration: config)
    }

    func testALateLookupCannotReopenALockedOrReplacedSession() async throws {
        let session = connectorSession()
        defer { session.invalidateAndCancel() }
        let client = CoreClient(endpoint: .init(port: 9, token: "test", backgroundOwner: true, version: "test"), session: session)
        let store = PluginsStore(client: client, open: { _ in false })
        for locked in [true, false] {
            store.setLocked(false)
            let opening = Task { await store.openApp("previous") }
            for _ in 0..<200 {
                if ConnectorReplies.pending.withLock({ $0 != nil }) { break }
                try await Task.sleep(for: .milliseconds(5))
            }
            let previous = try XCTUnwrap(ConnectorReplies.pending.withLock { item in
                defer { item = nil }
                return item
            })
            if locked { store.setLocked(true) } else { store.invalidate() }
            await store.openApp("notes")
            previous.reply()
            await opening.value
            if locked {
                XCTAssertNil(store.step)
                XCTAssertTrue(store.apps.isEmpty)
            } else {
                XCTAssertEqual(try detail(store).app.id, "notes")
                XCTAssertNil(try detail(store).operations)
            }
        }
    }

    func testAConflictingReviewShowsTheNewOfferWithoutAcceptingIt() async throws {
        ConnectorReplies.attempts.withLock { $0 = 0 }
        let session = connectorSession()
        defer { session.invalidateAndCancel() }
        let client = CoreClient(endpoint: .init(port: 9, token: "test", backgroundOwner: true, version: "test"), session: session)
        let store = PluginsStore(client: client, open: { _ in false })
        await store.openApp("notes")
        let first = try detail(store)
        XCTAssertEqual(first.pin, "old")
        await store.acceptTools(first.app.id, pin: first.pin)
        XCTAssertEqual(store.error, "The tools changed again.")
        XCTAssertEqual(try detail(store).pin, "new")
        XCTAssertEqual(try detail(store).changes, ["Removed export"])
        XCTAssertEqual(ConnectorReplies.attempts.withLock { $0 }, 1)
    }

    func testOnlyTheLatestDisplayedToolOfferCanBeAccepted() async throws {
        ConnectorReplies.attempts.withLock { $0 = 0 }
        let session = connectorSession()
        defer { session.invalidateAndCancel() }
        let client = CoreClient(endpoint: .init(port: 9, token: "test", backgroundOwner: true, version: "test"), session: session)
        let store = PluginsStore(client: client, open: { _ in false })
        await store.openApp("notes")
        let first = try detail(store)
        await store.acceptTools("notes", pin: first.pin)
        XCTAssertEqual(try detail(store).pin, "new")
        await store.acceptTools("notes", pin: first.pin)
        XCTAssertEqual(ConnectorReplies.attempts.withLock { $0 }, 1)
        XCTAssertEqual(try detail(store).pin, "new")
        store.invalidate()
        await store.acceptTools("notes", pin: "new")
        XCTAssertEqual(ConnectorReplies.attempts.withLock { $0 }, 1)
    }

    func testAPendingMonthStopsCheckingAndNeverResubmits() async throws {
        ConnectorReplies.monthRequests.withLock { $0 = [] }
        let session = connectorSession()
        defer { session.invalidateAndCancel() }
        let client = CoreClient(endpoint: .init(port: 9, token: "test", backgroundOwner: true, version: "test"), session: session)
        let store = PluginsStore(client: client, open: { _ in false })
        store.pollInterval = .milliseconds(5)
        await store.openApp("reportsPending")
        let form = try XCTUnwrap(detail(store).operations?.first)
        await store.advance("reportsPending", form, .month("2026-04"))
        for _ in 0..<200 {
            if store.error != nil { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertTrue(store.error?.contains("Reopen") == true)
        let reads = ConnectorReplies.monthRequests.withLock { $0 }
        XCTAssertEqual(reads.filter { $0.hasPrefix("POST ") }, ["POST /api/apps/reportsPending/operations"])
        XCTAssertEqual(reads.filter { $0 == "GET /api/apps/reportsPending" }.count, 10)
        let pending = try XCTUnwrap(detail(store).operations?.first)
        XCTAssertEqual(pending.state, "resuming")
        XCTAssertFalse(pending.canCancel || pending.canPoll)
    }

    func testSubmittedMonthFollowsTheLookupUsingOnlyLocalDetailReads() async throws {
        for app in ["reports", "reportsInterrupted"] {
            ConnectorReplies.monthRequests.withLock { $0 = [] }
            let session = connectorSession()
            defer { session.invalidateAndCancel() }
            let client = CoreClient(endpoint: .init(port: 9, token: "test", backgroundOwner: true, version: "test"), session: session)
            let store = PluginsStore(client: client, open: { _ in false })
            store.pollInterval = .milliseconds(5)
            await store.openApp(app)
            let form = try XCTUnwrap(detail(store).operations?.first)
            await store.advance(app, form, .month("2026-04"))
            let pending = try XCTUnwrap(detail(store).operations?.first)
            XCTAssertEqual(pending.state, app == "reports" ? "resuming" : "checking")
            XCTAssertFalse(pending.canCancel || pending.canPoll)
            XCTAssertTrue(pending.status.contains("Waiting"))
            await store.advance(app, form, .month("2026-04"))
            for _ in 0..<200 {
                if try detail(store).operations?.first?.state == "working" { break }
                try await Task.sleep(for: .milliseconds(5))
            }
            let task = try XCTUnwrap(detail(store).operations?.first)
            XCTAssertEqual(task.id, "task")
            XCTAssertTrue(task.canPoll)
            XCTAssertEqual(ConnectorReplies.monthRequests.withLock { $0 }, [
                "GET /api/apps/\(app)", "POST /api/apps/\(app)/operations",
                "GET /api/apps/\(app)", "GET /api/apps/\(app)", "GET /api/apps/\(app)"
            ])
        }
    }

    func testAMonthNoticeRefreshesTheOpenAppWithoutSubmittingAnAnswer() async throws {
        let client = PreviewCoreClient()
        let model = AppModel(client: client, preferences: DisplayPreferences(defaults: TestDefaults.make()), userFirstName: "Sam")
        defer { TestDefaults.removeAll() }
        model.selection = .plugins
        await model.plugins.openApp("notion")
        _ = try await client.plugins(.appEnabled("notion", false))
        model.route(CoreEvent(kind: .notification(title: "Lookup", body: "", kind: "connector_month")))
        for _ in 0..<200 {
            if try detail(model.plugins).app.state == "off" { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(try detail(model.plugins).app.state, "off")
        XCTAssertFalse(client.pluginsRequests.contains { if case .operation = $0 { true } else { false } })
        model.coreStatus = .stopped(details: "Disconnected")
        XCTAssertNil(model.plugins.step)
    }

    func testCatalogReviewKeepsTheOfferedVersionAndShowsRemovedTools() throws {
        let detail = AppDetail(
            app: AppCard(id: "notes", name: "Notes", url: "https://notes.example", state: "connected", changed: true),
            tools: [], pin: "offer", changes: ["Removed search"]
        )
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        let decoded = try CoreWire.decoder().decode(AppDetail.self, from: encoder.encode(detail))
        XCTAssertEqual(decoded.changes, ["Removed search"])
        let wire = PluginsRequest.acceptTools(decoded.app.id, pin: decoded.pin).wire
        XCTAssertEqual(wire.path, "/apps/notes/accept")
        XCTAssertEqual(wire.body?["pin"] as? String, "offer")
    }
}

extension PluginsTests {
    func testConnectorTaskRendersPendingCancellationAndChecksOnlyThatOperation() async throws {
        let (store, _, _) = await loaded()
        let app = try XCTUnwrap(store.connected.first)
        let json = #"{"id":"local","tool":"search","state":"cancelling","message":"Still working","after_ms":4000}"#
        var item = try CoreWire.decoder().decode(AppOperation.self, from: Data(json.utf8))
        XCTAssertEqual(item.afterMs, 4000)
        XCTAssertTrue(item.canPoll)
        XCTAssertFalse(item.canCancel)
        XCTAssertTrue(item.status.contains("Waiting for confirmation"))
        try render(LookupCard(store: store, app: app, item: item), CGSize(width: 420, height: 280), false)
        let wire = PluginsRequest.operation(app.id, id: item.id, action: .poll).wire
        XCTAssertEqual(wire.path, "/apps/notion/operations")
        XCTAssertEqual(wire.body as? [String: String], ["id":"local", "action":"poll"])
        item.state = "completed"
        XCTAssertFalse(item.canPoll)
        XCTAssertFalse(item.canCancel)
        let before = store.step
        await store.advance(app.id, item, .cancel)
        XCTAssertEqual(store.step, before)
    }
}

extension PluginsTests {
    func testUnavailableCancellationKeepsTheOriginalLookupCheckable() async throws {
        let (store, _, _) = await loaded()
        let app = try XCTUnwrap(store.connected.first)
        let json = #"{"id":"original","tool":"search","state":"cancel_unavailable","message":"","after_ms":5000}"#
        var item = try CoreWire.decoder().decode(AppOperation.self, from: Data(json.utf8))
        XCTAssertTrue(item.canPoll)
        XCTAssertFalse(item.canCancel)
        XCTAssertTrue(item.status.contains("doesn’t support cancellation"))
        try render(LookupCard(store: store, app: app, item: item), CGSize(width: 420, height: 320), false)
        item.state = "finishing"
        XCTAssertTrue(item.canPoll)
        XCTAssertFalse(item.canCancel)
        item.state = "stopped"
        XCTAssertFalse(item.canPoll)
        XCTAssertFalse(item.canCancel)
    }

    func testAnUncertainCancellationNeedsAProgressCheckBeforeAnotherRequest() throws {
        let json = #"{"id":"local","tool":"search","state":"cancel_unknown","message":"","after_ms":3000}"#
        var item = try CoreWire.decoder().decode(AppOperation.self, from: Data(json.utf8))
        XCTAssertTrue(item.canPoll)
        XCTAssertFalse(item.canCancel)
        XCTAssertTrue(item.status.contains("Check progress"))
        item.state = "working"
        XCTAssertTrue(item.canCancel)
        item.state = "cancelled"
        XCTAssertFalse(item.canCancel)
        XCTAssertFalse(item.canPoll)
    }

    func testConnectorMonthFormSendsOnlyTheSelectedMonthToOneLookup() async throws {
        let (store, _, _) = await loaded()
        let app = try XCTUnwrap(store.connected.first)
        let item = AppOperation(id: "local", tool: "search", state: "month", message: "", afterMs: 90000)
        XCTAssertFalse(item.canPoll)
        XCTAssertFalse(item.canCancel)
        XCTAssertNil(LookupMonth.value(year: 2026, month: 0))
        XCTAssertNil(LookupMonth.value(year: 2026, month: 13))
        XCTAssertNil(LookupMonth.value(year: 9999, month: 12))
        let month = try XCTUnwrap(LookupMonth.value(year: 2026, month: 4))
        let wire = PluginsRequest.operation(app.id, id: item.id, action: .month(month)).wire
        XCTAssertEqual(wire.body as? [String: String], ["id":"local", "action":"month", "month":"2026-04"])
        let decline = PluginsRequest.operation(app.id, id: item.id, action: .decline).wire
        XCTAssertEqual(decline.body as? [String: String], ["id":"local", "action":"decline"])
        try render(LookupCard(store: store, app: app, item: item), CGSize(width: 390, height: 380), true)
    }
}

private final class PluginRefreshReplies: URLProtocol, @unchecked Sendable {
    struct Scenario: Sendable {
        var failure: String?
        var delay: String?
        var state = "connected"
        var detailID = "notes"
        var pin = ""
        var saved = false
        var posts = [String]()
        var pluginEnabled = true
    }

    static let scenario = OSAllocatedUnfairLock(initialState: Scenario())
    static let pending = OSAllocatedUnfairLock<(@Sendable () -> Void)?>(initialState: nil)

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url else { return }
        let snapshot = Self.scenario.withLock { scenario in
            if request.httpMethod == "POST" {
                scenario.posts.append(url.path)
                if url.path == "/api/apps/notes/settings" { scenario.saved = true }
            }
            return scenario
        }
        if url.path == snapshot.failure {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        }
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        var app = AppCard(id: "notes", name: "Notes", url: "https://notes.example", state: snapshot.state,
                          lookupsOffered: true, lookups: snapshot.saved, toolCount: 1, lookupCount: 1)
        let data: Data
        do {
            switch url.path {
            case "/api/apps":
                data = try encoder.encode(AppList(apps: [app], vault: true))
            case "/api/plugins":
                var plugin = PluginCard(id: "brief", name: "Brief", about: "Summarize notes", skills: [])
                plugin.enabled = snapshot.pluginEnabled
                data = try encoder.encode(PluginList(installed: [plugin], offered: [], suggested: []))
            case "/api/apps/notes":
                app.id = snapshot.detailID
                let tool = AppTool(name: "search", title: "Search", about: "Search notes", looksOnly: true)
                data = try encoder.encode(AppDetail(app: app, tools: [tool], pin: snapshot.pin))
            case "/api/apps/notes/settings", "/api/apps/notes/tools":
                data = Data("{}".utf8)
            default:
                throw URLError(.unsupportedURL)
            }
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
            return
        }
        if snapshot.delay == url.path {
            Self.pending.withLock { $0 = { self.send(data, url: url) } }
            return
        }
        send(data, url: url)
    }

    private func send(_ data: Data, url: URL) {
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
}

extension PluginsTests {
    private func heldPluginReply() async throws -> @Sendable () -> Void {
        for _ in 0..<200 {
            if let resume = PluginRefreshReplies.pending.withLock({ pending in
                defer { pending = nil }
                return pending
            }) {
                PluginRefreshReplies.scenario.withLock { $0.delay = nil }
                return resume
            }
            try await Task.sleep(for: .milliseconds(5))
        }
        throw CoreError.failed("The fixture did not receive the expected request.")
    }

    func testAConnectedDetailCannotUndoANewerSignedOutList() async throws {
        let store = refreshStore()
        await store.load()
        PluginRefreshReplies.scenario.withLock { $0.delay = "/api/apps/notes" }
        let opening = Task { await store.openApp("notes") }
        let resume = try await heldPluginReply()
        PluginRefreshReplies.scenario.withLock { $0.state = "sign_in" }
        await store.load()
        resume()
        await opening.value
        XCTAssertEqual(store.connected.first?.state, "sign_in")
        await store.setTool("notes", "search", "never")
        await store.setLookups("notes", true)
        XCTAssertTrue(PluginRefreshReplies.scenario.withLock { $0.posts.isEmpty })
    }

    func testListStartedBeforeASavedEditCannotRestoreTheOldSwitch() async throws {
        let store = refreshStore()
        await store.load()
        await store.openApp("notes")
        PluginRefreshReplies.scenario.withLock { $0.delay = "/api/apps" }
        let refreshing = Task { await store.load() }
        let resume = try await heldPluginReply()
        await store.setLookups("notes", true)
        resume()
        await refreshing.value
        XCTAssertEqual(store.connected.first?.lookups, true)
        XCTAssertTrue(try detail(store).app.lookups)
        XCTAssertEqual(PluginRefreshReplies.scenario.withLock { $0.posts }, ["/api/apps/notes/settings"])
    }

    private func refreshStore() -> PluginsStore {
        PluginRefreshReplies.scenario.withLock { $0 = .init() }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [PluginRefreshReplies.self]
        let session = URLSession(configuration: config)
        addTeardownBlock { session.invalidateAndCancel() }
        let client = CoreClient(endpoint: .init(port: 9, token: "fixture", backgroundOwner: true, version: "test"), session: session)
        return PluginsStore(client: client, open: { _ in XCTFail("Unexpected sign-in"); return false })
    }

    func testAListFailureRetiresRowsAndHoldsOpenSettingsUntilRetry() async throws {
        let owner = refreshStore()
        for store in [owner, owner.connectionsDirectory()] {
            await store.load()
            XCTAssertEqual(store.installed.count, store.appsOnly ? 0 : 1)
            await store.openApp("notes")
            XCTAssertEqual(try detail(store).app.state, "connected")
            let failure = store.appsOnly ? "/api/apps" : "/api/plugins"
            PluginRefreshReplies.scenario.withLock { $0.failure = failure }
            await store.load()
            XCTAssertNotNil(store.loadState.failureText)
            XCTAssertEqual(try detail(store).app.id, "notes")
            XCTAssertTrue(store.apps.isEmpty && store.installed.isEmpty && store.available.isEmpty)
            await store.setLookups("notes", true)
            await store.setTool("notes", "search", "never")
            await store.setEnabled("notes", false)
            await store.disconnect("notes")
            XCTAssertTrue(PluginRefreshReplies.scenario.withLock { $0.posts.isEmpty })
            XCTAssertNotNil(store.error)
            PluginRefreshReplies.scenario.withLock { $0.failure = nil }
            await store.load()
            XCTAssertEqual(store.loadState, .loaded)
            XCTAssertEqual(store.connected.map(\.id), ["notes"])
            XCTAssertNil(store.notice)
            await store.setLookups("notes", true)
            XCTAssertEqual(PluginRefreshReplies.scenario.withLock { $0.posts }, ["/api/apps/notes/settings"])
            XCTAssertTrue(try detail(store).app.lookups)
            PluginRefreshReplies.scenario.withLock { $0 = .init() }
        }
    }

    func testAFailedReadKeepsWhatTheOwnerIsFillingIn() async throws {
        let store = refreshStore()
        await store.load()
        store.search = "wiki"
        store.startAddress(name: "Wiki", url: "https://wiki.example/mcp")
        PluginRefreshReplies.scenario.withLock { $0.failure = "/api/apps" }
        await store.load()
        XCTAssertNotNil(store.loadState.failureText)
        XCTAssertEqual(store.step, .address(name: "Wiki", url: "https://wiki.example/mcp"))
        XCTAssertEqual(store.search, "wiki")
    }

    func testAnOpenPluginIsReadAgainAfterAFailureBeforeItChanges() async throws {
        let store = refreshStore()
        await store.load()
        store.openPlugin(try XCTUnwrap(store.installed.first))
        PluginRefreshReplies.scenario.withLock { $0.failure = "/api/plugins" }
        await store.load()
        XCTAssertNotNil(store.step)
        await store.setPluginEnabled("brief", false)
        await store.removePlugin("brief")
        XCTAssertTrue(PluginRefreshReplies.scenario.withLock { $0.posts.isEmpty })
        XCTAssertNotNil(store.error)
        PluginRefreshReplies.scenario.withLock { $0.failure = nil; $0.pluginEnabled = false }
        await store.load()
        XCTAssertNil(store.step, "it was switched off meanwhile")
        XCTAssertNotNil(store.notice)
    }

    func testSuccessfulChangeWithUnreadableDetailRetiresSheetAndReloadsBothLists() async throws {
        let owner = refreshStore()
        await owner.load()
        let store = owner.connectionsDirectory()
        await store.load()
        await store.openApp("notes")
        XCTAssertFalse(try detail(store).app.lookups)
        PluginRefreshReplies.scenario.withLock { $0.failure = "/api/apps/notes" }
        await store.setLookups("notes", true)
        XCTAssertNil(store.step)
        XCTAssertTrue(store.notice?.contains("Reopen") == true)
        for view in [store, owner] {
            XCTAssertEqual(view.loadState, .loaded)
            XCTAssertEqual(view.connected.first?.lookups, true)
        }
        await store.setLookups("notes", false)
        XCTAssertEqual(PluginRefreshReplies.scenario.withLock { $0.posts }, ["/api/apps/notes/settings"])
        PluginRefreshReplies.scenario.withLock { $0.failure = nil }
        await store.openApp("notes")
        XCTAssertTrue(try detail(store).app.lookups)
        XCTAssertNil(store.notice)
    }

    func testAListReportingSignOutWithdrawsThePreviouslyActiveControls() async throws {
        let store = refreshStore()
        await store.load()
        await store.openApp("notes")
        XCTAssertEqual(try detail(store).app.state, "connected")
        PluginRefreshReplies.scenario.withLock { $0.state = "sign_in" }
        await store.load()
        XCTAssertEqual(store.connected.first?.state, "sign_in")
        await store.setLookups("notes", true)
        await store.setTool("notes", "search", "never")
        XCTAssertTrue(PluginRefreshReplies.scenario.withLock { $0.posts.isEmpty })
        await store.openApp("notes")
        XCTAssertEqual(try detail(store).app.state, "sign_in")
    }

    func testPendingToolReviewBlocksBothSettingsRequests() async throws {
        let store = refreshStore()
        PluginRefreshReplies.scenario.withLock { $0.pin = "review" }
        await store.load()
        await store.openApp("notes")
        XCTAssertEqual(try detail(store).pin, "review")
        await store.setLookups("notes", true)
        await store.setTool("notes", "search", "never")
        XCTAssertTrue(PluginRefreshReplies.scenario.withLock { $0.posts.isEmpty })
        XCTAssertEqual(try detail(store).pin, "review")
    }

    func testSignedOutOrMismatchedDetailCannotChangeSettings() async throws {
        let store = refreshStore()
        PluginRefreshReplies.scenario.withLock { $0.state = "sign_in" }
        await store.load()
        await store.openApp("notes")
        XCTAssertEqual(try detail(store).app.state, "sign_in")
        await store.setLookups("notes", true)
        await store.setTool("notes", "search", "never")
        XCTAssertTrue(PluginRefreshReplies.scenario.withLock { $0.posts.isEmpty })
        PluginRefreshReplies.scenario.withLock { $0.state = "connected"; $0.detailID = "other" }
        await store.refreshVisible()
        XCTAssertNil(store.step)
        XCTAssertNotNil(store.notice)
        XCTAssertEqual(store.connected.map(\.id), ["notes"])
    }

    func testLookupCopyDistinguishesUnknownNeverAndAllowedWithoutHidingTheSwitch() throws {
        let base = AppCard(id: "notes", name: "Notes", url: "https://notes.example", state: "connected",
                           lookupsOffered: true, lookups: true, toolCount: 2, lookupCount: 1)
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        var fields = try XCTUnwrap(JSONSerialization.jsonObject(with: encoder.encode(base)) as? [String: Any])
        for count in [nil, 0, 1] as [Int?] {
            fields["permitted_lookup_count"] = count
            let app = try CoreWire.decoder().decode(AppCard.self, from: JSONSerialization.data(withJSONObject: fields))
            let status = PluginsCopy.status(app)
            let summary = PluginsCopy.connectionSummary(app)
            let detail = AppDetail(app: app, tools: [])
            XCTAssertTrue(detail.showsLookupChoice)
            XCTAssertEqual(detail.toolPrompt(lookup: false), "Asks you")
            if count == 0 { XCTAssertNotEqual(detail.toolPrompt(lookup: true), "Allowed") }
            if count == 1 {
                XCTAssertTrue(status.contains("without asking"))
                XCTAssertTrue(summary.contains("without asking"))
            } else {
                XCTAssertFalse(status.contains("without asking"))
                XCTAssertFalse(summary.contains("without asking"))
                XCTAssertTrue(summary.contains(count == 0 ? "Never" : "Check"))
            }
            XCTAssertTrue(summary.contains("ask"))
        }
    }
}
