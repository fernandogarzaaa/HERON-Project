import XCTest
import HeronCore
@testable import HeronUI

/// The approval for `draft_email` says what really happens: a draft opens, and the owner sends it.
final class ApprovalCopyDraftTests: XCTestCase {
    private func request(tool: String, risk: String = "external") -> ApprovalRequest {
        ApprovalRequest(id: "a", tool: tool, summary: "to ann@example.com: Lunch", risk: risk,
                        detail: "Open an email draft in your mail app (Heron won't send it)\nTo: ann@example.com\nSubject: Lunch\n\nHi",
                        alwaysRule: nil, canAlways: false, canSession: false, tainted: false, outsideSource: nil, reason: nil, sessionID: "s")
    }

    func testADraftIsOpenedNeverSent() {
        let draft = request(tool: "draft_email")
        XCTAssertEqual(ApprovalCopy.title(draft), "Open an email draft in your mail app?")
        XCTAssertEqual(ApprovalCopy.primaryTitle(draft), "Open draft", "the button never says Send")
        XCTAssertFalse(ApprovalCopy.cannotBeUndone(draft), "a draft is closed without sending")
        XCTAssertTrue(ApprovalCopy.impact(draft).contains { $0.text.contains("Heron doesn't send it") })
    }

    func testOtherOutsideActionsKeepTheirWording() {
        let send = request(tool: "send_email")
        XCTAssertEqual(ApprovalCopy.primaryTitle(send), "Send")
        XCTAssertTrue(ApprovalCopy.cannotBeUndone(send))
        XCTAssertEqual(ApprovalCopy.impact(send).first?.text, "Sends something outside this Mac.")
    }
}
