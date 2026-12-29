import XCTest
@testable import HeronCore

final class SelfEvolutionModelTests: XCTestCase {
    func testTimelineDecodesFullAndEmptyPayloads() throws {
        let full = Data(#"""
        {"items":[{"id":"memory_proposal:p1","kind":"memory_proposal","at":1700000000,"title":"Two waiting memories say the same thing.","status":"pending","tainted":true,"detail":{"proposal":{"id":"p1"}}}]}
        """#.utf8)
        let items = try SelfEvolutionWire.timeline(full)
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(items[0].id, "memory_proposal:p1")
        XCTAssertEqual(items[0].kind, "memory_proposal")
        XCTAssertEqual(items[0].at, 1_700_000_000)
        XCTAssertTrue(items[0].tainted)
        XCTAssertTrue(items[0].isMemory)

        XCTAssertEqual(try SelfEvolutionWire.timeline(Data("{}".utf8)), [])
        XCTAssertEqual(try SelfEvolutionWire.timeline(Data(#"{"items":[]}"#.utf8)), [])
        let partial = try SelfEvolutionWire.timeline(Data(#"{"items":[{}]}"#.utf8))
        XCTAssertEqual(partial[0].id, "")
        XCTAssertEqual(partial[0].kind, "")
        XCTAssertFalse(partial[0].tainted)
    }

    func testProposalsRevisionsAndScorecardsDecodeFullAndMinimal() throws {
        let proposals = try SelfEvolutionWire.proposals(Data(#"""
        {"memory":[{"id":"m1","kind":"duplicate","status":"pending","memory_ids":[1,2],"summary":"Keep one","detail":{"keep_id":1},"origin_tainted":false,"outside":true,"created_at":10,"decided_at":0}],
         "skills":[{"id":"s1","kind":"skill","status":"pending","name":"buffer","title":"Offer a buffer","body":"Always offer 15 minutes.","diff":"+buffer","previous_body":"","signal_ids":["sig"],"origin_tainted":false,"created_at":11,"decided_at":0}]}
        """#.utf8))
        XCTAssertEqual(proposals.memory[0].keepId, 1)
        XCTAssertEqual(proposals.memory[0].memoryIds, [1, 2])
        XCTAssertTrue(proposals.memory[0].outside)
        XCTAssertTrue(proposals.memory[0].members.isEmpty)
        XCTAssertEqual(proposals.skills[0].diff, "+buffer")
        XCTAssertTrue(proposals.skills[0].isPending)

        let empty = try SelfEvolutionWire.proposals(Data("{}".utf8))
        XCTAssertEqual(empty.memory, [])
        XCTAssertEqual(empty.skills, [])

        let revisions = try SelfEvolutionWire.revisions(Data(#"{"revisions":[{"id":"r1","proposal_id":"s1","name":"buffer","previous_body":"","new_body":"x","diff":"+x","applied_at":12,"rolled_back_at":0}]}"#.utf8))
        XCTAssertEqual(revisions[0].name, "buffer")
        XCTAssertFalse(revisions[0].isRolledBack)
        XCTAssertEqual(try SelfEvolutionWire.revisions(Data("{}".utf8)), [])

        let cards = try SelfEvolutionWire.scorecards(Data(#"{"scorecards":[{"name":"buffer","uses":2,"successes":1,"failures":1,"done_check_pass":1,"done_check_fail":1,"undo_count":0,"updated_at":13,"done_check_pass_rate":0.5}]}"#.utf8))
        XCTAssertEqual(cards[0].doneCheckPassRate, 0.5)
        XCTAssertEqual(try SelfEvolutionWire.scorecards(Data(#"{"scorecards":[{}]}"#.utf8))[0].uses, 0)
    }

    func testIdlePassConsolidateDistillAndOrganismRunDecode() throws {
        let idle = try SelfEvolutionWire.idlePass(Data(#"{"memory_proposals":[],"skill_proposals":[]}"#.utf8))
        XCTAssertTrue(idle.memoryProposals.isEmpty)
        XCTAssertTrue(try SelfEvolutionWire.idlePass(Data("{}".utf8)).skillProposals.isEmpty)

        XCTAssertEqual(try SelfEvolutionWire.memoryProposals(Data(#"{"proposals":[]}"#.utf8)), [])
        XCTAssertEqual(try SelfEvolutionWire.skillProposals(Data("{}".utf8)), [])

        let run = try SelfEvolutionWire.organismRun(Data(#"{"id":"run1","goal":"Ship","status":"active","stop_reason":"","iteration":0,"created_at":1,"updated_at":1}"#.utf8))
        XCTAssertEqual(run.goal, "Ship")
        XCTAssertEqual(try SelfEvolutionWire.organismRuns(Data("{}".utf8)), [])
        let partial = try SelfEvolutionWire.organismRun(Data("{}".utf8))
        XCTAssertEqual(partial.id, "")
        XCTAssertEqual(partial.status, "")
    }

    func testMemoryProposalDecodesDetailMembersFromTheLiveShape() throws {
        let proposals = try SelfEvolutionWire.proposals(Data(#"""
        {"memory":[{"id":"m2","kind":"contradiction","status":"pending","memory_ids":[4,5],"summary":"2 waiting memories disagree. Choose which wording to keep.","detail":{"keep_id":4,"members":[{"id":4,"content":"The user lives in Lisbon","source":"outside","confirmed":false,"outside":true},{"id":5,"content":"The user lives in Porto","source":"user","confirmed":false,"outside":false}],"never_auto_confirm":true,"outside":true},"origin_tainted":true,"outside":true,"created_at":10,"decided_at":0}],"skills":[]}
        """#.utf8))
        XCTAssertEqual(proposals.memory[0].members.map(\.id), [4, 5])
        XCTAssertEqual(proposals.memory[0].members[0].content, "The user lives in Lisbon")
        XCTAssertEqual(proposals.memory[0].members[1].source, "user")
        XCTAssertTrue(proposals.memory[0].members[0].outside)
        XCTAssertTrue(proposals.memory[0].needsKeepChoice)
        XCTAssertEqual(proposals.memory[0].keepId, 4)
    }

    func testStudioRoutesMatchTheLiveHandlers() {
        XCTAssertEqual(EvolutionRequest.timeline.wire.path, "/evolution/timeline")
        XCTAssertEqual(EvolutionRequest.memoryTimeline.wire.path, "/memory/timeline")
        XCTAssertEqual(EvolutionRequest.proposals.wire.path, "/evolution/proposals")
        XCTAssertEqual(EvolutionRequest.revisions.wire.path, "/evolution/revisions")
        XCTAssertEqual(EvolutionRequest.scorecards.wire.path, "/evolution/scorecards")
        XCTAssertEqual(EvolutionRequest.idlePass.wire.method, "POST")
        XCTAssertEqual(EvolutionRequest.idlePass.wire.path, "/evolution/idle-pass")
        XCTAssertEqual(EvolutionRequest.consolidate.wire.path, "/evolution/consolidate")
        XCTAssertEqual(EvolutionRequest.distill.wire.path, "/evolution/distill")
        XCTAssertEqual(EvolutionRequest.organismRuns.wire.path, "/organism/runs")
        let approve = EvolutionRequest.approveProposal(id: "m1", keepId: 4).wire
        XCTAssertEqual(approve.path, "/evolution/proposals/m1/approve")
        XCTAssertTrue(String(decoding: approve.body ?? Data(), as: UTF8.self).contains("\"keep_id\":4"))
        XCTAssertEqual(EvolutionRequest.rejectProposal("m1").wire.path, "/evolution/proposals/m1/reject")
        XCTAssertEqual(EvolutionRequest.rollbackRevision("r1").wire.path, "/evolution/revisions/r1/rollback")
    }
}

extension SelfEvolutionModelTests {
    func testTextCheckUsesTheSuppliedTextAndOneFixedReadOnlyStep() throws {
        let plan = try XCTUnwrap(EvolutionTextCheck(goal: " Review a sample ", sample: "The sky is blue.", phrase: "sky"))
        let route = EvolutionRequest.createOrganismRun(plan).wire
        XCTAssertEqual(route.path, "/organism/runs")
        XCTAssertEqual(route.method, "POST")
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(route.body)) as? NSDictionary)
        let expected = Data(#"""
        {
          "goal":"Review a sample","tainted":true,"taint_sources":["sample_text"],
          "steps":[{"id":"sample","tool":"check_text","effect":"local_read","summary":"Check supplied text","output":"The sky is blue.","max_attempts":1}],
          "acceptance":[{"id":"phrase","description":"Sample contains the expected phrase","check":{"kind":"output_contains","step":"sample","text":"sky"}}]
        }
        """#.utf8)
        XCTAssertEqual(body, try JSONSerialization.jsonObject(with: expected) as? NSDictionary)
        XCTAssertNil(EvolutionTextCheck(goal: " ", sample: "sample", phrase: "test"))
        XCTAssertNil(EvolutionTextCheck(goal: "Review", sample: "\n", phrase: "test"))
        XCTAssertNil(EvolutionTextCheck(goal: "Review", sample: "sample", phrase: "  "))
    }

    func testPersistentRunReportsOnlyWhatActuallyHappened() throws {
        let runs = try SelfEvolutionWire.organismRuns(Data(#"""
        {"runs":[
          {"status":"completed","iteration":0,"steps":[]},
          {"status":"active","iteration":1,"hold":"approval:sample"},
          {"status":"active","iteration":1,"hold":"owner_confirmation"},
          {"status":"completed","iteration":1,"goal":"Review","outputs":{"sample":"Sun"},"steps":[{"id":"sample","tool":"check_text","effect":"local_read","status":"done","output":"Sun"}],"acceptance":[{"check":{"kind":"output_contains","step":"sample","text":"Sun"}}]},
          {"status":"budget_exhausted","iteration":1,"goal":"Review","outputs":{"sample":"Sun"},"steps":[{"id":"sample","tool":"check_text","effect":"local_read","status":"failed","output":"Sun"}],"acceptance":[{"check":{"kind":"output_contains","step":"sample","text":"Rain"}}]},
          {"status":"budget_exhausted","iteration":1,"goal":"Review","outputs":{},"steps":[{"id":"sample","tool":"check_text","effect":"local_read","status":"failed","output":"Sun"}],"acceptance":[{"check":{"kind":"output_contains","step":"sample","text":"Rain"}}]},
          {"status":"completed","iteration":3},
          {"status":"paused","hold":"approval:sample"},
          {"status":"cancelled"}
        ]}
        """#.utf8))
        XCTAssertEqual(runs.map(\.statusText), [
            "No steps ran", "Step blocked", "Waiting for confirmation", "Phrase found",
            "Phrase not found", "Stopped", "Completed", "Paused", "Cancelled",
        ])
    }

    func testMissingOrMismatchedProposalDetailsCannotBeApproved() throws {
        var items = try SelfEvolutionWire.proposals(Data(#"""
        {"memory":[
          {"status":"pending","memory_ids":[1,2],"detail":{"keep_id":1}},
          {"status":"pending","memory_ids":[1,2],"detail":{"keep_id":1,"members":[{"id":1,"content":"A","confirmed":false},{"id":3,"content":"B","confirmed":false}]}},
          {"status":"pending","memory_ids":[1,2],"detail":{"keep_id":1,"members":[{"id":1,"content":"A","confirmed":false},{"id":2,"content":"B","confirmed":true}]}},
          {"status":"pending","memory_ids":[1,2],"detail":{"keep_id":1,"members":[{"id":1,"content":"A","confirmed":false},{"id":2,"content":"B","confirmed":false}]}}
        ]}
        """#.utf8)).memory
        XCTAssertEqual(items.map { $0.canKeep(1) }, [false, false, false, true])
        XCTAssertFalse(items[3].canKeep(3))
        XCTAssertFalse(items[3].canKeep(nil))
        items[3].status = "approved"
        XCTAssertFalse(items[3].canKeep(1))
        XCTAssertThrowsError(try SelfEvolutionWire.proposals(Data(#"{"memory":[{"detail":{"members":"bad data"}}]}"#.utf8)))
    }

    func testEveryMemoryNeedsReadableWordingAndAnExplicitWaitingState() throws {
        let items = try SelfEvolutionWire.proposals(Data(#"""
        {"memory":[
          {"id":"ids","status":"pending","memory_ids":[1,2],"detail":{"members":[{"id":1},{"id":2}]}},
          {"id":"absent","status":"pending","memory_ids":[1,2],"detail":{"members":[{"id":1,"confirmed":false},{"id":2,"content":"Two","confirmed":false}]}},
          {"id":"blank","status":"pending","memory_ids":[1,2],"detail":{"members":[{"id":1,"content":"One","confirmed":false},{"id":2,"content":"\n \t\u200b","confirmed":false}]}},
          {"id":"unknown","status":"pending","memory_ids":[1,2],"detail":{"members":[{"id":1,"content":"One"},{"id":2,"content":"Two","confirmed":false}]}},
          {"id":"null","status":"pending","memory_ids":[1,2],"detail":{"members":[{"id":1,"content":"One","confirmed":false},{"id":2,"content":"Two","confirmed":null}]}},
          {"id":"ok","status":"pending","memory_ids":[1,2],"detail":{"members":[{"id":1,"content":"🍵","confirmed":false},{"id":2,"content":"茶","confirmed":false}]}}
        ]}
        """#.utf8)).memory
        XCTAssertEqual(items.filter { $0.canKeep(1) }.map(\.id), ["ok"])
        XCTAssertEqual(items.filter { $0.canKeep(2) }.map(\.id), ["ok"])
    }

    func testScorecardDistinguishesNoChecksFromNoPasses() throws {
        let cards = try SelfEvolutionWire.scorecards(Data(#"""
        {"scorecards":[
          {"name":"new","done_check_pass":0,"done_check_fail":0,"done_check_pass_rate":0},
          {"name":"failed","done_check_pass":0,"done_check_fail":2,"done_check_pass_rate":0},
          {"name":"mixed","done_check_pass":2,"done_check_fail":1,"done_check_pass_rate":0.66666666667},
          {"name":"older","done_check_pass":3,"done_check_fail":1}
        ]}
        """#.utf8))
        XCTAssertEqual(cards.map(\.checkSummary), [
            "No checks yet.", "Done-check pass rate 0%", "Done-check pass rate 67%", "Done-check pass rate 75%",
        ])
    }
}
