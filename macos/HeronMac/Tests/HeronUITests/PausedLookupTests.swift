import SwiftUI
import XCTest
@testable import HeronCore
@testable import HeronUI

@MainActor
final class PausedLookupTests: XCTestCase {
    func testPausedAppDoesNotShowTheOldAutomaticLookupChoice() async throws {
        func sheet(enabled: Bool, lookups: Bool) async throws -> CGImage {
            let client = PreviewCoreClient()
            _ = try await client.plugins(.appLookups("notion", lookups))
            _ = try await client.plugins(.appEnabled("notion", enabled))
            let store = PluginsStore(client: client, open: { _ in XCTFail("Unexpected sign-in"); return false })
            await store.openApp("notion")
            guard case .app(let detail, _) = store.step else { throw CoreError.failed("Missing preview app") }
            XCTAssertEqual(detail.app.state, enabled ? "connected" : "off")
            XCTAssertEqual(detail.app.lookups, lookups)
            return try Snapshot.renderHosted(PluginsSheet(store: store), size: CGSize(width: 620, height: 640), dark: false)
        }

        let active = try await sheet(enabled: true, lookups: true)
        let askFirst = try await sheet(enabled: true, lookups: false)
        XCTAssertGreaterThan(Snapshot.difference(active, askFirst).ratio, 0)
        let paused = try await sheet(enabled: false, lookups: true)
        let alsoPaused = try await sheet(enabled: false, lookups: false)
        XCTAssertEqual(Snapshot.difference(paused, alsoPaused).ratio, 0)
    }
}
