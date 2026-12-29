import XCTest
@testable import HeronCore
@testable import HeronUI

@MainActor
final class EvolutionStudioTests: XCTestCase {
    func testStudioDropsExpiredItemsAndDoesNotRestoreForgottenTitlesFromAnEarlierTimeline() async {
        let store = EvolutionStore(fetch: { request in
            switch request {
            case .signals: return Data(#"{"signals":[]}"#.utf8)
            case .candidates: return Data(#"{"candidates":[]}"#.utf8)
            case .history: return Data(#"{"history":[]}"#.utf8)
            case .timeline:
                return Data(#"{"items":[{"kind":"memory","id":"memory:2","title":"Forgotten"},{"kind":"evolution_signal","id":"s","title":"Signal","at":8},{"kind":"memory_proposal","id":"memory_proposal:old","title":"Old proposal","valid_until":1}]}"#.utf8)
            case .memoryTimeline:
                return Data(#"{"items":[{"kind":"memory","id":"memory:1","title":"Expired","valid_until":1},{"kind":"memory","id":"memory:3","title":"Current","valid_until":4102444800}]}"#.utf8)
            case .proposals:
                return Data(#"{"memory":[{"id":"old","status":"pending","valid_until":1,"detail":{"members":[{"id":1,"content":"Expired correction"}]}},{"id":"keep","status":"pending","valid_until":4102444800}]}"#.utf8)
            default: return Data("{}".utf8)
            }
        })
        await store.load()
        XCTAssertEqual(store.filteredTimeline.map(\.title), ["Signal", "Current"])
        XCTAssertEqual(store.memoryProposals.map(\.id), ["keep"])
        XCTAssertEqual(store.pendingProposalCount, 1)
        store.expireStudioMemories(at: Date(timeIntervalSince1970: 4_102_444_800))
        XCTAssertEqual(store.filteredTimeline.map(\.title), ["Signal"])
        XCTAssertTrue(store.memoryProposals.isEmpty)
        XCTAssertEqual(store.pendingProposalCount, 0)
    }

    func testRefreshLoadsTimelineProposalsRevisionsAndScorecards() async {
        let state = StudioState()
        let store = EvolutionStore(fetch: { @Sendable request in try await state.handle(request) })
        await store.load()
        XCTAssertEqual(store.evolutionTimeline.map(\.id), ["memory_proposal:m1"])
        XCTAssertEqual(store.memoryTimeline.map(\.kind), ["memory"])
        XCTAssertEqual(store.memoryProposals.map(\.id), ["m1"])
        XCTAssertEqual(store.skillProposals.map(\.id), ["s1"])
        XCTAssertEqual(store.revisions.map(\.id), ["r1"])
        XCTAssertEqual(store.scorecards.map(\.name), ["buffer"])
        XCTAssertEqual(store.pendingProposalCount, 2)
        store.timelineFilter = .memory
        XCTAssertTrue(store.filteredTimeline.allSatisfy(\.isMemory))
    }

    func testApproveRejectAndRollbackRefreshAndClearInFlight() async {
        let state = StudioState()
        let store = EvolutionStore(fetch: { @Sendable request in try await state.handle(request) })
        await store.load()
        await store.approveMemory(store.memoryProposals[0])
        XCTAssertEqual(state.approvedKeep, 1)
        XCTAssertEqual(store.memoryProposals[0].status, "approved")
        XCTAssertNil(store.inFlight)
        XCTAssertEqual(store.studioNote, "Approved.")

        await store.rejectSkill(store.skillProposals[0])
        XCTAssertTrue(state.rejectedSkill)
        XCTAssertEqual(store.skillProposals[0].status, "rejected")

        await store.rollback(store.revisions[0])
        XCTAssertTrue(state.rolledBack)
        XCTAssertTrue(store.revisions[0].isRolledBack)
        XCTAssertEqual(store.studioNote, "Rolled back.")
    }

    func testDesktopControlsAndErrorHandling() async {
        let state = StudioState()
        let store = EvolutionStore(fetch: { @Sendable request in try await state.handle(request) })
        await store.load()
        await store.runIdlePass()
        XCTAssertTrue(state.idle)
        await store.runConsolidate()
        XCTAssertTrue(state.consolidated)
        await store.runDistill()
        XCTAssertTrue(state.distilled)
        store.organismGoal = "Review a sample"
        store.organismSample = "The sky is blue."
        store.organismPhrase = "sky"
        await store.startOrganismRun()
        XCTAssertEqual(state.startedGoal, "Review a sample")
        XCTAssertEqual(store.organismRuns.map(\.goal), ["Review a sample"])
        XCTAssertEqual(store.organismRuns.first?.statusText, "Check queued")
        XCTAssertEqual(store.studioNote, "Text check submitted. Refresh to see its result.")
        XCTAssertTrue(store.organismSample.isEmpty)
        XCTAssertNil(store.actionError)

        state.failApprove = true
        await store.load()
        await store.approveSkill(store.skillProposals[0])
        XCTAssertEqual(store.actionError, "no")
        XCTAssertNil(store.inFlight)
    }

    func testEmptyStudioPayloadsDoNotFailThePage() async {
        let store = EvolutionStore(fetch: { @Sendable request in
            switch request {
            case .signals: return Data(#"{"signals":[]}"#.utf8)
            case .candidates: return Data(#"{"candidates":[]}"#.utf8)
            case .history: return Data(#"{"history":[]}"#.utf8)
            default: return Data("{}".utf8)
            }
        })
        await store.load()
        XCTAssertEqual(store.loadState, .loaded)
        XCTAssertTrue(store.studioIsEmpty)
        XCTAssertNil(store.actionError)
        XCTAssertTrue(store.desktopControlsAvailable)
    }

    func testFailedStudioFetchSurfacesAnError() async {
        let store = EvolutionStore(fetch: { @Sendable request in
            switch request {
            case .signals: return Data(#"{"signals":[]}"#.utf8)
            case .candidates: return Data(#"{"candidates":[]}"#.utf8)
            case .history: return Data(#"{"history":[]}"#.utf8)
            case .timeline: throw CoreError.failed("timeline unavailable")
            default: return Data("{}".utf8)
            }
        })
        await store.load()
        XCTAssertEqual(store.loadState, .loaded)
        XCTAssertEqual(store.studioLoadError, "timeline unavailable")
        XCTAssertNil(store.actionError)
        XCTAssertTrue(store.desktopControlsAvailable)
    }

    func testKeepNeverSendsAnApprovalWhenTheOtherMemoryIsMissing() async throws {
        let state = StudioState()
        let store = EvolutionStore(fetch: { request in
            if case .proposals = request {
                return Data(#"""
                {"memory":[{"id":"m1","status":"pending","memory_ids":[1,2],"detail":{"keep_id":1,
                    "members":[{"id":1,"content":"Lives in Lisbon","confirmed":false},{"id":2,"confirmed":false}]}}]}
                """#.utf8)
            }
            return try await state.handle(request)
        })
        await store.load()
        let proposal = try XCTUnwrap(store.memoryProposals.first)
        await store.approveMemory(proposal)
        XCTAssertNil(state.approvedKeep)
        XCTAssertNotNil(store.actionError)
        XCTAssertTrue(store.studioNote.isEmpty)
        XCTAssertNil(store.inFlight)
    }

    func testApprovingAMemoryProposalSendsTheChosenKeepId() async {
        let state = StudioState()
        state.contradiction = true
        let store = EvolutionStore(fetch: { @Sendable request in try await state.handle(request) })
        await store.load()
        XCTAssertEqual(store.memoryProposals[0].members.map(\.content), ["Lives in Lisbon", "Lives in Porto"])
        await store.approveMemory(store.memoryProposals[0], keepId: 2)
        XCTAssertEqual(state.approvedKeep, 2)
        XCTAssertEqual(store.memoryProposals.first?.keepId, 2)
        XCTAssertEqual(store.studioNote, "Approved.")
        XCTAssertNil(store.actionError)
    }

    func testAResponseWithoutTheRequestedCheckDoesNotClaimSuccessOrEraseTheInput() async {
        let store = EvolutionStore(fetch: { request in
            switch request {
            case .createOrganismRun: return Data(#"{"id":"run","status":"active","steps":[]}"#.utf8)
            case .history: return Data(#"{"history":[]}"#.utf8)
            default: return Data("{}".utf8)
            }
        })
        store.organismGoal = "Check example"
        store.organismSample = "The sky is blue."
        store.organismPhrase = "sky"
        await store.startOrganismRun()
        XCTAssertNotNil(store.actionError)
        XCTAssertTrue(store.studioNote.isEmpty)
        XCTAssertEqual(store.organismSample, "The sky is blue.")
        XCTAssertNil(store.inFlight)
    }

    func testPartialFailureStillShowsWorkingSectionsAndControls() async {
        let state = StudioState()
        let store = EvolutionStore(fetch: { request in
            switch request {
            case .signals: throw CoreError.failed("Signals unavailable")
            case .scorecards: throw CoreError.failed("Scorecards unavailable")
            default: return try await state.handle(request)
            }
        })
        await store.load()
        XCTAssertEqual(store.loadState, .loaded)
        XCTAssertTrue(store.desktopControlsAvailable)
        XCTAssertEqual(store.pendingProposalCount, 2)
        XCTAssertEqual(store.loadErrors[.signals], "Signals unavailable")
        XCTAssertEqual(store.loadErrors[.scorecards], "Scorecards unavailable")
        XCTAssertNil(store.actionError)
    }

    func testFailedKeepChoiceIsNotReportedAsApproved() async throws {
        let state = StudioState()
        let store = EvolutionStore(fetch: { request in
            if case .approveProposal = request {
                return Data(#"{"kind":"memory","proposal":{"id":"m1","status":"approved","detail":{"keep_id":1}}}"#.utf8)
            }
            return try await state.handle(request)
        })
        await store.load()
        let proposal = try XCTUnwrap(store.memoryProposals.first)
        await store.approveMemory(proposal, keepId: 2)
        XCTAssertNotNil(store.actionError)
        XCTAssertTrue(store.studioNote.isEmpty)
        XCTAssertNil(store.inFlight)
    }

    func testRollbackConflictSurfacesTheCoreMessage() async {
        let state = StudioState()
        state.failRollback = true
        let store = EvolutionStore(fetch: { @Sendable request in try await state.handle(request) })
        await store.load()
        await store.rollback(store.revisions[0])
        XCTAssertEqual(store.actionError, "a newer revision of that skill is still applied")
        XCTAssertNil(store.inFlight)
        XCTAssertFalse(state.rolledBack)
    }
}

private final class StudioState: @unchecked Sendable {
    var approvedKeep: Int64?
    var rejectedSkill = false
    var rolledBack = false
    var idle = false
    var consolidated = false
    var distilled = false
    var startedGoal: String?
    var failApprove = false
    var failRollback = false
    var contradiction = false
    var memoryStatus = "pending"
    var skillStatus = "pending"
    var revisionRolled: Int64 = 0
    var runsJSON = #"{"runs":[]}"#

    func handle(_ request: EvolutionRequest) async throws -> Data {
        switch request {
        case .signals: return Data(#"{"signals":[]}"#.utf8)
        case .candidates: return Data(#"{"candidates":[]}"#.utf8)
        case .history: return Data(#"{"history":[]}"#.utf8)
        case .timeline:
            return Data(#"{"items":[{"id":"memory_proposal:m1","kind":"memory_proposal","at":20,"title":"Keep one","status":"\#(memoryStatus)","tainted":false}]}"#.utf8)
        case .memoryTimeline:
            return Data(#"{"items":[{"id":"memory:1","kind":"memory","at":10,"title":"Lives in Lisbon","status":"waiting","tainted":true}]}"#.utf8)
        case .proposals:
            if contradiction {
                return Data(#"""
                {"memory":[{"id":"m1","kind":"contradiction","status":"\#(memoryStatus)","memory_ids":[1,2],"summary":"2 waiting memories disagree. Choose which wording to keep.","detail":{"keep_id":\#(approvedKeep ?? 1),"members":[{"id":1,"content":"Lives in Lisbon","source":"outside","confirmed":false,"outside":true},{"id":2,"content":"Lives in Porto","source":"user","confirmed":false,"outside":false}]},"origin_tainted":true,"outside":true,"created_at":20,"decided_at":0}],
                 "skills":[{"id":"s1","kind":"skill","status":"\#(skillStatus)","name":"buffer","title":"Offer a buffer","body":"Always.","diff":"+x","previous_body":"","signal_ids":[],"origin_tainted":false,"created_at":21,"decided_at":0}]}
                """#.utf8)
            }
            return Data(#"""
            {"memory":[{"id":"m1","kind":"duplicate","status":"\#(memoryStatus)","memory_ids":[1,2],"summary":"Keep one","detail":{"keep_id":\#(approvedKeep ?? 1),"members":[{"id":1,"content":"Lives in Lisbon","source":"user","confirmed":false,"outside":false},{"id":2,"content":"Lives in Lisbon near the river","source":"user","confirmed":false,"outside":false}]},"origin_tainted":false,"outside":false,"created_at":20,"decided_at":0}],
             "skills":[{"id":"s1","kind":"skill","status":"\#(skillStatus)","name":"buffer","title":"Offer a buffer","body":"Always.","diff":"+x","previous_body":"","signal_ids":[],"origin_tainted":false,"created_at":21,"decided_at":0}]}
            """#.utf8)
        case .approveProposal(let id, let keepId):
            if failApprove { throw CoreError.failed("no") }
            if id == "s1" {
                skillStatus = "applied"
                return Data(#"{"kind":"skill","proposal":{"id":"s1","status":"applied"}}"#.utf8)
            }
            approvedKeep = keepId
            memoryStatus = "approved"
            return Data(#"{"kind":"memory","proposal":{"id":"m1","kind":"duplicate","status":"approved","memory_ids":[1,2],"summary":"Keep one","detail":{"keep_id":\#(keepId ?? 1)},"origin_tainted":false,"outside":false,"created_at":20,"decided_at":22}}"#.utf8)
        case .rejectProposal:
            rejectedSkill = true
            skillStatus = "rejected"
            return Data(#"{"kind":"skill","proposal":{"id":"s1","kind":"skill","status":"rejected","name":"buffer","title":"Offer a buffer","body":"Always.","diff":"+x","previous_body":"","signal_ids":[],"origin_tainted":false,"created_at":21,"decided_at":22}}"#.utf8)
        case .revisions:
            return Data(#"{"revisions":[{"id":"r1","proposal_id":"s1","name":"buffer","previous_body":"","new_body":"x","diff":"+x","applied_at":12,"rolled_back_at":\#(revisionRolled)}]}"#.utf8)
        case .rollbackRevision:
            if failRollback { throw CoreError.failed("a newer revision of that skill is still applied") }
            rolledBack = true
            revisionRolled = 30
            return Data(#"{"revision":{"id":"r1","proposal_id":"s1","name":"buffer","previous_body":"","new_body":"x","diff":"+x","applied_at":12,"rolled_back_at":30}}"#.utf8)
        case .scorecards:
            return Data(#"{"scorecards":[{"name":"buffer","uses":1,"successes":1,"failures":0,"done_check_pass":1,"done_check_fail":0,"undo_count":0,"updated_at":13,"done_check_pass_rate":1}]}"#.utf8)
        case .idlePass:
            idle = true
            return Data(#"{"memory_proposals":[],"skill_proposals":[]}"#.utf8)
        case .consolidate:
            consolidated = true
            return Data(#"{"proposals":[]}"#.utf8)
        case .distill:
            distilled = true
            return Data(#"{"proposals":[]}"#.utf8)
        case .organismRuns:
            return Data(runsJSON.utf8)
        case .createOrganismRun(let plan):
            startedGoal = plan.goal
            let body = try XCTUnwrap(request.wire.body)
            var run = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
            run["id"] = "run1"
            run["status"] = "active"
            runsJSON = String(decoding: try JSONSerialization.data(withJSONObject: ["runs": [run]]), as: UTF8.self)
            return try JSONSerialization.data(withJSONObject: run)
        default:
            return Data("{}".utf8)
        }
    }
}
