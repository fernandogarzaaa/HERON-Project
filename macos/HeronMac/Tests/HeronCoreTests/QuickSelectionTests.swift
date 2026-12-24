import XCTest
@testable import HeronCore

final class QuickSelectionTests: XCTestCase {
    func testBlankTextIsNoSelection() {
        XCTAssertNil(QuickSelection(app: "Mail", text: " \n\t "))
        XCTAssertEqual(QuickSelection(app: "Mail", text: " hi ")?.text, " hi ", "the text is kept as it was selected")
    }

    func testAVeryLongSelectionIsCutAndCannotBeReplaced() throws {
        let long = String(repeating: "a", count: QuickSelection.maxCharacters + 1)
        let selection = try XCTUnwrap(QuickSelection(app: "Pages", text: long, canReplace: true))
        XCTAssertTrue(selection.isCut)
        XCTAssertEqual(selection.text.count, QuickSelection.maxCharacters)
        XCTAssertFalse(selection.canReplace, "the part that is not here would be lost")
    }

    func testPasswordAppsAreNotReadAndCommandLinesNotWrittenTo() {
        XCTAssertFalse(QuickRules.mayRead(bundle: "com.1Password.1password"))
        XCTAssertFalse(QuickRules.mayRead(bundle: "com.apple.Passwords"))
        XCTAssertTrue(QuickRules.mayRead(bundle: "com.apple.mail"))
        XCTAssertFalse(QuickRules.mayReplace(bundle: "com.apple.Terminal"))
        XCTAssertFalse(QuickRules.mayReplace(bundle: "com.googlecode.iterm2"))
        XCTAssertTrue(QuickRules.mayReplace(bundle: "com.apple.Notes"))
    }

    func testAReplyLosesHiddenAndControlCharactersButKeepsEmojiAndLines() {
        XCTAssertEqual(QuickRules.cleaned("\u{1B}[31mHi\u{202E}\u{E0041}\r\n\tthere 👩‍💻 \n"), "[31mHi\n\tthere 👩‍💻")
    }
}
