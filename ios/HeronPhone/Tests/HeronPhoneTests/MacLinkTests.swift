import XCTest
@testable import HeronPhone

final class MacLinkTests: XCTestCase {
    private let link = MacLink(host: "192.168.1.20", port: 17341, token: "phone-token")

    func testTheTokenIsAHeaderAndNotPartOfTheAddress() {
        let request = link.ask("Hello")
        XCTAssertEqual(request?.url?.absoluteString, "http://192.168.1.20:17341/api/ask")
        XCTAssertEqual(request?.value(forHTTPHeaderField: "x-heron-token"), "phone-token")
        XCTAssertFalse(request?.url?.absoluteString.contains("phone-token") ?? true)
        XCTAssertEqual(request?.httpMethod, "POST")
        let body = String(data: request?.httpBody ?? Data(), encoding: .utf8)
        XCTAssertEqual(body, #"{"message":"Hello"}"#)
    }

    func testAQuoteInTheMessageStaysInsideTheJson() {
        let body = String(data: link.ask(#"say "hi""#)?.httpBody ?? Data(), encoding: .utf8)
        XCTAssertEqual(body, #"{"message":"say \"hi\""}"#)
    }

    func testAnEmptyTokenOrATokenInTheAddressIsRefused() {
        XCTAssertNil(MacLink(host: "192.168.1.20", port: 17341, token: " ").ask("Hello"))
        XCTAssertNil(MacLink(host: "http://192.168.1.20", port: 17341, token: "phone-token").ask("Hello"))
        XCTAssertNil(MacLink(host: "phone-token", port: 17341, token: "phone-token").approvals())
        XCTAssertNil(link.answer(id: 4, card: "c1", allow: true, ownerIsPresent: false))
        let allowed = link.answer(id: 4, card: "c1", allow: true, ownerIsPresent: true)
        XCTAssertEqual(allowed?.url?.path, "/api/approvals/4")
        XCTAssertEqual(String(data: allowed?.httpBody ?? Data(), encoding: .utf8), #"{"action":"approve","card":"c1"}"#)
    }

    func testRepliesAndParkedActionsDecode() {
        let reply = #"{"reply":"Done","session_id":"s1"}"#.data(using: .utf8)!
        XCTAssertEqual(PhoneDecode.reply(reply), AskReply(reply: "Done", sessionId: "s1"))
        let parked = #"[{"id":4,"summary":"Send the note","tool":"browser_click","risk":"external","tainted":true,"card":"c1"}]"#.data(using: .utf8)!
        XCTAssertEqual(PhoneDecode.parked(parked)?.first?.summary, "Send the note")
        XCTAssertNil(PhoneDecode.reply(Data("nope".utf8)))
    }
}
