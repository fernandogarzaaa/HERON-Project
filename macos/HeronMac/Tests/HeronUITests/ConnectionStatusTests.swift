import AppKit
import XCTest
import SwiftUI
import os
import HeronCore
@testable import HeronUI

private final class SourceStatusReplies: URLProtocol, @unchecked Sendable {
    struct Pending {
        var path: String?
        var started: XCTestExpectation?
        var request: SourceStatusReplies?
    }
    static let pending = OSAllocatedUnfairLock(initialState: Pending())
    static let sources = OSAllocatedUnfairLock(initialState: String?.none)
    static let accounts = OSAllocatedUnfairLock(initialState: String?.none)
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url else { return }
        if Self.pending.withLock({ state in
            guard state.path == url.path, state.request == nil else { return false }
            state.request = self
            state.started?.fulfill()
            return true
        }) { return }
        let body: String?
        switch url.path {
        case "/api/settings":
            body = #"{"workspace":"Desk","mode":"ask","rule_notices":[],"allow_unattended_subscription":false}"#
        case "/api/sources":
            body = Self.sources.withLock { $0 }
        case "/api/oauth":
            body = Self.accounts.withLock { $0 }
        default:
            body = nil
        }
        answer(body)
    }

    func answer(_ body: String?) {
        guard let url = request.url else { return }
        let response = HTTPURLResponse(url: url, statusCode: body == nil ? 503 : 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data((body ?? "{}").utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

@MainActor
final class ConnectionStatusTests: XCTestCase {
    private func makeClient() -> CoreClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [SourceStatusReplies.self]
        let session = URLSession(configuration: config)
        addTeardownBlock { session.invalidateAndCancel() }
        let endpoint = CoreEndpoint(port: 9, token: "fixture", backgroundOwner: true, version: "test")
        return CoreClient(endpoint: endpoint, session: session)
    }

    private func makeStore() -> SettingsStore {
        SettingsStore(client: makeClient())
    }

    private func reload(_ store: SettingsStore, sources: String?, accounts: String? = nil) async {
        SourceStatusReplies.accounts.withLock { $0 = accounts }
        SourceStatusReplies.sources.withLock { $0 = sources }
        await store.reloadConnections()
        XCTAssertEqual(store.settings?.workspace, "Desk")
    }

    private func render(_ id: String, in store: SettingsStore) throws -> CGImage {
        switch id {
        case "mail_local": try Snapshot.render(LocalMailRow(store: store), width: 680, height: 0)
        case "calendar_local": try Snapshot.render(LocalCalendarRow(store: store), width: 680, height: 0)
        default: try Snapshot.render(SourceRows(store: store, ids: [id], onSheet: { _ in }), width: 680, height: 0)
        }
    }

    func testRetryDistinguishesUnavailableLocalSourcesFromBothReportedStates() async throws {
        let store = makeStore()
        for id in ["mail_local", "calendar_local"] {
            await reload(store, sources: nil)
            let unavailable = try render(id, in: store)
            await reload(store, sources: #"{"\#(id)":{"connected":false}}"#)
            let off = try render(id, in: store)
            XCTAssertGreaterThan(Snapshot.difference(unavailable, off).ratio, 0, id)
            store.askToDisconnect(id)
            XCTAssertNil(store.pendingDisconnect, id)
            await reload(store, sources: #"{"\#(id)":{"connected":true,"indexed":3}}"#)
            let on = try render(id, in: store)
            XCTAssertGreaterThan(Snapshot.difference(unavailable, on).ratio, 0, id)
            XCTAssertGreaterThan(Snapshot.difference(off, on).ratio, 0, id)
            store.askToDisconnect(id)
            XCTAssertEqual(store.pendingDisconnect?.id, id)
            store.cancelDisconnect()
        }
    }

    func testListedAccountsBlockSourceRemovalEvenWhenSignedOutOrStatusIsMissing() async throws {
        let store = makeStore()
        let noAccounts = #"""
        {"providers":[
          {"provider":"google","client_configured":true,"read_only":true,"connected":false,"max_accounts":5,"upgrade_pending":false,"accounts":[]},
          {"provider":"microsoft","client_configured":true,"read_only":true,"connected":false,"max_accounts":5,"upgrade_pending":false,"accounts":[]}]}
        """#
        let signedOut = #"""
        {"providers":[
          {"provider":"google","client_configured":true,"read_only":true,"connected":false,"max_accounts":5,"upgrade_pending":false,"accounts":[]},
          {"provider":"microsoft","client_configured":true,"read_only":true,"connected":false,"max_accounts":5,"upgrade_pending":false,
           "accounts":[{"id":"work","connected":false,"needs_sign_in":true}]}]}
        """#
        for (id, flag) in [("email", "imap_connected"), ("calendar", "ics_connected")] {
            let legacy = #"{"\#(id)":{"\#(flag)":true},"documents":{"connected":true}}"#
            let clear = #"{"\#(id)":{"\#(flag)":true},"oauth_accounts_listed":false}"#
            let listed = #"{"\#(id)":{"\#(flag)":true},"oauth_accounts_listed":true}"#
            await reload(store, sources: clear)
            let removable = try render(id, in: store)
            store.askToDisconnect(id)
            XCTAssertEqual(store.pendingDisconnect?.id, id)

            await reload(store, sources: listed)
            XCTAssertNil(store.pendingDisconnect)
            XCTAssertGreaterThan(Snapshot.difference(removable, try render(id, in: store)).ratio, 0, id)
            store.askToDisconnect(id)
            XCTAssertNil(store.pendingDisconnect)

            await reload(store, sources: legacy, accounts: noAccounts)
            store.askToDisconnect(id)
            XCTAssertEqual(store.pendingDisconnect?.id, id)
            await reload(store, sources: legacy, accounts: signedOut)
            XCTAssertNil(store.pendingDisconnect)
            store.askToDisconnect(id)
            XCTAssertNil(store.pendingDisconnect)

            await reload(store, sources: legacy)
            store.askToDisconnect(id)
            XCTAssertNil(store.pendingDisconnect)
            store.askToDisconnect("documents")
            XCTAssertEqual(store.pendingDisconnect?.id, "documents")
            store.cancelDisconnect()

            await reload(store, sources: #"{"\#(id)":{"\#(flag)":true},"oauth_accounts_listed":0}"#)
            store.askToDisconnect(id)
            XCTAssertNil(store.pendingDisconnect)
            await reload(store, sources: clear, accounts: OAuthStatusReplies.connected)
            store.askToDisconnect(id)
            XCTAssertNil(store.pendingDisconnect)
            await reload(store, sources: clear, accounts: noAccounts)
            store.askToDisconnect(id)
            XCTAssertEqual(store.pendingDisconnect?.id, id)
            store.cancelDisconnect()
        }
    }

    func testReplacingAMailboxRequiresANewDisconnectConfirmation() async throws {
        let store = makeStore()
        let original = #"{"email":{"imap_connected":true,"address":"one@example.invalid","imap_host":"mail.example.invalid"},"oauth_accounts_listed":false}"#
        let replacement = original.replacingOccurrences(of: "one@", with: "two@")
        await reload(store, sources: original)
        store.askToDisconnect("email")
        let first = try XCTUnwrap(store.pendingDisconnect)
        await reload(store, sources: original)
        XCTAssertEqual(store.pendingDisconnect, first)
        await reload(store, sources: replacement)
        XCTAssertNil(store.pendingDisconnect)
        store.askToDisconnect("email")
        guard case .source(let current) = store.pendingDisconnect else { return XCTFail("Expected a new confirmation") }
        XCTAssertEqual(current.detail, "two@example.invalid")
        XCTAssertNotEqual(first, .source(current))
    }

    func testALateSettingsOrSourceReadCannotRestoreConnectionsAfterRetry() async throws {
        let store = makeStore()
        let connected = #"{"email":{"imap_connected":true},"oauth_accounts_listed":false}"#
        let disconnected = #"{"email":{"imap_connected":false},"oauth_accounts_listed":false}"#
        await reload(store, sources: connected)
        let cases: [(String, Bool, String, String?)] = [
            ("/api/sources", false, disconnected, connected),
            ("/api/sources", true, disconnected, connected),
            ("/api/settings", false, connected, nil)
        ]
        for (path, settingsOnly, latest, older) in cases {
            let started = expectation(description: "First read waiting for \(path)")
            SourceStatusReplies.pending.withLock { $0 = .init(path: path, started: started) }
            defer { SourceStatusReplies.pending.withLock { $0 = .init() } }
            let earlier = Task {
                if settingsOnly { await store.reloadSettings() }
                else { _ = await store.reloadConnections() }
            }
            defer { earlier.cancel() }
            let result = await XCTWaiter.fulfillment(of: [started], timeout: 3)
            XCTAssertEqual(result, .completed)
            let held = try XCTUnwrap(SourceStatusReplies.pending.withLock { $0.request })
            await reload(store, sources: latest)
            SourceStatusReplies.accounts.withLock { $0 = OAuthStatusReplies.connected }
            held.answer(older)
            await earlier.value
            XCTAssertEqual(store.reportedConnection("email")?.connected, latest == connected)
            XCTAssertTrue(store.oauthProviders.isEmpty)
            store.askToDisconnect("email")
            XCTAssertEqual(store.pendingDisconnect?.id, latest == connected ? "email" : nil)
            store.cancelDisconnect()
        }
    }

    func testLosingStatusDismissesTheOpenDisconnectUntilRetryConfirmsItAgain() async {
        let store = makeStore()
        let connected = #"{"email":{"imap_connected":true},"oauth_accounts_listed":false}"#
        await reload(store, sources: connected)
        store.askToDisconnect("email")
        XCTAssertEqual(store.pendingDisconnect?.id, "email")
        await reload(store, sources: nil)
        XCTAssertNil(store.pendingDisconnect)
        await reload(store, sources: connected)
        XCTAssertNil(store.pendingDisconnect)
        store.askToDisconnect("email")
        XCTAssertEqual(store.pendingDisconnect?.id, "email")
    }

    func testOnlyIndividualSourceFlagsEnableActionsAndOtherRowsRemainAvailable() async throws {
        let store = makeStore()
        for (id, field) in [("email", "imap_connected"), ("calendar", "ics_connected")] {
            await reload(store, sources: nil)
            let unavailable = try render(id, in: store)
            for aggregate in [true, false] {
                await reload(store, sources: #"{"\#(id)":{"connected":\#(aggregate)},"documents":{"connected":true},"computer":{}}"#)
                XCTAssertEqual(Snapshot.difference(unavailable, try render(id, in: store)).ratio, 0, id)
                for unknown in [id, "computer"] {
                    store.askToDisconnect(unknown)
                    XCTAssertNil(store.pendingDisconnect, unknown)
                }
                store.askToDisconnect("documents")
                XCTAssertEqual(store.pendingDisconnect?.id, "documents")
                store.cancelDisconnect()
            }
            for reported in [false, true] {
                await reload(store, sources: #"{"\#(id)":{"connected":\#(!reported),"\#(field)":\#(reported)},"oauth_accounts_listed":false}"#)
                XCTAssertGreaterThan(Snapshot.difference(unavailable, try render(id, in: store)).ratio, 0, id)
                store.askToDisconnect(id)
                XCTAssertEqual(store.pendingDisconnect?.id, reported ? id : nil)
                store.cancelDisconnect()
            }
        }
    }

    func testSetupAndTourAgreeWhenOnlyAnAggregateConnectionIsReported() async {
        let suite = TestDefaults.makeNamed()
        defer { suite.defaults.removePersistentDomain(forName: suite.name) }
        let model = AppModel(client: makeClient(), preferences: DisplayPreferences(defaults: suite.defaults), userFirstName: "Sam")
        let tour = FeatureTour(model: model)
        for (source, flag, label) in [
            ("email", "imap_connected", "App password mailbox"),
            ("calendar", "ics_connected", "Calendar link"),
        ] {
            await reload(model.settings, sources: #"{"\#(source)":{"connected":true}}"#)
            XCTAssertTrue(model.openNextSteps.contains(.sources), source)
            XCTAssertTrue(tour.page(.accounts).readings.contains(TourReading(label, nil)))
            await reload(model.settings, sources: #"{"\#(source)":{"connected":true,"\#(flag)":true}}"#)
            XCTAssertFalse(model.openNextSteps.contains(.sources), source)
            XCTAssertTrue(tour.page(.accounts).readings.contains(TourReading(label, "Connected")))
            await reload(model.settings, sources: #"{"\#(source)":{"connected":true,"\#(flag)":false}}"#)
            XCTAssertTrue(model.openNextSteps.contains(.sources), source)
            XCTAssertTrue(tour.page(.accounts).readings.contains(TourReading(label, "Not connected")))
        }
    }

    func testConnectionsDistinguishOneSystemProfileFromAFileScanAfterRetry() async throws {
        let store = makeStore()
        let scope = #"{"calendar":{"ics_connected":false},"email":{"imap_connected":false},"calendar_local":{"connected":true,"indexed":12},"mail_local":{"connected":true,"indexed":42},"documents":{"connected":true,"folders":["Samples"],"indexed":20485,"left_out":3,"scan":"incomplete"},"computer":{"connected":true,"indexed":1}}"#
        await reload(store, sources: nil)
        let missing = try capture(store, name: "sources-unavailable")
        await reload(store, sources: scope, accounts: OAuthStatusReplies.connected)
        XCTAssertTrue(OAuthProviderID.allCases.allSatisfy { store.hasOAuthStatus($0) })
        let rows = try XCTUnwrap(store.settings?.connections)
        XCTAssertEqual(rows.first { $0.id == "computer" }?.detail, "1 system profile saved")
        let files = try XCTUnwrap(rows.first { $0.id == "documents" }?.detail)
        XCTAssertTrue(files.contains("3 left out"))
        XCTAssertTrue(files.contains("Incomplete scan"))
        XCTAssertNotEqual(missing, try capture(store, name: "sources-restored"))
    }

    private func capture(_ store: SettingsStore, name: String) throws -> Data {
        let theme = HeronTheme.resolve(theme: .dusk, accent: .system, isDark: true)
        let page = ConnectionsPanel(store: store).padding(20)
            .environment(\.colorScheme, .dark)
            .environment(\.heronTheme, theme)
            .environment(\.heronSnapshotMode, true)
            .frame(width: 710, alignment: .topLeading)
            .fixedSize(horizontal: false, vertical: true).background(theme.surface)
        let height = NSHostingView(rootView: page).fittingSize.height.rounded(.up)
        XCTAssertGreaterThan(height, 260)
        let image = try Snapshot.renderHosted(page, size: CGSize(width: 710, height: height), dark: true)
        let data = try Snapshot.pngData(image)
        if let output = ProcessInfo.processInfo.environment["HERON_PROOF_DIR"], !output.isEmpty {
            let directory = URL(fileURLWithPath: output, isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: directory.appendingPathComponent("search-\(name).png"))
        }
        return data
    }
}
