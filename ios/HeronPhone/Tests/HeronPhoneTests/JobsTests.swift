import XCTest
@testable import HeronPhone

private actor RulesLink: HeronLink {
    private var answers = false
    func answer() { answers = true }
    func askRules() throws -> AskRules {
        guard answers else { throw LinkError.unreachable }
        return AskRules(rules: ["Before paying"], offers: [])
    }
    func hello() -> Hello { Hello(computer: "one", hosts: [], ready: true) }
    func today() -> Today { Today() }
    func workers() -> [Worker] { [] }
    func conversations() -> [Conversation] { [] }
    func transcript(_ id: String) throws -> Transcript { throw LinkError.unreachable }
    func needs() -> [Need] { [] }
    func answer(_ need: Need, allow: Bool) {}
    func send(_ message: Outgoing) throws -> String { throw LinkError.unreachable }
    func stop(_ session: String) {}
    func notify(at address: PushAddress?) {}
    nonisolated func events(since: Int?) -> AsyncThrowingStream<HeronEvent, Error> { AsyncThrowingStream { $0.finish() } }
}

@MainActor
final class JobsTests: XCTestCase {
    /// As `list_jobs` in src/server/phone_jobs.rs answers.
    func testModelPolicyDistinguishesOldAndUnknownJobs() throws {
        let jobs = try Wire.decode(Jobs.self, Data(#"""
        {"paused":false,"now":[],"jobs":[
          {"id":1,"name":"Receipts","kind":"repeats","when":"Daily","on":true,"may_resume":false,"running":false,"needs_face":false,"model_policy":"local_only"},
          {"id":2,"name":"Draft","kind":"once","when":"Once","on":false,"may_resume":false,"running":false,"needs_face":false,"model_policy":"future_policy"},
          {"id":3,"name":"Older","kind":"event","when":"Mail arrives","on":true,"may_resume":false,"running":false,"needs_face":false}]}
        """#.utf8))
        XCTAssertEqual(jobs.jobs[0].modelPolicy?.title, "This Mac only")
        XCTAssertEqual(jobs.jobs[1].modelPolicy, .unavailable)
        XCTAssertNil(jobs.jobs[2].modelPolicy)
    }

    func testJobsAreReadAndPutInOrder() throws {
        let jobs = try Wire.decode(Jobs.self, Data(#"""
        {"paused":false,"now":[{"session_id":"s","title":"Fix the menu","agent":"willow","job":null},{"session_id":"t","title":"News","agent":"heron","job":1}],
        "jobs":[{"id":1,"name":"News","kind":"repeats","when":"Every day","on":true,"next":300,"last":null,"result":null,"may_resume":false,"running":true,"needs_face":true},
        {"id":2,"name":"Call Anna","kind":"once","when":"Once","on":true,"next":200,"last":null,"result":null,"may_resume":false,"running":false,"needs_face":false},
        {"id":3,"name":"Mail","kind":"event","when":"When a new email arrives","on":true,"next":null,"last":5,"result":"Done.","may_resume":false,"running":false,"needs_face":false},
        {"id":4,"name":"Old","kind":"something new","when":"Repeats","on":false,"next":null,"last":null,"result":null,"may_resume":true,"running":false,"needs_face":false}]}
        """#.utf8))
        XCTAssertEqual(jobs.now.map(\.job), [nil, 1])
        XCTAssertEqual([jobs.next.map(\.id), jobs.onEvents.map(\.id), jobs.off.map(\.id)], [[2, 1], [3], [4]])
        XCTAssertTrue(jobs.off[0].mayResume)
        XCTAssertEqual(jobs.next.map(\.needsFace), [false, true])
    }

    func testRulesThatCouldNotBeReadSaySoAndCanBeReadAgain() async {
        let link = RulesLink(), mac = Computer(id: "one", name: "one", hosts: ["one.local"], port: 7879, fingerprint: "A", key: "k")
        let model = PhoneModel(vault: MemoryVault([mac]), signer: OpenSigner(), settings: UserDefaults(suiteName: "heron-tests-\(UUID().uuidString)")!, connect: { _ in link })
        await model.loadRules()
        XCTAssertNil(model.askRules)
        XCTAssertEqual(model.rulesProblem, LinkError.unreachable.errorDescription)
        await link.answer()
        await model.loadRules()
        XCTAssertEqual(model.askRules?.rules, ["Before paying"])
        XCTAssertNil(model.rulesProblem)
    }

    func testANeedMayBringARule() throws {
        let needs = try Wire.decode([Need].self, Data(#"[{"id":4,"tool":"shell","summary":"make","tainted":false,"ask_rule":{"id":"commands","words":"Before running a command"}},{"id":5,"tool":"x","summary":"y","tainted":false,"ask_rule":null}]"#.utf8))
        XCTAssertEqual(needs.map(\.askRule?.id), ["commands", nil])
    }

    private func day(_ from: String, _ to: String) throws -> QuietDay { try XCTUnwrap(QuietDay(QuietHours(from: from, to: to))) }

    func testANightStandsAtBothEndsOfTheBar() throws {
        let night = try day("22:00", "07:00")
        XCTAssertEqual(night.day, [180..<1080])
        XCTAssertEqual([night.from, night.to], ["22:00", "07:00"])
        for (from, to) in [("22:10", "06:55"), ("00:00", "05:00"), ("01:00", "07:00"), ("13:00", "14:00"), ("04:00", "05:00"), ("22:00", "04:00")] {
            let kept = try day(from, to)
            XCTAssertEqual([kept.from, kept.to], [from, to], "nothing changes before it is dragged")
        }
        XCTAssertEqual(try day("13:00", "14:00").day, [0..<540, 600..<1440], "a quiet hour in the middle of the day")
        for (from, to) in [("22:00", "22:00"), ("x", "07:00"), ("25:00", "07:00")] { XCTAssertNil(QuietDay(QuietHours(from: from, to: to))) }
        XCTAssertNil(QuietDay(QuietHours(from: nil, to: nil)))
    }

    func testTheEndsMoveInQuartersAndNeverMeet() throws {
        var night = try day("22:00", "07:00")
        night.moveWake(to: 187)
        XCTAssertEqual(night.to, "07:00")
        night.moveWake(to: 188)
        XCTAssertEqual(night.to, "07:15")
        for start in [("22:00", "07:00"), ("13:00", "14:00"), ("04:00", "05:00"), ("22:00", "04:00"), ("03:50", "04:10"), ("04:05", "04:00"), ("04:00", "03:40"), ("03:35", "03:55")] {
            for place in stride(from: -200, through: 1700, by: 50) {
                var one = try day(start.0, start.1), two = one
                one.moveWake(to: place)
                two.moveSleep(to: place)
                for moved in [one, two] {
                    XCTAssertNotNil(QuietDay(QuietHours(from: moved.from, to: moved.to)), "\(start) to \(place) is still some hours")
                    XCTAssertTrue(moved.day.allSatisfy { $0.lowerBound >= 0 && $0.upperBound <= QuietDay.whole })
                }
            }
        }
    }

    private func demo(_ settings: UserDefaults) async -> PhoneModel {
        let model = PhoneModel(vault: MemoryVault(), settings: settings)
        model.choose(PhoneModel.demoID)
        await model.refresh()
        return model
    }

    private func fresh() -> UserDefaults { UserDefaults(suiteName: "heron-tests-\(UUID().uuidString)")! }

    func testReadOnlyJobsCanBeReadWithoutAskingForAnAction() async throws {
        let model = await demo(fresh())
        let ordinary = try XCTUnwrap(model.jobs)
        let job = try XCTUnwrap(ordinary.next.first)
        var snapshot = try Wire.decode(Jobs.self, Data(#"{"paused":false,"read_only":true,"now":[],"jobs":[]}"#.utf8))
        snapshot.jobs = ordinary.jobs
        model.jobs = snapshot
        await model.turn(job, on: false)
        XCTAssertEqual(model.jobs, snapshot)
        var asks = 0
        let ran = await model.run(job) {
            asks += 1
            return true
        }
        XCTAssertFalse(ran)
        XCTAssertEqual(asks, 0)
        XCTAssertEqual(model.jobs, snapshot)
        await model.loadJobs()
        XCTAssertEqual(model.jobs?.next.first?.id, job.id)
    }

    func testReadOnlyQuietHoursRemainVisibleAfterAnAttemptedChange() async throws {
        let model = await demo(fresh())
        let saved = try Wire.decode(QuietHours.self, Data(#"{"from":"22:30","to":"07:00","read_only":true}"#.utf8))
        model.quietHours = saved
        let cleared = await model.setQuiet(nil)
        let changed = await model.setQuiet(.usual)
        XCTAssertFalse(cleared)
        XCTAssertFalse(changed)
        XCTAssertEqual(model.quietHours, saved)
        await model.loadQuietHours()
        XCTAssertEqual(model.quietHours?.from, saved.from)
        XCTAssertEqual(model.quietHours?.to, saved.to)
    }

    func testAJobIsPausedAndRunOnlyWhenTheOwnerSaysSo() async throws {
        let model = await demo(fresh())
        let job = try XCTUnwrap(model.jobs?.next.first)
        await model.turn(job, on: false)
        XCTAssertEqual(model.jobs?.off.map(\.id), [job.id])
        await model.turn(job, on: true)
        XCTAssertEqual(model.jobs?.off, [])
        let refused = await model.run(job) { false }
        XCTAssertFalse(refused)
        let began = await model.run(job) { true }
        XCTAssertTrue(began)
        XCTAssertEqual(model.jobs?.jobs.first { $0.id == job.id }?.running, true)
    }

    func testANoOffersARuleOnceAndAnUnwantedOneNeverAgain() async throws {
        let settings = fresh()
        let model = await demo(settings), need = try XCTUnwrap(model.needs.first)
        await model.answer(need, allow: false)
        XCTAssertEqual(model.ruleOffer?.id, "files")
        await model.add(.offer("files"))
        XCTAssertNil(model.ruleOffer)
        XCTAssertEqual(model.askRules?.rules.contains("Before changing a file"), true)

        model.offerRule(after: need)
        model.declineRule()
        model.offerRule(after: need)
        XCTAssertNil(model.ruleOffer)
    }

    func testQuietHoursAreWhatTheComputerTook() async throws {
        let model = await demo(fresh())
        await model.loadQuietHours()
        XCTAssertEqual(model.quietHours?.from, "22:30")
        await model.setQuiet(.usual)
        XCTAssertEqual([model.quietHours?.from, model.quietHours?.to], ["22:00", "07:00"])
        await model.setQuiet(nil)
        XCTAssertNil(model.quietHours.flatMap(QuietDay.init))
    }
}
