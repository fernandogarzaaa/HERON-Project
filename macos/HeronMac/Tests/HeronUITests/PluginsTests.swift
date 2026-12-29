import XCTest
import SwiftUI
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
