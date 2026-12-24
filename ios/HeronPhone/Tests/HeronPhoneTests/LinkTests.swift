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

    func testTheKeyIsAHeaderAndNeverPartOfTheAddress() {
        let request = ComputerLink.request("100.64.0.7", 7879, "/chat", key: "phone-key", body: Data("{}".utf8))
        XCTAssertEqual(request.url?.absoluteString, "https://100.64.0.7:7879/api/chat")
        XCTAssertEqual(request.value(forHTTPHeaderField: "x-heron-token"), "phone-key")
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertNil(ComputerLink.request("mac.local", 1, "/phone", key: "").value(forHTTPHeaderField: "x-heron-token"))
    }

    func testOnlyThePinnedCertificateMatches() {
        let der = Data("a certificate".utf8)
        let real = SHA256.hash(data: der).map { String(format: "%02x", $0) }.joined()
        XCTAssertTrue(PinnedTrust.matches(certificateDER: der, fingerprint: real))
        XCTAssertFalse(PinnedTrust.matches(certificateDER: der, fingerprint: sha))
        XCTAssertFalse(PinnedTrust.matches(certificateDER: der, fingerprint: ""))
    }

    func testAnEventStreamIsSplitOnlyAtNewLines() {
        var lines = EventLines()
        let text = ": keep-alive\n\nid: 7\ndata: {\"type\":\"text\",\"seq\":7,\"session_id\":\"s\",\"text\":\"one\u{2028}two\"}\n\ndata: not json\n\n"
        let events = Array(text.utf8).compactMap { lines.feed($0) }
        XCTAssertEqual(events, [HeronEvent("text", seq: 7, session: "s", text: "one\u{2028}two")])
    }

    /// The shapes the core sends (`parked_calls_say_whether_the_phone_may_allow_them` and the fixtures in tests/fixtures/api).
    func testNeedsAndTranscriptsDecode() throws {
        let needs = try Wire.decode([Need].self, Data(#"[{"id":4,"tool":"shell","summary":"make","detail":"","tainted":true,"session_id":"s","risk":"execute","ts":1,"phone_may_allow":false},{"type":"approval","id":"a-1","tool":"write_file","summary":"plan.md","risk":"write","detail":"Create plan.md","tainted":false,"bot":null,"session_id":"s","run_id":"r","phone_may_allow":true}]"#.utf8))
        XCTAssertEqual(needs.map(\.kind), [.parked(4), .live("a-1")])
        XCTAssertEqual(needs.map(\.phoneMayAllow), [false, true])
        XCTAssertEqual(needs[0].title(who: "Willow"), "Willow wants to run a command")

        let chat = try Wire.decode(Transcript.self, Data(#"{"id":"s","title":"T","busy":false,"team":false,"messages":[{"role":"user","content":"Save it"},{"role":"assistant","tool_calls":[{"id":"1","type":"function","function":{"name":"write_file","arguments":"{}"}}]},{"role":"tool","content":"wrote","tool_call_id":"1"},{"role":"assistant","content":"Done."}]}"#.utf8))
        XCTAssertEqual(chat.lines, [ChatLine(id: "0", mine: true, text: "Save it"), ChatLine(id: "3", mine: false, text: "Done.", steps: 1)])
    }
}
