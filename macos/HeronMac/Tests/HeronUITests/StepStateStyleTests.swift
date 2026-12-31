import XCTest
import HeronCore
@testable import HeronUI

/// Runs and Activity share one look for a step's state; approval cards say tool, target and why.
final class StepStateStyleTests: XCTestCase {
    func testRunStatusesMapToOneStateEach() {
        XCTAssertEqual(StepState.run("running"), .running)
        XCTAssertEqual(StepState.run("done"), .done)
        XCTAssertEqual(StepState.run("error"), .failed)
        XCTAssertEqual(StepState.run("cancelled"), .stopped)
        XCTAssertEqual(StepState.run("waiting"), .waiting)
        XCTAssertEqual(StepState.run("something-new"), .done, "an unknown status reads as finished, as before")
    }

    func testActivityRowsUseTheSameStatesAsRuns() {
        let refused = AuditEntry(id: 1, timestamp: Date(), sessionID: "s", tool: "shell", args: "", decision: "refused",
                                 result: "", provider: "", cliVersion: "")
        var allowed = refused
        allowed.decision = "allowed"
        XCTAssertEqual(StepState.audit(refused), .refused)
        XCTAssertEqual(StepState.audit(allowed), .done)
        XCTAssertEqual(StepState.audit(refused).tone, StepState.failed.tone, "refused and failed look the same")
    }

    func testEveryStateHasAWordSoColourIsNotTheOnlySignal() {
        for state in [StepState.running, .done, .failed, .refused, .waiting, .stopped] {
            XCTAssertFalse(state.label.isEmpty)
        }
    }

    func testApprovalCardTargetIsTheFirstLineOfTheDetail() {
        XCTAssertEqual(ApprovalCardCopy.target(tool: "send_email", summary: "Send the summary",
                                               detail: "To: team@northwind.example\nSubject: Friday summary"),
                       "To: team@northwind.example")
        XCTAssertEqual(ApprovalCardCopy.target(tool: "shell", summary: "Run ls", detail: ""), "Run ls")
    }

    func testApprovalCardSaysWhyItAsks() {
        XCTAssertEqual(ApprovalCardCopy.why(risk: "external", tainted: false),
                       "Heron asks because this sends something outside this Mac.")
        XCTAssertTrue(ApprovalCardCopy.why(risk: "write", tainted: true).contains("outside content"))
        XCTAssertEqual(ApprovalCardCopy.why(tool: "browser_click", risk: "sensitive-write", tainted: false), "Heron asks because this buys or pays for something.")
        XCTAssertEqual(ApprovalCardCopy.why(tool: "browser_fill_login", risk: "sensitive-write", tainted: false), "Heron asks because this touches something sensitive.")
        XCTAssertEqual(ApprovalCardCopy.why(risk: "unknown", tainted: false), "Heron asks before actions like this.")
    }
}
