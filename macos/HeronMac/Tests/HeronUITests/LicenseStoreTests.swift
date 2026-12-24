import XCTest
import HeronCore
@testable import HeronUI

@MainActor
final class LicenseStoreTests: XCTestCase {
    nonisolated static func answer(_ state: String, hint: String? = nil, buy: String = "https://shop.example/heron") -> Data {
        let hint = hint.map { "\"\($0)\"" } ?? "null"
        return Data(#"{"state":"\#(state)","works":true,"message":"Words.","name":"Heron","price":"$50","buy_url":"\#(buy)","test":true,"source":null,"key_hint":\#(hint)}"#.utf8)
    }

    func testNothingIsSaidWhileHeronIsNotSold() async {
        let store = LicenseStore(client: PreviewCoreClient())
        await store.load()
        XCTAssertEqual(store.license?.isSold, false)
    }

    func testAKeyIsSentTrimmedAndThenForgotten() async {
        let client = PreviewCoreClient()
        client.interceptLicense { request in
            switch request {
            case .show: return Self.answer("to_buy")
            case .activate(let key):
                XCTAssertEqual(key, "HERON-1")
                return Self.answer("bought", hint: "…ON-1")
            case .remove: return Self.answer("to_buy")
            }
        }
        let store = LicenseStore(client: client)
        await store.load()
        XCTAssertEqual(store.license?.canBuy, true)
        XCTAssertFalse(store.canAdd)
        store.key = "  HERON-1\n"
        await store.add()
        XCTAssertEqual(store.license?.state, "bought")
        XCTAssertEqual(store.license?.keyHint, "…ON-1")
        XCTAssertEqual(store.key, "")
        XCTAssertNil(store.license?.buyPage)
        await store.remove()
        XCTAssertEqual(store.license?.state, "to_buy")
    }

    func testARefusedKeyStaysInTheBoxWithTheReason() async {
        let client = PreviewCoreClient()
        client.interceptLicense { request in
            if case .activate = request { throw CoreError.failed("That key was not found.") }
            return Self.answer("to_buy")
        }
        let store = LicenseStore(client: client)
        await store.load()
        store.key = "WRONG"
        await store.add()
        XCTAssertEqual(store.error, "That key was not found.")
        XCTAssertEqual(store.key, "WRONG")
        XCTAssertEqual(store.license?.state, "to_buy")
    }

    func testOnlyASafeWebPageCanBeOpenedToBuy() async throws {
        for (address, opens) in [("https://shop.example/heron", true), ("", false), ("file:///etc/hosts", false)] {
            let client = PreviewCoreClient()
            client.interceptLicense { _ in Self.answer("to_buy", buy: address) }
            let license = try await client.currentLicense()
            XCTAssertEqual(license.buyPage != nil, opens, address)
        }
    }

    func testAHeldReplyLeadsToTheLicense() {
        let card = ChatErrorCard.from(message: "Heron costs $50.", code: "license_needed", provider: nil, version: nil)
        XCTAssertEqual(card.text, "Heron costs $50.")
        XCTAssertEqual(card.actions, [.license])
    }
}
