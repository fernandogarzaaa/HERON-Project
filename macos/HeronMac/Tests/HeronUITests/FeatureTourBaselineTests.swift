import XCTest
import HeronCore
@testable import HeronUI

@MainActor
final class FeatureTourBaselineTests: XCTestCase {
    override func tearDown() {
        TestDefaults.removeAll()
        super.tearDown()
    }

    func testSidebarGuideCoversSessionsPracticeAndRunReview() {
        for item in [Destination.sessions, .practice, .debugger] {
            let text = WayAroundView.about(item, agentName: "Juno")
            XCTAssertFalse(text?.isEmpty ?? true, item.title)
        }
        XCTAssertTrue(WayAroundView.about(.practice, agentName: "Juno")?.contains("Juno") == true)
    }

    func testLookingAtSettingsDuringSetupDoesNotFinishOrResetTheGuide() async throws {
        let client = PreviewCoreClient()
        let model = AppModel(client: client, preferences: DisplayPreferences(defaults: TestDefaults.make()))
        model.firstRun.step = .next
        model.firstRun.ownerName = "Sam"
        model.chat.composer = "An unfinished draft"
        let before = try await client.grants()
        for tab in [SettingsTab.model, .permissions, .connections, .usage, .phone, .general] {
            model.openSettings(tab)
            XCTAssertEqual(model.settingsTab, tab)
        }
        let after = try await client.grants()
        XCTAssertEqual(after, before)
        XCTAssertTrue(model.showsSetup)
        XCTAssertEqual(model.firstRun.step, .next)
        XCTAssertEqual(model.firstRun.ownerName, "Sam")
        XCTAssertEqual(model.chat.composer, "An unfinished draft")
        XCTAssertTrue(client.sourceRequests.isEmpty)
        XCTAssertTrue(client.oauthStartRequests.isEmpty)
    }

    func testSourcesOffersAndSessionDiscoveryHaveIndependentConsent() async throws {
        let client = PreviewCoreClient()
        let model = AppModel(client: client, preferences: DisplayPreferences(defaults: TestDefaults.make()))
        try await client.setAwareness(false)
        client.seedOffers([], settings: ProactivitySettings(level: "suggest", sources: [.sessions]))
        await model.settings.load()
        await model.offers.load()
        XCTAssertNil(model.inherit.found)
        XCTAssertTrue(model.offers.isOn)
        XCTAssertEqual(model.settings.settings?.awareness, false)
        await model.inherit.load()
        XCTAssertTrue(model.offersNeedSessions)
        await model.inherit.setOn(true)
        XCTAssertTrue(model.inherit.isAsking)
        XCTAssertEqual(model.inherit.found?.enabled, false)
        await model.offers.setOn(false)
        await model.settings.setAwareness(true)
        XCTAssertFalse(model.offers.isOn)
        XCTAssertEqual(model.settings.settings?.awareness, true)
        XCTAssertEqual(model.inherit.found?.enabled, false)
        XCTAssertTrue(client.sourceRequests.isEmpty)
    }
}
