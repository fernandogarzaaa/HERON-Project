import XCTest
@testable import HeronCore

final class InheritTests: XCTestCase {
    func test_eachRequestNamesItsRouteAndSendsOnlyWhatChanged() {
        XCTAssertEqual(InheritRequest.sessions().wire.path, "/inherit")
        XCTAssertEqual(InheritRequest.sessions(all: true).wire.query, [URLQueryItem(name: "all", value: "true")])
        XCTAssertEqual(InheritRequest.resume(key: "codex:1", account: nil, copy: true).wire.body, .object(["key": .string("codex:1"), "copy": .bool(true)]))
        XCTAssertEqual(InheritRequest.set(enabled: true, onLimit: nil).wire.body, .object(["enabled": .bool(true)]))
        XCTAssertEqual(InheritRequest.set(enabled: nil, onLimit: .ask).wire.body, .object(["on_limit": .string("ask")]))
        let resume = InheritRequest.resume(key: "codex:1", account: nil).wire
        XCTAssertEqual(resume.method, "POST")
        XCTAssertEqual(resume.path, "/inherit/continue")
        XCTAssertEqual(resume.body, .object(["key": .string("codex:1")]), "Heron chooses the account when none is named")
        XCTAssertEqual(InheritRequest.resume(key: "codex:1", account: "a").wire.body, .object(["key": .string("codex:1"), "account": .string("a")]))
    }

    func test_theCoresAnswerDecodes() async throws {
        let client = PreviewCoreClient()
        client.interceptInherit { request in
            if case .resume = request { return Data(#"{"session_id":"s9","run_id":null,"account":"ChatGPT"}"#.utf8) }
            return Data(#"{"enabled":true,"days":14,"on_limit":"ask","tools":[{"id":"codex","name":"Codex","present":true,"readable":true}],"sessions":[{"key":"claude:1","tool":"Claude Code","provider":"claude-cli","title":"Fix the login","folder":"/Users/sam/site","branch":"login","model":"opus","stop":{"why":"limited","resets_at":1795003200,"detail":"limit"},"last_activity":1795000000},{"key":"codex:2","tool":"Codex","provider":"codex-cli","title":"Tests","folder":"","branch":"","model":"","stop":{"why":"interrupted"},"last_activity":1794000000}]}"#.utf8)
        }
        let found = try await client.inheritedSessions()
        XCTAssertEqual(found.onLimit, .ask)
        XCTAssertEqual(found.tools.map(\.name), ["Codex"])
        XCTAssertEqual(found.sessions.map(\.stop.why), ["limited", "interrupted"])
        XCTAssertEqual(found.sessions[0].resets, Date(timeIntervalSince1970: 1_795_003_200))
        XCTAssertNil(found.sessions[1].resets)
        let begun = try await client.continueInherited(key: "claude:1", account: nil)
        XCTAssertEqual(begun, ContinuedSession(sessionId: "s9", account: "ChatGPT"))
    }
}
