import HeronPractice
import XCTest
@testable import HeronCore

final class PracticeTransportTests: XCTestCase {
    func testEveryPracticeRouteUsesTheAuthenticatedCore() async throws {
        let endpoint = CoreEndpoint(port: 4242, token: "practice-fixture", backgroundOwner: true, version: "test")
        StubProtocol.reset { _ in .init() }
        let client = CoreClient(endpoint: endpoint, session: StubProtocol.session())
        let turn = UUID().uuidString
        let setup = PracticeSetup(kind: "pitch", person: "iris", about: "A project", minutes: 5)
        let cases: [(PracticeRequest, String, String, TimeInterval)] = [
            (.room, "GET", "", 60),
            (.prep, "GET", "/prep", 60),
            (.start(setup), "POST", "", 75),
            (.one("p"), "GET", "/p", 60),
            (.say("p", text: "Our project", after: 3, cutIn: true, turnID: turn, revision: 2), "POST", "/p/say", 75),
            (.compare("p", line: 1, text: "A better answer.", revision: 3), "POST", "/p/compare", 60),
            (.cardReply(objection: "Too late.", context: "Friday.", answer: "When?"), "POST", "/cards/reply", 75),
            (.finish("p", revision: 3), "POST", "/p/finish", 200),
            (.discardEmpty("p"), "POST", "/p/discard-empty", 60),
            (.delete("p"), "DELETE", "/p", 60),
        ]
        for (request, method, suffix, timeout) in cases {
            _ = try await client.practice(request)
            let seen = try XCTUnwrap(StubProtocol.seen.last)
            XCTAssertEqual(seen.token, endpoint.token)
            XCTAssertEqual(seen.method, method)
            XCTAssertEqual(seen.path, "/api/practice\(suffix)")
            XCTAssertNil(seen.query)
            XCTAssertEqual(seen.timeout, timeout)
            if method == "POST" {
                XCTAssertEqual(seen.contentType, "application/json")
                let body = try XCTUnwrap(seen.body)
                let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(body.utf8)) as? NSDictionary)
                let expected = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.wire.body)) as? NSDictionary)
                XCTAssertEqual(object, expected)
            } else { XCTAssertNil(seen.body) }
        }
    }

    func testStaleTurnIsNotRetriedAsANewAnswer() async {
        let endpoint = CoreEndpoint(port: 4242, token: "practice-fixture", backgroundOwner: true, version: "test")
        StubProtocol.reset { _ in .init(409, json: #"{"error":"Reload the practice."}"#) }
        let client = CoreClient(endpoint: endpoint, session: StubProtocol.session())
        do {
            _ = try await client.practice(.say("p", text: "More", after: 1, cutIn: false, turnID: UUID().uuidString))
            XCTFail("The core refused this turn.")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("Reload"), error.localizedDescription)
        }
        XCTAssertEqual(StubProtocol.seen.count, 1)
    }
}
