import XCTest
import HeronCore
@testable import HeronUI

/// The approval card says what the action really is, and Return allows only what is safe to allow by habit.
final class ApprovalSafetyTests: XCTestCase {
    private func request(_ tool: String, _ risk: String, summary: String = "x", detail: String = "", tainted: Bool = false) -> ApprovalRequest {
        ApprovalRequest(id: "a", tool: tool, summary: summary, risk: risk, detail: detail, alwaysRule: nil, canAlways: false,
                        canSession: false, tainted: tainted, outsideSource: nil, reason: nil, sessionID: "s")
    }

    func testTheTitleSaysWhichFileAndWhere() {
        XCTAssertEqual(ApprovalCopy.title(request("write_file", "write", summary: "notes/plan.md")), "Write “plan.md” in your working folder?")
        XCTAssertEqual(ApprovalCopy.title(request("edit_file", "DANGEROUS", summary: "/etc/hosts")), "Change “hosts” outside your working folder?")
        XCTAssertEqual(ApprovalCopy.title(request("edit_file", "sensitive-write", summary: "~/.zshrc")), "Change “.zshrc”, a protected file?")
        XCTAssertEqual(ApprovalCopy.title(request("write_file", "write", summary: String(repeating: "a", count: 300))), "Write a file in your working folder?")
    }

    func testUndoIsPromisedOnlyWhereItExists() {
        let promises = { (r: ApprovalRequest) in ApprovalCopy.impact(r).contains { $0.text.contains("undo it") } }
        XCTAssertTrue(promises(request("write_file", "write")))
        XCTAssertFalse(promises(request("make_picture", "write")))
        for tool in ["schedule_add", "remember", "task_add", "anything"] {
            let r = request(tool, "state")
            XCTAssertFalse(promises(r), tool)
            XCTAssertFalse(ApprovalCopy.impact(r).contains { $0.text.contains("working folder") }, tool)
        }
        XCTAssertTrue(ApprovalCopy.impact(request("schedule_add", "state"))[0].text.contains("again on its own"))
    }

    func testReturnNeverAllowsACommandOrAnythingAfterOutsideContent() {
        XCTAssertTrue(ApprovalCopy.returnAllows(request("write_file", "write")))
        XCTAssertFalse(ApprovalCopy.returnAllows(request("shell", "exec")))
        XCTAssertFalse(ApprovalCopy.returnAllows(request("write_file", "write", tainted: true)))
        XCTAssertFalse(ApprovalCopy.returnAllows(request("send_email", "external")))
        XCTAssertFalse(ApprovalCopy.returnAllows(request("write_file", "write", detail: "NOT ALL OF THIS IS SHOWN: it is 200000 characters long")))
    }

    func testOnlyWebPagesOpenAndTheRealSiteIsNamed() throws {
        let site = { (s: String) in try WebLink.site(XCTUnwrap(URL(string: s))) }
        XCTAssertEqual(try site("https://Example.com/a?b=c"), "example.com")
        XCTAssertEqual(try site("https://bank.example@evil.example/login"), "evil.example")
        for refused in ["file:///tmp/report.command", "smb://host/share", "shortcuts://run-shortcut?name=x", "javascript:alert(1)", "report.command", "https:///x"] {
            XCTAssertNil(try site(refused), refused)
        }
        let long = try XCTUnwrap(URL(string: "https://example.com/" + String(repeating: "a", count: 5000)))
        XCTAssertLessThan(WebLink.shown(long).count, 300)
    }
}
