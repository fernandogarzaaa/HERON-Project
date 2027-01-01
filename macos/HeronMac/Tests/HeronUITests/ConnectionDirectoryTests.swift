import XCTest
@testable import HeronCore
@testable import HeronUI

@MainActor
final class ConnectionDirectoryTests: XCTestCase {
    func testAppDetailsNeverOfferAutomaticReadsWhileAccessIsPaused() {
        let app = AppCard(id: "notes", name: "Notes", url: "https://notes.example", state: "connected",
                          lookupsOffered: true, lookups: true, toolCount: 2, lookupCount: 1)
        var detail = AppDetail(app: app, tools: [])
        for state in ["off", "sign_in", "not_added"] {
            detail.app.state = state
            XCTAssertFalse(detail.showsLookupChoice)
            XCTAssertEqual(detail.toolPrompt(lookup: true), "Paused")
            XCTAssertEqual(detail.toolPrompt(lookup: false), "Paused")
        }
        detail.app = app
        detail.pin = "review"
        XCTAssertFalse(detail.showsLookupChoice)
        XCTAssertEqual(detail.toolPrompt(lookup: true), "Paused")
        detail.pin = ""
        detail.app.changed = true
        XCTAssertEqual(detail.toolPrompt(lookup: true), "Paused")
        detail.app = app
        XCTAssertTrue(detail.showsLookupChoice)
        XCTAssertEqual(detail.toolPrompt(lookup: true), "Allowed")
        XCTAssertEqual(detail.toolPrompt(lookup: false), "Asks you")
        detail.app.lookups = false
        XCTAssertEqual(detail.toolPrompt(lookup: true), "Asks you")
    }

    func testDirectoryEditsRefreshSavedConnectionsEvenIfTheMainSearchHidesThem() async throws {
        let client = PreviewCoreClient()
        let owner = PluginsStore(client: client, open: { _ in XCTFail("Unexpected sign-in"); return false })
        await owner.load()
        owner.search = "unrelated"
        let directory = owner.connectionsDirectory()
        await directory.load()
        await directory.openApp("notion")
        let notion = try XCTUnwrap(owner.apps.first { $0.id == "notion" })
        await directory.setLookups("notion", !notion.lookups)
        XCTAssertEqual(owner.apps.first { $0.id == "notion" }?.lookups, !notion.lookups)
        XCTAssertTrue(owner.connected.isEmpty)
        XCTAssertEqual(owner.search, "unrelated")
        await directory.disconnect("notion")
        XCTAssertFalse(owner.apps.contains { $0.id == "notion" && $0.isAdded })
        XCTAssertNil(owner.step)
        XCTAssertEqual(client.pluginsRequests.filter { $0 == .appLookups("notion", !notion.lookups) }.count, 1)
    }

    func testConnectionsCatalogOnlyReadsTheAppListAndRespectsLockAndConsent() async throws {
        let client = PreviewCoreClient(), opener = URLOpener()
        let main = PluginsStore(client: client, open: { opener.open($0) })
        await main.load()
        main.search = "pages"
        let initial = client.pluginsRequests
        let catalog = main.connectionsDirectory()
        await catalog.load()
        XCTAssertEqual(client.pluginsRequests, initial + [.apps])
        XCTAssertEqual(catalog.connected.map(\.id), ["notion"])
        XCTAssertTrue(catalog.installed.isEmpty && catalog.offered.isEmpty)
        catalog.search = "public project"
        let app = try XCTUnwrap(catalog.available.flatMap(\.apps).first)
        XCTAssertEqual(app.id, "deepwiki")
        catalog.startConnecting(app)
        guard case .connect(let target, _) = catalog.step else { return XCTFail("Missing confirmation") }
        XCTAssertEqual(target.url, app.url)
        XCTAssertNil(main.step)
        XCTAssertEqual(main.search, "pages")
        catalog.setLocked(true)
        await catalog.load()
        XCTAssertNil(catalog.step)
        XCTAssertTrue(catalog.search.isEmpty && catalog.apps.isEmpty)
        XCTAssertEqual(client.pluginsRequests, initial + [.apps])
        XCTAssertTrue(opener.recorded.isEmpty)
        catalog.setLocked(false)
        await catalog.load()
        XCTAssertEqual(client.pluginsRequests, initial + [.apps, .apps])
    }

}

extension ConnectionDirectoryTests {
    func testOwnerEditsReachTheDirectoryWithoutReopeningAnInactiveWindow() async throws {
        let client = PreviewCoreClient()
        let owner = PluginsStore(client: client, open: { _ in false })
        let directory = owner.connectionsDirectory()
        for store in [owner, directory] {
            await store.load()
            await store.openApp("notion")
        }
        await owner.setEnabled("notion", false)
        let before = client.pluginsRequests
        await directory.setLookups("notion", true)
        await directory.setTool("notion", "search", "never")
        XCTAssertEqual(client.pluginsRequests, before)
        XCTAssertEqual(directory.connected.first?.state, "off")

        await owner.setEnabled("notion", true)
        XCTAssertEqual(directory.connected.first?.state, "connected")
        await directory.openApp("notion")
        await owner.setTool("notion", "search", "never")
        guard case .app(let current, _) = directory.step else { return XCTFail("Expected the refreshed app") }
        XCTAssertEqual(current.tools.first { $0.name == "search" }?.setting, "never")
        directory.invalidate()
        let requests = client.pluginsRequests
        await owner.setTool("notion", "search", "ask")
        XCTAssertEqual(client.pluginsRequests, requests + [.appTool("notion", tool: "search", setting: "ask"), .app("notion")])
        XCTAssertTrue(directory.apps.isEmpty)
        XCTAssertEqual(directory.loadState, .idle)
    }

    func testDismissedOrUnrelatedControlsCannotSwitchOrDisconnectAnApp() async {
        let client = PreviewCoreClient()
        let store = PluginsStore(client: client, open: { _ in false })
        await store.load()
        await store.openApp("notion")
        let before = client.pluginsRequests
        await store.setEnabled("linear", false)
        await store.disconnect("linear")
        XCTAssertEqual(client.pluginsRequests, before)
        store.invalidate()
        await store.setEnabled("notion", true)
        await store.disconnect("notion")
        XCTAssertEqual(client.pluginsRequests, before)
        XCTAssertNil(store.step)
    }

    func testDirectoryAndOpenOwnerStopAcceptingToolEditsWhenSwitchedOff() async throws {
        let client = PreviewCoreClient()
        let owner = PluginsStore(client: client, open: { _ in XCTFail("Unexpected sign-in"); return false })
        await owner.load()
        await owner.openApp("notion")
        let directory = owner.connectionsDirectory()
        await directory.load()
        await directory.openApp("notion")
        await directory.setEnabled("notion", false)
        let before = client.pluginsRequests
        for store in [directory, owner] {
            await store.setLookups("notion", true)
            await store.setTool("notion", "search", "never")
        }
        XCTAssertEqual(client.pluginsRequests, before)
        for store in [directory, owner] {
            XCTAssertEqual(store.apps.first { $0.id == "notion" }?.state, "off")
        }
        await directory.setEnabled("notion", true)
        await directory.setLookups("notion", true)
        await directory.setTool("notion", "search", "never")
        XCTAssertEqual(client.pluginsRequests.filter { $0 == .appLookups("notion", true) }.count, 1)
        XCTAssertEqual(client.pluginsRequests.filter { $0 == .appTool("notion", tool: "search", setting: "never") }.count, 1)
        for store in [directory, owner] {
            XCTAssertTrue(store.apps.contains { $0.id == "notion" && $0.lookups })
        }
    }

    func testOnlyTheOpenAppAndItsOwnToolsCanBeChanged() async {
        let client = PreviewCoreClient()
        let store = PluginsStore(client: client, open: { _ in false })
        await store.load()
        await store.openApp("notion")
        let before = client.pluginsRequests
        await store.setLookups("linear", true)
        await store.setTool("linear", "search", "never")
        await store.setTool("notion", "removed_tool", "never")
        XCTAssertEqual(client.pluginsRequests, before)
        store.invalidate()
        await store.setLookups("notion", true)
        await store.setTool("notion", "search", "never")
        XCTAssertEqual(client.pluginsRequests, before)
    }
}
