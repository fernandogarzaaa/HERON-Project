import XCTest
@testable import HeronCore
@testable import HeronUI

@MainActor
final class ConnectionDirectoryTests: XCTestCase {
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
