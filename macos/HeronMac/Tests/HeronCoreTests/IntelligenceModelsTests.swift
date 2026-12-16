import XCTest
@testable import HeronCore

final class IntelligenceModelsTests: XCTestCase {
    private func fixture(_ name: String) throws -> Data {
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { root.deleteLastPathComponent() }
        return try Data(contentsOf: root.appendingPathComponent("tests/fixtures/api/intelligence/\(name).json"))
    }

    func testVerifiedExecutionRetainsActualCheckEvidence() throws {
        let detail = try JSONDecoder().decode(IntelligenceExecutionDetail.self, from: fixture("execution-detail"))
        XCTAssertEqual(detail.execution.phase, .verified)
        XCTAssertEqual(detail.checks.first?.outcome, .passed)
        XCTAssertEqual(detail.checks.first?.observed, "The milestone is Friday.")
        XCTAssertFalse(detail.hasUncertainEffects)
        XCTAssertFalse(detail.execution.phase.canEdit)
        let roundtrip = try JSONDecoder().decode(IntelligenceExecutionDetail.self, from: JSONEncoder().encode(detail))
        XCTAssertEqual(detail, roundtrip)
    }

    func testInterruptedExecutionDoesNotBecomeVerified() throws {
        let detail = try JSONDecoder().decode(IntelligenceExecutionDetail.self, from: fixture("execution-interrupted"))
        XCTAssertEqual(detail.execution.phase, .interrupted)
        XCTAssertTrue(detail.hasUncertainEffects)
        XCTAssertFalse(detail.execution.phase.isActive)
    }

    func testCompletionAndOwnerConfirmationHaveDistinctLabels() {
        XCTAssertNotEqual(ExecutionPhase.completed.title, ExecutionPhase.verified.title)
        XCTAssertEqual(ExecutionCheckResult.Outcome.owner_confirmed.title, "Confirmed by you")
        XCTAssertNotEqual(ExecutionCheckResult.Outcome.owner_confirmed.title, ExecutionCheckResult.Outcome.passed.title)
    }
}
