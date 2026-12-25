import XCTest
@testable import HeronCore

final class SharedTests: XCTestCase {
    private static let bot = #"{"heron":"bot","format":1,"bot":{"name":"Mango","title":"Garden keeper","personality":"","expertise":["roses"],"instructions":"Keep it short.","look":{"hat_kind":"straw","size":2},"voice":{"engine":"kokoro","voice_id":"af_heart"},"jobs":[{"name":"Water","about":"","steps":[{"text":"Look at [[bed]]","how":"files","asks":false}],"inputs":[{"name":"bed","value":"","changes":true}],"rules":""}]}}"#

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
