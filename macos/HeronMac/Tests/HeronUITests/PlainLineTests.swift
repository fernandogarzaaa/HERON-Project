import XCTest
@testable import HeronUI

final class PlainLineTests: XCTestCase {
    func testMarkdownBecomesOnePlainLine() {
        XCTAssertEqual(PlainLine.markdown("## Morning brief\n\n- **Two** meetings, see [the plan](https://example.com)\n- `make` passed\n\n---\n> Done"),
                       "Morning brief Two meetings, see the plan make passed Done")
        XCTAssertEqual(PlainLine.markdown("#5 is fixed, 2 * 3 = 6"), "#5 is fixed, 2 * 3 = 6")
    }

    func testCommandsFromOneFolderCanBeToldApart() {
        XCTAssertEqual(PlainLine.command("cd /Users/me/Documents/Project && cargo test"), "cargo test (in Project)")
        XCTAssertEqual(PlainLine.command("cd \"/Users/me/My Work\" && git push && ls"), "git push && ls (in My Work)")
        XCTAssertEqual(PlainLine.command(#"cd /Users/me/My\ Work && ls"#), "ls (in My Work)")
    }

    /// Only a plain folder change moves. Anything else stays in the order it runs.
    func testOtherCommandsStayAsTheyAre() {
        for text in ["cargo test", "cd $(pick) && rm -r x", "cd a; rm -r x", "cd a || rm -r x", "cd / && ls", "cd a", "Send an email to Ada"] {
            XCTAssertEqual(PlainLine.command(text), text)
        }
    }
}
