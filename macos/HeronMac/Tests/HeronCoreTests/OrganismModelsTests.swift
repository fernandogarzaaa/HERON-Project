import XCTest
@testable import HeronCore

final class OrganismModelsTests: XCTestCase {
    func testWireDecodesFeedbackPressureAndHandoff() throws {
        let feedback = try CoreWire.envelope(Data(#"{"type":"feedback_tick","seq":4,"session_id":"s1","run_id":"run","iteration":2,"verdict":"partial","status":"active"}"#.utf8)).event
        guard case .feedbackTick(let iteration, let verdict, let status) = feedback?.kind else { return XCTFail("\(String(describing: feedback))") }
        XCTAssertEqual(iteration, 2)
        XCTAssertEqual(verdict, "partial")
        XCTAssertEqual(status, "active")
        XCTAssertEqual(feedback?.runID, "run")

        let pressure = try CoreWire.envelope(Data(#"{"type":"context_pressure","seq":5,"session_id":"s1","run_id":"run","utilization":0.9,"threshold":0.82,"estimated_tokens":90,"context_limit":100}"#.utf8)).event
        guard case .contextPressure(let utilization, let threshold, let estimated, let limit) = pressure?.kind else { return XCTFail() }
        XCTAssertEqual(utilization, 0.9, accuracy: 0.001)
        XCTAssertEqual(threshold, 0.82, accuracy: 0.001)
        XCTAssertEqual(estimated, 90)
        XCTAssertEqual(limit, 100)

        let handoff = try CoreWire.envelope(Data(#"{"type":"session_handoff","seq":6,"session_id":"s1","run_id":"run","from_session_id":"s1","to_session_id":"s2","generation":1,"reason":"context_pressure","tainted":true}"#.utf8)).event
        guard case .sessionHandoff(let from, let to, let generation, let reason, let tainted) = handoff?.kind else { return XCTFail() }
        XCTAssertEqual(from, "s1")
        XCTAssertEqual(to, "s2")
        XCTAssertEqual(generation, 1)
        XCTAssertEqual(reason, "context_pressure")
        XCTAssertTrue(tainted)
    }

    func testHandoffChainFollowsOnlyTheOpenSessionAndKeepsTaint() {
        var continuity = OrganismContinuity.idle
        continuity.openSessionID = "s1"
        let pressure = CoreEvent(seq: 1, sessionID: "s1", runID: "run", kind: .contextPressure(utilization: 0.91, threshold: 0.82, estimatedTokens: 91, contextLimit: 100))
        XCTAssertNil(continuity.apply(pressure))
        XCTAssertEqual(continuity.runID, "run")
        XCTAssertEqual(continuity.pressureLabel, "91% of context")

        let tick = CoreEvent(seq: 2, sessionID: "s1", runID: "run", kind: .feedbackTick(iteration: 3, verdict: "error", status: "active"))
        XCTAssertNil(continuity.apply(tick))
        XCTAssertEqual(continuity.iteration, 3)
        XCTAssertEqual(continuity.verdict, "error")
        XCTAssertEqual(continuity.status, "active")

        let first = CoreEvent(seq: 3, sessionID: "s1", runID: "run", kind: .sessionHandoff(fromSession: "s1", toSession: "s2", generation: 1, reason: "context_pressure", tainted: true))
        XCTAssertEqual(continuity.apply(first), "s2")
        XCTAssertEqual(continuity.chainLabel, "Session 1 → Session 2")
        XCTAssertEqual(continuity.currentSessionID, "s2")
        XCTAssertTrue(continuity.handoffs[0].tainted)

        continuity.openSessionID = "other"
        let second = CoreEvent(seq: 4, sessionID: "s2", runID: "run", kind: .sessionHandoff(fromSession: "s2", toSession: "s3", generation: 2, reason: "manual", tainted: true))
        XCTAssertNil(continuity.apply(second), "a handoff of a conversation that is not open stays on that conversation")
        XCTAssertEqual(continuity.chainLabel, "Session 1 → Session 2 → Session 3")
        XCTAssertTrue(continuity.handoffs.allSatisfy(\.tainted))
    }

    func testAFalseTaintOnTheWireDoesNotInventACleanLink() {
        var continuity = OrganismContinuity.idle
        continuity.openSessionID = "s1"
        _ = continuity.apply(CoreEvent(runID: "run", kind: .sessionHandoff(fromSession: "s1", toSession: "s2", generation: 1, reason: "manual", tainted: true)))
        _ = continuity.apply(CoreEvent(runID: "run", kind: .sessionHandoff(fromSession: "s2", toSession: "s3", generation: 2, reason: "manual", tainted: true)))
        XCTAssertTrue(continuity.handoffs.allSatisfy(\.tainted))
    }
}
