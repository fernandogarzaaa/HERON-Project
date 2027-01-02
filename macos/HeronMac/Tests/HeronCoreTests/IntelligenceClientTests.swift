import XCTest
@testable import HeronCore

final class IntelligenceClientTests: XCTestCase {
    func testRequestsCarryAuthenticationAndPreserveProjectFilter() async throws {
        StubProtocol.reset { _ in .init(json: "{\"executions\":[]}") }
        let client = CoreClient(endpoint: CoreEndpoint(port: 1, token: "fixture-token", backgroundOwner: true, version: "test"), session: StubProtocol.session())
        _ = try await client.intelligence(.executions(7))
        XCTAssertEqual(StubProtocol.seen.last?.path, "/api/executions")
        XCTAssertEqual(StubProtocol.seen.last?.query, "project_id=7")
        XCTAssertEqual(StubProtocol.seen.last?.token, "fixture-token")
    }
    func testReconcileExplicitlyAcknowledgesRiskWithoutClaimingSuccess() async throws {
        StubProtocol.reset { _ in .init(409, json: "{\"error\":\"Cannot retry this action\"}") }
        let client = CoreClient(endpoint: CoreEndpoint(port: 1, token: "t", backgroundOwner: true, version: "test"), session: StubProtocol.session())
        do { _ = try await client.intelligence(.reconcile("run/1", "step/2")); XCTFail("409 must remain an error") }
        catch { }
        XCTAssertEqual(StubProtocol.seen.last?.method, "POST")
        XCTAssertTrue(StubProtocol.seen.last?.body?.contains("acknowledge_duplicate_risk") == true)
        XCTAssertFalse(StubProtocol.seen.last?.body?.contains("verified") == true)
    }
    func test_projectRequestsNameTheRoutesTheCoreHas() {
        XCTAssertEqual(IntelligenceRequest.moveSession("a/b", nil).wire.path, "/sessions/a%2Fb/project")
        XCTAssertEqual(IntelligenceRequest.moveSession("a", nil).wire.body, .object(["project_id": .null, "move": .bool(true)]))
        XCTAssertEqual(IntelligenceRequest.separate(3, place: 1).wire.path, "/projects/3/separate")
        XCTAssertEqual(IntelligenceRequest.findProjects(on: nil, ai: true).wire.body, .object(["ai": .bool(true)]), "the other switch is left as it is")
        XCTAssertEqual(IntelligenceRequest.answerProject("q1", yes: false).wire.path, "/projects/find/asks/q1")
        XCTAssertEqual(IntelligenceRequest.judgeProjects.timeout, 120, "a model gets its minute and a half")
        XCTAssertNil(IntelligenceRequest.projects.timeout)
    }
    func test_proposalAnswerDecodesTheSlowBodyAndTheFastDraft() throws {
        let slow = Data(#"{"status":"proposing","task_id":7,"message":"The plan is still being written."}"#.utf8)
        XCTAssertEqual(try PlanProposalOutcome.decode(slow), .drafting(task: 7, message: "The plan is still being written."))
        let draft = Data("""
        {"id":"e1","task_id":7,"project_id":null,"schedule_id":null,"session_id":"s","phase":"draft",
        "workflow":null,"inputs":null,"criteria":[],"definition_hash":"h","created_at":1,"updated_at":1}
        """.utf8)
        guard case .draft(let execution) = try PlanProposalOutcome.decode(draft) else { return XCTFail("fast path is a draft") }
        XCTAssertEqual(execution.id, "e1")
    }
    func test_taskExecutionsAsksForOneTasksPlans() async throws {
        StubProtocol.reset { _ in .init(json: "{\"executions\":[]}") }
        let client = CoreClient(endpoint: CoreEndpoint(port: 1, token: "t", backgroundOwner: true, version: "test"), session: StubProtocol.session())
        _ = try await client.intelligence(.taskExecutions(7))
        XCTAssertEqual(StubProtocol.seen.last?.path, "/api/executions")
        XCTAssertEqual(StubProtocol.seen.last?.query, "task_id=7")
    }
}
