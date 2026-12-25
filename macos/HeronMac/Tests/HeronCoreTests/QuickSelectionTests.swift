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

    func testPasswordAppsAndTheOwnersOwnListAreNotRead() {
        for (app, bundle) in [("1Password", "com.1Password.1password"), ("Passwords", "com.apple.Passwords"), ("NordPass", "com.nordsec.nordpass"),
                              ("Proton Pass", "me.proton.pass.electron"), ("Enpass", "in.sinew.Enpass-Desktop.App"),
                              ("Strongbox Pro", "test.unknown"), ("MyBank", "test.unknown")] {
            XCTAssertFalse(QuickRules.mayRead(app: app, bundle: bundle), app)
        }
        XCTAssertTrue(QuickRules.mayRead(app: "Mail", bundle: "com.apple.mail"))
        XCTAssertFalse(QuickRules.mayRead(app: "Mail", bundle: "com.apple.mail", excluded: ["com.apple.Mail"]))
    }

    func testCommandLinesAreNotWrittenTo() {
        for (app, bundle) in [("Terminal", "com.apple.Terminal"), ("iTerm2", "com.googlecode.iterm2"), ("Tabby", "test.unknown"), ("Rio", "test.unknown"),
                              ("Code", "com.microsoft.VSCode"), ("Code - Insiders", "com.microsoft.VSCodeInsiders"), ("PyCharm", "com.jetbrains.pycharm")] {
            XCTAssertFalse(QuickRules.mayReplace(app: app, bundle: bundle), app)
        }
        XCTAssertTrue(QuickRules.mayReplace(app: "Notes", bundle: "com.apple.Notes"))
    }

    func testLineBreaksDoNotReplaceASingleLine() {
        XCTAssertTrue(QuickRules.addsLines("one\ntwo", over: "one two"))
        XCTAssertTrue(QuickRules.addsLines("one\ntwo", over: "one two\n"), "a break at the end is not a second line")
        XCTAssertFalse(QuickRules.addsLines("one\ntwo", over: "a\nb"))
        XCTAssertFalse(QuickRules.addsLines("one two", over: "one"))
    }

    func testAReplyLosesHiddenAndControlCharactersButKeepsEmojiAndLines() {
        XCTAssertEqual(QuickRules.cleaned("\u{1B}[31mHi\u{202E}\u{E0041}\r\n\tthere 👩‍💻 \n"), "[31mHi\n\tthere 👩‍💻")
        XCTAssertEqual(QuickRules.cleaned("a\u{200B}b\u{FEFF}c\u{2028}d"), "abc\nd")
    }
}
