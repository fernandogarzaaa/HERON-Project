import XCTest
import os
import HeronCore
@testable import HeronUI

final class OAuthStatusReplies: URLProtocol, @unchecked Sendable {
    static let connected = #"""
    {"providers":[
      {"provider":"google","client_configured":true,"read_only":true,"connected":true,
       "max_accounts":5,"upgrade_pending":false,"accounts":[{"id":"one","connected":true,"needs_sign_in":false}]},
      {"provider":"microsoft","client_configured":true,"read_only":true,"connected":false,
       "max_accounts":5,"upgrade_pending":false,"accounts":[]}]}
    """#
    static let providers = OSAllocatedUnfairLock(initialState: String?.none)
    static let writes = OSAllocatedUnfairLock(initialState: [String]())
    static let syncReply = OSAllocatedUnfairLock(initialState: String?.none)
    static let holdNext = OSAllocatedUnfairLock(initialState: false)
    static let held = OSAllocatedUnfairLock(initialState: OAuthStatusReplies?.none)

    @MainActor static func makeClient(in test: XCTestCase) -> CoreClient {
        providers.withLock { $0 = connected }
        writes.withLock { $0 = [] }
        syncReply.withLock { $0 = nil }
        holdNext.withLock { $0 = false }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [OAuthStatusReplies.self]
        let session = URLSession(configuration: config)
        test.addTeardownBlock { session.invalidateAndCancel() }
        return CoreClient(endpoint: .init(port: 9, token: "fixture", backgroundOwner: true, version: "test"), session: session)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        guard let url = request.url else { return }
        if request.httpMethod != "GET" { Self.writes.withLock { $0.append(url.path) } }
        switch url.path {
        case "/api/settings":
            answer(#"{"workspace":"Desk","mode":"ask","rule_notices":[],"allow_unattended_subscription":false}"#)
        case "/api/sources":
            answer(#"{"calendar":{"ics_connected":false},"email":{"imap_connected":false},"calendar_local":{"connected":false},"mail_local":{"connected":false},"documents":{"connected":false},"computer":{"connected":false}}"#)
        case "/api/oauth/google/accounts/one/sync":
            answer(Self.syncReply.withLock { $0 })
        case "/api/oauth":
            if Self.holdNext.withLock({ value in defer { value = false }; return value }) {
                Self.held.withLock { $0 = self }
                return
            }
            answer(Self.providers.withLock { $0 })
        default:
            answer(nil)
        }
    }

    func answer(_ body: String?) {
        guard let url = request.url else { return }
        let response = HTTPURLResponse(url: url, statusCode: body == nil ? 503 : 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data((body ?? "{}").utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

private final class MailStatusReplies: URLProtocol, @unchecked Sendable {
    static let initial = OSAllocatedUnfairLock(initialState: true)
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else { return }
        let json: String
        switch (request.httpMethod, url.path) {
        case ("GET", "/api/oauth") where Self.initial.withLock({ first in
            defer { first = false }
            return first
        }):
            json = #"""
            {"providers":[{"provider":"google","client_configured":true,"read_only":true,"connected":true,
              "max_accounts":5,"upgrade_pending":false,"accounts":[
                {"id":"one","connected":true,"needs_sign_in":false,"mail_progress":"Earlier check"},
                {"id":"two","connected":true,"needs_sign_in":false,"mail_progress":"Second inbox"}]}]}
            """#
        case ("POST", "/api/oauth/google/accounts/one/sync"):
            json = #"{"mail_current":false,"emails":null,"events":0}"#
        case ("DELETE", "/api/oauth/google/accounts/one"):
            json = #"{"removed_items":1,"removed_memories":0}"#
        default:
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(json.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

/// Settings › Connections with several accounts per provider (heron-multi-account.md §5, §5a, §8, §10), against the
/// `PreviewCoreClient` stub. An extension of `ScreenStoreTests` so it shares its helpers (`makeClient`, `signInStore`, `Opened`).
extension ScreenStoreTests {
    /// Lets a test look at the store, or act on the core, each time the store goes to sleep between two polls.
    private final class SleepProbe: @unchecked Sendable {
        var store: SettingsStore?
        var key = ""
        var sleeps = 0
        var spinning: [Bool] = []
        var expire: (@Sendable () -> Void)?
    }

    private func googleID(_ address: String) -> String { PreviewCoreClient.accountID(.google, address: address) }

    private func googleKey(_ address: String) -> String { OAuthProviderID.google.accountKey(googleID(address)) }

    /// The personal and the work Gmail, both connected, as a core that already holds them lists them.
    private func seedTwoGoogleAccounts(_ client: PreviewCoreClient) {
        client.seedOAuthAccounts(.google, [
            OAuthAccount(id: googleID("sam@gmail.com"), label: "sam@gmail.com", connected: true, needsSignIn: false),
            OAuthAccount(id: googleID("sam@northwind.example"), label: "sam@northwind.example", connected: true, needsSignIn: false),
        ])
    }

    func testFailedStatusCheckAfterSyncWithdrawsBadgesAndRefreshUntilRetry() async throws {
        for syncSucceeded in [false, true] {
            let suite = TestDefaults.makeNamed()
            defer { suite.defaults.removePersistentDomain(forName: suite.name) }
            let model = AppModel(client: OAuthStatusReplies.makeClient(in: self),
                                 preferences: DisplayPreferences(defaults: suite.defaults), userFirstName: "Sam")
            let store = model.settings
            let tour = FeatureTour(model: model)
            await store.reloadConnections()
            let account = try XCTUnwrap(store.accounts(.google).first)
            let key = OAuthProviderID.google.accountKey(account.id)
            XCTAssertTrue(tour.page(.accounts).readings.contains(TourReading("Google", "Connected")))
            store.askToDisconnect(account, of: .google)
            XCTAssertNotNil(store.pendingDisconnect)

            OAuthStatusReplies.syncReply.withLock { $0 = syncSucceeded ? "{}" : nil }
            OAuthStatusReplies.providers.withLock { $0 = nil }
            await store.refreshAccount(account, of: .google)
            XCTAssertTrue(store.oauthProviders.isEmpty)
            XCTAssertTrue(tour.page(.accounts).readings.contains(TourReading("Google", nil)))
            XCTAssertNil(store.pendingDisconnect)
            XCTAssertNotNil(store.sourceErrors[key])
            await store.refreshAccount(account, of: .google)
            XCTAssertEqual(OAuthStatusReplies.writes.withLock { $0 }, ["/api/oauth/google/accounts/one/sync"])
            if !syncSucceeded {
                store.askToDisconnect(account, of: .google)
                XCTAssertNil(store.pendingDisconnect)
            }

            OAuthStatusReplies.providers.withLock { $0 = OAuthStatusReplies.connected }
            await store.reloadConnections()
            XCTAssertTrue(tour.page(.accounts).readings.contains(TourReading("Google", "Connected")))
            XCTAssertNil(store.pendingDisconnect)
            if syncSucceeded { XCTAssertNil(store.sourceErrors[key]) }
            OAuthStatusReplies.syncReply.withLock { $0 = "{}" }
            await store.refreshAccount(account, of: .google)
            XCTAssertNil(store.sourceErrors[key])
            XCTAssertEqual(OAuthStatusReplies.writes.withLock { $0.count }, 2)
        }
    }

    func testFailedSyncAndRemovalStayVisibleWhenAccountStatusIsUnavailable() async throws {
        for removing in [false, true] {
            let store = SettingsStore(client: OAuthStatusReplies.makeClient(in: self))
            OAuthStatusReplies.providers.withLock { $0 = nil }
            await store.reloadConnections()
            let plain = try Snapshot.render(ProviderSection(provider: .google, store: store), width: 680, height: 0)
            OAuthStatusReplies.providers.withLock { $0 = OAuthStatusReplies.connected }
            await store.reloadConnections()
            let account = try XCTUnwrap(store.accounts(.google).first)
            OAuthStatusReplies.providers.withLock { $0 = nil }
            OAuthStatusReplies.syncReply.withLock { $0 = removing ? "{}" : nil }
            await store.refreshAccount(account, of: .google)
            if removing {
                store.askToDisconnect(account, of: .google)
                XCTAssertNotNil(store.pendingDisconnect)
                await store.confirmDisconnect()
                XCTAssertEqual(OAuthStatusReplies.writes.withLock { $0.last }, "/api/oauth/google/accounts/one")
            }
            XCTAssertTrue(store.oauthProviders.isEmpty)
            XCTAssertNil(store.pendingDisconnect)
            let failure = try Snapshot.render(ProviderSection(provider: .google, store: store), width: 680, height: 0)
            XCTAssertGreaterThan(Snapshot.difference(plain, failure).ratio, 0)
            let other = try Snapshot.render(ProviderSection(provider: .microsoft, store: store), width: 680, height: 0)
            OAuthStatusReplies.providers.withLock { $0 = OAuthStatusReplies.connected }
            await store.reloadConnections()
            OAuthStatusReplies.syncReply.withLock { $0 = "{}" }
            await store.refreshAccount(account, of: .google)
            OAuthStatusReplies.providers.withLock { $0 = nil }
            await store.reloadConnections()
            let restored = try Snapshot.render(ProviderSection(provider: .google, store: store), width: 680, height: 0)
            XCTAssertEqual(Snapshot.difference(plain, restored).ratio, 0)
            let unchanged = try Snapshot.render(ProviderSection(provider: .microsoft, store: store), width: 680, height: 0)
            XCTAssertEqual(Snapshot.difference(other, unchanged).ratio, 0)
        }
    }

    func testFailedOAuthReloadWithdrawsActionsAndRetryRestoresKnownAccounts() async throws {
        let store = SettingsStore(client: OAuthStatusReplies.makeClient(in: self))
        await store.reloadConnections()
        let account = try XCTUnwrap(store.accounts(.google).first)
        let signedOut = try Snapshot.render(ProviderSection(provider: .microsoft, store: store), width: 680, height: 0)
        store.askToDisconnect(account, of: .google)
        XCTAssertNotNil(store.pendingDisconnect)

        OAuthStatusReplies.providers.withLock { $0 = nil }
        await store.reloadConnections()
        XCTAssertTrue(store.oauthProviders.isEmpty)
        XCTAssertNil(store.pendingDisconnect)
        XCTAssertEqual(store.settings?.workspace, "Desk")
        let unavailable = try Snapshot.render(ProviderSection(provider: .microsoft, store: store), width: 680, height: 0)
        XCTAssertGreaterThan(Snapshot.difference(signedOut, unavailable).ratio, 0)
        store.askToDisconnect(account, of: .google)
        XCTAssertNil(store.pendingDisconnect)
        await store.confirmDisconnect()
        await store.refreshAccount(account, of: .google)
        await store.beginSignIn(.microsoft) { _ in XCTFail("Unexpected browser"); return false }.value
        XCTAssertTrue(OAuthStatusReplies.writes.withLock { $0.isEmpty })

        OAuthStatusReplies.providers.withLock { $0 = OAuthStatusReplies.connected }
        await store.reloadConnections()
        XCTAssertEqual(store.oauthProviders.count, 2)
        XCTAssertNil(store.pendingDisconnect)
        store.askToDisconnect(account, of: .google)
        XCTAssertEqual(store.pendingDisconnect, .account(.google, account))
    }

    func testMissingOAuthProviderWithdrawsOnlyItsOwnControls() async throws {
        let store = SettingsStore(client: OAuthStatusReplies.makeClient(in: self))
        await store.reloadConnections()
        let account = try XCTUnwrap(store.accounts(.google).first)
        store.askToDisconnect(account, of: .google)
        OAuthStatusReplies.providers.withLock {
            $0 = #"{"providers":[{"provider":"microsoft","client_configured":true,"read_only":true,"connected":false,"max_accounts":5,"upgrade_pending":false,"accounts":[]}]}"#
        }
        await store.reloadConnections()
        XCTAssertNil(store.pendingDisconnect)
        await store.confirmDisconnect()
        await store.beginSignIn(.google) { _ in XCTFail("Unexpected browser"); return false }.value
        XCTAssertTrue(OAuthStatusReplies.writes.withLock { $0.isEmpty })
        await store.beginSignIn(.microsoft) { _ in false }.value
        XCTAssertEqual(OAuthStatusReplies.writes.withLock { $0.count }, 1)
    }

    func testOlderOAuthReplyCannotUndoANewerRetryOrFailure() async throws {
        let store = SettingsStore(client: OAuthStatusReplies.makeClient(in: self))
        for latest in [nil, OAuthStatusReplies.connected] as [String?] {
            OAuthStatusReplies.holdNext.withLock { $0 = true }
            let earlier = Task { await store.reloadConnections() }
            defer { earlier.cancel() }
            for _ in 0..<20_000 where OAuthStatusReplies.held.withLock({ $0 == nil }) { await Task.yield() }
            let pending = try XCTUnwrap(OAuthStatusReplies.held.withLock { value in
                defer { value = nil }
                return value
            })
            OAuthStatusReplies.providers.withLock { $0 = latest }
            await store.reloadConnections()
            pending.answer(latest == nil ? OAuthStatusReplies.connected : nil)
            _ = await earlier.value
            XCTAssertEqual(store.oauthProviders.map(\.provider), latest == nil ? [] : [.google, .microsoft])
        }
    }

    func testMailResumeRefreshUsesOnlyTheSelectedSignedInAccount() async throws {
        let client = try await makeClient()
        let one = OAuthAccount(id: googleID("one@example.com"))
        let two = OAuthAccount(id: googleID("two@example.com"), connected: false, needsSignIn: true)
        client.seedOAuthAccounts(.google, [one, two])
        let store = await signInStore(client)
        await store.refreshAccount(two, of: .google)
        XCTAssertEqual(store.accounts(.google), [one, two])
        await store.refreshAccount(one, of: .google)
        XCTAssertEqual(store.accounts(.google).first?.mailProgress, "Preview only. No account was read.")
        XCTAssertEqual(store.accounts(.google).last, two)
        XCTAssertTrue(store.syncingAccounts.isEmpty)
        XCTAssertTrue(client.oauthStartRequests.isEmpty)
    }

    func testMailResumeDoesNotKeepOldProgressOrDisconnectedRowsWhenStatusIsOffline() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MailStatusReplies.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        MailStatusReplies.initial.withLock { $0 = true }
        let client = CoreClient(endpoint: .init(port: 9, token: "test", backgroundOwner: true, version: "test"), session: session)
        let store = SettingsStore(client: client)
        await store.reloadConnections()
        let account = try XCTUnwrap(store.accounts(.google).first)
        XCTAssertEqual(account.mailProgress, "Earlier check")
        await store.refreshAccount(account, of: .google)
        XCTAssertEqual(store.accounts(.google).map(\.id), ["one", "two"])
        XCTAssertNil(store.accounts(.google).first?.mailProgress)
        XCTAssertNotNil(store.sourceErrors[OAuthProviderID.google.accountKey(account.id)])
        store.askToDisconnect(account, of: .google)
        await store.confirmDisconnect()
        XCTAssertEqual(store.accounts(.google).map(\.id), ["two"])
        XCTAssertEqual(store.accounts(.google).first?.mailProgress, "Second inbox")
        XCTAssertTrue(store.provider(.google).connected)
    }

    func testSignInOpensTheConsentPagePollsUntilAddedThenFollowsTheFirstRead() async throws {
        let client = try await makeClient()
        client.completeSignIn(afterPolls: 3, address: "sam@gmail.com")
        let store = await signInStore(client)
        XCTAssertTrue(store.accounts(.google).isEmpty)
        XCTAssertFalse(store.provider(.google).connected)
        let opened = Opened()
        await store.beginSignIn(.google) { opened.urls.append($0); return opened.canOpen }.value
        XCTAssertEqual(opened.urls, [URL(string: "https://accounts.example.com/consent?provider=google")!], "the consent page went to the system browser")
        XCTAssertEqual(store.accounts(.google).map(\.label), ["sam@gmail.com"])
        XCTAssertTrue(store.provider(.google).connected)
        XCTAssertEqual(client.oauthStartRequests, [OAuthStartRequest(provider: .google, accountID: nil)])
        XCTAssertNil(store.signingIn)
        XCTAssertTrue(store.syncingAccounts.isEmpty, "the first read is over")
        XCTAssertNil(store.sourceErrors["google"])
        XCTAssertNil(store.sourceErrors[googleKey("sam@gmail.com")])
        XCTAssertTrue(store.provider(.microsoft).accounts.isEmpty, "one provider's sign-in doesn't touch the other")
    }

    func testTheSpinnerRunsUntilTheFirstReadEnds() async throws {
        let client = try await makeClient()
        client.completeSignIn(afterPolls: 1, address: "sam@gmail.com")
        let probe = SleepProbe()
        probe.key = googleKey("sam@gmail.com")
        let store = SettingsStore(client: client, localCalendar: FakeCalendar(), sleep: { _ in
            await MainActor.run { probe.spinning.append(probe.store?.syncingAccounts.contains(probe.key) ?? false) }
            await Task.yield()
        })
        probe.store = store
        await store.load()
        await store.beginSignIn(.google) { _ in true }.value
        // One sleep before the sign-in ends, one while the account's first read is running; then the core says it is done.
        XCTAssertEqual(probe.spinning, [false, true])
        XCTAssertTrue(store.syncingAccounts.isEmpty)
        XCTAssertEqual(client.oauthStartRequests.count, 1, "the app starts the sign-in once and never asks the core to sync")
    }

    func testAnExpiredSignInRecordStopsTheSpinnerAndReloads() async throws {
        let client = try await makeClient()
        client.completeSignIn(afterPolls: 1, address: "sam@gmail.com")
        let probe = SleepProbe()
        probe.expire = { client.expireSignIns() }
        let store = SettingsStore(client: client, localCalendar: FakeCalendar(), sleep: { _ in
            await MainActor.run {
                probe.sleeps += 1
                // The second sleep is the first read's: the core forgets the sign-in while it is still `running`.
                if probe.sleeps == 2 { probe.expire?() }
            }
            await Task.yield()
        })
        await store.load()
        await store.beginSignIn(.google) { _ in true }.value
        XCTAssertTrue(store.syncingAccounts.isEmpty, "the spinner stopped")
        XCTAssertEqual(store.accounts(.google).map(\.label), ["sam@gmail.com"], "Settings was read again")
        XCTAssertNil(store.sourceErrors[googleKey("sam@gmail.com")])
        XCTAssertNil(store.sourceErrors["google"])
    }

    func testAddsASecondGoogleAccount() async throws {
        let client = try await makeClient()
        client.seedOAuthAccounts(.google, [OAuthAccount(id: googleID("sam@gmail.com"), label: "sam@gmail.com")])
        client.completeSignIn(afterPolls: 2, address: "sam@northwind.example")
        let store = await signInStore(client)
        XCTAssertEqual(store.accounts(.google).count, 1)
        await store.beginSignIn(.google) { _ in true }.value
        XCTAssertEqual(store.accounts(.google).map(\.label), ["sam@gmail.com", "sam@northwind.example"], "a second row, beside the first")
        XCTAssertEqual(client.oauthStartRequests, [OAuthStartRequest(provider: .google, accountID: nil)], "Add names no account")
        XCTAssertTrue(store.accountNotices.isEmpty, "a new account isn't a renewal")
        XCTAssertNil(store.sourceErrors["google"])
        XCTAssertTrue(store.syncingAccounts.isEmpty)
        XCTAssertFalse(store.isAtCap(.google))
        XCTAssertTrue(store.accounts(.google).allSatisfy { $0.connected && !$0.needsSignIn })
    }

    func testAddingAListedAccountShowsRenewed() async throws {
        let client = try await makeClient()
        client.seedOAuthAccounts(.google, [OAuthAccount(id: googleID("sam@gmail.com"), label: "sam@gmail.com")])
        client.completeSignIn(afterPolls: 1, address: "sam@gmail.com", outcome: .renewed)
        let store = await signInStore(client)
        await store.beginSignIn(.google) { _ in true }.value
        XCTAssertEqual(store.accounts(.google).count, 1, "no new row")
        XCTAssertEqual(store.accountNotices[googleKey("sam@gmail.com")], "sam@gmail.com is already in Heron. Heron renewed its sign-in.")
        XCTAssertEqual(store.accountNotices[googleKey("sam@gmail.com")], SourceCopy.alreadyInHeron("sam@gmail.com"))
        XCTAssertNil(store.sourceErrors["google"], "a renewal isn't an error")
        XCTAssertTrue(store.syncingAccounts.isEmpty, "both renewals follow the first read")
    }

    func testDisconnectRemovesOnlyThatAccount() async throws {
        let client = try await makeClient()
        seedTwoGoogleAccounts(client)
        let store = await signInStore(client)
        let personal = store.accounts(.google)[0]
        let work = store.accounts(.google)[1]
        store.askToDisconnect(work, of: .google)
        XCTAssertEqual(store.pendingDisconnect, .account(.google, work))
        XCTAssertEqual(store.pendingDisconnect?.id, googleKey("sam@northwind.example"))
        let sentence = SourceCopy.forgetSentence(try XCTUnwrap(store.pendingDisconnect))
        XCTAssertTrue(sentence.contains("sign out of sam@northwind.example"), "the sheet names the address")
        XCTAssertTrue(sentence.contains("Your other Google accounts stay connected."))
        XCTAssertTrue(client.oauthDisconnects.isEmpty, "asking changes nothing")
        XCTAssertEqual(store.accounts(.google).count, 2)
        await store.confirmDisconnect()
        XCTAssertNil(store.pendingDisconnect)
        XCTAssertEqual(client.oauthDisconnects, [OAuthDisconnectRequest(provider: .google, accountID: work.id)])
        XCTAssertEqual(store.accounts(.google), [personal], "the personal account is untouched")
        XCTAssertTrue(store.provider(.google).connected)
        XCTAssertFalse(store.isBusy(source: googleKey("sam@northwind.example")))

        // A source row still goes to `disconnectSource`, not to an account route.
        store.askToDisconnect("email")
        XCTAssertNil(store.pendingDisconnect, "The server keeps the mailbox while another provider account is listed")
        await store.confirmDisconnect()
        XCTAssertEqual(store.accounts(.google), [personal])
        XCTAssertEqual(client.oauthDisconnects.count, 1)
        XCTAssertEqual(store.settings?.connections.first { $0.id == "email" }?.connected, true)

        client.seedOAuthAccounts(.google, [])
        await store.reloadConnections()
        XCTAssertTrue(store.accounts(.google).isEmpty)
        store.askToDisconnect("email")
        guard case .source(let row)? = store.pendingDisconnect else { return XCTFail("a source row asked to disconnect") }
        XCTAssertEqual(row.id, "email")
        await store.confirmDisconnect()
        XCTAssertEqual(client.oauthDisconnects.count, 1, "no account was disconnected for a source")
        XCTAssertEqual(store.settings?.connections.first { $0.id == "email" }?.connected, false)

        // An account the core doesn't list has nothing to disconnect.
        store.askToDisconnect(work, of: .google)
        XCTAssertNil(store.pendingDisconnect)
    }

    func testASignedOutAccountCanBeDisconnectedToo() async throws {
        let client = try await makeClient()
        let signedOut = OAuthAccount(id: googleID("sam@gmail.com"), label: "sam@gmail.com", connected: false, needsSignIn: true)
        client.seedOAuthAccounts(.google, [signedOut])
        let store = await signInStore(client)
        XCTAssertFalse(store.provider(.google).connected, "no account is connected")
        store.askToDisconnect(signedOut, of: .google)
        XCTAssertEqual(store.pendingDisconnect, .account(.google, signedOut))
        await store.confirmDisconnect()
        XCTAssertTrue(store.accounts(.google).isEmpty)
    }

    func testAFailedAccountDisconnectSaysWhyOnThatRow() async throws {
        let client = try await makeClient()
        seedTwoGoogleAccounts(client)
        let store = await signInStore(client)
        let personal = store.accounts(.google)[0]
        let work = store.accounts(.google)[1]
        // The core no longer lists the work account: the preview answers "not found", as the real route does.
        client.seedOAuthAccounts(.google, [personal])
        store.askToDisconnect(work, of: .google)
        await store.confirmDisconnect()
        XCTAssertEqual(store.sourceErrors[googleKey("sam@northwind.example")], "That item no longer exists.")
        XCTAssertNil(store.sourceErrors["google"], "the provider's own line is untouched")
        XCTAssertEqual(store.accounts(.google), [personal], "the page was read again")
    }

    func testFailedSignInShowsTheCoreMessage() async throws {
        let message = "Your organisation's Google admin doesn't allow Heron. An admin can mark Heron as trusted in the Google Admin console, under Security › Access and data control › API controls."
        let client = try await makeClient()
        client.seedOAuthAccounts(.google, [OAuthAccount(id: googleID("sam@gmail.com"), label: "sam@gmail.com")])
        client.completeSignIn(afterPolls: 2, address: "sam@northwind.example", outcome: .failed(message))
        let store = await signInStore(client)
        await store.beginSignIn(.google) { _ in true }.value
        XCTAssertEqual(store.sourceErrors["google"], message, "the core's own words, in that provider's error line")
        XCTAssertNil(store.signingIn)
        XCTAssertEqual(store.accounts(.google).count, 1, "no account was added")
        XCTAssertTrue(store.syncingAccounts.isEmpty)
        XCTAssertNil(store.sourceErrors["microsoft"])
        // The next sign-in clears the line.
        client.completeSignIn(afterPolls: 1, address: "sam@northwind.example")
        await store.beginSignIn(.google) { _ in true }.value
        XCTAssertNil(store.sourceErrors["google"])
        XCTAssertEqual(store.accounts(.google).count, 2)
    }

    func testFailedFirstSyncShowsTheMessage() async throws {
        let client = try await makeClient()
        client.completeSignIn(afterPolls: 1, address: "sam@gmail.com")
        client.failNextFirstSync(with: .failed("Google answered HTTP 403."))
        let store = await signInStore(client)
        await store.beginSignIn(.google) { _ in true }.value
        XCTAssertEqual(store.accounts(.google).first?.connected, true, "the sign-in itself worked")
        XCTAssertEqual(store.sourceErrors[googleKey("sam@gmail.com")],
                       "Signed in, but the first read failed (Google answered HTTP 403.). Heron will try again later.")
        XCTAssertEqual(store.sourceErrors[googleKey("sam@gmail.com")], SourceCopy.firstSyncFailed("Google answered HTTP 403."))
        XCTAssertNil(store.sourceErrors["google"], "the error is on the account's row")
        XCTAssertTrue(store.syncingAccounts.isEmpty)
    }

    func testCapDisablesAddAnotherAccount() async throws {
        let client = try await makeClient()
        let five = (1...5).map { OAuthAccount(id: googleID("a\($0)@example.com"), label: "a\($0)@example.com") }
        client.seedOAuthAccounts(.google, five)
        let store = await signInStore(client)
        XCTAssertEqual(store.provider(.google).maxAccounts, 5)
        XCTAssertTrue(store.isAtCap(.google), "the button is off")
        XCTAssertFalse(store.isAtCap(.microsoft), "the cap is per provider")
        XCTAssertEqual(SourceCopy.capSentence(.google, max: 5), "Heron can connect up to five Google accounts. Disconnect one to add another.")
        XCTAssertEqual(SourceCopy.addAnotherButton(.google), "Add another Google account")

        // A sixth account that arrives anyway (from the Slint app, say) is refused by the core, and the app says so.
        client.completeSignIn(afterPolls: 1, address: "sixth@example.com")
        await store.beginSignIn(.google) { _ in true }.value
        XCTAssertEqual(store.sourceErrors["google"], "Heron can connect up to five Google accounts. Disconnect one to add another.")
        XCTAssertEqual(store.accounts(.google).count, 5)

        // Disconnecting one gives the slot back.
        store.askToDisconnect(store.accounts(.google)[0], of: .google)
        await store.confirmDisconnect()
        XCTAssertFalse(store.isAtCap(.google))
    }

    func testSignInAgainSendsTheAccountID() async throws {
        let client = try await makeClient()
        let personal = OAuthAccount(id: googleID("sam@gmail.com"), label: "sam@gmail.com", connected: true, needsSignIn: false)
        let work = OAuthAccount(id: googleID("sam@northwind.example"), label: "sam@northwind.example", connected: false, needsSignIn: true)
        client.seedOAuthAccounts(.google, [personal, work])
        client.completeSignIn(afterPolls: 1, address: "sam@northwind.example", outcome: .renewed)
        let store = await signInStore(client)
        XCTAssertTrue(store.accounts(.google)[1].needsSignIn, "the row is signed out")
        await store.beginSignIn(.google, accountID: work.id) { _ in true }.value
        XCTAssertEqual(client.oauthStartRequests, [OAuthStartRequest(provider: .google, accountID: work.id)], "the account's ID, not an Add")
        XCTAssertEqual(store.accounts(.google).count, 2, "no new row")
        let renewed = store.accounts(.google)[1]
        XCTAssertEqual(renewed.id, work.id)
        XCTAssertTrue(renewed.connected)
        XCTAssertFalse(renewed.needsSignIn)
        XCTAssertEqual(store.accountNotices[googleKey("sam@northwind.example")], "Signed in again as sam@northwind.example. Nothing Heron read from it was lost.")
        XCTAssertEqual(store.accounts(.google)[0], personal, "the other account is untouched")
        XCTAssertTrue(store.syncingAccounts.isEmpty, "a renewal follows the first read too")

        // An account the core doesn't list is refused at start, and the message is on the provider's line.
        await store.beginSignIn(.google, accountID: "ffffffffffffffffffffffffffffffff") { _ in true }.value
        XCTAssertNotNil(store.sourceErrors["google"])
        XCTAssertNil(store.signingIn)
    }

    func testCancelStopsWaitingLocally() async throws {
        let client = try await makeClient()
        client.completeSignIn(afterPolls: nil)   // the user never finishes
        let store = SettingsStore(client: client, localCalendar: FakeCalendar(), sleep: { _ in try await Task.sleep(for: .seconds(60)) })
        await store.load()
        let task = store.beginSignIn(.google) { _ in true }
        for _ in 0..<20_000 where store.signingIn?.attempt == nil { await Task.yield() }
        let attempt = try XCTUnwrap(store.signingIn?.attempt, "the core's handle")
        XCTAssertEqual(store.signingIn?.provider, .google, "waiting for the browser")
        XCTAssertTrue(store.showsBlockedHint(.google), "the hint shows from the start of the wait")
        store.cancelSignIn()
        XCTAssertNil(store.signingIn)
        XCTAssertFalse(store.showsBlockedHint(.google))
        await task.value
        XCTAssertTrue(store.accounts(.google).isEmpty)
        XCTAssertNil(store.sourceErrors["google"], "cancelling is not an error")
        // Cancel is local: the core's record is left to expire, and nothing was started again or disconnected.
        let record = try await client.signInStatus(attempt: attempt)
        XCTAssertEqual(record.status, .waiting)
        XCTAssertEqual(client.oauthStartRequests.count, 1)
        XCTAssertTrue(client.oauthDisconnects.isEmpty)
    }

    func testSignInThatIsNotFinishedInTimeSaysSoAndStopsWaiting() async throws {
        let client = try await makeClient()
        client.completeSignIn(afterPolls: nil)
        let store = await signInStore(client)
        store.pollInterval = .seconds(2)
        store.signInTimeout = .seconds(10)
        await store.beginSignIn(.microsoft) { _ in true }.value
        XCTAssertEqual(store.sourceErrors["microsoft"], SourceCopy.signInTimedOut)
        XCTAssertNil(store.signingIn)
        XCTAssertTrue(store.showsBlockedHint(.microsoft), "the hint stays with the timeout text")
        XCTAssertFalse(store.showsBlockedHint(.google))
    }

    func testAnExpiredSignInReadsAsTheTimeout() async throws {
        let client = try await makeClient()
        client.completeSignIn(afterPolls: 5, address: "sam@gmail.com")
        let probe = SleepProbe()
        probe.expire = { client.expireSignIns() }
        let store = SettingsStore(client: client, localCalendar: FakeCalendar(), sleep: { _ in
            await MainActor.run {
                probe.sleeps += 1
                if probe.sleeps == 2 { probe.expire?() }
            }
            await Task.yield()
        })
        await store.load()
        await store.beginSignIn(.google) { _ in true }.value
        XCTAssertEqual(store.sourceErrors["google"], SourceCopy.signInTimedOut)
        XCTAssertNil(store.signingIn)
    }

    func testAProviderThisBuildCannotSignInToIsOffAndNeverStartsASignIn() async throws {
        let client = try await makeClient()
        client.setOAuthConfigured(.google, false)
        let store = await signInStore(client)
        XCTAssertFalse(store.provider(.google).clientConfigured)
        XCTAssertTrue(store.provider(.microsoft).clientConfigured, "the other provider is unaffected")
        let opened = Opened()
        await store.beginSignIn(.google) { opened.urls.append($0); return true }.value
        XCTAssertTrue(opened.urls.isEmpty, "nothing opens")
        XCTAssertEqual(store.sourceErrors["google"], SourceCopy.signInNotSetUp(.google))
        XCTAssertNil(store.signingIn)
        XCTAssertTrue(client.oauthStartRequests.isEmpty)
    }

    func testSettingUpAGoogleAppTurnsTheSignInOn() async throws {
        let client = try await makeClient()
        client.setOAuthConfigured(.google, false)
        let store = await signInStore(client)
        let refused = await store.setSignInApp(.google, ("me@example.com", "made-up"))
        XCTAssertFalse(refused)
        XCTAssertNotNil(store.sourceErrors[SettingsStore.signInAppKey(.google)])
        XCTAssertFalse(store.provider(.google).clientConfigured)
        let saved = await store.setSignInApp(.google, ("1-heron.apps.googleusercontent.com", "made-up"))
        XCTAssertTrue(saved)
        XCTAssertNil(store.sourceErrors[SettingsStore.signInAppKey(.google)])
        XCTAssertTrue(store.provider(.google).clientConfigured)
        XCTAssertEqual(store.provider(.google).ownClientID, "1-heron.apps.googleusercontent.com")
        let removed = await store.setSignInApp(.google, nil)
        XCTAssertTrue(removed)
        XCTAssertFalse(store.provider(.google).clientConfigured)
    }

    func testSettingUpAMicrosoftAppNeedsOnlyItsID() async throws {
        let client = try await makeClient()
        client.setOAuthConfigured(.microsoft, false)
        let store = await signInStore(client)
        let saved = await store.setSignInApp(.microsoft, ("11111111-2222-4333-8444-555555555555", ""))
        XCTAssertTrue(saved)
        XCTAssertTrue(store.provider(.microsoft).clientConfigured)
        XCTAssertNil(store.provider(.google).ownClientID, "only the provider that was set up changes")
    }

    func testAProviderTheCoreDidNotListFallsBackToTryingIt() async throws {
        let client = try await makeClient()
        let store = SettingsStore(client: client)
        // Not loaded yet: nothing is listed.
        let status = store.provider(.google)
        XCTAssertTrue(status.accounts.isEmpty)
        XCTAssertTrue(status.clientConfigured)
        XCTAssertEqual(status.maxAccounts, 5)
        XCTAssertFalse(status.upgradePending)
        XCTAssertFalse(store.isAtCap(.google))
        XCTAssertEqual(store.accounts(.microsoft), [])
    }

    func testAFailedStartAndABrowserThatWontOpenShowAMessage() async throws {
        let client = try await makeClient()
        let store = await signInStore(client)
        client.failNextOAuthStart(with: .failed("Too many unfinished sign-ins. Try again later."))
        await store.beginSignIn(.google) { _ in true }.value
        XCTAssertEqual(store.sourceErrors["google"], "Too many unfinished sign-ins. Try again later.")
        await store.beginSignIn(.google) { _ in false }.value
        XCTAssertEqual(store.sourceErrors["google"], SourceCopy.browserWouldNotOpen)
        XCTAssertNil(store.signingIn)
    }

    func testUpgradePendingShowsTheNotice() async throws {
        let client = try await makeClient()
        client.setUpgradePending(.google, true)
        client.seedOAuthAccounts(.google, [OAuthAccount(id: googleID("sam@gmail.com"), label: nil, connected: false, needsSignIn: true)])
        client.completeSignIn(afterPolls: 1, address: "sam@northwind.example")
        let store = await signInStore(client)
        XCTAssertTrue(store.provider(.google).upgradePending)
        XCTAssertFalse(store.provider(.microsoft).upgradePending, "only the provider that is still upgrading")
        XCTAssertEqual(SourceCopy.upgradePending(.google),
                       "Heron couldn't finish upgrading your Google account. It will try again the next time Heron starts.")
        // The unlabelled account is named by its provider.
        XCTAssertEqual(SourceCopy.accountName(store.accounts(.google)[0], of: .google), "Google account")
        // Adding other accounts works, and doesn't finish the upgrade.
        await store.beginSignIn(.google) { _ in true }.value
        XCTAssertEqual(store.accounts(.google).count, 2)
        XCTAssertTrue(store.provider(.google).upgradePending)
        // The core finishes the upgrade on its next start: the notice goes.
        client.setUpgradePending(.google, false)
        await store.reloadConnections()
        XCTAssertFalse(store.provider(.google).upgradePending)
    }

    func testTheBlockedAccessHintNamesTheProviderAndHasHowToFixSteps() {
        XCTAssertEqual(SourceCopy.blockedHint(.google),
                       "If Google says access is blocked, this address may not be on Heron's test-user list yet, or your organisation may not allow Heron.")
        XCTAssertTrue(SourceCopy.blockedHint(.microsoft).hasPrefix("If Microsoft says"))
        XCTAssertEqual(SourceCopy.howToFixTitle, "How to fix this")
        XCTAssertFalse(SourceCopy.howToFixSteps(.google).isEmpty)
        XCTAssertFalse(SourceCopy.howToFixSteps(.microsoft).isEmpty)
        XCTAssertEqual(SourceCopy.signedOutSentence(.google),
                       "Google signed Heron out of this account. Sign in again so Heron can keep reading it. Nothing Heron learned from it is lost.")
    }
}
