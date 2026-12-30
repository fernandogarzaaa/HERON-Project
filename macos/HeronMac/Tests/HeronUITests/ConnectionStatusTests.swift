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
        var completedChanges: [String] = []
        var posts: [Data] = []
        var unexpectedDelete: XCTestExpectation?
        var settings: String?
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
            body = Self.pending.withLock { $0.settings } ?? #"{"workspace":"Desk","mode":"ask","rule_notices":[],"allow_unattended_subscription":false}"#
        case "/api/sources/mail_local", "/api/sources/calendar_local":
            if request.httpMethod == "POST" {
                var data = request.httpBody ?? Data()
                if let stream = request.httpBodyStream {
                    stream.open()
                    defer { stream.close() }
                    var buffer = [UInt8](repeating: 0, count: 4096)
                    while stream.hasBytesAvailable {
                        let count = stream.read(&buffer, maxLength: buffer.count)
                        guard count > 0 else { break }
                        data.append(buffer, count: count)
                    }
                }
                Self.pending.withLock { [data] state in state.posts.append(data) }
            }
            body = "{}"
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
        if body != nil, url.path.hasPrefix("/api/sources/"), let method = request.httpMethod {
            Self.pending.withLock { state in
                state.completedChanges.append(method)
                if method == "DELETE" { state.unexpectedDelete?.fulfill() }
            }
            Self.sources.withLock { $0 = #"{"\#(url.lastPathComponent)":{"connected":\#(method == "POST")}}"# }
        }
        let response = HTTPURLResponse(url: url, statusCode: body == nil ? 503 : 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data((body ?? "{}").utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

private actor PausedLocalReader: LocalMailAccess, LocalCalendarAccess {
    private var firstRead: (@Sendable () async -> Void)?

    init(_ firstRead: @escaping @Sendable () async -> Void) { self.firstRead = firstRead }

    nonisolated func isMailRunning() -> Bool { true }
    nonisolated func authorization() -> CalendarAuthorization { .granted }
    func requestAccess() async -> CalendarAuthorization { .granted }

    private func snapshotID() async -> String {
        guard let firstRead else { return "new" }
        self.firstRead = nil
        await firstRead()
        return "old"
    }

    func messages() async throws -> [LocalMailMessage] {
        [LocalMailMessage(id: await snapshotID(), date: 1_795_100_000)]
    }

    func events() async throws -> [LocalCalendarEvent] {
        [LocalCalendarEvent(uid: await snapshotID(), title: "Meeting", start: 1_795_100_000)]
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

    func testOnlyAutomaticMacRefreshesCarryTheConnectedSourceRevision() async throws {
        for id in ["mail_local", "calendar_local"] {
            SourceStatusReplies.pending.withLock { $0 = .init() }
            defer { SourceStatusReplies.pending.withLock { $0 = .init() } }
            let store = SettingsStore(client: makeClient(), localCalendar: FakeCalendar(), localMail: FakeMail(result: .success([])))
            await reload(store, sources: #"{"mail_local":{"connected":true,"refresh_revision":"mail-one"},"calendar_local":{"connected":true,"refresh_revision":"calendar-one"}}"#)
            if id == "mail_local" { await store.refreshLocalMailIfConnected() }
            else { await store.refreshLocalCalendarIfConnected() }
            await reload(store, sources: #"{"\#(id)":{"connected":false}}"#)
            if id == "mail_local" { _ = await store.connectLocalMail() }
            else { _ = await store.connectLocalCalendar() }
            let posts = SourceStatusReplies.pending.withLock { $0.posts }
            XCTAssertEqual(posts.count, 2, id)
            guard posts.count == 2 else { continue }
            let refresh = try XCTUnwrap(JSONSerialization.jsonObject(with: posts[0]) as? [String: Any])
            let manual = try XCTUnwrap(JSONSerialization.jsonObject(with: posts[1]) as? [String: Any])
            let payload = id == "mail_local" ? "messages" : "events"
            XCTAssertNotNil(refresh[payload])
            XCTAssertNotNil(manual[payload])
            XCTAssertEqual(refresh["refresh_revision"] as? String, id == "mail_local" ? "mail-one" : "calendar-one")
            XCTAssertNil(manual["refresh_revision"])
        }
    }

    func testLocalRevisionChangeDuringReadDiscardsTheOldSnapshotWithoutAnObservedDisconnect() async throws {
        for id in ["mail_local", "calendar_local"] {
            SourceStatusReplies.pending.withLock { $0 = .init() }
            defer { SourceStatusReplies.pending.withLock { $0 = .init() } }
            let started = expectation(description: "Reading \(id)")
            let (wait, release) = AsyncStream<Void>.makeStream()
            defer { release.finish() }
            let reader = PausedLocalReader {
                started.fulfill()
                for await _ in wait {}
            }
            let store = SettingsStore(client: makeClient(), localCalendar: reader, localMail: reader)
            await reload(store, sources: #"{"\#(id)":{"connected":true,"refresh_revision":"original"}}"#)
            let refresh = Task {
                if id == "mail_local" { await store.refreshLocalMailIfConnected() }
                else { await store.refreshLocalCalendarIfConnected() }
            }
            let waiting = await XCTWaiter.fulfillment(of: [started], timeout: 3)
            XCTAssertEqual(waiting, .completed)
            await reload(store, sources: #"{"\#(id)":{"connected":true,"refresh_revision":"replacement"}}"#)
            release.finish()
            await refresh.value
            XCTAssertTrue(SourceStatusReplies.pending.withLock { $0.posts.isEmpty }, id)
            if id == "mail_local" { await store.refreshLocalMailIfConnected() }
            else { await store.refreshLocalCalendarIfConnected() }
            let posts = SourceStatusReplies.pending.withLock { $0.posts }
            XCTAssertEqual(posts.count, 1)
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(posts.last)) as? [String: Any])
            XCTAssertEqual(body["refresh_revision"] as? String, "replacement")
        }
    }

    func testMalformedLocalRevisionCannotTurnARefreshIntoAConnect() async {
        let mail = FakeMail(result: .success([]))
        let store = SettingsStore(client: makeClient(), localCalendar: FakeCalendar(), localMail: mail)
        SourceStatusReplies.pending.withLock { $0 = .init() }
        defer { SourceStatusReplies.pending.withLock { $0 = .init() } }
        for value in ["null", "false", "12", "\"\""] {
            await reload(store, sources: #"{"mail_local":{"connected":true,"refresh_revision":\#(value)}}"#)
            await store.refreshLocalMailIfConnected()
        }
        XCTAssertTrue(SourceStatusReplies.pending.withLock { $0.posts.isEmpty })
        XCTAssertEqual(mail.calls, 0)
    }

    func testDisconnectDiscardsLateLocalCalendarAndMailReads() async throws {
        try await checkLateLocalReads(.disconnect)
    }

    func testReconnectingBeforeAnOldLocalReadReturnsKeepsTheNewSnapshot() async throws {
        try await checkLateLocalReads(.reconnect)
    }

    func testObservedDisconnectAndReconnectAlsoDiscardAnOldLocalRead() async throws {
        try await checkLateLocalReads(.reconnectElsewhere)
    }

    private enum WhileReading { case disconnect, reconnect, reconnectElsewhere }

    private func checkLateLocalReads(_ action: WhileReading) async throws {
        for initial in [SourceConnection.localCalendar(events: []), .localMail(messages: [])] {
            let id = initial.sourceID
            let client = PreviewCoreClient()
            try await client.connectSource(initial)
            let started = expectation(description: "Reading \(id)")
            let (wait, release) = AsyncStream<Void>.makeStream()
            defer { release.finish() }
            let reader = PausedLocalReader {
                started.fulfill()
                for await _ in wait {}
            }
            let store = SettingsStore(client: client, localCalendar: reader, localMail: reader)
            await store.reloadConnections()
            let refresh = Task {
                if id == "mail_local" { await store.refreshLocalMailIfConnected() }
                else { await store.refreshLocalCalendarIfConnected() }
            }
            let waiting = await XCTWaiter.fulfillment(of: [started], timeout: 3)
            XCTAssertEqual(waiting, .completed)
            if action == .reconnectElsewhere {
                try await client.disconnectSource(id: id)
                await store.reloadConnections()
                XCTAssertEqual(store.reportedConnection(id)?.connected, false)
                try await client.connectSource(initial)
                await store.reloadConnections()
            } else {
                store.askToDisconnect(id)
                XCTAssertEqual(store.pendingDisconnect?.id, id)
                let disconnected = expectation(description: "Disconnect without waiting on \(id)")
                let removal = Task {
                    await store.confirmDisconnect()
                    disconnected.fulfill()
                }
                let result = await XCTWaiter.fulfillment(of: [disconnected], timeout: 3)
                if result != .completed { release.finish() }
                XCTAssertEqual(result, .completed)
                await removal.value
                XCTAssertEqual(store.reportedConnection(id)?.connected, false)
                if action == .reconnect {
                    if id == "mail_local" { await store.connectLocalMail() }
                    else { await store.connectLocalCalendar() }
                }
            }
            let expected = client.sourceRequests
            XCTAssertEqual(expected.count, action == .disconnect ? 1 : 2)
            release.finish()
            await refresh.value
            XCTAssertEqual(client.sourceRequests, expected, id)
            XCTAssertEqual(store.reportedConnection(id)?.connected, action != .disconnect, id)
            XCTAssertFalse(store.isBusy(source: id))
            if action == .reconnect {
                if id == "mail_local" { await store.refreshLocalMailIfConnected() }
                else { await store.refreshLocalCalendarIfConnected() }
                XCTAssertEqual(client.sourceRequests.count, 3)
                XCTAssertEqual(client.sourceRequests.last, expected.last)
            }
        }
    }

    func testDisconnectFinishesAfterAnInFlightLocalSnapshotWrite() async throws {
        for id in ["mail_local", "calendar_local"] {
            let store = SettingsStore(client: makeClient(), localCalendar: FakeCalendar(), localMail: FakeMail(result: .success([])))
            await reload(store, sources: #"{"\#(id)":{"connected":true}}"#)
            let started = expectation(description: "Uploading \(id)")
            SourceStatusReplies.pending.withLock { $0 = .init(path: "/api/sources/\(id)", started: started) }
            defer { SourceStatusReplies.pending.withLock { $0 = .init() } }
            let refresh = Task {
                if id == "mail_local" { await store.refreshLocalMailIfConnected() }
                else { await store.refreshLocalCalendarIfConnected() }
            }
            defer { refresh.cancel() }
            let waiting = await XCTWaiter.fulfillment(of: [started], timeout: 3)
            XCTAssertEqual(waiting, .completed)
            let held = try XCTUnwrap(SourceStatusReplies.pending.withLock { $0.request })
            store.askToDisconnect(id)
            XCTAssertEqual(store.pendingDisconnect?.id, id)
            let early = expectation(description: "Disconnect must not finish before \(id) upload")
            early.isInverted = true
            SourceStatusReplies.pending.withLock { $0.unexpectedDelete = early }
            let removal = Task { await store.confirmDisconnect() }
            let ordering = await XCTWaiter.fulfillment(of: [early], timeout: 0.1)
            XCTAssertEqual(ordering, .completed)
            SourceStatusReplies.pending.withLock { $0.unexpectedDelete = nil }
            XCTAssertTrue(store.isBusy(source: id))
            held.answer("{}")
            await refresh.value
            await removal.value
            XCTAssertEqual(SourceStatusReplies.pending.withLock { $0.completedChanges }, ["POST", "DELETE"])
            XCTAssertEqual(store.reportedConnection(id)?.connected, false)
            XCTAssertFalse(store.isBusy(source: id))
        }
    }

    func testFailedSettingsReadCannotLeaveADeletedLocalSourceEligibleForRefresh() async throws {
        for id in ["mail_local", "calendar_local"] {
            let store = SettingsStore(client: makeClient(), localCalendar: FakeCalendar(), localMail: FakeMail(result: .success([])))
            await reload(store, sources: #"{"\#(id)":{"connected":true}}"#)
            store.askToDisconnect(id)
            let started = expectation(description: "Reading settings after deleting \(id)")
            SourceStatusReplies.pending.withLock { $0 = .init(path: "/api/settings", started: started, settings: "{}") }
            defer { SourceStatusReplies.pending.withLock { $0 = .init() } }
            let removal = Task { await store.confirmDisconnect() }
            defer { removal.cancel() }
            let waiting = await XCTWaiter.fulfillment(of: [started], timeout: 3)
            XCTAssertEqual(waiting, .completed)
            let held = try XCTUnwrap(SourceStatusReplies.pending.withLock { $0.request })
            await store.reloadSettings()
            held.answer(#"{"workspace":"Desk","mode":"ask","rule_notices":[],"allow_unattended_subscription":false}"#)
            await removal.value
            XCTAssertNotEqual(store.reportedConnection(id)?.connected, true)
            SourceStatusReplies.pending.withLock { $0.settings = nil }
            if id == "mail_local" { await store.refreshLocalMailIfConnected() }
            else { await store.refreshLocalCalendarIfConnected() }
            await store.reloadConnections()
            XCTAssertEqual(SourceStatusReplies.pending.withLock { $0.completedChanges }, ["DELETE"])
            XCTAssertEqual(store.reportedConnection(id)?.connected, false)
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

    func testLateSettingsReadCannotUndoANewerWorkFolderSave() async throws {
        let store = makeStore()
        await reload(store, sources: nil)
        let started = expectation(description: "Reading the old folder list")
        let fresh = #"{"workspace":"Desk","mode":"ask","rule_notices":[],"allow_unattended_subscription":false,"work_folders":["/Projects/Code"]}"#
        SourceStatusReplies.pending.withLock { $0 = .init(path: "/api/settings", started: started, settings: fresh) }
        defer { SourceStatusReplies.pending.withLock { $0 = .init() } }
        let old = Task { await store.reloadSettings() }
        defer { old.cancel() }
        let waiting = await XCTWaiter.fulfillment(of: [started], timeout: 3)
        XCTAssertEqual(waiting, .completed)
        let held = try XCTUnwrap(SourceStatusReplies.pending.withLock { $0.request })
        let added = await store.addWorkFolder("/Projects/Code")
        XCTAssertTrue(added)
        XCTAssertEqual(store.settings?.workFolders, ["/Projects/Code"])
        held.answer(#"{"workspace":"Desk","mode":"ask","rule_notices":[],"allow_unattended_subscription":false,"work_folders":[]}"#)
        await old.value
        XCTAssertEqual(store.settings?.workFolders, ["/Projects/Code"])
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
