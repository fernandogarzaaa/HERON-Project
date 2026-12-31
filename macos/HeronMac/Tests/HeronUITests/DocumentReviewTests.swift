import os
import XCTest
import HeronCore
@testable import HeronUI

@MainActor
final class DocumentReviewTests: XCTestCase {
    private func makeClient() -> PreviewCoreClient {
        PreviewCoreClient(endpoint: CoreEndpoint(port: 1, token: "fixture", backgroundOwner: true, version: "test"),
                          now: Date(timeIntervalSince1970: 100))
    }

    private nonisolated static let prices = Data(#"{"model":"gpt-6-luna","check":"local","expires":200,"choices":[{"window":"standard","estimate_usd":0.02,"reserved_usd":0.03,"discount":0},{"window":"8h","estimate_usd":0.012,"reserved_usd":0.018,"discount":40}]}"#.utf8)
    private nonisolated static let waiting = #"{"id":"fixture","model":"gpt-6-luna","window":"8h","status":"queued","created":100,"reserved_usd":0.018}"#

    func testChangingTextRevokesConfirmationAndDelayedRequiresExplicitStorage() async throws {
        let client = makeClient()
        client.interceptPaidText { request in
            guard case .reviewPrices = request else { throw CoreError.failed("Unexpected request") }
            return Self.prices
        }
        let now = Date(timeIntervalSince1970: 100)
        let store = DocumentReviewStore(client: client, now: { now })
        store.document.text = "Water report"
        store.document.reviewed = true
        await store.compare()
        let standard = try XCTUnwrap(store.prices?.choices.first)
        let delayed = try XCTUnwrap(store.prices?.choices.last)
        XCTAssertTrue(store.canSubmit(standard, at: now))
        store.storageOK = true
        XCTAssertFalse(store.canSubmit(delayed, at: now))
        store.document.nonurgent = true
        store.document.strictRetention = false
        XCTAssertNil(store.prices)
        await store.compare()
        XCTAssertFalse(store.canSubmit(delayed, at: now))
        store.storageOK = true
        XCTAssertTrue(store.canSubmit(delayed, at: now))
        XCTAssertFalse(store.canSubmit(delayed, at: Date(timeIntervalSince1970: 200)))
        store.document.text += " revision"
        XCTAssertFalse(store.document.reviewed)
        XCTAssertFalse(store.storageOK)
        XCTAssertFalse(store.canSubmit(delayed, at: now))
    }

    func testReloadChecksOnlyTheOriginalReviewAndNeverCreatesAnotherRequest() async throws {
        let client = makeClient()
        let count = Submissions()
        client.interceptPaidText { request in
            switch request {
            case .reviewPrices:
                return Self.prices
            case let .submitReview(document, check, window, consent):
                XCTAssertTrue(document.reviewed && consent)
                XCTAssertEqual(check, "local")
                XCTAssertEqual(window, .eight)
                await count.add()
                return Data(Self.waiting.utf8)
            case .savedReviews:
                return Data("{\"reviews\":[\(Self.waiting)]}".utf8)
            case .refreshReview("fixture"):
                return Data(#"{"id":"fixture","model":"gpt-6-luna","window":"8h","status":"completed","created":100,"reserved_usd":0.018,"charged_usd":0.012,"text":"Check the dates."}"#.utf8)
            default: throw CoreError.failed("Unexpected request")
            }
        }
        let first = DocumentReviewStore(client: client, now: { Date(timeIntervalSince1970: 100) })
        first.document.text = "Water report"
        first.document.nonurgent = true
        first.document.strictRetention = false
        first.document.reviewed = true
        await first.compare()
        let delayed = try XCTUnwrap(first.prices?.choices.last)
        first.storageOK = true
        await first.submit(delayed)
        await first.submit(delayed)
        XCTAssertEqual(first.saved.first?.status, .queued)
        let restored = DocumentReviewStore(client: client)
        await restored.load()
        let queued = try XCTUnwrap(restored.saved.first)
        await restored.check(queued)
        await restored.check(queued)
        XCTAssertEqual(restored.saved.first?.text, "Check the dates.")
        let submitted = await count.total
        XCTAssertEqual(submitted, 1)
    }

    func testAnIncompletePriceCannotAuthorizeAReview() async throws {
        let client = makeClient()
        client.interceptPaidText { request in
            guard case .reviewPrices = request else { throw CoreError.failed("Unexpected request") }
            return Data(#"{"check":"local","expires":200,"choices":[{"window":"standard","estimate_usd":0.02,"reserved_usd":0.03,"discount":0}]}"#.utf8)
        }
        let now = Date(timeIntervalSince1970: 100)
        let store = DocumentReviewStore(client: client, now: { now })
        store.document.text = "Water report"
        store.document.reviewed = true
        await store.compare()
        XCTAssertNil(store.prices)
        XCTAssertNotNil(store.problem)
    }

    func testAReviewWithoutAnAnswerCanBeRemovedOnceItIsOldEnough() async throws {
        let client = makeClient()
        let asked = OSAllocatedUnfairLock(initialState: [PaidTextRequest]())
        client.interceptPaidText { request in
            if request == .savedReviews { return Data("{\"reviews\":[\(Self.waiting)]}".utf8) }
            let first = asked.withLock { $0.append(request); return $0.count == 1 }
            if first { throw CoreError.failed("Usage changed.") }
            return Data(#"{"discarded":true}"#.utf8)
        }
        var now = Date(timeIntervalSince1970: 999)
        let store = DocumentReviewStore(client: client, now: { now })
        await store.load()
        let stuck = try XCTUnwrap(store.saved.first)
        await store.remove(stuck, charged: false)
        XCTAssertEqual(asked.withLock { $0 }, [], "it may still be on its way")
        now = Date(timeIntervalSince1970: 1000)
        await store.remove(stuck, charged: false)
        XCTAssertEqual(store.problem, "Usage changed.")
        XCTAssertEqual(store.saved, [stuck])
        await store.remove(stuck, charged: false)
        XCTAssertEqual(asked.withLock { $0 }, [.discardReview("fixture", charged: false), .discardReview("fixture", charged: false)])
        XCTAssertTrue(store.saved.isEmpty)
        XCTAssertNil(store.problem)
        XCTAssertNotNil(store.notice)
    }

    func testReloadAfterAnErrorShowsTheCurrentReceiptWithoutAnOldWarning() async throws {
        let client = makeClient()
        let store = DocumentReviewStore(client: client)
        client.interceptPaidText { _ in throw CoreError.failed("Offline") }
        await store.load()
        XCTAssertNotNil(store.problem)
        client.interceptPaidText { _ in Data("{\"reviews\":[\(Self.waiting)]}".utf8) }
        await store.load()
        XCTAssertNil(store.problem)
        XCTAssertEqual(store.saved.first?.status, .queued)
    }

    private actor Submissions {
        private(set) var total = 0
        func add() { total += 1 }
    }
}
