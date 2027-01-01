import XCTest
@testable import HeronCore
@testable import HeronUI

@MainActor
final class EvolutionFlowTests: XCTestCase {
    func testReadyCandidatePostsANotificationAndAcceptSendsTheBoundApproval() async {
        let poster = Recorder()
        let state = State()
        let store = EvolutionStore(fetch: { @Sendable request in try await state.handle(request) }, poster: poster)
        await store.load()
        XCTAssertEqual(store.readyCount, 1)
        XCTAssertEqual(poster.titles, ["Evolution ready: Evolve: export a calendar"])
        XCTAssertEqual(store.notices.first?.identifier, "heron.evolution.ready.c1")
        await store.accept(store.candidates[0])
        XCTAssertEqual(state.acceptedSurface, "Desktop")
        XCTAssertEqual(state.acceptedTainted, false)
        XCTAssertEqual(state.acceptedHash, "abc")
        XCTAssertEqual(store.candidates.first?.status, "Verifying")
    }

    func testRejectDropsTheCandidateAndAPolicyFenceCannotBeAccepted() async {
        let state = State()
        state.fence = "deny_policy"
        state.status = "Proposed"
        let store = EvolutionStore(fetch: { @Sendable request in try await state.handle(request) })
        await store.load()
        XCTAssertEqual(store.readyCount, 0)
        XCTAssertFalse(store.candidates[0].fence.allowsAccept)
        await store.accept(store.candidates[0])
        XCTAssertNil(state.acceptedSurface, "Accept is not sent when the fence refuses")
        await store.reject(store.candidates[0])
        XCTAssertTrue(state.rejected)
        XCTAssertTrue(store.candidates.isEmpty)
    }
}

private final class Recorder: NotificationPosting {
    var titles: [String] = []
    func post(title: String, body: String, identifier: String, suggestion: Int?) { titles.append(title) }
}

private final class State: @unchecked Sendable {
    var fence = "owner_review"
    var status = "ReadyForReview"
    var acceptedSurface: String?
    var acceptedTainted: Bool?
    var acceptedHash: String?
    var rejected = false

    func handle(_ request: EvolutionRequest) async throws -> Data {
        switch request {
        case .signals:
            return Data(#"{"signals":[{"id":"s1","kind":"MissingCapability","location":"tools","summary":"no ics export","count":2,"origin_tainted":false,"version":"0.4.1","commit":"abc"}]}"#.utf8)
        case .candidates:
            if rejected { return Data(#"{"candidates":[]}"#.utf8) }
            return Data(candidateJSON.utf8)
        case .history:
            return Data(#"{"history":[]}"#.utf8)
        case .diagnose:
            return Data(#"{"candidates":[]}"#.utf8)
        case .accept(let body):
            let text = String(decoding: request.wire.body ?? Data(), as: UTF8.self)
            acceptedSurface = text.contains("\"surface\":\"Desktop\"") ? "Desktop" : "other"
            acceptedTainted = text.contains("\"approval_tainted\":true")
            acceptedHash = body.diffHash
            status = "Verifying"
            return Data(#"{"candidate":\#(one)}"#.utf8)
        case .reject:
            rejected = true
            status = "Rejected"
            return Data(#"{"candidate":\#(one)}"#.utf8)
        case .timeline, .memoryTimeline:
            return Data(#"{"items":[]}"#.utf8)
        case .proposals:
            return Data(#"{"memory":[],"skills":[]}"#.utf8)
        case .revisions:
            return Data(#"{"revisions":[]}"#.utf8)
        case .scorecards:
            return Data(#"{"scorecards":[]}"#.utf8)
        case .organismRuns:
            return Data(#"{"runs":[]}"#.utf8)
        default:
            return Data("{}".utf8)
        }
    }

    private var one: String {
        #"{"id":"c1","title":"Evolve: export a calendar","diagnosis":"No ics writer","proposed_plan":"Add one","diff_patch":"+export()","fence_verdict":"\#(fence)","status":"\#(status)","approval_nonce":"n","approval_diff_hash":"abc","approval_expires_at":10,"origin_tainted":false,"research_tainted":true,"regression_test_summary":"note","rollback_reason":"","references":[{"id":"r1","title":"iCalendar","url":"https://example.com/ics","source_kind":"web","summary":"spec","fetched_at":1,"research_tainted":true}]}"#
    }

    private var candidateJSON: String { #"{"candidates":[\#(one)]}"# }
}
