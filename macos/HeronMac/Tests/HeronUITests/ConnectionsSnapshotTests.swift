import XCTest
import SwiftUI
import HeronCore
@testable import HeronUI

/// Snapshots of Settings › Connections, the disconnect confirm, and of the first-run sources step (Dusk, light and dark). The email and calendar sheets are not snapshotted: `ImageRenderer` draws a text field as a placeholder.
@MainActor
final class ConnectionsSnapshotTests: XCTestCase {
    override func tearDown() {
        TestDefaults.removeAll()
        super.tearDown()
    }
    private func model(seed: (PreviewCoreClient) -> Void = { _ in }) async -> (AppModel, PreviewCoreClient) {
        let client = PreviewCoreClient()
        seed(client)
        let defaults = TestDefaults.make()
        let model = AppModel(client: client, preferences: DisplayPreferences(defaults: defaults), userFirstName: "Sam")
        await model.settings.load()
        return (model, client)
    }

    func testConnectionsTabListsEverySourceWithItsActionLight() async throws {
        let (model, _) = await model()
        XCTAssertEqual(model.settings.settings?.connections.map(\.id), ["email", "calendar", "documents", "computer", "calendar_local", "mail_local"])
        try assertScrollingSnapshot(SettingsTabContent(model: model, tab: .connections), name: "connections-tab-light", size: WindowMinimum.settingsPage, dark: false)
    }

    func testConnectionsTabListsEverySourceWithItsActionDark() async throws {
        let (model, _) = await model()
        try assertScrollingSnapshot(SettingsTabContent(model: model, tab: .connections), name: "connections-tab-dark", size: WindowMinimum.settingsPage, dark: true, scrollerStyle: .overlay)
    }

    func testConnectionsTabWhenThisBuildHasNoGoogleClientLight() async throws {
        let (model, _) = await model { $0.setOAuthConfigured(.google, false) }
        XCTAssertFalse(model.settings.provider(.google).clientConfigured)
        try assertScrollingSnapshot(SettingsTabContent(model: model, tab: .connections), name: "connections-tab-not-configured-light", size: WindowMinimum.settingsPage, dark: false)
    }

    func testTheGoogleAppSheetLight() async throws {
        let (model, _) = await model { $0.setOAuthConfigured(.google, false) }
        // Real views: the plain picture can't draw text fields.
        try assertScrollingSnapshot(SignInAppSheet(provider: .google, store: model.settings, current: nil), name: "google-app-sheet-light", size: CGSize(width: 480, height: 400))
    }

    func testTheMicrosoftAppSheetLight() async throws {
        let (model, _) = await model { $0.setOAuthConfigured(.microsoft, false) }
        try assertScrollingSnapshot(SignInAppSheet(provider: .microsoft, store: model.settings, current: nil), name: "microsoft-app-sheet-light", size: CGSize(width: 480, height: 620))
    }

    func testConnectionsTabWithAGoogleAccountConnectedLight() async throws {
        let (model, client) = await model()
        client.completeSignIn(afterPolls: 1, address: "sam@studio.example")
        model.settings.pollInterval = .milliseconds(10)
        await model.settings.beginSignIn(.google) { _ in true }.value
        XCTAssertEqual(model.settings.accounts(.google).map(\.label), ["sam@studio.example"])
        try assertScrollingSnapshot(SettingsTabContent(model: model, tab: .connections), name: "connections-tab-google-connected-light", size: WindowMinimum.settingsPage, dark: false)
    }

    /// The personal Gmail is connected and the work Gmail has been signed out by Google (the weekly expiry).
    func testConnectionsTabWithTwoGoogleAccountsLight() async throws {
        let (model, _) = await model {
            $0.seedOAuthAccounts(.google, [
                OAuthAccount(id: PreviewCoreClient.accountID(.google, address: "sam@studio.example"), label: "sam@studio.example", connected: true, needsSignIn: false),
                OAuthAccount(id: PreviewCoreClient.accountID(.google, address: "sam@northwind.example"), label: "sam@northwind.example", connected: false, needsSignIn: true),
            ])
        }
        XCTAssertEqual(model.settings.accounts(.google).count, 2)
        XCTAssertFalse(model.settings.isAtCap(.google))
        try assertScrollingSnapshot(SettingsTabContent(model: model, tab: .connections), name: "connections-tab-two-google-accounts-light", size: WindowMinimum.settingsPage, dark: false)
    }

    /// The upgrade notice, with the account that hasn't finished moving listed as signed out.
    func testConnectionsTabWithAnUpgradePendingLight() async throws {
        let (model, _) = await model {
            $0.setUpgradePending(.google, true)
            $0.seedOAuthAccounts(.google, [OAuthAccount(id: PreviewCoreClient.accountID(.google, address: "sam@studio.example"), label: nil, connected: false, needsSignIn: true)])
        }
        XCTAssertTrue(model.settings.provider(.google).upgradePending)
        try assertScrollingSnapshot(SettingsTabContent(model: model, tab: .connections), name: "connections-tab-upgrade-pending-light", size: WindowMinimum.settingsPage, dark: false)
    }

    func testConnectionsTabWhileWaitingForTheBrowserLight() async throws {
        let (model, client) = await model()
        client.completeSignIn(afterPolls: nil)
        let store = SettingsStore(client: client, localCalendar: SystemCalendarAccess(), sleep: { _ in try await Task.sleep(for: .seconds(60)) })
        await store.load()
        let waiting = store.beginSignIn(.google) { _ in true }
        for _ in 0..<20_000 where store.signingIn?.attempt == nil { await Task.yield() }
        XCTAssertEqual(store.signingIn?.provider, .google)
        let page = ConnectionsPanel(store: store).padding(Spacing.s6)
        try assertSnapshot(page, name: "connections-waiting-light", size: CGSize(width: 720, height: 0), dark: false)
        store.cancelSignIn()
        await waiting.value
        _ = model
    }

    func testConnectionsTabWhenMailPermissionWasDeniedLight() async throws {
        let client = PreviewCoreClient()
        let store = SettingsStore(client: client, localCalendar: FakeCalendar(), localMail: FakeMail(result: .failure(.notAuthorized)), sleep: { _ in await Task.yield() })
        await store.load()
        _ = await store.connectLocalMail()
        XCTAssertEqual(store.localMailProblem, .automationDenied)
        try assertSnapshot(ConnectionsPanel(store: store).padding(Spacing.s6), name: "connections-mail-denied-light", size: CGSize(width: 720, height: 0), dark: false)
    }

    private struct SearchableMail: MailHistoryReading {
        func isMailRunning() -> Bool { true }
        func messages() async throws -> [LocalMailMessage] {
            [LocalMailMessage(id: "<a@x>", subject: "Hi", date: Int(Date().timeIntervalSince1970), account: "iCloud")]
        }
        func searchHistory(_ query: MailHistoryQuery) async throws -> MailHistoryResults {
            XCTFail("Displaying a connection must not trigger a search")
            throw CancellationError()
        }
    }

    func testConnectionsTabWithMacMailConnectedLight() async throws {
        let client = PreviewCoreClient()
        let mail = SearchableMail()
        let store = SettingsStore(client: client, localCalendar: FakeCalendar(), localMail: mail, sleep: { _ in await Task.yield() })
        await store.load()
        _ = await store.connectLocalMail()
        XCTAssertTrue(store.canSearchMailHistory)
        try assertSnapshot(ConnectionsPanel(store: store).padding(Spacing.s6), name: "connections-mail-connected-light", size: CGSize(width: 720, height: 0), dark: false)
    }

    func testDisconnectConfirmLight() throws {
        let row = ConnectionInfo(id: "email", name: "Email", connected: true, detail: "sam@northwind.example")
        try assertSnapshot(SourceDisconnectConfirmView(source: row, onCancel: {}, onConfirm: {}), name: "connections-disconnect-light",
                           size: CGSize(width: 480, height: 0), dark: false)
    }

    func testSourcesStepOfFirstRunLight() async throws {
        let (model, _) = await model()
        await model.runSetupAgain()
        model.firstRun.step = .next
        try assertScrollingSnapshot(FirstRunView(model: model, opened: .sources), name: "first-run-sources-light", size: WindowMinimum.firstRun, dark: false)
    }
}
