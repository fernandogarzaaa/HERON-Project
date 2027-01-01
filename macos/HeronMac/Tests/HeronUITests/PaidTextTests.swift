import XCTest
import HeronCore
@testable import HeronUI

@MainActor
final class PaidTextTests: XCTestCase {
    private func client() -> PreviewCoreClient {
        PreviewCoreClient(endpoint: CoreEndpoint(port: 1, token: "fixture", backgroundOwner: true, version: "test"),
                          now: Date(timeIntervalSince1970: 100))
    }

    func testApprovalIsBoundToTheDraftAndCanOnlyBeUsedOnce() async throws {
        let client = client()
        let count = Sends()
        client.interceptPaidText { request in
            switch request {
            case .status:
                return Data(#"{"model":"claude-opus-5-6"}"#.utf8)
            case .quote:
                return Data(#"{"check":"local","model":"claude-opus-5-6","expires":200,"reserved_usd":0.02,"output_limit":1024}"#.utf8)
            case let .confirm(session, question, check):
                await count.add()
                XCTAssertNil(session)
                XCTAssertEqual(question, "A story")
                XCTAssertEqual(check, "local")
                throw CoreError.failed("No receipt")
            default: throw CoreError.failed("Unexpected document review")
            }
        }
        let chat = ChatStore(client: client, now: { Date(timeIntervalSince1970: 100) })
        await chat.refreshTextOffer()
        chat.composer = "A story"
        await chat.reviewTextRequest()
        let stale = try XCTUnwrap(chat.textPreview)
        XCTAssertEqual(stale.reservedUsd, 0.02)
        chat.composer = "Changed"
        await chat.confirmTextRequest(stale)
        let initial = await count.total
        XCTAssertEqual(initial, 0)
        chat.composer = "A story"
        await chat.reviewTextRequest()
        let fresh = try XCTUnwrap(chat.textPreview)
        await chat.confirmTextRequest(fresh)
        await chat.confirmTextRequest(fresh)
        let finalCount = await count.total
        XCTAssertEqual(finalCount, 1)
        XCTAssertFalse(chat.textPending)
        XCTAssertNil(chat.textPreview)
        XCTAssertEqual(chat.composer, "A story")
        XCTAssertNotNil(chat.composerError)
    }

    func testExpiredContinuationNeverCallsProviderAndNewConversationClearsIt() async throws {
        let client = client()
        client.interceptPaidText { request in
            guard case .status = request else {
                XCTFail("Expired offer was submitted")
                throw CoreError.failed("Expired")
            }
            return Data(#"{"model":"claude-opus-5-6","offer":{"check":"local","model":"claude-opus-5-6","expires":100,"reserved_usd":0.02,"output_limit":1024}}"#.utf8)
        }
        let chat = ChatStore(client: client, now: { Date(timeIntervalSince1970: 100) })
        await chat.refreshTextOffer()
        let offer = try XCTUnwrap(chat.continuation)
        await chat.confirmTextRequest(offer)
        XCTAssertNil(chat.composerError)
        chat.startNewConversation()
        XCTAssertNil(chat.continuation)
    }

    private actor Sends {
        private(set) var total = 0
        func add() { total += 1 }
    }
}
