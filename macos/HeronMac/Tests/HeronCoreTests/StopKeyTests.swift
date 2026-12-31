import XCTest
@testable import HeronCore

@MainActor
final class StopKeyTests: XCTestCase {
    func test_theStopKeysAreOnlyNamedWhenTheyWork() {
        var handlers = 0
        var free = false
        let key = StopKey(addHandler: { handlers += 1; return true }, addKey: { free })
        XCTAssertFalse(key.install(), "another app holds the keys")
        XCTAssertFalse(key.works)
        let without = StopKey.pill(apps: ["Notes"], step: 1, of: 60, keyWorks: key.works)
        XCTAssertFalse(without.contains("to stop"), without)
        XCTAssertTrue(without.contains("step 1/60"))
        free = true
        XCTAssertTrue(key.install(), "it tries again")
        XCTAssertEqual(handlers, 1, "one press must not count twice")
        XCTAssertTrue(StopKey.pill(apps: ["Notes"], step: 1, of: 60, keyWorks: key.works).contains("⌃⌥⌘. to stop"))
    }

    func test_keysWithNothingListeningDoNotWork() {
        var asked = false
        let key = StopKey(addHandler: { false }, addKey: { asked = true; return true })
        XCTAssertFalse(key.install())
        XCTAssertFalse(asked)
    }

    func test_thePermitSheetSaysHowToStop() {
        let proposal = PermitProposal(goal: "g", apps: ["Notes"], allowTyping: true, maxSteps: 60, minutes: 20, tainted: false)
        XCTAssertTrue(CardPresenter.prompt(proposal).detail.contains("Press ⌃⌥⌘. to stop"))
        let detail = CardPresenter.prompt(proposal, stopKeyWorks: false).detail
        XCTAssertFalse(detail.contains("Press ⌃⌥⌘. to stop"), detail)
        XCTAssertTrue(detail.contains("Stop button"), detail)
    }
}
