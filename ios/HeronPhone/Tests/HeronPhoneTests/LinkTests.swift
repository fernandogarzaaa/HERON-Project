import CryptoKit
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

    func testTheKeyIsAHeaderAndNeverPartOfTheAddress() {
        let request = ComputerLink.request(.init(host: "100.64.0.7", port: 7879), "/chat", key: "phone-key", body: Data("{}".utf8))
        XCTAssertEqual(request.url?.absoluteString, "https://100.64.0.7:7879/api/chat")
        XCTAssertEqual(request.value(forHTTPHeaderField: "x-heron-token"), "phone-key")
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertNil(ComputerLink.request(.init(host: "mac.local", port: 1), "/phone", key: "").value(forHTTPHeaderField: "x-heron-token"))
    }

    func testOnlyThePinnedCertificateMatches() {
        let der = Data("a certificate".utf8)
        let real = SHA256.hash(data: der).map { String(format: "%02x", $0) }.joined()
        XCTAssertTrue(PinnedTrust.matches(certificateDER: der, fingerprint: real))
        XCTAssertFalse(PinnedTrust.matches(certificateDER: der, fingerprint: sha))
        XCTAssertFalse(PinnedTrust.matches(certificateDER: der, fingerprint: ""))
    }

    /// As `get_today` in src/server/watchers.rs answers.
    func testTodayIsReadWithItsMeetings() throws {
        let today = try Wire.decode(Today.self, Data("""
        {"events":["(invite) [Google Calendar] Design review — Thu 14:00","[Draft] Lunch — 12:30","Walk"],"due_tasks":[{"id":3,"title":"Write the invoice","due":"2026-12-24","overdue":false}],
        "open_tasks":1,"heron_tasks":0,"waiting":0,"unconfirmed":0,"new_mail":2,"unread":0,"paused":false}
        """.utf8))
        XCTAssertEqual(today.events.map(\.title), ["Design review", "[Draft] Lunch", "Walk"])
        XCTAssertEqual(today.dueTasks.map(\.title), ["Write the invoice"])
        XCTAssertEqual(today.newMail, 2)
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

    /// As `team_json` in src/server/team.rs answers.
    func testATeamAndItsPostsAreRead() throws {
        let team = try XCTUnwrap(try Wire.decode(TeamList.self, Data("""
        {"teams":[{"session_id":"t","copy":null,"title":"Write the news","status":"working","busy":true,"turn":1,"turn_text":"","seq":4,
        "members":[{"name":"Willow","agent":"willow","character":"willow","look":{"body":"fox"},"roles":["lead","reviewer"],"model":"m","account":"settings","account_name":"Heron's model","standing_in":false},
        {"name":"Heron's model","agent":null,"character":"heron","look":{"body":"heron"},"roles":["builder"],"model":"m","account":"settings","account_name":"Heron's model","standing_in":false}],
        "tasks":[{"id":1,"title":"Draft it","owner":"Willow","state":"review","after":[],"review":true,"reopened":0}]}]}
        """.utf8)).teams.first)
        XCTAssertEqual([team.id, team.speaker?.character, team.members[0].look.body, team.tasks[0].state], ["t", "heron", "fox", "review"])
        XCTAssertEqual(team.post("**Willow** · lead and reviewer · m\n\nI **split** it.\n\n**Heron's model** · builder\n\nNot from them."), .init(name: "Willow", about: "lead and reviewer · m", text: "I **split** it.\n\n**Heron's model** · builder\n\nNot from them."))
        XCTAssertEqual(team.post("**Heron**\n\nThey reached the limit."), .init(name: "Heron", about: "", text: "They reached the limit."))
        for plain in ["Hello", "**Bold** words first", "**Willow** went home", "**Willow"] { XCTAssertNil(team.post(plain), plain) }
    }
}
