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
}
