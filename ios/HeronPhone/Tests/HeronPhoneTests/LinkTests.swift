import CryptoKit
import Network
import XCTest
@testable import HeronPhone

final class LinkTests: XCTestCase {
    private let sha = String(repeating: "AB", count: 32)

    func testACodeFromTheMacIsRead() throws {
        let link = try XCTUnwrap(PairLink("heron://pair?v=1&h=mac.local&h=100.64.0.7&p=7879&f=\(sha.lowercased())&c=secret"))
        XCTAssertEqual(link.hosts, ["mac.local", "100.64.0.7"])
        XCTAssertEqual([link.fingerprint, link.code, "\(link.port)"], [sha, "secret", "7879"])
    }

    func testAnythingElseIsNotACode() {
        let good = "v=1&h=mac.local&p=7879&f=\(sha)&c=secret"
        XCTAssertNotNil(PairLink("heron://pair?\(good)"))
        for bad in [
            "https://pair?\(good)", "heron://other?\(good)", "", "hello",
            "heron://pair?v=2&h=mac.local&p=7879&f=\(sha)&c=secret",
            "heron://pair?v=1&p=7879&f=\(sha)&c=secret",
            "heron://pair?v=1&h=mac.local&p=0&f=\(sha)&c=secret",
            "heron://pair?v=1&h=mac.local&p=7879&f=ABCD&c=secret",
            "heron://pair?v=1&h=mac.local&p=7879&f=\(sha)&c=",
            "heron://pair?v=1&h=evil.example%2Fpath&p=7879&f=\(sha)&c=secret",
            "heron://pair?v=1&h=me%40evil.example&p=7879&f=\(sha)&c=secret",
        ] { XCTAssertNil(PairLink(bad), bad) }
    }

    func testACodeSaysTheWayInFromOutsideAndEveryFarPlace() throws {
        let base = "heron://pair?v=1&h=mac.local&h=192.168.1.4&h=100.64.0.7&h=mac.tail1.ts.net&p=7879&f=\(sha)&c=secret"
        let own = try XCTUnwrap(PairLink(base + "&r=\(PairLink.ownRelay)&m=room-1&j=key"))
        XCTAssertEqual(own.relay, Relay(url: PairLink.ownRelay, room: "room-1", key: "key"))
        XCTAssertEqual(own.farHosts, [])
        XCTAssertNil(try XCTUnwrap(PairLink(base + "&r=evil.example%2Fx&m=room-1&j=key")).relay, "a relay is a host and nothing more")
        XCTAssertEqual(try XCTUnwrap(PairLink(base + "&h=evil.example&r=relay.example&m=r&j=k")).farHosts, ["evil.example", "relay.example"])
        for far in ["8.8.8.8", "172.32.0.1", "100.128.0.1", "134744072", "0x08080808", "local.evil.example", "10.0.0.1.evil.example", "010.0.0.256"] { XCTAssertFalse(PairLink.isNear(far), far) }
        for near in ["10.0.0.1", "172.16.0.1", "MAC.local", "mac"] { XCTAssertTrue(PairLink.isNear(near), near) }
    }

    func testARelayThatIsFullForTodayIsToldFromOneThatIsOnlyBusy() throws {
        let noon = Date(timeIntervalSince1970: 1_798_200_000), midnight = Date(timeIntervalSince1970: 1_798_243_200)
        func until(_ status: Int, _ headers: [String: String] = [:]) throws -> Date? {
            RelayTunnel.fullUntil(HTTPURLResponse(url: try XCTUnwrap(URL(string: "https://relay.example")), statusCode: status, httpVersion: nil, headerFields: headers), now: noon)
        }
        XCTAssertEqual(try until(503, ["x-heron-relay": "full"]), midnight)
        XCTAssertEqual(try until(429), midnight)
        XCTAssertNil(try until(429, ["retry-after": "60"]))
        XCTAssertNil(try until(503))
        XCTAssertNil(try until(404))
        XCTAssertNil(RelayTunnel.fullUntil(nil))
        XCTAssertTrue(try XCTUnwrap(LinkError.relayFull(until: midnight).errorDescription).contains(midnight.formatted(date: .omitted, time: .shortened)))
    }

    func testTheTunnelRemembersThatTheRelaySaidItIsFull() async throws {
        let queue = DispatchQueue(label: "relay"), door = try NWListener(using: .tcp, on: .any)
        defer { door.cancel() }
        door.newConnectionHandler = { came in
            came.start(queue: queue)
            came.receive(minimumIncompleteLength: 1, maximumLength: 4096) { _, _, _, _ in
                came.send(content: Data("HTTP/1.1 503 Service Unavailable\r\nx-heron-relay: full\r\ncontent-length: 0\r\n\r\n".utf8), completion: .idempotent)
            }
        }
        door.start(queue: queue)
        for _ in 0..<500 where door.state != .ready { try await Task.sleep(for: .milliseconds(10)) }
        let there = try XCTUnwrap(door.port)
        let tunnel = RelayTunnel(way: URLRequest(url: try XCTUnwrap(URL(string: "ws://127.0.0.1:\(there.rawValue)/"))))
        defer { tunnel.close() }
        XCTAssertNil(tunnel.fullUntil)
        let port = try await tunnel.open()
        let app = NWConnection(host: "127.0.0.1", port: try XCTUnwrap(NWEndpoint.Port(rawValue: UInt16(port))), using: .tcp)
        app.start(queue: queue)
        defer { app.cancel() }
        for _ in 0..<500 where tunnel.fullUntil == nil { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertNotNil(tunnel.fullUntil)
    }

    func testTheKeyIsAHeaderAndNeverPartOfTheAddress() {
        let request = ComputerLink.request(.init(host: "100.64.0.7", port: 7879), "/chat", key: "phone-key", body: Data("{}".utf8))
        XCTAssertEqual(request.url?.absoluteString, "https://100.64.0.7:7879/api/chat")
        XCTAssertEqual(request.value(forHTTPHeaderField: "x-heron-token"), "phone-key")
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertNil(ComputerLink.request(.init(host: "mac.local", port: 1), "/phone", key: "").value(forHTTPHeaderField: "x-heron-token"))
    }

    func testAPlusInAQueryArrivesAsAPlus() throws {
        let request = ComputerLink.request(.init(host: "mac.local", port: 1), "/voice/speak", query: [URLQueryItem(name: "text", value: "A+B & 1")], key: "k")
        let parts = try XCTUnwrap(URLComponents(url: XCTUnwrap(request.url), resolvingAgainstBaseURL: false))
        XCTAssertEqual(parts.percentEncodedQuery, "text=A%2BB%20%26%201")
        XCTAssertEqual(parts.queryItems?.first?.value, "A+B & 1")
    }

    func testOnlyThePinnedCertificateMatches() {
        let der = Data("a certificate".utf8)
        let real = SHA256.hash(data: der).map { String(format: "%02x", $0) }.joined()
        XCTAssertTrue(PinnedTrust.matches(certificateDER: der, fingerprint: real))
        XCTAssertFalse(PinnedTrust.matches(certificateDER: der, fingerprint: sha))
        XCTAssertFalse(PinnedTrust.matches(certificateDER: der, fingerprint: ""))
    }

    /// As `get_today` in src/server/watchers.rs answers.
    func testTodayReadsWeatherWhenPresentAndAcceptsOlderComputers() throws {
        let day = try Wire.decode(Today.self, Data(#"{"events":[],"due_tasks":[],"new_mail":0,"paused":false,"lake_weather":"rain"}"#.utf8))
        XCTAssertEqual(day.lakeWeather, "rain")
        let old = try Wire.decode(Today.self, Data(#"{"events":[],"due_tasks":[],"new_mail":0,"paused":false}"#.utf8))
        XCTAssertNil(old.lakeWeather)
    }

    func testTodayMarksAnIncompleteMailRefreshInTheBrief() throws {
        let day = try Wire.decode(Today.self, Data(#"{"events":[],"due_tasks":[],"new_mail":0,"paused":false,"mail_progress":["2 pages checked, more pending"]}"#.utf8))
        XCTAssertEqual(day.mailProgress, ["2 pages checked, more pending"])
        let spoken = PhoneBriefing.compose(today: day, waiting: 0)
        XCTAssertTrue(spoken.contains("Mail is still catching up"))
        XCTAssertFalse(spoken.contains("inbox is quiet"))
        XCTAssertFalse(spoken.contains("mail preview"))
    }

    func testTodayReadsCalendarChangesBesideMeetings() throws {
        let day = try Wire.decode(Today.self, Data(#"{"events":[],"due_tasks":[],"new_mail":0,"paused":false,"calendar_changes":["Moved lunch","Added meeting"]}"#.utf8))
        XCTAssertEqual(day.calendarChanges, ["Moved lunch", "Added meeting"])
        XCTAssertTrue(day.events.isEmpty)
    }

    func testTodayIsReadWithItsMeetings() throws {
        let today = try Wire.decode(Today.self, Data("""
        {"events":["(invite) [Google Calendar] Design review — Thu 14:00","[Draft] Lunch — 12:30","Walk"],"due_tasks":[{"id":3,"title":"Write the invoice","due":"2026-12-24","overdue":false}],
        "open_tasks":1,"heron_tasks":0,"waiting":0,"unconfirmed":0,"new_mail":2,"unread":0,"paused":false}
        """.utf8))
        XCTAssertEqual(today.events.map(\.title), ["Design review", "[Draft] Lunch", "Walk"])
        XCTAssertEqual(today.dueTasks.map(\.title), ["Write the invoice"])
        XCTAssertFalse(try XCTUnwrap(today.dueTasks.first).isOwn, "a computer that doesn't say whose words they are")
        for (outside, own) in [("true", false), ("false", true)] {
            let due = try Wire.decode(Today.Due.self, Data(#"{"id":3,"title":"Pay","due":null,"overdue":false,"outside":\#(outside)}"#.utf8))
            XCTAssertEqual(due.isOwn, own)
        }
        XCTAssertEqual(today.newMail, 2)
        XCTAssertTrue(PhoneBriefing.compose(today: today, waiting: 0).contains("2 recent mail previews"))
    }

    func testAnEventStreamIsSplitOnlyAtNewLines() {
        var lines = EventLines()
        let text = ": keep-alive\n\nid: 7\ndata: {\"type\":\"text\",\"seq\":7,\"session_id\":\"s\",\"text\":\"one\u{2028}two\"}\n\ndata: not json\n\n"
        let events = Array(text.utf8).compactMap { lines.feed($0) }
        XCTAssertEqual(events, [HeronEvent("text", seq: 7, session: "s", text: "one\u{2028}two")])
    }

    /// The shapes the core sends (`parked_calls_say_whether_the_phone_may_allow_them` and the fixtures in tests/fixtures/api).
    func testNeedsAndTranscriptsDecode() throws {
        let needs = try Wire.decode([Need].self, Data(#"[{"id":4,"tool":"shell","summary":"make","detail":"","tainted":true,"session_id":"s","risk":"execute","ts":1,"phone_may_allow":false,"card":"c1"},{"type":"approval","id":"a-1","tool":"write_file","summary":"plan.md","risk":"write","detail":"Create plan.md","tainted":false,"bot":null,"session_id":"s","run_id":"r","phone_may_allow":true}]"#.utf8))
        XCTAssertEqual(needs.map(\.card), ["c1", ""], "a yes says which card it is for")
        XCTAssertEqual(needs.map(\.kind), [.parked(4), .live("a-1")])
        XCTAssertEqual(needs.map(\.phoneMayAllow), [false, true])
        XCTAssertEqual(needs[0].title(who: "Willow"), "Willow wants to run a command")

        XCTAssertNil(needs[1].bot)

        let chat = try Wire.decode(Transcript.self, Data(#"{"id":"s","title":"T","busy":false,"team":false,"messages":[{"role":"user","content":"Save it"},{"role":"assistant","tool_calls":[{"id":"1","type":"function","function":{"name":"write_file","arguments":"{}"}}]},{"role":"tool","content":"wrote","tool_call_id":"1"},{"role":"assistant","content":"Done."}]}"#.utf8))
        XCTAssertEqual(chat.lines, [ChatLine(id: "0", mine: true, text: "Save it"), ChatLine(id: "3", mine: false, text: "Done.", steps: 1)])
    }

    /// As `for_phone` in src/server/team.rs answers.
    func testATeamAndItsPostsAreRead() throws {
        let team = try XCTUnwrap(try Wire.decode(TeamList.self, Data("""
        {"teams":[{"session_id":"t","title":"Write the news","status":"working","busy":true,"turn":1,
        "members":[{"name":"Willow","character":"willow","look":{"body":"fox"},"roles":["lead","reviewer"]},{"name":"Heron's model","character":"heron","look":{"body":"heron"},"roles":["builder"]}],
        "tasks":[{"id":1,"title":"Draft it","owner":"Willow","state":"review"}]}]}
        """.utf8)).teams.first)
        XCTAssertEqual([team.id, team.speaker?.character, team.members[0].look.body, team.tasks[0].state], ["t", "heron", "fox", "review"])
        XCTAssertEqual(team.post("**Willow** · lead and reviewer · m\n\nI **split** it.\n\n**Heron's model** · builder\n\nNot from them."), .init(name: "Willow", about: "lead and reviewer · m", text: "I **split** it.\n\n**Heron's model** · builder\n\nNot from them."))
        XCTAssertEqual(team.post("**Heron**\n\nThey reached the limit."), .init(name: "Heron", about: "", text: "They reached the limit."))
        for plain in ["Hello", "**Bold** words first", "**Willow** went home", "**Willow"] { XCTAssertNil(team.post(plain), plain) }
    }
}
