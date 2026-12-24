import XCTest
@testable import HeronCore

/// The recap's requests and answers (`src/recap.rs`).
final class RecapTests: XCTestCase {
    func test_theRequestsMatchTheCoresRoutes() {
        XCTAssertEqual(RecapRequest.recap.wire.path, "/recap")
        XCTAssertEqual(RecapRequest.recap.wire.method, "GET")
        XCTAssertEqual(RecapRequest.seen(until: 12).wire.body?["until"] as? Int, 12)
        XCTAssertEqual(RecapRequest.seen(until: nil).wire.body?.count, 0, "a body without a time means now")
        XCTAssertEqual(RecapRequest.year(2026).wire.query, [URLQueryItem(name: "year", value: "2026")])
        let estimate = RecapRequest.estimate(agent: "ada", minutes: 15).wire
        XCTAssertEqual(estimate.path, "/recap/estimates")
        XCTAssertEqual(estimate.body?["agent"] as? String, "ada")
        XCTAssertEqual(estimate.body?["minutes"] as? Int, 15)
    }

    func test_theCoresAnswersAreRead() throws {
        let recap = try JSONDecoder().decode(Recap.self, from: Data(#"""
        {"since":100,"until":900,"show":true,"more":2,"finished":1,"failed":0,"items":[
          {"session_id":"s1","agent":{"id":"ada","name":"Ada"},"title":"Fix the menu","origin":"user","started":200,"ended":800,"worked_seconds":540,"ok":true,"not_done":1,
           "facts":["2 files changed"],"said":null,"outside":true,
           "steps":[{"ts":210,"tool":"edit_file","args":"{}","decision":"allowed (mode)","ok":true}],"more_steps":3}]}
        """#.utf8))
        XCTAssertEqual(recap.items.first?.workedSeconds, 540)
        XCTAssertEqual(recap.items.first?.steps.first?.tool, "edit_file")
        XCTAssertEqual(recap.items.first?.notDone, 1)
        XCTAssertNil(recap.items.first?.said)

        let year = try JSONDecoder().decode(RecapYear.self, from: Data(#"""
        {"year":2026,"jobs":3,"since":1790000000,"months":[0,0,0,0,0,0,0,0,1,0,0,2],"worked_seconds":7200,"saved_minutes":null,
         "agents":[{"id":"ada","name":"Ada","jobs":2,"worked_seconds":7000,"estimate_minutes":15},{"id":"gone","name":null,"jobs":1,"worked_seconds":200,"estimate_minutes":null}]}
        """#.utf8))
        XCTAssertNil(year.agents[1].name, "a removed agent has no name")
        XCTAssertNil(year.savedMinutes)
        XCTAssertEqual(year.agents[0].estimateMinutes, 15)
    }
}
