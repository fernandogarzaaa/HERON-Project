import XCTest
@testable import HeronCore
@testable import HeronUI

@MainActor
final class EvolutionOrderingTests: XCTestCase {
    func testOlderRefreshCannotReplaceANewerDecision() async throws {
        let source = StudioReplies()
        let store = EvolutionStore(fetch: { try await source.reply($0) })
        await store.load()
        let proposal = try XCTUnwrap(store.skillProposals.first)
        source.beforeDelivery = { await store.rejectSkill(proposal) }
        await store.refresh()
        XCTAssertEqual(store.skillProposals.map(\.status), ["rejected"])
        XCTAssertEqual(store.pendingProposalCount, 0)
        XCTAssertEqual(store.studioNote, "Rejected.")
    }

    func testRefreshAndActionFailuresStaySeparate() async throws {
        let store = EvolutionStore(fetch: { request in
            switch request {
            case .history: return Data(#"{"history":[]}"#.utf8)
            case .timeline: throw CoreError.failed("Timeline unavailable")
            case .idlePass: throw CoreError.failed("Idle pass refused")
            default: return Data("{}".utf8)
            }
        })
        await store.load()
        XCTAssertEqual(store.studioLoadError, "Timeline unavailable")
        XCTAssertNil(store.actionError)
        await store.runIdlePass()
        XCTAssertEqual(store.actionError, "Idle pass refused")
        XCTAssertEqual(store.studioLoadError, "Timeline unavailable")
        XCTAssertEqual(store.studioNote, "")
        XCTAssertNil(store.inFlight)
    }

    func testFailedRefreshAfterDecisionDoesNotOfferThatDecisionAgain() async throws {
        let source = StudioReplies(failAfterDecision: true)
        let store = EvolutionStore(fetch: { try await source.reply($0) })
        await store.load()
        let proposal = try XCTUnwrap(store.skillProposals.first)
        await store.rejectSkill(proposal)
        XCTAssertEqual(store.studioNote, "Rejected.")
        XCTAssertEqual(store.studioLoadError, "Proposals unavailable")
        XCTAssertNil(store.actionError)
        XCTAssertEqual(store.pendingProposalCount, 0)
        XCTAssertTrue(store.skillProposals.isEmpty)
        await store.rejectSkill(proposal)
        XCTAssertEqual(source.decisions, 1)
    }

    func testGoalAloneCannotStartAnEmptyRun() async {
        let store = EvolutionStore(fetch: { request in
            if case .createOrganismRun = request { XCTFail("A goal by itself has no steps to check.") }
            return Data("{}".utf8)
        })
        store.organismGoal = "Review a sample"
        await store.startOrganismRun()
        XCTAssertNotNil(store.actionError)
        XCTAssertTrue(store.studioNote.isEmpty)
        XCTAssertNil(store.inFlight)
    }
}

@MainActor
private final class StudioReplies {
    var beforeDelivery: (@MainActor () async -> Void)?
    private let failAfterDecision: Bool
    private(set) var decisions = 0

    init(failAfterDecision: Bool = false) {
        self.failAfterDecision = failAfterDecision
    }

    func reply(_ request: EvolutionRequest) async throws -> Data {
        switch request {
        case .history: return Data(#"{"history":[]}"#.utf8)
        case .proposals:
            if failAfterDecision && decisions != 0 { throw CoreError.failed("Proposals unavailable") }
            let status = decisions == 0 ? "pending" : "rejected"
            let action = beforeDelivery
            beforeDelivery = nil
            await action?()
            return Data(#"{"skills":[{"id":"s","status":"\#(status)","name":"review","diff":"+Review"}]}"#.utf8)
        case .rejectProposal:
            decisions += 1
            return Data(#"{"kind":"skill","proposal":{"id":"s","status":"rejected"}}"#.utf8)
        default: return Data("{}".utf8)
        }
    }
}
