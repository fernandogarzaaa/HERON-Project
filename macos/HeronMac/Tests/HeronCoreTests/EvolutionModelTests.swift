import XCTest
@testable import HeronCore

final class EvolutionModelTests: XCTestCase {
    func testCandidateAndReferencesDecodeWithTaint() throws {
        let json = """
        {"candidates":[{
          "id":"c1","title":"Evolve: export a calendar","diagnosis":"No ics writer",
          "proposed_plan":"Add one","diff_patch":"+export()","fence_verdict":"owner_review",
          "status":"ReadyForReview","approval_nonce":"n","approval_diff_hash":"abc",
          "approval_expires_at":10,"origin_tainted":false,"research_tainted":true,
          "regression_test_summary":"note","rollback_reason":"",
          "references":[{"id":"r1","title":"iCalendar","url":"https://example.com/ics","source_kind":"web","summary":"spec","fetched_at":1,"research_tainted":true}]
        }]}
        """.data(using: .utf8)!
        let candidates = try EvolutionWire.candidates(json)
        XCTAssertEqual(candidates.count, 1)
        XCTAssertTrue(candidates[0].researchTainted)
        XCTAssertTrue(candidates[0].references[0].researchTainted)
        XCTAssertEqual(candidates[0].fence, .ownerReview)
        XCTAssertTrue(candidates[0].isReady)
        XCTAssertEqual(EvolutionReadyNotice.from(candidate: candidates[0])?.title, "Evolution ready: Evolve: export a calendar")
    }

    func testFenceBadgeRefusesTaintAndPolicyLoosening() {
        XCTAssertFalse(FenceBadge.denyTainted.allowsAccept)
        XCTAssertFalse(FenceBadge.denyPolicy.allowsAccept)
        XCTAssertFalse(FenceBadge.deny.allowsAccept)
        XCTAssertTrue(FenceBadge.ownerReview.allowsAccept)
        XCTAssertTrue(FenceBadge.fenced.allowsAccept)
        XCTAssertEqual(FenceBadge(rawValue: "deny_policy"), .denyPolicy)
    }

    func testAcceptWireIsDesktopAndNotTainted() {
        let candidate = sample()
        let wire = EvolutionRequest.accept(EvolutionAccept(candidate: candidate, now: Date(timeIntervalSince1970: 1_700_000_000))).wire
        XCTAssertEqual(wire.method, "POST")
        let body = String(decoding: wire.body ?? Data(), as: UTF8.self)
        XCTAssertTrue(body.contains("\"surface\":\"Desktop\""), body)
        XCTAssertTrue(body.contains("\"approval_tainted\":false"), body)
        XCTAssertTrue(body.contains("\"nonce\":\"n\""), body)
        XCTAssertTrue(body.contains("\"diff_hash\":\"abc\""), body)
    }

    private func sample() -> EvolutionCandidate {
        let json = """
        {"id":"c1","title":"Evolve: gap","diagnosis":"d","proposed_plan":"p","diff_patch":"+x",
         "fence_verdict":"fenced","status":"ReadyForReview","approval_nonce":"n","approval_diff_hash":"abc",
         "approval_expires_at":10,"origin_tainted":false,"research_tainted":true,"regression_test_summary":"",
         "rollback_reason":"","references":[]}
        """.data(using: .utf8)!
        return try! EvolutionWire.candidates(Data("{\"candidates\":[\(String(decoding: json, as: UTF8.self))]}".utf8))[0]
    }
}
