import XCTest
@testable import HeronCore

/// Answers every request the client makes, so no port is opened. The body is read from `httpBodyStream`:
/// URLSession moves `httpBody` into a stream before the protocol sees the request.
final class StubProtocol: URLProtocol, @unchecked Sendable {
    struct Reply {
        var status = 200
        var headers: [String: String] = ["Content-Type": "application/json"]
        var body = Data()
        init(_ status: Int = 200, json: String = "{}", contentType: String = "application/json") {
            self.status = status
            self.headers = ["Content-Type": contentType]
            self.body = Data(json.utf8)
        }
    }

    struct Seen: Equatable {
        var method: String
        var path: String
        var query: String?
        var token: String?
        var contentType: String?
        var body: String?
        var timeout: TimeInterval = 0
    }

    nonisolated(unsafe) static var handler: (@Sendable (Seen) -> Reply)?
    nonisolated(unsafe) static var requests: [Seen] = []
    private static let lock = NSLock()

    static func reset(_ handler: @escaping @Sendable (Seen) -> Reply) {
        lock.withLock {
            self.handler = handler
            requests = []
        }
    }

    static var seen: [Seen] { lock.withLock { requests } }

    static func session() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubProtocol.self]
        return URLSession(configuration: configuration)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        var body: Data?
        if let stream = request.httpBodyStream {
            stream.open()
            var data = Data()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let n = stream.read(&buffer, maxLength: buffer.count)
                if n <= 0 { break }
                data.append(buffer, count: n)
            }
            stream.close()
            body = data
        } else {
            body = request.httpBody
        }
        let url = request.url!
        let seen = Seen(method: request.httpMethod ?? "GET", path: url.path, query: url.query(percentEncoded: true),
                        token: request.value(forHTTPHeaderField: "x-heron-token"),
                        contentType: request.value(forHTTPHeaderField: "Content-Type"),
                        body: body.map { String(decoding: $0, as: UTF8.self) }, timeout: request.timeoutInterval)
        let reply: Reply = Self.lock.withLock {
            Self.requests.append(seen)
            return Self.handler?(seen) ?? Reply(404)
        }
        let response = HTTPURLResponse(url: url, statusCode: reply.status, httpVersion: "HTTP/1.1", headerFields: reply.headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if !reply.body.isEmpty { client?.urlProtocol(self, didLoad: reply.body) }
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

final class CoreClientTests: XCTestCase {
    private let endpoint = CoreEndpoint(port: 4242, token: "secret-token", backgroundOwner: true, version: "0.3.1")

    private func makeClient(_ handler: @escaping @Sendable (StubProtocol.Seen) -> StubProtocol.Reply) -> CoreClient {
        StubProtocol.reset(handler)
        return CoreClient(endpoint: endpoint, session: StubProtocol.session())
    }

    private func body(_ seen: StubProtocol.Seen) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(try XCTUnwrap(seen.body).utf8)) as? [String: Any])
    }

    func testSuggestionsShowTheListThatLoadedWhenTheOtherFails() async throws {
        let card = #"[{"id":9,"ts":1795000100,"kind":"prep_meeting","class":"direct","title":"Prepare","why":"Soon","status":"new","evidence":[],"params":{},"expires_at":null,"answered_at":null,"reason":null,"session_id":null}]"#
        let legacy = #"[{"id":2,"ts":1795000000,"title":"Tidy","why":"Full","prompt":"Tidy","status":"new","result":null,"session_id":null}]"#
        var client = makeClient { $0.query?.contains("catalog") == true ? .init(500, json: "{}") : .init(200, json: legacy) }
        var ids = try await client.suggestions().map(\.id)
        XCTAssertEqual(ids, [2], "the card request failed, the older list still shows")
        client = makeClient { $0.query?.contains("catalog") == true ? .init(200, json: card) : .init(500, json: "{}") }
        ids = try await client.suggestions().map(\.id)
        XCTAssertEqual(ids, [9], "the older request failed, the cards still show")
        client = makeClient { _ in .init(500, json: "{}") }
        do {
            _ = try await client.suggestions()
            XCTFail("both lists failing must throw")
        } catch {}
    }

    func testEveryRequestCarriesTheToken() async throws {
        let state = try Fixtures.text("state.json")
        let client = makeClient { _ in .init(200, json: state) }
        let s = try await client.state()
        XCTAssertEqual(s.sandbox, "seatbelt")
        XCTAssertEqual(StubProtocol.seen.count, 1)
        XCTAssertEqual(StubProtocol.seen[0].method, "GET")
        XCTAssertEqual(StubProtocol.seen[0].path, "/api/state")
        XCTAssertEqual(StubProtocol.seen[0].token, "secret-token")
    }

    func testJSONBodiesAreSentWithAContentType() async throws {
        let client = makeClient { _ in .init(200, json: #"{"ok":true}"#) }
        try await client.approve(id: "approval-1", decision: .always)
        let seen = try XCTUnwrap(StubProtocol.seen.first)
        XCTAssertEqual(seen.method, "POST")
        XCTAssertEqual(seen.path, "/api/approve")
        XCTAssertEqual(seen.contentType, "application/json")
        let json = try body(seen)
        XCTAssertEqual(json["id"] as? String, "approval-1")
        XCTAssertEqual(json["decision"] as? String, "always")
    }

    func testAYesForOneSiteNeverSendsTheWiderOne() async throws {
        let client = makeClient { _ in .init(200, json: #"{"ok":true}"#) }
        try await client.approve(id: "approval-1", decision: .alwaysSite)
        try await client.answerParked(id: 2, card: "c1", action: .alwaysSite)
        let seen = StubProtocol.seen
        XCTAssertEqual(seen.map(\.path), ["/api/approve", "/api/approvals/2"])
        XCTAssertEqual(try body(seen[0])["decision"] as? String, "always_site")
        XCTAssertEqual(try body(seen[1])["action"] as? String, "always_site")
        XCTAssertEqual(try body(seen[1])["card"] as? String, "c1")
    }

    func testDeleteGrantSendsTheRuleInTheBody() async throws {
        let client = makeClient { _ in .init(200, json: #"{"ok":true,"rule":"shell:git *"}"#) }
        try await client.revokeGrant(rule: "shell:git *")
        let seen = try XCTUnwrap(StubProtocol.seen.first)
        XCTAssertEqual(seen.method, "DELETE")
        XCTAssertEqual(seen.path, "/api/grants")
        XCTAssertEqual(try body(seen)["rule"] as? String, "shell:git *")
    }

    func testNeversAreListedWithGetAndRemovedWithDeleteAndTheRule() async throws {
        let list = try Fixtures.text("nevers.json")
        let client = makeClient { _ in .init(200, json: list) }
        let nevers = try await client.nevers()
        XCTAssertEqual(nevers.map(\.rule), ["web_fetch:*"])
        var seen = try XCTUnwrap(StubProtocol.seen.first)
        XCTAssertEqual(seen.method, "GET")
        XCTAssertEqual(seen.path, "/api/nevers")
        XCTAssertEqual(seen.token, "secret-token")

        let remover = makeClient { _ in .init(200, json: #"{"ok":true}"#) }
        try await remover.removeNever(rule: "web_fetch:*example.com*")
        seen = try XCTUnwrap(StubProtocol.seen.first)
        XCTAssertEqual(seen.method, "DELETE")
        XCTAssertEqual(seen.path, "/api/nevers")
        XCTAssertEqual(seen.token, "secret-token")
        XCTAssertEqual(seen.contentType, "application/json")
        XCTAssertEqual(try body(seen)["rule"] as? String, "web_fetch:*example.com*")
    }

    func testAskRulesAreListedAddedAndRemovedWithTheRule() async throws {
        let list = try Fixtures.text("ask-rules.json")
        let client = makeClient { _ in .init(200, json: list) }
        let rules = try await client.askRules()
        XCTAssertEqual(rules.map(\.rule), ["shell:*git push*"])
        var seen = try XCTUnwrap(StubProtocol.seen.first)
        XCTAssertEqual(seen.method, "GET")
        XCTAssertEqual(seen.path, "/api/ask-rules")
        XCTAssertEqual(seen.token, "secret-token")

        let adder = makeClient { _ in .init(200, json: list) }
        let added = try await adder.addAskRule(rule: "shell:*git push*")
        XCTAssertEqual(added.map(\.tool), ["shell"])
        seen = try XCTUnwrap(StubProtocol.seen.first)
        XCTAssertEqual(seen.method, "POST")
        XCTAssertEqual(seen.path, "/api/ask-rules")
        XCTAssertEqual(try body(seen)["rule"] as? String, "shell:*git push*")

        let remover = makeClient { _ in .init(200, json: "[]") }
        let left = try await remover.removeAskRule(rule: "shell:*git push*")
        XCTAssertEqual(left, [])
        seen = try XCTUnwrap(StubProtocol.seen.first)
        XCTAssertEqual(seen.method, "DELETE")
        XCTAssertEqual(seen.path, "/api/ask-rules")
        XCTAssertEqual(try body(seen)["rule"] as? String, "shell:*git push*")
    }

    func testABadAskRuleCarriesTheCoresReason() async throws {
        let client = makeClient { _ in .init(400, json: #"{"error":"bad_rule","message":"an ask rule is tool:pattern, such as shell:*git push*"}"#) }
        do {
            _ = try await client.addAskRule(rule: "gitpush")
            XCTFail("a bad rule was accepted")
        } catch CoreError.failed(let message) {
            XCTAssertEqual(message, "an ask rule is tool:pattern, such as shell:*git push*")
        }
    }

    func testMemoryRevisionAndHistoryUseTheirRoutes() async throws {
        let reviser = makeClient { _ in .init(200, json: #"{"id":12,"confirmed":false}"#) }
        let id = try await reviser.reviseMemory(id: 7, content: "Maria Alvarez leads procurement")
        XCTAssertEqual(id, 12)
        var seen = try XCTUnwrap(StubProtocol.seen.first)
        XCTAssertEqual(seen.method, "POST")
        XCTAssertEqual(seen.path, "/api/memories/7/revise")
        XCTAssertEqual(try body(seen)["content"] as? String, "Maria Alvarez leads procurement")

        let historian = makeClient { _ in .init(200, json: #"{"id":12,"history":["Maria leads procurement"]}"#) }
        let history = try await historian.memoryHistory(id: 12)
        XCTAssertEqual(history, ["Maria leads procurement"])
        seen = try XCTUnwrap(StubProtocol.seen.first)
        XCTAssertEqual(seen.method, "GET")
        XCTAssertEqual(seen.path, "/api/memories/12/history")
    }

    func testAForgottenMemoryIsPutBackThroughItsRoute() async throws {
        let client = makeClient { _ in .init(200, json: #"{"id":7}"#) }
        try await client.restoreMemory(id: 7)
        let seen = try XCTUnwrap(StubProtocol.seen.first)
        XCTAssertEqual(seen.method, "POST")
        XCTAssertEqual(seen.path, "/api/memories/7/restore")
        let late = makeClient { _ in .init(404, json: #"{"error":"That memory can no longer be brought back."}"#) }
        do {
            try await late.restoreMemory(id: 7)
            XCTFail("a memory the core no longer has was restored")
        } catch CoreError.notFound {}
    }

    func testRecipeImportSendsTheValuesAndTheDryRunCheck() async throws {
        let client = makeClient { _ in .init(200, json: #"{"id":9,"name":"Watch","enabled":false,"allow":""}"#) }
        let id = try await client.importRecipe(.bundled("ticket-watch"), values: ["url": "https://example.com"], check: "abc123")
        XCTAssertEqual(id, 9)
        let seen = try XCTUnwrap(StubProtocol.seen.first)
        XCTAssertEqual(seen.method, "POST")
        XCTAssertEqual(seen.path, "/api/recipes/import")
        let sent = try body(seen)
        XCTAssertEqual(sent["bundled"] as? String, "ticket-watch")
        XCTAssertEqual(sent["check"] as? String, "abc123")
        XCTAssertEqual((sent["values"] as? [String: String])?["url"], "https://example.com")
    }

    func testRecipeDryRunDecodesItsSteps() async throws {
        let client = makeClient { _ in .init(200, json: #"{"status":"ok","steps":[{"id":"page","what":"web_fetch","status":"ok","output":"(dry run)","ms":0}],"notices":[],"error":null,"check":"c1","outline":"1. Use web_fetch"}"#) }
        let dry = try await client.dryRunRecipe(.text("{}"), values: [:])
        XCTAssertEqual(dry.check, "c1")
        XCTAssertEqual(dry.steps.map(\.id), ["page"])
        XCTAssertEqual(try XCTUnwrap(StubProtocol.seen.first).path, "/api/recipes/dry-run")
    }

    func testMacMailMessagesGoToTheMailLocalRoute() async throws {
        let client = makeClient { _ in .init(200, json: #"{"indexed":1}"#) }
        try await client.connectSource(.localMail(messages: [LocalMailMessage(id: "<a@x>", from: "Dana", subject: "Hi", date: 1_795_100_000, account: "iCloud", body: "Text")]))
        let seen = try XCTUnwrap(StubProtocol.seen.last)
        XCTAssertEqual([seen.method, seen.path], ["POST", "/api/sources/mail_local"])
        let sent = try XCTUnwrap(try body(seen)["messages"] as? [[String: Any]])
        XCTAssertEqual(sent.count, 1)
        XCTAssertEqual([sent[0]["id"] as? String, sent[0]["account"] as? String, sent[0]["body"] as? String], ["<a@x>", "iCloud", "Text"])
        XCTAssertEqual(sent[0]["date"] as? Int, 1_795_100_000)
        XCTAssertEqual(SourceConnection.localMail(messages: []).sourceID, "mail_local")
        XCTAssertFalse("\(SourceConnection.localMail(messages: [LocalMailMessage(id: "i", date: 1, body: "secret text")]))".contains("secret text"), "the text is not printed")
    }

    func testICloudMailIsTheEmailSourceWithIcloudsServerFilledIn() async throws {
        let client = makeClient { _ in .init(200, json: #"{"indexed":3}"#) }
        try await client.connectSource(.iCloudMail(address: "sam@icloud.com", password: "abcd-efgh-ijkl-mnop"))
        let seen = StubProtocol.seen
        XCTAssertEqual(seen.map(\.path), ["/api/sources/email"])
        let sent = try body(seen[0])
        XCTAssertEqual(sent["host"] as? String, "imap.mail.me.com")
        XCTAssertEqual(sent["username"] as? String, "sam@icloud.com")
        XCTAssertEqual(sent["port"] as? Int, 993)
        XCTAssertEqual(sent["tls"] as? Bool, true)
        XCTAssertFalse("\(SourceConnection.iCloudMail(address: "sam@icloud.com", password: "abcd-efgh-ijkl-mnop"))".contains("abcd"), "the password is never printed")
    }

    func testConnectingEachSourceSendsItsFieldsToItsRoute() async throws {
        let client = makeClient { _ in .init(200, json: #"{"indexed":3}"#) }
        try await client.connectSource(.documents(path: "/Users/sam/Notes"))
        try await client.connectSource(.calendar(url: "https://example.com/private.ics"))
        try await client.connectSource(.email(host: "imap.gmail.com", username: "sam@example.com", password: "app-pass", port: nil, tls: nil))
        try await client.connectSource(.computer)
        let seen = StubProtocol.seen
        XCTAssertEqual(seen.map(\.method), ["POST", "POST", "POST", "POST"])
        XCTAssertEqual(seen.map(\.path), ["/api/sources/documents", "/api/sources/calendar", "/api/sources/email", "/api/sources/computer"])
        XCTAssertEqual(seen.map(\.token), Array(repeating: "secret-token", count: 4))
        XCTAssertEqual(try body(seen[0])["path"] as? String, "/Users/sam/Notes")
        XCTAssertEqual(try body(seen[1])["url"] as? String, "https://example.com/private.ics")
        let email = try body(seen[2])
        XCTAssertEqual(email["host"] as? String, "imap.gmail.com")
        XCTAssertEqual(email["username"] as? String, "sam@example.com")
        XCTAssertEqual(email["password"] as? String, "app-pass")
        XCTAssertNil(email["port"], "the core's defaults (993, TLS) apply when the app says nothing")
        XCTAssertNil(email["tls"])
        XCTAssertEqual(seen[3].contentType, "application/json", "the scan sends an empty object, which axum's Json needs")
        XCTAssertEqual(try body(seen[3]).count, 0)
    }

    func testEmailPortAndTLSAreSentWhenGiven() async throws {
        let client = makeClient { _ in .init(200, json: #"{"indexed":0}"#) }
        try await client.connectSource(.email(host: "mail.example.com", username: "a@example.com", password: "p", port: 143, tls: false))
        let json = try body(try XCTUnwrap(StubProtocol.seen.first))
        XCTAssertEqual(json["port"] as? Int, 143)
        XCTAssertEqual(json["tls"] as? Bool, false)
    }

    func testMacCalendarEventsAreSentAsJSONToTheirSource() async throws {
        let client = makeClient { _ in .init(200, json: #"{"indexed":2}"#) }
        try await client.connectSource(.localCalendar(events: [
            LocalCalendarEvent(uid: "e1", title: "Dentist", start: 1_795_100_000, end: 1_795_101_800, allDay: false, location: "Main St"),
            LocalCalendarEvent(uid: "e2", title: "Holiday", start: 1_795_200_000, end: nil, allDay: true, reply: "declined"),
        ]))
        let seen = try XCTUnwrap(StubProtocol.seen.first)
        XCTAssertEqual(seen.method, "POST")
        XCTAssertEqual(seen.path, "/api/sources/calendar_local")
        let events = try XCTUnwrap(try body(seen)["events"] as? [[String: Any]])
        XCTAssertEqual(events.count, 2)
        XCTAssertEqual(events[0]["uid"] as? String, "e1")
        XCTAssertEqual(events[0]["start"] as? Int, 1_795_100_000)
        XCTAssertEqual(events[0]["end"] as? Int, 1_795_101_800)
        XCTAssertEqual(events[0]["location"] as? String, "Main St")
        XCTAssertEqual(events[1]["all_day"] as? Bool, true)
        XCTAssertNil(events[1]["end"], "an event with no end sends none")
        XCTAssertNil(events[0]["reply"])
        XCTAssertEqual(events[1]["reply"] as? String, "declined")
    }

    func testOAuthRoutes() async throws {
        let id = "68c0b45ff8d4a21e5bb2430d4507a770"
        let status = #"{"providers":[{"provider":"google","client_configured":true,"read_only":true,"connected":true,"max_accounts":5,"upgrade_pending":false,"accounts":[{"id":"\#(id)","label":"you@gmail.com","connected":true,"needs_sign_in":false}]}]}"#
        var client = makeClient { _ in .init(200, json: status) }
        let providers = try await client.oauthProviders()
        XCTAssertEqual(providers.map(\.provider), [.google])
        XCTAssertEqual(providers.first?.accounts.map(\.id), [id])
        var seen = try XCTUnwrap(StubProtocol.seen.first)
        XCTAssertEqual([seen.method, seen.path, seen.token ?? ""], ["GET", "/api/oauth", "secret-token"])

        // Add: no account_id in the body.
        let start = #"{"provider":"google","authorization_url":"https://accounts.google.com/o/oauth2/v2/auth?state=s","attempt":"att-1","expires_in_seconds":600}"#
        client = makeClient { _ in .init(200, json: start) }
        let add = try await client.startOAuth(provider: .google, accountID: nil)
        XCTAssertEqual(add.url.host, "accounts.google.com")
        XCTAssertEqual(add.attempt, "att-1")
        seen = try XCTUnwrap(StubProtocol.seen.first)
        XCTAssertEqual([seen.method, seen.path], ["POST", "/api/oauth/google/start"])
        XCTAssertEqual(seen.contentType, "application/json", "the core's Json extractor needs a body")
        XCTAssertFalse(try XCTUnwrap(seen.body).contains("account_id"), "Add names no account")

        // Sign in again: the account's ID goes in the body.
        client = makeClient { _ in .init(200, json: start) }
        _ = try await client.startOAuth(provider: .google, accountID: id)
        seen = try XCTUnwrap(StubProtocol.seen.first)
        XCTAssertEqual(seen.path, "/api/oauth/google/start")
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(try XCTUnwrap(seen.body).utf8)) as? [String: Any])
        XCTAssertEqual(body["account_id"] as? String, id)

        client = makeClient { _ in .init(200, json: #"{"status":"added","provider":"google","account_id":"\#(id)","label":"you@gmail.com","message":null,"first_sync":"running","first_sync_message":null}"#) }
        let polled = try await client.signInStatus(attempt: "att-1")
        XCTAssertEqual(polled.status, .added)
        XCTAssertEqual(polled.accountID, id)
        seen = try XCTUnwrap(StubProtocol.seen.first)
        XCTAssertEqual([seen.method, seen.path], ["GET", "/api/oauth/sign-ins/att-1"])

        client = makeClient { _ in .init(200, json: #"{"provider":"google","account_id":"\#(id)","removed_items":1,"removed_memories":0}"#) }
        let removed = try await client.disconnectOAuth(provider: .google, accountID: id)
        XCTAssertEqual(removed, DisconnectResult(removedItems: 1, removedMemories: 0))
        seen = try XCTUnwrap(StubProtocol.seen.first)
        XCTAssertEqual([seen.method, seen.path], ["DELETE", "/api/oauth/google/accounts/\(id)"])
    }

    func testTheGoogleAppIsSavedAndASignInThatCannotFinishIsOff() async throws {
        var client = makeClient { _ in .init(200, json: #"{"saved":true}"#) }
        try await client.saveSignInApp(.google, clientID: "1-h.apps.googleusercontent.com", clientSecret: "made-up")
        let seen = try XCTUnwrap(StubProtocol.seen.first)
        XCTAssertEqual([seen.method, seen.path], ["PUT", "/api/oauth/google/client"])
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(try XCTUnwrap(seen.body).utf8)) as? [String: String])
        XCTAssertEqual(body, ["client_id": "1-h.apps.googleusercontent.com", "client_secret": "made-up"])
        // The ID is known but its secret is not: the sign-in button stays off.
        client = makeClient { _ in .init(200, json: #"{"providers":[{"provider":"google","client_configured":true,"client_ready":false,"own_client_id":null,"read_only":true,"connected":false,"max_accounts":5,"upgrade_pending":false,"accounts":[]}]}"#) }
        let google = try await client.oauthProviders().first
        XCTAssertEqual(google?.clientConfigured, false)
        XCTAssertNil(google?.ownClientID)
    }

    func testAnAccountThatIsNotListedIsNotFound() async throws {
        let client = makeClient { _ in .init(404, json: #"{"error":"No such account."}"#) }
        do { _ = try await client.disconnectOAuth(provider: .google, accountID: "0123456789abcdef0123456789abcdef"); XCTFail("expected the failure") } catch {
            XCTAssertEqual(error as? CoreError, .notFound)
        }
        do { _ = try await client.startOAuth(provider: .google, accountID: "0123456789abcdef0123456789abcdef"); XCTFail("expected the failure") } catch {
            XCTAssertEqual(error as? CoreError, .notFound)
        }
    }

    func testAnOAuthStartThatTheCoreRefusesCarriesItsSentence() async throws {
        let client = makeClient { _ in .init(400, json: #"{"error":"This build has no public desktop OAuth client ID."}"#) }
        do { _ = try await client.startOAuth(provider: .google, accountID: nil); XCTFail("expected the failure") } catch {
            XCTAssertEqual(error as? CoreError, .failed("This build has no public desktop OAuth client ID."))
        }
    }

    func testDisconnectingASourceDeletesItsRoute() async throws {
        let client = makeClient { _ in .init(200, json: #"{"removed_items":4,"removed_memories":1}"#) }
        try await client.disconnectSource(id: "email")
        let seen = try XCTUnwrap(StubProtocol.seen.first)
        XCTAssertEqual(seen.method, "DELETE")
        XCTAssertEqual(seen.path, "/api/sources/email")
        XCTAssertEqual(seen.token, "secret-token")
    }

    func testASourceFailureCarriesTheCoresSentence() async throws {
        let client = makeClient { _ in .init(400, json: #"{"error":"Heron could not find that folder. Check the path and try again."}"#) }
        do { try await client.connectSource(.documents(path: "/nope")); XCTFail("expected the failure") } catch {
            XCTAssertEqual(error as? CoreError, .failed("Heron could not find that folder. Check the path and try again."))
        }
    }

    func testAnEmailSourceDescriptionNeverPrintsThePassword() {
        let source = SourceConnection.email(host: "imap.gmail.com", username: "sam@example.com", password: "hunter2-app-pass", port: nil, tls: nil)
        XCTAssertFalse("\(source)".contains("hunter2-app-pass"))
    }

    func testRemovingARuleThatIsNotANeverIsNotFound() async throws {
        let client = makeClient { _ in .init(404, json: #"{"error":"That rule is not a never."}"#) }
        do { try await client.removeNever(rule: "nope:*"); XCTFail("expected 404") } catch {
            XCTAssertEqual(error as? CoreError, .notFound)
        }
    }

    func testAMessageSentDuringAReplyIsKeptOrStartsItsOwn() async throws {
        let busy = makeClient { _ in .init(202, json: #"{"session_id":"s1","waiting":{"id":"w1","text":"hi","when":"next","held":false,"created_at":1795003200}}"#) }
        let kept = try await busy.sendWhileBusy(sessionID: "s1", message: "hi", when: .next)
        XCTAssertEqual(kept, .waiting(WaitingMessage(id: "w1", text: "hi", when: .next)))
        let gone = makeClient { _ in .init(200, json: #"{"removed":{"id":"w1","text":"hi","when":"next","held":true,"created_at":1795003200}}"#) }
        let words = try await gone.removeWaiting(sessionID: "s1", id: "w1")
        XCTAssertEqual(words, "hi")
    }

    func testStatusCodesBecomeTheErrorsScreensReactTo() async throws {
        let busy = makeClient { _ in .init(409, json: #"{"error":"session_busy","message":"Heron is still replying."}"#) }
        do { _ = try await busy.sendMessage(sessionID: "s1", message: "hi", title: nil); XCTFail("expected sessionBusy") } catch {
            XCTAssertEqual(error as? CoreError, .sessionBusy)
        }
        let blocked = makeClient { _ in .init(428, json: #"{"error":"risk_notice_not_accepted"}"#) }
        do { _ = try await blocked.sendMessage(sessionID: nil, message: "hi", title: nil); XCTFail("expected 428") } catch {
            XCTAssertEqual(error as? CoreError, .riskNoticeNotAccepted)
        }
        let missing = makeClient { _ in .init(404, json: #"{"error":"That request is no longer waiting for an answer."}"#) }
        do { try await missing.approve(id: "gone", decision: .once); XCTFail("expected 404") } catch {
            XCTAssertEqual(error as? CoreError, .notFound)
        }
        let other = makeClient { _ in .init(400, json: #"{"error":"Type a message first."}"#) }
        do { try await other.setPaused(true); XCTFail("expected a failure") } catch {
            XCTAssertEqual(error as? CoreError, .failed("Type a message first."))
        }
    }

    func testRiskNoticeAcceptanceHandles204And409() async throws {
        let ok = makeClient { _ in .init(204, json: "") }
        try await ok.acceptRiskNotice(version: 1)
        XCTAssertEqual(try body(try XCTUnwrap(StubProtocol.seen.first))["version"] as? Int, 1)

        let outdated = makeClient { _ in .init(409, json: #"{"error":"Version 1 is not the current risk notice (2). Reload it and read it again."}"#) }
        do { try await outdated.acceptRiskNotice(version: 1); XCTFail("expected 409") } catch {
            XCTAssertEqual(error as? CoreError, .riskNoticeOutdated)
        }
    }

    func testSendMessageReturnsAtTheSessionEventAndSendsNoTitle() async throws {
        let sse = """
        id: 1
        data: {"seq":1,"session_id":"sess-9","run_id":"run-9","type":"session","id":"sess-9"}

        id: 2
        data: {"seq":2,"session_id":"sess-9","run_id":"run-9","type":"text","text":"hi"}


        """
        let client = makeClient { _ in .init(200, json: sse, contentType: "text/event-stream") }
        let start = try await client.sendMessage(sessionID: nil, message: "Hello", title: "Ignored title")
        XCTAssertEqual(start, ChatStart(sessionID: "sess-9", runID: "run-9"))
        let json = try body(try XCTUnwrap(StubProtocol.seen.first))
        XCTAssertEqual(json["message"] as? String, "Hello")
        XCTAssertNil(json["session_id"], "a new conversation sends no session id")
        XCTAssertNil(json["title"], "/api/chat has no title field")
        XCTAssertNil(json["agent"], "a send with no chip leaves the agent off")
    }

    func testSendMessageNamesTheComposerAgent() async throws {
        let sse = "id: 1\ndata: {\"seq\":1,\"session_id\":\"s\",\"run_id\":\"r\",\"type\":\"session\",\"id\":\"s\",\"run_id\":\"r\"}\n\n"
        let client = makeClient { _ in .init(200, json: sse, contentType: "text/event-stream") }
        _ = try await client.sendMessage(sessionID: "s", message: "Water the beds", title: nil, agent: "mango")
        XCTAssertEqual(try body(try XCTUnwrap(StubProtocol.seen.first))["agent"] as? String, "mango")
    }

    func testAgentsRoutesListAddEditAndArchive() async throws {
        let list = try Fixtures.text("agents.json")
        let one = #"{"id":"mango","name":"Mango","call_names":["Mango"],"instructions":"Garden notes.","mode_ceiling":"readonly","voice":{"engine":"kokoro","voice_id":"af_heart"}}"#
        let client = makeClient { seen in
            switch (seen.method, seen.path) {
            case ("GET", "/api/agents"): return .init(200, json: list)
            case ("POST", "/api/agents"): return .init(200, json: one)
            case ("POST", "/api/agents/mango"): return .init(200, json: one)
            case ("DELETE", "/api/agents/mango"): return .init(200, json: #"{"deleted":true}"#)
            default: return .init(404)
            }
        }
        let agents = try await client.agents()
        XCTAssertEqual(agents.map(\.id), ["heron", "mango"])
        let added = try await client.addAgent(name: "Mango")
        XCTAssertEqual(added.id, "mango")
        XCTAssertEqual(try body(StubProtocol.seen[1])["name"] as? String, "Mango")
        XCTAssertNil(try body(StubProtocol.seen[1])["mode_ceiling"], "a plain add still sends only the name")
        XCTAssertNil(try body(StubProtocol.seen[1])["starter"])
        let edited = try await client.editAgent(id: "mango", instructions: "Garden notes.", ceiling: .readonly)
        XCTAssertEqual(edited.modeCeiling, .readonly)
        let edit = try body(StubProtocol.seen[2])
        XCTAssertEqual(edit["instructions"] as? String, "Garden notes.")
        XCTAssertEqual(edit["mode_ceiling"] as? String, "readonly")
        XCTAssertNil(edit["voice_engine"], "voice is a later choice")
        try await client.archiveAgent(id: "mango")
        XCTAssertEqual(StubProtocol.seen[3].method, "DELETE")
        XCTAssertEqual(StubProtocol.seen[3].path, "/api/agents/mango")
    }

    func testCreatingAnAgentCanSendInstructionsCeilingIdentityAndLook() async throws {
        let one = #"{"id":"sage","name":"Sage","call_names":["Sage"],"instructions":"Stay read-only.","mode_ceiling":"readonly","voice":{"engine":"kokoro","voice_id":"af_heart"}}"#
        let client = makeClient { seen in
            seen.method == "POST" && seen.path == "/api/agents" ? .init(200, json: one) : .init(404)
        }
        var look = AgentLook()
        look.body = "rabbit"
        let added = try await client.addAgent(name: "Sage", instructions: "Stay read-only.", modeCeiling: .readonly, identity: AgentIdentity(title: "QA", personality: "Kind.", expertise: ["security"]), look: look)
        XCTAssertEqual(added.modeCeiling, .readonly)
        let sent = try body(try XCTUnwrap(StubProtocol.seen.first))
        XCTAssertEqual(sent["name"] as? String, "Sage")
        XCTAssertEqual(sent["instructions"] as? String, "Stay read-only.")
        XCTAssertEqual(sent["mode_ceiling"] as? String, "readonly")
        XCTAssertEqual((sent["identity"] as? [String: Any])?["title"] as? String, "QA")
        XCTAssertEqual((sent["look"] as? [String: Any])?["body"] as? String, "rabbit")
    }

    func testCreatingFromATemplateSendsItsStableIDWithoutGrantingRules() async throws {
        let one = #"{"id":"kip","name":"Kip","call_names":["Kip"],"instructions":"Plan.","mode_ceiling":"readonly"}"#
        let client = makeClient { seen in
            seen.method == "POST" && seen.path == "/api/agents" ? .init(200, json: one) : .init(404)
        }
        let api: any CoreClientProtocol = client
        _ = try await api.addAgent(name: "Kip", instructions: "Plan.", modeCeiling: .readonly,
                                   identity: AgentIdentity(title: "Planner"), look: nil, starter: "planner")
        let sent = try body(try XCTUnwrap(StubProtocol.seen.first))
        XCTAssertEqual(sent["starter"] as? String, "planner")
        XCTAssertEqual(sent["name"] as? String, "Kip")
        XCTAssertEqual(sent["mode_ceiling"] as? String, "readonly")
        XCTAssertNil(sent["rules"])
        XCTAssertNil(sent["harness"])
    }

    func testPermissionChangeAsksTheAppToReadTheCurrentState() throws {
        let events = try CoreWire.events(jsonLines: #"{"seq":43,"type":"unrestricted_changed"}"#)
        XCTAssertEqual(events, [CoreEvent(seq: 43, kind: .unrestrictedChanged)])
    }

    func testOfficeChangedHasNoSessionOrRun() throws {
        let events = try CoreWire.events(jsonLines: #"{"seq":42,"type":"office_changed"}"#)
        XCTAssertEqual(events, [CoreEvent(seq: 42, kind: .officeChanged)])
    }

    func test_editingAnAgentSendsItsModelOnlyWhenAsked() async throws {
        let one = #"{"id":"mango","name":"Mango","call_names":["Mango"],"instructions":"","mode_ceiling":"ask","voice":{"engine":"kokoro","voice_id":"af_heart"},"model":"claude-haiku"}"#
        let client = makeClient { _ in .init(200, json: one) }
        let edited = try await client.editAgent(id: "mango", instructions: "", ceiling: .ask, voice: nil, model: "claude-haiku")
        XCTAssertEqual(edited.model, "claude-haiku")
        XCTAssertEqual(try body(StubProtocol.seen[0])["model"] as? String, "claude-haiku")
        _ = try await client.editAgent(id: "mango", instructions: "", ceiling: .ask, voice: nil, model: "")
        XCTAssertEqual(try body(StubProtocol.seen[1])["model"] as? String, "", "an empty name clears the pin")
        _ = try await client.editAgent(id: "mango", instructions: "", ceiling: .ask)
        XCTAssertNil(try body(StubProtocol.seen[2])["model"], "an edit that says nothing about the model keeps it")
    }

    func test_whoAnAgentIsIsSentAndReadBack() async throws {
        let one = #"{"id":"mango","name":"Mango","call_names":[],"instructions":"","mode_ceiling":"ask","identity":{"title":"Garden keeper","personality":"Patient.","expertise":["roses"]}}"#
        let client = makeClient { _ in .init(200, json: one) }
        let who = AgentIdentity(title: "Garden keeper", personality: "Patient.", expertise: ["roses"])
        let edited = try await client.editAgent(id: "mango", instructions: "", ceiling: .ask, voice: nil, model: nil, account: nil, identity: who)
        XCTAssertEqual(edited.identity, who)
        let sent = try body(StubProtocol.seen[0])["identity"] as? [String: Any]
        XCTAssertEqual(sent?["title"] as? String, "Garden keeper")
        XCTAssertEqual(sent?["expertise"] as? [String], ["roses"])
        _ = try await client.editAgent(id: "mango", instructions: "", ceiling: .ask)
        XCTAssertNil(try body(StubProtocol.seen[1])["identity"], "an edit that says nothing about it keeps it")
    }

    func test_anAgentWithoutAModelDecodesAsSameAsHeron() throws {
        let agents = try CoreWire.agents(Data(#"[{"id":"heron","name":"Heron","call_names":["heron"],"instructions":"","mode_ceiling":"ask","model":null},{"id":"mango","name":"Mango","call_names":[],"instructions":"","mode_ceiling":"ask"},{"id":"lux","name":"Lux","call_names":[],"instructions":"","mode_ceiling":"ask","model":""}]"#.utf8))
        XCTAssertEqual(agents.map(\.model), [nil, nil, nil])
    }

    func testSendMessageIntoAnExistingConversation() async throws {
        let sse = "id: 1\ndata: {\"seq\":1,\"session_id\":\"abc\",\"run_id\":\"r\",\"type\":\"session\",\"id\":\"abc\"}\n\n"
        let client = makeClient { _ in .init(200, json: sse, contentType: "text/event-stream") }
        _ = try await client.sendMessage(sessionID: "abc", message: "more", title: nil)
        XCTAssertEqual(try body(try XCTUnwrap(StubProtocol.seen.first))["session_id"] as? String, "abc")
    }

    /// The sidebar's menu: rename, pin and archive go to `POST /api/sessions/{id}` with only what changed.
    func testSessionUpdatesSendOnlyWhatChanged() async throws {
        let client = makeClient { _ in .init(200, json: "{}") }
        try await client.updateSession(id: "a b", title: "Taxes", pinned: nil, archived: nil)
        try await client.updateSession(id: "s1", title: nil, pinned: true, archived: false)
        let seen = StubProtocol.seen
        XCTAssertEqual(seen.map(\.method), ["POST", "POST"])
        XCTAssertEqual(seen[0].path, "/api/sessions/a b", "the id travels as one path segment")
        XCTAssertEqual(try body(seen[0]) as NSDictionary, ["title": "Taxes"])
        XCTAssertEqual(try body(seen[1]) as NSDictionary, ["pinned": true, "archived": false])
    }

    func testArchivedSessionsAskForTheArchivedListAndDecodeTheMarks() async throws {
        let list = #"[{"id":"s1","title":"Old","created_at":1,"updated_at":1795003200,"messages":3,"pinned":true,"archived":true}]"#
        let client = makeClient { _ in .init(200, json: list) }
        let archived = try await client.archivedSessions()
        XCTAssertEqual(StubProtocol.seen.first?.path, "/api/sessions")
        XCTAssertEqual(StubProtocol.seen.first?.query, "archived=true")
        XCTAssertEqual(archived.map(\.pinned), [true])
        XCTAssertEqual(archived.map(\.archived), [true])
        // A core older than the menu sends neither mark.
        let older = try CoreWire.sessions(Data(#"[{"id":"s1","title":"Old","updated_at":1,"messages":3}]"#.utf8))
        XCTAssertEqual(older.map(\.pinned), [false])
        XCTAssertEqual(older.map(\.archived), [false])
    }

    func testAnAlwaysAnswerThatWasNotKeptSaysSo() async throws {
        let client = makeClient { _ in .init(200, json: #"{"result":"Done.","notice":"Heron couldn't save it."}"#) }
        let notice = try await client.answerParked(id: 2, card: "c1", action: .always)
        XCTAssertEqual(notice, "Heron couldn't save it.")
        let kept = makeClient { _ in .init(200, json: #"{"result":"Done."}"#) }
        let nothing = try await kept.answerParked(id: 2, card: "c1", action: .always)
        XCTAssertNil(nothing)
    }

    func testQueriesAndPaths() async throws {
        let client = makeClient { _ in .init(200, json: "[]") }
        _ = try await client.memories(query: "tea & milk")
        _ = try await client.memories(query: "  ")
        let seen = StubProtocol.seen
        XCTAssertEqual(seen[0].path, "/api/memories")
        XCTAssertEqual(seen[0].query, "q=tea%20%26%20milk", "the ampersand is escaped")
        XCTAssertNil(seen[1].query, "a blank query is no query")
    }

    func testTaskDoneAndScheduleRoutes() async throws {
        let client = makeClient { _ in .init(200, json: #"{"updated":true,"started":true,"id":5}"#) }
        try await client.setTaskDone(id: 3, done: true)
        try await client.runSchedule(id: 8)
        try await client.answerParked(id: 2, card: "c1", action: .dismiss)
        try await client.answerSuggestion(id: 4, answer: .accept)
        let id = try await client.addTask(title: "File taxes", due: "2026-11-30")
        XCTAssertEqual(id, 5)
        let seen = StubProtocol.seen
        XCTAssertEqual(seen.map(\.path), ["/api/tasks/3", "/api/schedules/8/run", "/api/approvals/2", "/api/suggestions/4", "/api/tasks"])
        XCTAssertEqual(try body(seen[0])["status"] as? String, "done")
        XCTAssertEqual(try body(seen[2])["action"] as? String, "dismiss")
        XCTAssertEqual(try body(seen[3])["action"] as? String, "accept")
        XCTAssertEqual(try body(seen[4])["due"] as? String, "2026-11-30")
    }

    /// B8: the core lists cards only on `?catalog=1`, and a card has no `prompt`.
    func testSuggestionCardsAreListedFromTheCatalogBesideTheOldList() async throws {
        let card = #"{"id":9,"ts":1795000100,"kind":"draft_reply","class":"run","title":"Draft a reply to Ana","why":"She asked for the numbers.","status":"new","evidence":[],"params":{}}"#
        let legacy = #"{"id":2,"ts":1795000000,"title":"Tidy","why":"Downloads is full","prompt":"Tidy Downloads","status":"new","result":null,"session_id":null}"#
        let client = makeClient { $0.query == "catalog=1" ? .init(200, json: "[\(card)]") : .init(200, json: "[\(legacy)]") }
        let listed = try await client.suggestions()
        XCTAssertEqual(StubProtocol.seen.map(\.path), ["/api/suggestions", "/api/suggestions"])
        XCTAssertTrue(StubProtocol.seen.contains { $0.query == "catalog=1" })
        XCTAssertEqual(listed.map(\.id), [9, 2], "newest first")
        XCTAssertEqual(listed[0].cardClass, "run")
        XCTAssertEqual(listed[0].prompt, "", "the core never sends a card's brief")
        XCTAssertNil(listed[1].cardClass)
    }

    /// A core that does not know `catalog` answers both requests with the old list.
    func testSuggestionsAreNotListedTwiceByACoreWithoutCards() async throws {
        let legacy = #"[{"id":2,"ts":1795000000,"title":"Tidy","why":"Downloads is full","prompt":"Tidy Downloads","status":"new"}]"#
        let client = makeClient { _ in .init(200, json: legacy) }
        let listed = try await client.suggestions()
        XCTAssertEqual(listed.map(\.id), [2])
    }

    /// B8: approving is the only answer that starts a card's work; the core answers with its conversation.
    func testSuggestionApproveIsSentAndReturnsTheConversation() async throws {
        let client = makeClient { _ in .init(200, json: #"{"status":"approved","session_id":"s-9","run_id":"r-1"}"#) }
        let session = try await client.answerSuggestion(id: 9, answer: .approve)
        XCTAssertEqual(session, "s-9")
        XCTAssertEqual(StubProtocol.seen.map(\.path), ["/api/suggestions/9"])
        XCTAssertEqual(try body(StubProtocol.seen[0])["action"] as? String, "approve")
    }

    func testDontSuggestAgainNamesItsScope() async throws {
        let client = makeClient { _ in .init(200, json: #"{"status":"dismissed","rule_id":1}"#) }
        try await client.answerSuggestion(id: 9, answer: .neverSource)
        try await client.answerSuggestion(id: 9, answer: .neverKind)
        try await client.answerSuggestion(id: 9, answer: .snooze)
        let seen = StubProtocol.seen
        XCTAssertEqual(try body(seen[0]) as NSDictionary, ["action": "never", "scope": "source"] as NSDictionary)
        XCTAssertEqual(try body(seen[1]) as NSDictionary, ["action": "never", "scope": "kind"] as NSDictionary)
        XCTAssertEqual(try body(seen[2]) as NSDictionary, ["action": "snooze"] as NSDictionary)
    }

    func testAwarenessEditsCarryTheRevisionShownAtReview() async throws {
        let client = makeClient { _ in
            .init(200, json: #"{"enabled":true,"proactive":"off","sources":[],"settings_revision":"latest"}"#)
        }
        let settings = try await client.proactivity()
        let status = try await client.awarenessStatus()
        _ = try await client.setProactivity(level: "suggest", sources: [.mail], expectedRevision: settings.settingsRevision)
        try await client.setAwareness(false, expectedRevision: status.settingsRevision)
        let sent = StubProtocol.seen
        XCTAssertEqual(sent.count, 4)
        XCTAssertEqual(try body(sent[2])["expected_revision"] as? String, "latest")
        XCTAssertEqual(try body(sent[3])["expected_revision"] as? String, "latest")
    }

    func testProactivityIsReadAndSavedThroughAwareness() async throws {
        let client = makeClient { _ in .init(200, json: #"{"enabled":false,"proactive":"suggest","sources":["mail","code","later"],"cards_last_pass":{"ts":1795000000,"status":"held_subscription","items":0,"cards":0}}"#) }
        let saved = try await client.setProactivity(level: "suggest", sources: [.mail, .code])
        XCTAssertEqual(saved.sources, [.mail, .code], "a source this app does not know is left out")
        XCTAssertEqual(saved.lastStatus, "held_subscription")
        XCTAssertTrue(saved.isOn)
        XCTAssertEqual(StubProtocol.seen.map(\.path), ["/api/awareness"])
        XCTAssertEqual(try body(StubProtocol.seen[0]) as NSDictionary, ["proactive": "suggest", "sources": ["mail", "code"]] as NSDictionary)
    }

    func testWatchingIsReadChangedAndFed() async throws {
        let client = makeClient { _ in .init(200, json: #"{"apps":true,"screen":false,"keys":false,"exclude":["com.a"],"held":3,"held_since":null,"retention_days":14,"paused":true,"paused_until":null}"#) }
        let got = try await client.setWatching(WatchChange(apps: true, pause: .untilResumed))
        XCTAssertEqual(got, WatchSettings(apps: true, exclude: ["com.a"], paused: true, held: 3))
        try await client.sendVisits([WatchVisit(start: 1, end: 2, app: "Mail", bundle: "com.apple.mail", title: "Inbox")])
        XCTAssertEqual(StubProtocol.seen.map(\.path), ["/api/observe", "/api/observe/visits"])
        XCTAssertEqual(try body(StubProtocol.seen[0]) as NSDictionary, ["apps": true, "pause_minutes": NSNull()] as NSDictionary)
    }

    func testABotsOfferCarriesItsBriefAndEvidence() throws {
        let offer = #"[{"id":3,"ts":1795000000,"kind":"bot_offer","class":"run","title":"Tidy","why":"w","status":"new","evidence":[{"label":"Offered by Mango"}],"params":{"brief":"Sort the notes."}}]"#
        let s = try XCTUnwrap(CoreWire.suggestions(Data(offer.utf8)).first)
        XCTAssertEqual(s.brief, "Sort the notes.")
        XCTAssertEqual(s.evidence, ["Offered by Mango"])
    }

    func testCLIModelIsSavedAsCliModel() async throws {
        let client = makeClient { _ in .init(200, json: "{}") }
        try await client.setCLIModel("opencode/deepseek-v4.1-flash-free")
        let seen = StubProtocol.seen
        XCTAssertEqual(seen.map(\.path), ["/api/settings"])
        XCTAssertEqual(seen[0].method, "POST")
        XCTAssertEqual(try body(seen[0]) as NSDictionary, ["cli_model": "opencode/deepseek-v4.1-flash-free"] as NSDictionary)
    }

    func testAPIKeyModelIsSavedThroughSettingsAndRemovedOnRequest() async throws {
        let client = makeClient { _ in .init(200, json: "{}") }
        try await client.saveAPIKeyModel(baseURL: "https://api.anthropic.com/v1", model: "claude-sonnet-5-5", apiKey: "  sk-ant-test \n",
                                         use: true, resetEndpointModels: true)
        try await client.saveAPIKeyModel(baseURL: "https://api.openai.com/v1", model: "gpt-5.5", apiKey: "   ", use: false, resetEndpointModels: false)
        try await client.removeAPIKey()
        let seen = StubProtocol.seen
        XCTAssertEqual(seen.map(\.path), ["/api/settings", "/api/settings", "/api/settings"])
        XCTAssertEqual(seen.map(\.method), ["POST", "POST", "POST"])
        XCTAssertEqual(try body(seen[0]) as NSDictionary, ["base_url": "https://api.anthropic.com/v1", "model": "claude-sonnet-5-5", "api_key": "sk-ant-test",
                                                           "provider": "http", "fast_model": "", "fallback_models": ""] as NSDictionary)
        XCTAssertEqual(try body(seen[1]) as NSDictionary, ["base_url": "https://api.openai.com/v1", "model": "gpt-5.5"] as NSDictionary,
                       "a blank key is left out, so the saved one stays, and the provider in use is not changed")
        XCTAssertEqual(try body(seen[2]) as NSDictionary, ["remove_api_key": true] as NSDictionary)
    }

    func testApprovingAParkedActionWaitsAsLongAsTheActionMayRun() async throws {
        let client = makeClient { _ in .init(200, json: #"{"result":"ok"}"#) }
        try await client.answerParked(id: 2, card: "c1", action: .approve)
        try await client.setTaskDone(id: 3, done: true)
        let seen = StubProtocol.seen
        XCTAssertEqual(try body(seen[0])["card"] as? String, "c1", "the yes names the card it was given to")
        XCTAssertGreaterThanOrEqual(seen[0].timeout, 30 * 60, "an approved build or test run is not cut off after a minute")
        XCTAssertLessThan(seen[1].timeout, 30 * 60, "other requests keep the short timeout")
    }

    func testAutomaticMemoryOnlySendsItsOwnSettingAndDistinguishesMissing() async throws {
        let client = makeClient { _ in .init(200, json: "{}") }
        try await client.setAutomaticMemory(false)
        let request = try XCTUnwrap(StubProtocol.seen.first)
        XCTAssertEqual(request.path, "/api/settings")
        let patch = try body(request)
        XCTAssertEqual(patch.count, 1)
        XCTAssertEqual(patch["auto_memory"] as? Bool, false)
        let reported = #"{"workspace":"Demo","mode":"ask","rule_notices":[],"allow_unattended_subscription":false,"auto_memory":false}"#
        XCTAssertEqual(try CoreWire.settings(Data(reported.utf8)).autoMemory, false)
        let missing = reported.replacingOccurrences(of: #","auto_memory":false"#, with: "")
        XCTAssertNil(try CoreWire.settings(Data(missing.utf8)).autoMemory)
    }

    func testSettingsRoutes() async throws {
        let client = makeClient { _ in .init(200, json: "{}") }
        try await client.selectProvider(id: "codex-cli")
        try await client.setUnattendedSubscription(true)
        try await client.setAwareness(true)
        try await client.setOnboarded()
        try await client.acceptProviderVersion(id: "claude-cli", version: "2.3.0")
        try await client.setSwitchAccounts(false)
        let seen = StubProtocol.seen
        XCTAssertEqual(seen.map(\.path), ["/api/settings", "/api/settings", "/api/awareness", "/api/onboarded", "/api/providers/claude-cli/accept-version", "/api/settings"])
        XCTAssertEqual(try body(seen[5])["switch_accounts"] as? Bool, false)
        XCTAssertEqual(try body(seen[0])["provider"] as? String, "codex-cli")
        XCTAssertEqual(try body(seen[1])["allow_unattended_subscription"] as? Bool, true)
        XCTAssertEqual(try body(seen[2])["enabled"] as? Bool, true)
        XCTAssertEqual(try body(seen[4])["version"] as? String, "2.3.0")
    }

    func testUnpricedCallsQualifyOnlyAffectedSpendingEstimates() throws {
        let json = """
        {"budget":{"month":{"used":5}},"models":[],"spending":{
          "today":0.0,"today_unpriced_calls":1,"month":2.25,"unpriced_calls":2,
          "bots":[{"id":"a","name":"Ada","month":0.0,"unpriced_calls":0},
                  {"id":"b","name":"Bo","month":0.0,"unpriced_calls":1}],
          "unpriced":[],"own_prices":[],"prices_read":"2026-12-24"}}
        """
        let spending = try XCTUnwrap(CoreWire.usage(Data(json.utf8)).spending)
        XCTAssertEqual(spending.todayEstimate, "Cost unknown")
        XCTAssertEqual(spending.monthEstimate, "$2.25 (partial)")
        XCTAssertEqual(spending.bots.map(\.monthEstimate), ["$0.00", "Cost unknown"])
    }

    func testWhetherARequestWasChargedIsSentAsTheOwnerSaidIt() async throws {
        let listed = #"{"requests":[{"id":7,"provider":"api.openai.com","model":"voice","estimate_usd":0.03,"at":1700000000}]}"#
        let client = makeClient { request in .init(200, json: request.path == "/api/spend/unconfirmed" ? listed : #"{"saved":true}"#) }
        let costs = try await client.unconfirmedCosts()
        let cost = try XCTUnwrap(costs.first)
        XCTAssertEqual(cost.estimateUsd, 0.03)
        try await client.settle(cost, charged: false)
        var seen = try XCTUnwrap(StubProtocol.seen.last)
        XCTAssertEqual(seen.path, "/api/spend/unconfirmed/7")
        XCTAssertEqual(try body(seen) as NSDictionary, ["at": 1_700_000_000, "charged": false])
        let id = String(repeating: "ab", count: 32)
        try await client.discardReview(id, charged: true)
        seen = try XCTUnwrap(StubProtocol.seen.last)
        XCTAssertEqual(seen.path, "/api/document-reviews/\(id)/discard")
        XCTAssertEqual(try body(seen) as NSDictionary, ["charged": true])
        try await client.discardReview("../spend", charged: true)
        XCTAssertEqual(StubProtocol.seen.last?.path, "/api/document-reviews/invalid/discard")
    }

    func testSpendingLimitsAreSentWithNullForNoLimitAndReadBack() async throws {
        let report = #"{"budget":{"month":{"used":5}},"models":[],"spending":{"today":0.5,"month":2.25,"day_limit":null,"month_limit":20.0,"bots":[{"id":"heron","name":"Heron","month":2.25,"limit":5.0},{"id":"a","name":"Ada","month":0.0,"limit":null}],"unpriced":["mine"],"unpriced_calls":3,"own_prices":[{"model":"other","input":1.0,"output":2.0}],"prices_read":"2026-12-24"}}"#
        let client = makeClient { _ in .init(200, json: report) }
        let usage = try await client.setSpending(SpendingChange(day: nil, month: 20, bots: ["heron": 5, "a": nil], prices: ["other": SpendingChange.Price(input: 1, output: 2), "gone": nil]))
        let spending = try XCTUnwrap(usage.spending)
        XCTAssertEqual(spending.monthLimit, 20)
        XCTAssertNil(spending.dayLimit)
        XCTAssertEqual(spending.bots.map(\.limit), [5, nil])
        XCTAssertEqual(spending.unpricedCalls, 3)
        XCTAssertEqual(spending.todayEstimate, "$0.50 (priced only)")
        XCTAssertEqual(spending.monthEstimate, "$2.25 (partial)")
        XCTAssertEqual(spending.bots.map(\.monthEstimate), ["$2.25 (priced only)", "$0.00 (priced only)"])
        XCTAssertEqual(spending.ownPrices, [Spending.OwnPrice(model: "other", input: 1, output: 2)])
        let seen = try XCTUnwrap(StubProtocol.seen.last)
        XCTAssertEqual(seen.path, "/api/usage/spending")
        let sent = try body(seen)
        XCTAssertTrue(sent["day"] is NSNull, "null takes a limit away")
        XCTAssertEqual(sent["month"] as? Double, 20)
        let bots = try XCTUnwrap(sent["bots"] as? [String: Any])
        XCTAssertEqual(bots["heron"] as? Double, 5)
        XCTAssertTrue(bots["a"] is NSNull)
        let prices = try XCTUnwrap(sent["prices"] as? [String: Any])
        XCTAssertEqual((prices["other"] as? [String: Double])?["output"], 2)
        XCTAssertTrue(prices["gone"] is NSNull)
    }

    func testTheTokenSaverPostsOnlyItsOwnKeyAndReadsTheReportBack() async throws {
        let report = #"{"budget":{"month":{"used":5}},"models":[],"axiom":{"enabled":false,"saved_today":0,"saved_month":7}}"#
        let client = makeClient { _ in .init(200, json: report) }
        let usage = try await client.setAxiom(false)
        XCTAssertEqual(usage.axiom, TokenSaver(enabled: false, savedToday: 0, savedMonth: 7))
        let seen = try XCTUnwrap(StubProtocol.seen.last)
        XCTAssertEqual(seen.method, "POST")
        XCTAssertEqual(seen.path, "/api/usage")
        XCTAssertEqual(try body(seen)["axiom"] as? Bool, false)
        XCTAssertEqual(try body(seen).count, 1, "limits and routing stay as they are")
    }

    func testProvidersJoinTheSettingsRoute() async throws {
        let providers = try Fixtures.text("providers.json")
        let settings = try Fixtures.text("settings.json")
        let client = makeClient { seen in seen.path == "/api/providers" ? .init(200, json: providers) : .init(200, json: settings) }
        let list = try await client.providers()
        XCTAssertEqual(list.first { $0.id == "claude-cli" }?.loginCommand, "claude auth login")
    }

    func testProvidersCarryTheCoresInstallOffer() async throws {
        let providers = try Fixtures.text("providers.json")
        let settings = try Fixtures.text("settings.json")
        let client = makeClient { seen in seen.path == "/api/providers" ? .init(200, json: providers) : .init(200, json: settings) }
        let list = try await client.providers()
        XCTAssertEqual(list.first { $0.id == "claude-cli" }?.install, .command("npm install -g @anthropic-ai/claude-code@2.1.352", viaHomebrew: false, runsInstallScripts: true))
        XCTAssertEqual(list.first { $0.id == "codex-cli" }?.install, .command("npm install -g --ignore-scripts @openai/codex@0.179.0", viaHomebrew: false, runsInstallScripts: false))
        XCTAssertEqual(list.first { $0.id == "cursor-cli" }?.install, .page(URL(string: "https://cursor.com/cli")!))
        XCTAssertEqual(list.first { $0.id == "custom-cli" }?.install, InstallOffer.none)
    }

    func testPageOffersMustBeHTTPS() {
        XCTAssertEqual(CoreWire.installOffer(("page", nil, "http://example.com", nil)), .none)
        XCTAssertEqual(CoreWire.installOffer(("page", nil, "file:///etc/passwd", nil)), .none)
        XCTAssertEqual(CoreWire.installOffer(("npm", nil, nil, nil)), .none)
        XCTAssertEqual(CoreWire.installOffer(("npm", "npm install -g --ignore-scripts pkg@1.0.0", nil, false)), .command("npm install -g --ignore-scripts pkg@1.0.0", viaHomebrew: false, runsInstallScripts: false))
        XCTAssertEqual(CoreWire.installOffer(("npm", "npm install -g pkg@1.0.0", nil, true)), .command("npm install -g pkg@1.0.0", viaHomebrew: false, runsInstallScripts: true))
    }

    func testInstallRoutes() async throws {
        let client = makeClient { seen in
            if seen.method == "GET" { return .init(200, json: #"{"job":1,"lines":["a"],"next":1,"dropped":false,"done":true,"exit_code":0,"error":null,"installed":true}"#) }
            return seen.method == "POST" ? .init(202, json: #"{"job":1}"#) : .init(204, json: "")
        }
        try await client.startInstall(providerID: "codex-cli")
        let status = try await client.installStatus(providerID: "codex-cli", from: 7)
        try await client.cancelInstall(providerID: "codex-cli")
        let seen = StubProtocol.seen
        XCTAssertEqual(seen.map { "\($0.method) \($0.path)" }, ["POST /api/providers/codex-cli/install", "GET /api/providers/codex-cli/install", "DELETE /api/providers/codex-cli/install"])
        XCTAssertEqual(status, InstallJobStatus(lines: ["a"], next: 1, done: true, exitCode: 0, installed: true))
    }

    func testSettingsStillLoadWhenTheConnectionRoutesFail() async throws {
        let settings = try Fixtures.text("settings.json")
        let client = makeClient { seen in seen.path == "/api/settings" ? .init(200, json: settings) : .init(500, json: #"{"error":"boom"}"#) }
        let s = try await client.settings()
        XCTAssertEqual(s.connections, [])
        XCTAssertFalse(s.awareness)
    }

    func testAConversationIsMadeInItsProjectWithOneRequest() async throws {
        let client = makeClient { _ in .init(200, json: #"{"id":"s1"}"#) }
        _ = try await client.intelligence(.newSession(7))
        let seen = try XCTUnwrap(StubProtocol.seen.first)
        XCTAssertEqual([seen.method, seen.path], ["POST", "/api/sessions"])
        XCTAssertEqual(try body(seen) as NSDictionary, ["project_id": 7] as NSDictionary)
    }

    func testASharedBotWithATakenNameIsToldFromOtherRefusals() async throws {
        for status in [409, 400] {
            let client = makeClient { _ in .init(status, json: #"{"error":"Why not."}"#) }
            do {
                _ = try await client.shared(.add(text: "{}", check: "c", name: nil))
                XCTFail("the core refused it")
            } catch { XCTAssertEqual(error as? CoreError, status == 409 ? .nameTaken("Why not.") : .failed("Why not.")) }
        }
    }

    func testARefusedWorkingFolderSaysWhy() async throws {
        let client = makeClient { _ in .init(400, json: #"{"error":"There is no folder at /Users/sam/Plans."}"#) }
        do {
            try await client.setWorkspace("/Users/sam/Plans")
            XCTFail("the core refused it")
        } catch { XCTAssertEqual(error as? CoreError, .failed("There is no folder at /Users/sam/Plans.")) }
    }

    func testSandboxSettingsPostEveryValueToTheSettingsRoute() async throws {
        let client = makeClient { _ in .init(200, json: "{}") }
        try await client.setSandbox(egress: "open", hosts: ["github.com", "*.crates.io"], denyPorts: [5432], maxRepeats: 0)
        let seen = try XCTUnwrap(StubProtocol.seen.first)
        XCTAssertEqual([seen.method, seen.path], ["POST", "/api/settings"])
        let sent = try body(seen)
        XCTAssertEqual(sent["egress"] as? String, "open")
        XCTAssertEqual(sent["egress_allow"] as? [String], ["github.com", "*.crates.io"])
        XCTAssertEqual(sent["deny_local_ports"] as? [Int], [5432])
        XCTAssertEqual(sent["max_repeats"] as? Int, 0)
    }

    func testSettingsReadTheSandboxFieldsAndDefaultThemForAnOlderCore() async throws {
        let withFields = #"{"workspace":"~/Work","mode":"ask","rule_notices":[],"allow_unattended_subscription":false,"egress":"open","egress_allow":["a.example.com"],"deny_local_ports":[9000],"max_repeats":0}"#
        var s = try await makeClient { _ in .init(200, json: withFields) }.settings()
        XCTAssertEqual([s.egress, s.egressAllow.joined(), s.denyLocalPorts.map(String.init).joined(), String(s.maxRepeats)], ["open", "a.example.com", "9000", "0"])
        let without = #"{"workspace":"~/Work","mode":"ask","rule_notices":[],"allow_unattended_subscription":false}"#
        s = try await makeClient { _ in .init(200, json: without) }.settings()
        XCTAssertEqual([s.egress, String(s.egressAllow.count), String(s.denyLocalPorts.count), String(s.maxRepeats)], ["allowlist", "0", "0", "4"])
    }

    func testUnrestrictedAndTheSandboxChoicesHaveTheirOwnRequests() async throws {
        let client = makeClient { _ in .init(200, json: "{}") }
        try await client.setUnrestricted(true)
        try await client.setUnrestricted(false)
        try await client.setWorkFolders(["/Users/x/Code"])
        try await client.setAskOutsideSandbox(true)
        let seen = StubProtocol.seen
        XCTAssertEqual(seen.map(\.path), ["/api/unrestricted", "/api/unrestricted", "/api/settings", "/api/settings"])
        let bodies = try seen.map { try body($0) }
        XCTAssertEqual([bodies[0]["on"] as? Bool, bodies[0]["understood"] as? Bool, bodies[1]["on"] as? Bool], [true, true, false])
        XCTAssertEqual(bodies[2].keys.sorted() + bodies[3].keys.sorted(), ["work_folders", "ask_outside_sandbox"], "nothing else is sent along")
        let json = #"{"workspace":"~/Work","mode":"ask","rule_notices":[],"allow_unattended_subscription":false,"work_folders":["/a"],"ask_outside_sandbox":true,"unrestricted":true}"#
        let s = try await makeClient { _ in .init(200, json: json) }.settings()
        XCTAssertEqual(s.workFolders, ["/a"])
        XCTAssertTrue(s.askOutsideSandbox && s.unrestricted)
    }

    func testToolchainReadsAChangedStateAndTrustSendsTheSinceItShowed() async throws {
        let changed = #"{"state":"changed","toolchains":["stable-x"],"files":["bin/rustc"],"since":1763900000,"during":"cargo install --path ."}"#
        let client = makeClient { seen in seen.method == "GET" ? .init(200, json: changed) : .init(200, json: #"{"state":"trusted"}"#) }
        let status = try await client.toolchain()
        XCTAssertEqual(status, ToolchainStatus(state: .changed, toolchains: ["stable-x"], files: ["bin/rustc"], since: 1763900000, during: "cargo install --path ."))
        let trusted = try await client.trustToolchain(since: status.since)
        XCTAssertEqual(trusted, ToolchainStatus(state: .trusted))
        let seen = StubProtocol.seen
        XCTAssertEqual(seen.map(\.path), ["/api/toolchain", "/api/toolchain/trust"])
        XCTAssertEqual(try body(seen[1])["since"] as? Int, 1763900000)
    }

    func testTrustWithoutASinceSendsNull() async throws {
        let client = makeClient { _ in .init(200, json: #"{"state":"no_baseline"}"#) }
        let status = try await client.trustToolchain(since: nil)
        XCTAssertEqual(status.state, .noBaseline)
        XCTAssertTrue(try body(try XCTUnwrap(StubProtocol.seen.first))["since"] is NSNull)
    }

    func testTrustRefusedForAStaleSinceCarriesTheCoresSentence() async throws {
        let sentence = "The toolchain changed again since you looked. Check it again before you trust it."
        let client = makeClient { _ in .init(409, json: #"{"error":"\#(sentence)"}"#) }
        do {
            _ = try await client.trustToolchain(since: 1)
            XCTFail("a stale trust must throw")
        } catch { XCTAssertEqual(error as? CoreError, .failed(sentence)) }
    }

    func testAPageWatchSendsTheConditionAndThePriceTheOwnerPicked() async throws {
        let client = makeClient { _ in .init(200, json: #"{"id":3}"#) }
        try await client.addPageWatch(PageWatchDraft(url: "https://shop.example/lamp", condition: .priceAtMost, amount: "49,90",
                                                     price: PagePrice(shown: "$60.00", currency: "$", from: "text", label: "Our price:", nth: 0), once: true))
        let seen = try XCTUnwrap(StubProtocol.seen.first)
        XCTAssertEqual(seen.path, "/api/page-watches")
        let body = try XCTUnwrap(seen.body.flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] })
        XCTAssertEqual(body["when"] as? [String: String], ["kind": "price_at_most", "amount": "49,90", "currency": "$"])
        XCTAssertEqual((body["price"] as? [String: Any])?["label"] as? String, "Our price:")
        XCTAssertEqual(body["every"] as? Int, 60)
    }

    func testRemovingASchedule() async throws {
        let client = makeClient { _ in .init(200, json: "{}") }
        try await client.deleteSchedule(id: 1)
        XCTAssertEqual(StubProtocol.seen.map(\.path), ["/api/schedules/1"])
        XCTAssertEqual(StubProtocol.seen.map(\.method), ["DELETE"])
    }

    func testPausingAndTurningOnASingleSchedule() async throws {
        let client = makeClient { _ in .init(200, json: #"{"ok":true,"enabled":false}"#) }
        try await client.setScheduleEnabled(id: 1, enabled: false)
        try await client.setScheduleEnabled(id: 7, enabled: true)
        let seen = StubProtocol.seen
        XCTAssertEqual(seen.map(\.path), ["/api/schedules/1", "/api/schedules/7"])
        XCTAssertEqual(seen.map(\.method), ["POST", "POST"])
        XCTAssertEqual(try body(seen[0])["enabled"] as? Bool, false)
        XCTAssertEqual(try body(seen[1])["enabled"] as? Bool, true)
    }

    func testACancelledRequestIsNotAnUnreachableCore() {
        XCTAssertTrue(CoreClient.unreachable(URLError(.cancelled)) is CancellationError)
        XCTAssertTrue(CoreClient.unreachable(CancellationError()) is CancellationError)
        guard case CoreError.failed(let message) = CoreClient.unreachable(URLError(.cannotConnectToHost)) else { return XCTFail("expected a failure") }
        XCTAssertTrue(message.hasPrefix("Can't reach Heron's core"), message)
    }

    func testEventsConnectionAsksForSinceAndYieldsLines() async throws {
        let client = makeClient { _ in .init(200, json: "id: 3\ndata: {\"seq\":3,\"type\":\"run_end\"}\n\n", contentType: "text/event-stream") }
        let bytes = try await client.openEventConnection(since: 2)
        var text = ""
        for try await chunk in bytes { text += String(decoding: chunk, as: UTF8.self) }
        XCTAssertEqual(text, "id: 3\ndata: {\"seq\":3,\"type\":\"run_end\"}\n\n")
        XCTAssertEqual(StubProtocol.seen.first?.path, "/api/events")
        XCTAssertEqual(StubProtocol.seen.first?.query, "since=2")
        XCTAssertEqual(StubProtocol.seen.first?.token, "secret-token")
    }
}

final class ManagedCoreClientTests: XCTestCase {
    func testACallMadeBeforeTheEndpointWaitsForIt() async throws {
        let core = try FakeCore(.waitForStdin)
        let process = CoreProcess(launch: .init(executable: core.script))
        defer { process.stop(grace: 1) }
        let state = try Fixtures.text("state.json")
        StubProtocol.reset { _ in .init(200, json: state) }
        let managed = ManagedCoreClient(process: process, makeClient: { CoreClient(endpoint: $0, session: StubProtocol.session()) })

        let pending = Task { try await managed.state() } // before the core was started
        try await Task.sleep(for: .milliseconds(100))
        process.start()
        let s = try await pending.value
        XCTAssertEqual(s.waiting, 1)
        XCTAssertEqual(managed.endpoint.port, 9001)
        XCTAssertEqual(StubProtocol.seen.first?.token, "token1", "the request used the endpoint the core printed")
    }

    func testAnAwarenessChangeMadeBeforeTheEndpointWaitsForIt() async throws {
        let core = try FakeCore(.waitForStdin)
        let process = CoreProcess(launch: .init(executable: core.script))
        defer { process.stop(grace: 1) }
        StubProtocol.reset { _ in .init(200, json: "{}") }
        let managed = ManagedCoreClient(process: process, makeClient: { CoreClient(endpoint: $0, session: StubProtocol.session()) })
        let pending = Task { try await managed.setAwareness(true, expectedRevision: "r1") }
        try await Task.sleep(for: .milliseconds(100))
        process.start()
        try await pending.value
        XCTAssertEqual(StubProtocol.seen.last?.token, "token1")
    }

    func testCallsFailOnceTheCoreHasStoppedForGood() async throws {
        let core = try FakeCore(.exitAtOnce)
        let process = CoreProcess(launch: .init(executable: core.script), now: StepClock(step: 0).now)
        defer { process.stop(grace: 0.2) }
        let stream = process.statuses()
        let managed = ManagedCoreClient(process: process, makeClient: { CoreClient(endpoint: $0, session: StubProtocol.session()) })
        StubProtocol.reset { _ in .init(200, json: "{}") }
        process.start()
        _ = try await collect(stream, until: { isStopped($0.last) })
        try await Task.sleep(for: .milliseconds(200))
        do { _ = try await managed.sessions(); XCTFail("expected a failure") } catch {
            guard case CoreError.coreStopped(let details) = error else { return XCTFail("\(error)") }
            XCTAssertTrue(details.contains("exited with status 0"), details)
        }
    }

    /// Sending a message is the user asking Heron to work, so a stopped core is started again for it, and the
    /// message goes to the new core instead of failing with the old core's details.
    func testSendingWhileTheCoreIsStoppedStartsItAgain() async throws {
        let core = try FakeCore(.exitFirst(2))
        let process = CoreProcess(launch: .init(executable: core.script), now: StepClock(step: 0).now)
        defer { process.stop(grace: 0.5) }
        let stream = process.statuses()
        let managed = ManagedCoreClient(process: process, makeClient: { CoreClient(endpoint: $0, session: StubProtocol.session()) })
        StubProtocol.reset { _ in .init(200, json: "data: {\"seq\":1,\"session_id\":\"s1\",\"run_id\":\"r1\",\"type\":\"session\",\"id\":\"s1\"}\n\n", contentType: "text/event-stream") }
        process.start()
        _ = try await collect(stream, until: { isStopped($0.last) })
        try await Task.sleep(for: .milliseconds(200))
        let start = try await managed.sendMessage(sessionID: "s1", message: "hello", title: nil)
        XCTAssertEqual(start.sessionID, "s1")
        XCTAssertEqual(StubProtocol.seen.last?.token, "token3", "the message went to the restarted core")
        if case .running = process.status {} else { XCTFail("the core runs again: \(process.status)") }
    }

    /// A core that can't start at all: the one retry for the message fails, and says the core isn't running.
    func testSendingFailsPlainlyWhenTheCoreCannotStartAgain() async throws {
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent("heron-no-such-core-\(UUID().uuidString)")
        let process = CoreProcess(launch: .init(executable: missing), now: StepClock(step: 0).now)
        defer { process.stop(grace: 0.2) }
        let stream = process.statuses()
        let managed = ManagedCoreClient(process: process, makeClient: { CoreClient(endpoint: $0, session: StubProtocol.session()) })
        process.start()
        _ = try await collect(stream, until: { isStopped($0.last) })
        try await Task.sleep(for: .milliseconds(200))
        let after = process.statuses()
        do { _ = try await managed.sendMessage(sessionID: nil, message: "hello", title: nil); XCTFail("expected a failure") } catch {
            guard case CoreError.coreStopped(let details) = error else { return XCTFail("\(error)") }
            XCTAssertTrue(details.contains("couldn't start"), details)
        }
        let seen = try await collect(after, until: { isStopped($0.last) && $0.count > 1 })
        XCTAssertTrue(seen.contains(.starting), "the message started the core once more: \(seen)")
    }
}
