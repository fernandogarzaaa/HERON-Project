import XCTest
@testable import HeronCore

/// The looks' requests and answers (`src/looks.rs`).
final class LooksTests: XCTestCase {
    func test_looksHaveRoutesOfTheirOwn() throws {
        XCTAssertEqual(OfficeRequest.looks.wire.path, "/looks")
        XCTAssertEqual(OfficeRequest.looks.wire.method, "GET")

        let ask = OfficeRequest.describe(agent: "a b/c", words: "a red fox")
        XCTAssertEqual(ask.wire.method, "POST")
        XCTAssertEqual(ask.wire.path, "/looks/a%20b%2Fc/describe")
        XCTAssertEqual(ask.wire.body, .object(["words": .string("a red fox")]))
        let more = OfficeRequest.describe(agent: "ada", words: "a hat too", from: AgentLook())
        XCTAssertEqual(more.wire.body, .object(["words": .string("a hat too"), "look": AgentLook().json]))
        XCTAssertNotNil(ask.timeout, "a model may take a while")
        XCTAssertNil(OfficeRequest.now.timeout)
        XCTAssertEqual(OfficeRequest.manner(agent: "a b", "dry").wire.path, "/office/manner/a%20b")
        XCTAssertEqual(LakeRequest.place(nil).wire.body, .object(["place": .null]))
        XCTAssertEqual(LakeRequest.focus(minutes: 25).wire.body, .object(["minutes": .number(25)]))
        XCTAssertEqual(LakeRequest.stopFocus.wire.method, "DELETE")

        XCTAssertEqual(OfficeRequest.wear(agent: "ada", nil).wire.path, "/looks/ada")
        XCTAssertEqual(OfficeRequest.wear(agent: "ada", nil).wire.body, .object(["look": .null]))
    }

    func testConditionalSaveCannotBecomeAnOrdinaryWriteOnOlderHosts() {
        var next = AgentLook()
        next.hat = "wizard"
        let request = OfficeRequest.replaceLook(agent: "a b/c", expected: AgentLook(), next: next)
        XCTAssertEqual(request.wire.method, "POST")
        XCTAssertEqual(request.wire.path, "/looks/a%20b%2Fc")
        XCTAssertEqual(request.wire.body, .object(["expected": AgentLook().json, "next": next.json]))
        let reset = OfficeRequest.replaceLook(agent: "a", expected: next, next: nil)
        XCTAssertEqual(reset.wire.body, .object(["expected": next.json, "next": .null]))
    }

    func test_everyFieldOfALookIsSentAndReadBack() throws {
        var look = AgentLook()
        look.body = "person"
        look.color = "#b5452c"
        look.hair = "curly"
        look.hat = "wizard"
        look.glasses = "monocle"
        look.face = "beard"
        look.wear = "cape"
        look.mark = "bolt"
        look.build = "tall"
        look.desk = "duck"
        XCTAssertEqual(try JSONDecoder().decode(AgentLook.self, from: JSONEncoder().encode(look.json)), look)
        guard case .object(let sent) = look.json else { return XCTFail("a look is an object") }
        XCTAssertEqual(sent.count, Mirror(reflecting: look).children.count, "no field is left out")
    }

    func test_answersAreRead() throws {
        let all = try JSONDecoder().decode(AgentLooks.self, from: Data(#"{"looks":[{"id":"heron","name":"Heron","look":{}}]}"#.utf8))
        XCTAssertEqual(all.looks, [AgentLooks.Row(id: "heron", name: "Heron", look: AgentLook())])
        let made = try JSONDecoder().decode(DescribedLook.self, from: Data(#"{"look":{"body":"frog"},"note":null}"#.utf8))
        XCTAssertEqual(made.look.body, "frog")
        XCTAssertEqual(made.note, "")
    }
}
