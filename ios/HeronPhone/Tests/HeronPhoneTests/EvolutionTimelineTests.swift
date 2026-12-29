import XCTest
@testable import HeronPhone

@MainActor
final class EvolutionTimelineTests: XCTestCase {
    func testTimelineAndStudioPayloadsDecodeFullAndEmpty() throws {
        let items = try EvolutionStudioWire.timeline(Data(#"""
        {"items":[{"id":"skill_proposal:s1","kind":"skill_proposal","at":1700000000,"title":"Offer a buffer","status":"pending","tainted":false,"detail":{"proposal_id":"s1"}}]}
        """#.utf8))
        XCTAssertEqual(items[0].kind, "skill_proposal")
        XCTAssertTrue(items[0].isEvolution)
        XCTAssertEqual(try EvolutionStudioWire.timeline(Data("{}".utf8)), [])
        XCTAssertEqual(try EvolutionStudioWire.timeline(Data(#"{"items":[{}]}"#.utf8))[0].title, "")

        let proposals = try EvolutionStudioWire.proposals(Data(#"""
        {"memory":[{"id":"m1","kind":"cluster","status":"pending","memory_ids":[3],"summary":"Related","detail":{"keep_id":3,"members":[{"id":3,"content":"Related fact","source":"outside","confirmed":false,"outside":true}]},"origin_tainted":true,"outside":true,"created_at":1,"decided_at":0}],
         "skills":[{"id":"s1","kind":"preference","status":"applied","name":"buffer","title":"Offer a buffer","body":"Always.","diff":"+x","origin_tainted":false,"created_at":2,"decided_at":3}]}
        """#.utf8))
        XCTAssertTrue(proposals.memory[0].isPending)
        XCTAssertEqual(proposals.memory[0].members[0].content, "Related fact")
        XCTAssertTrue(proposals.memory[0].outside)
        XCTAssertEqual(proposals.skills[0].status, "applied")
        XCTAssertEqual(try EvolutionStudioWire.proposals(Data("{}".utf8)).memory, [])

        let revisions = try EvolutionStudioWire.revisions(Data(#"{"revisions":[{"id":"r1","proposal_id":"s1","name":"buffer","diff":"+x","applied_at":4,"rolled_back_at":0}]}"#.utf8))
        XCTAssertFalse(revisions[0].isRolledBack)
        XCTAssertEqual(try EvolutionStudioWire.revisions(Data("{}".utf8)), [])

        let cards = try EvolutionStudioWire.scorecards(Data(#"{"scorecards":[{"name":"buffer","uses":1,"successes":1,"failures":0,"done_check_pass":1,"done_check_fail":0,"undo_count":0,"updated_at":5,"done_check_pass_rate":1}]}"#.utf8))
        XCTAssertEqual(cards[0].uses, 1)
        XCTAssertEqual(try EvolutionStudioWire.scorecards(Data(#"{"scorecards":[{}]}"#.utf8))[0].name, "")
    }

    func testPhoneStudioIsReadOnly() {
        XCTAssertEqual(Set(PhoneEvolutionRead.allCases.map(\.rawValue)), [
            "/evolution/timeline", "/memory/timeline", "/evolution/proposals", "/evolution/revisions", "/evolution/scorecards",
        ])
        XCTAssertTrue(PhoneEvolutionRead.allCases.allSatisfy { $0.method == "GET" })
        for path in PhoneEvolutionRead.allCases.map(\.rawValue) {
            XCTAssertFalse(path.contains("approve"), path)
            XCTAssertFalse(path.contains("reject"), path)
            XCTAssertFalse(path.contains("rollback"), path)
            XCTAssertFalse(path.contains("idle-pass"), path)
            XCTAssertFalse(path.contains("consolidate"), path)
            XCTAssertFalse(path.contains("distill"), path)
            XCTAssertFalse(path.contains("organism"), path)
        }
    }

    func testDemoComputerLoadsAnEmptyStudioWithoutOfferingMutations() async {
        let model = PhoneModel(vault: MemoryVault(), settings: UserDefaults(suiteName: "heron-evolution-\(UUID().uuidString)")!)
        model.choose(PhoneModel.demoID)
        await model.loadEvolutionStudio()
        XCTAssertTrue(model.evolutionLoaded)
        XCTAssertNil(model.evolutionProblem)
        XCTAssertTrue(model.evolutionStudioItems.isEmpty)
        XCTAssertTrue(model.evolutionProposals.memory.isEmpty)
        XCTAssertTrue(model.evolutionRevisions.isEmpty)
        XCTAssertTrue(model.evolutionScorecards.isEmpty)
    }

    func testOfflineStudioShowsAProblem() async {
        let model = PhoneModel(vault: MemoryVault(), settings: UserDefaults(suiteName: "heron-evolution-\(UUID().uuidString)")!)
        await model.loadEvolutionStudio()
        XCTAssertTrue(model.evolutionLoaded)
        XCTAssertNotNil(model.evolutionProblem)
    }
}

extension EvolutionTimelineTests {
    func testDecisionsDescribeOnlyTheSuggestedOrRecordedMemory() throws {
        let list = try EvolutionStudioWire.proposals(Data(#"""
        {"memory":[{"id":"m1","status":"pending","memory_ids":[3,4],"detail":{"keep_id":4,"members":[
          {"id":3,"content":"A","source":"outside","confirmed":false,"outside":true},
          {"id":4,"content":"B","source":"user","confirmed":false,"outside":false}
        ]}}]}
        """#.utf8))
        var item = try XCTUnwrap(list.memory.first)
        XCTAssertEqual(item.members.map(\.source), ["outside", "user"])
        XCTAssertTrue(item.members[0].outside)
        XCTAssertFalse(item.members[1].confirmed)
        XCTAssertEqual(item.disposition(of: item.members[0]), "Would retire")
        XCTAssertEqual(item.disposition(of: item.members[1]), "Suggested to keep")
        item.status = "approved"
        XCTAssertEqual(item.disposition(of: item.members[0]), "Retired")
        XCTAssertEqual(item.disposition(of: item.members[1]), "Kept")
        item.status = "rejected"
        XCTAssertNil(item.disposition(of: item.members[1]))
        item.status = "pending"
        item.keepId = 99
        XCTAssertNil(item.disposition(of: item.members[0]))
        XCTAssertThrowsError(try EvolutionStudioWire.proposals(Data(#"{"memory":[{"detail":{"members":"bad data"}}]}"#.utf8)))
    }

    func testReadOnlyScorecardsDistinguishNoChecksFromZeroPasses() throws {
        let cards = try EvolutionStudioWire.scorecards(Data(#"""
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

    func testTheFullChangeIsAvailableAfterRollback() throws {
        let revisions = try EvolutionStudioWire.revisions(Data(#"""
        {"revisions":[{"id":"r","name":"review","diff":"-one\n+two\n+three\n+four\n+five\n+six\n+seven\n+eight\n+nine","applied_at":10,"rolled_back_at":20}]}
        """#.utf8))
        let revision = try XCTUnwrap(revisions.first)
        XCTAssertTrue(revision.isRolledBack)
        XCTAssertEqual(revision.appliedAt, 10)
        XCTAssertEqual(revision.rolledBackAt, 20)
        XCTAssertEqual(revision.diff.split(separator: "\n").last, "+nine")
    }
}
