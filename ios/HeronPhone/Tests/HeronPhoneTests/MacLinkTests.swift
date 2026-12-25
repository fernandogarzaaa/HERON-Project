import XCTest
import CryptoKit
@testable import HeronPhone

final class MacLinkTests: XCTestCase {
    private let link = MacLink(host: "192.168.1.20", port: 17341, token: "phone-token", allowPlainHTTP: true)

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
        XCTAssertNil(MacLink(host: "192.168.1.20", port: 17341, token: " ", allowPlainHTTP: true).ask("Hello"))
        XCTAssertNil(MacLink(host: "http://192.168.1.20", port: 17341, token: "phone-token", allowPlainHTTP: true).ask("Hello"))
        XCTAssertNil(MacLink(host: "phone-token", port: 17341, token: "phone-token", allowPlainHTTP: true).approvals())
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

    func testAFingerprintPinsTheLinkToHttps() {
        let pin = "ab:cd:" + String(repeating: "0", count: 60)
        let pinned = MacLink(host: "192.168.1.20", port: 17341, token: "phone-token", fingerprint: pin)
        XCTAssertEqual(pinned.pin, .sha256("ABCD" + String(repeating: "0", count: 60)))
        XCTAssertEqual(pinned.ask("Hello")?.url?.absoluteString, "https://192.168.1.20:17341/api/ask")
        XCTAssertEqual(link.pin, .unpinned)
        XCTAssertEqual(link.approvals()?.url?.scheme, "http", "no fingerprint, no HTTPS")
        let forgotten = MacLink(host: "192.168.1.20", port: 17341, token: "phone-token")
        XCTAssertNil(forgotten.ask("Hello"), "a forgotten fingerprint sends nothing")
        let wrong = MacLink(host: "192.168.1.20", port: 17341, token: "phone-token", fingerprint: "not a fingerprint", allowPlainHTTP: true)
        XCTAssertEqual(wrong.pin, .invalid)
        XCTAssertNil(wrong.ask("Hello"), "a mistyped pin sends nothing, not even over plain HTTP")
    }

    func testOnlyThePinnedCertificateMatches() {
        let der = Data("a certificate".utf8)
        // A well-formed SHA-256 that is not this certificate's.
        let sha = "2C1ED8B4DE14D6F1C5FE3C5D37B7E7A1D1C8D2B8C4F2D3C8B0F5F2B0A6F1E9D2"
        XCTAssertFalse(PinnedTrust.matches(certificateDER: der, pin: sha), "a different hash does not match")
        let real = SHA256Helper.hex(der)
        XCTAssertTrue(PinnedTrust.matches(certificateDER: der, pin: real))
        XCTAssertTrue(PinnedTrust.matches(certificateDER: der, pin: real.lowercased()))
        XCTAssertFalse(PinnedTrust.matches(certificateDER: der, pin: ""))
    }
}

enum SHA256Helper {
    static func hex(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02X", $0) }.joined() }
}
