import XCTest
@testable import HeronPhone

final class KeyboardTests: XCTestCase {
    func testATapWhileTypingOnlyDismissesTheKeyboard() {
        XCTAssertEqual(LakeKeyboard.tap(who: "heron", typing: true), .dismissKeyboard)
        XCTAssertEqual(LakeKeyboard.tap(who: nil, typing: true), .dismissKeyboard)
        XCTAssertEqual(LakeKeyboard.tap(who: "mango", typing: true), .dismissKeyboard)
    }

    func testATapWithTheKeyboardDownCanOpenSomeone() {
        XCTAssertEqual(LakeKeyboard.tap(who: "heron", typing: false), .character("heron"))
        XCTAssertEqual(LakeKeyboard.tap(who: nil, typing: false), .background)
    }

    func testTypingFramesHeronAboveTheComposer() {
        XCTAssertTrue(LakeKeyboard.framesHeron(typing: true, panelOpen: false, inCall: false))
        XCTAssertFalse(LakeKeyboard.framesHeron(typing: false, panelOpen: false, inCall: false))
        XCTAssertFalse(LakeKeyboard.framesHeron(typing: true, panelOpen: true, inCall: false))
        XCTAssertFalse(LakeKeyboard.framesHeron(typing: true, panelOpen: false, inCall: true))
        XCTAssertEqual(LakeKeyboard.free(screen: 844, foothold: 420), 434)
        XCTAssertEqual(LakeKeyboard.free(screen: 844, foothold: 80), 140)
    }

    func testMarksHideWhileTyping() {
        XCTAssertFalse(LakeKeyboard.showsMarks(typing: true))
        XCTAssertTrue(LakeKeyboard.showsMarks(typing: false))
    }
}
