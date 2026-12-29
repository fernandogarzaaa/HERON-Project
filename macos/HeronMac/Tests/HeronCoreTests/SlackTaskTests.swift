import XCTest
@testable import HeronCore

final class SlackTaskTests: XCTestCase {
    private let reply = "https://demo.slack.com/archives/C1/p1721111111222333?thread_ts=1721111000.111222&cid=C1"

    func testSlackOnlyResolvesExplicitlySelectedMessagesThroughTheAuthenticatedCore() async throws {
        let endpoint = CoreEndpoint(port: 4242, token: "fixture", backgroundOwner: true, version: "test")
        let link = reply
        StubProtocol.reset { req in
            switch req.path {
            case "/api/tasks/slack": .init(200, json: #"{"id":32}"#)
            case "/api/tasks": .init(200, json: #"[{"id":32,"title":"Review","notes":"","status":"open","owner":"user","slack_source":true}]"#)
            case "/api/tasks/32/slack": .init(200, json: #"{"permalink":"\#(link)"}"#)
            default: .init(404)
            }
        }
        let client = CoreClient(endpoint: endpoint, session: StubProtocol.session())
        let id = try await client.addSlackTask(title: "Review", permalink: reply)
        let listed = try await client.tasks()
        XCTAssertEqual(id, 32)
        XCTAssertEqual(listed.first?.slackSource, true)
        XCTAssertEqual(listed.first?.notes, "")
        let linkResult = try await client.slackTaskLink(id: id)
        XCTAssertEqual(linkResult.absoluteString, reply)
        XCTAssertEqual(StubProtocol.seen.map(\.method), ["POST", "GET", "POST"])
        XCTAssertTrue(StubProtocol.seen.allSatisfy { $0.token == endpoint.token && $0.query == nil })
        let body = try XCTUnwrap(StubProtocol.seen.first?.body)
        let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: String])
        XCTAssertEqual(payload, ["title": "Review", "permalink": reply])
    }

    func testSlackRejectsUnexpectedDestinationsAndKeepsOldTasksReadable() throws {
        let old = try CoreWire.tasks(Data(#"[{"id":1,"title":"Plain","notes":"","status":"open","owner":"user"}]"#.utf8))
        XCTAssertEqual(old.first?.slackSource, false)
        for invalid in [
            reply.replacingOccurrences(of: "https:", with: "http:"),
            reply.replacingOccurrences(of: "demo.", with: "user@demo."),
            reply.replacingOccurrences(of: "slack.com", with: "slack.com.example.org"),
            reply.replacingOccurrences(of: "cid=C1", with: "cid=C2"),
            reply + "#different", reply + "&token=bad", "file:///task",
        ] {
            XCTAssertThrowsError(try CoreWire.slackTaskLink(Data(#"{"permalink":"\#(invalid)"}"#.utf8)))
        }
    }
}
