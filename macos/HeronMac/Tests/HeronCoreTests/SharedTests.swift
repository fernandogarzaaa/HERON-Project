import XCTest
@testable import HeronCore

final class SharedTests: XCTestCase {
    private static let bot = #"{"heron":"bot","format":1,"bot":{"name":"Mango","title":"Garden keeper","personality":"","expertise":["roses"],"instructions":"Keep it short.","look":{"hat_kind":"straw","size":2},"voice":{"engine":"kokoro","voice_id":"af_heart"},"jobs":[{"name":"Water","about":"","steps":[{"text":"Look at [[bed]]","how":"files","asks":false}],"inputs":[{"name":"bed","value":"","changes":true}],"rules":""}]}}"#

    func testScheduleListShowsPolicyAndAcceptsAnOlderDaemon() throws {
        let jobs = try CoreWire.schedules(Data(#"""
        [{"id":3,"name":"Bills","cron":"0 10 * * *","prompt":"Sort","enabled":true,"allow":"","last_tokens":0,"model_policy":"zero_retention"},
         {"id":4,"name":"Earlier","cron":"","prompt":"Sort","enabled":false,"allow":"","last_tokens":0}]
        """#.utf8))
        XCTAssertEqual(jobs[0].modelPolicy, .zeroRetention)
        XCTAssertNil(jobs[1].modelPolicy)
    }

    func testModelPolicyRoutesKeepOldJobsAndExplicitRestrictionsSeparate() throws {
        let request = SharedRequest.modelReview(schedule: 8)
        XCTAssertEqual(request.wire.path, "/model-policy")
        XCTAssertEqual(request.query, [URLQueryItem(name: "schedule", value: "8")])
        XCTAssertTrue(SharedRequest.modelReview(schedule: nil).query.isEmpty)
        let update = SharedRequest.setModelPolicy(schedule: 8, expected: .localOnly, policy: .zeroRetention)
        XCTAssertEqual(update.wire.path, "/schedules/8/model-policy")
        XCTAssertEqual(update.wire.body, .object(["expected": .string("local_only"), "policy": .string("zero_retention")]))
        let run = SharedRequest.policyRun(key: "ready:tidy", values: ["folder": "Bills"], policy: .localOnly)
        XCTAssertEqual(run.wire.path, "/shared/run-with-policy")
        XCTAssertEqual(run.wire.body, .object(["key": .string("ready:tidy"), "values": .object(["folder": .string("Bills")]), "model_policy": .string("local_only")]))
        XCTAssertEqual(SharedRequest.run(key: "ready:tidy", values: [:]).wire.path, "/shared/run")
    }

    func testModelPolicyReviewPreservesUnknownsAndInheritedLimits() async throws {
        let client = PreviewCoreClient()
        client.interceptShared { request in
            guard request == .modelReview(schedule: 18) else { return nil }
            return Data(#"""
            {"policy":"configured","inherited":"local_only","destinations":[
             {"name":"Selected model","model":"owner","retention":"unknown","local_only":true,"zero_retention":false},
             {"name":"Fallback 1","model":"other","retention":"unknown","local_only":false,"zero_retention":false,
              "change":{"requested":"other","reported":"new-name","owner_price":false}}]}
            """#.utf8)
        }
        let review = try await client.jobModelReview(schedule: 18)
        let policy = review.policy.combined(with: review.inherited)
        XCTAssertEqual(policy, .localOnly)
        XCTAssertTrue(review.destinations[0].allows(policy))
        XCTAssertFalse(review.destinations[1].allows(policy))
        XCTAssertFalse(review.destinations[0].allows(.zeroRetention))
        XCTAssertEqual(review.destinations[1].change?.reported, "new-name")
        XCTAssertNil(review.destinations[1].change?.billable)
        XCTAssertTrue(review.destinations[1].change?.quote.contains("Unknown price") == true)
        XCTAssertEqual(review.destinations[0].retentionText, "Retention unverified")
    }

    func testModelPolicySaveRequiresAnExactConfirmation() async throws {
        let client = PreviewCoreClient()
        client.interceptShared { _ in Data(#"{"policy":"configured"}"#.utf8) }
        do {
            try await client.setJobModelPolicy(schedule: 18, expected: .configured, policy: .localOnly)
            XCTFail("A different policy must not confirm a save")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("confirm"))
        }
        client.interceptShared { _ in Data(#"{"policy":"local_only"}"#.utf8) }
        try await client.setJobModelPolicy(schedule: 18, expected: .configured, policy: .localOnly)
    }

    func test_everyRequestNamesItsRoute() {
        XCTAssertEqual(SharedRequest.list.wire.path, "/shared")
        XCTAssertEqual(SharedRequest.run(key: "ready:tidy", values: ["folder": "Downloads"]).wire.body,
                       .object(["key": .string("ready:tidy"), "values": .object(["folder": .string("Downloads")])]))
        XCTAssertEqual(SharedRequest.draftJob(key: "ready:tidy").wire.body, .object(["job": .string("ready:tidy")]))
        XCTAssertEqual(SharedRequest.draftBot(id: "mango", jobs: ["file:1"]).wire.body, .object(["bot": .string("mango"), "jobs": .array([.string("file:1")])]))
        XCTAssertEqual(SharedRequest.add(text: "t", check: "c", name: nil).wire.body, .object(["text": .string("t"), "check": .string("c")]))
        let remove = SharedRequest.remove(id: "ab12").wire
        XCTAssertEqual(remove.method + " " + remove.path, "DELETE /shared/jobs/ab12")
    }

    func test_aBotGoesBackAsItCameWithALookThisAppDoesNotKnow() throws {
        let thing = try CoreWire.decode(SharedThing.self, Data(Self.bot.utf8))
        XCTAssertEqual(thing.name, "Mango")
        XCTAssertEqual(thing.bot?.jobs.first?.steps.first?.how, .files)
        XCTAssertNil(thing.job)
        let before = try JSONDecoder().decode(IntelligenceJSON.self, from: Data(Self.bot.utf8))
        XCTAssertEqual(thing.json, before, "nothing is lost or renamed")
    }

    func test_aFileThatIsAnAutomationIsToldApart() async throws {
        let client = PreviewCoreClient()
        client.interceptShared { request in
            guard case let .read(text) = request else { return nil }
            return text == "recipe" ? Data(#"{"automation":"Morning"}"#.utf8) : Data(#"{"file":\#(Self.bot),"check":"c1","addresses":["example.com"],"hidden":2}"#.utf8)
        }
        let recipe = try await client.readShared("recipe")
        XCTAssertEqual(recipe, .automation("Morning"))
        guard case let .arrival(new) = try await client.readShared("bot") else { return XCTFail("a bot") }
        XCTAssertEqual(new.check, "c1")
        XCTAssertEqual(new.hidden, 2)
        XCTAssertTrue(new.file.isBot)
    }

    func test_onlyAJobFromAFileIsFromSomeoneElse() throws {
        let row = #"{"key":"%","job":{"name":"Water","about":"","steps":[],"inputs":[],"rules":""}}"#
        let jobs = try CoreWire.decode(SharedJobs.self, Data(#"{"ready":[\#(row.replacingOccurrences(of: "%", with: "ready:a"))],"files":[\#(row.replacingOccurrences(of: "%", with: "file:b"))],"shown":[]}"#.utf8))
        XCTAssertFalse(jobs.ready[0].isBorrowed)
        XCTAssertNil(jobs.ready[0].fileID)
        XCTAssertTrue(jobs.files[0].isBorrowed)
        XCTAssertEqual(jobs.files[0].fileID, "b")
    }
}

extension SharedTests {
    func testRenamedJobStillShowsExternalStepsAndRememberedInputsWithoutAMatch() throws {
        let data = Data(#"""
            {"file":{"heron":"job","format":1,"job":{"name":"Monthly summary","about":"","rules":"","steps":[
             {"text":"Read notes","how":"files","asks":false},
             {"text":"Update [[project]]","how":"connected","asks":false},
             {"text":"Visit the dashboard","how":"browser","asks":true},
             {"text":"Submit to [[owner]]","how":"heron","asks":true}],
             "inputs":[{"name":"project","value":"private fixture","changes":false},
                       {"name":"owner","value":"","changes":true}]}},
             "check":"unmatched","addresses":[],"hidden":0,"comparisons":[]}
            """#.utf8)
        var arrival = try CoreWire.decode(SharedArrival.self, data)
        XCTAssertFalse(arrival.isRevision)
        XCTAssertEqual(arrival.comparisonNotice, "No saved job matched by name. A renamed job can appear as new.")
        XCTAssertEqual(arrival.stepsToReview, [2, 3, 4])
        XCTAssertEqual(arrival.rememberedInputNames, ["project"])
        arrival.comparisons = nil
        XCTAssertEqual(arrival.comparisonNotice, "No comparison is available. Review every step.")
        XCTAssertEqual(arrival.stepsToReview, [2, 3, 4])
    }

    func testDuplicateTitlesListEachCandidateWithoutChoosingAnOriginal() throws {
        let data = Data(#"""
            {"file":{"heron":"job","format":1,"job":{"name":"Summary","about":"","rules":"",
              "steps":[{"text":"Read notes","how":"files","asks":false}],"inputs":[]}},
             "check":"multiple","addresses":[],"hidden":0,"comparisons":[
              {"name":"Summary","key":"file:second","at":10,"linked_bot":false,"local_inputs":[],
               "new_destinations":[],"inserted_steps":[],"removed_steps":[],"changed_inputs":[]},
              {"name":"Summary","key":"file:first","at":10,"linked_bot":false,"local_inputs":[],
               "new_destinations":[],"inserted_steps":[],"removed_steps":[],"changed_inputs":[]}]}
            """#.utf8)
        let arrival = try CoreWire.decode(SharedArrival.self, data)
        XCTAssertEqual(arrival.comparisonNotice, "2 possible matches by name. Check each copy’s date and code.")
        XCTAssertEqual(arrival.comparisons?.map(\.key), ["file:second", "file:first"])
        XCTAssertTrue(arrival.stepsToReview.isEmpty)
        XCTAssertTrue(arrival.rememberedInputNames.isEmpty)
    }

    func test_revisedSharedJobDisplaysNewDestinationStepsAndLocalValueNames() async throws {
        let client = PreviewCoreClient()
        client.interceptShared { request in
            guard case .read = request else { return nil }
            return Data(#"""
            {"file":{"heron":"job","format":1,"job":{"name":"Report","about":"","steps":[],"inputs":[],"rules":""}},
            "check":"bound","addresses":["new.example"],"hidden":0,"comparisons":[
            {"name":"Report","key":"file:old","at":10,"linked_bot":true,"new_destinations":["new.example"],
            "inserted_steps":[{"number":2,"step":{"text":"Post to new.example","how":"connected","asks":true}}],
            "removed_steps":[{"number":2,"step":{"text":"Approve","how":"you","asks":false}}],
            "changed_inputs":[{"name":"target","before":true,"after":false},{"name":"folder","before":false,"after":null}],
            "previous_rules":"Check recipients","local_inputs":["folder"]}]}
            """#.utf8)
        }
        guard case let .arrival(item) = try await client.readShared("revision") else { return XCTFail("missing review") }
        XCTAssertTrue(item.isRevision)
        let change = try XCTUnwrap(item.comparisons?.first)
        XCTAssertEqual(change.id, "file:old")
        XCTAssertEqual(change.newDestinations, ["new.example"])
        XCTAssertTrue(try XCTUnwrap(change.insertedSteps.first).external)
        XCTAssertEqual(change.removedSteps.first?.step.text, "Approve")
        XCTAssertEqual(change.previousRules, "Check recipients")
        XCTAssertEqual(change.localInputs, ["folder"])
        XCTAssertEqual(change.changedInputs.map(\.summary), ["target changed from “ask each time” to “remember on this Mac”", "Removed input “folder”"])
        XCTAssertFalse(change.samePlan)
    }
}
