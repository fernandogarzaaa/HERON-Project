import XCTest
@testable import HeronAvatar

final class CreatorSaveOrderingTests: XCTestCase {
    func testPairedEditInvalidatesRestoreConfirmation() {
        var original = AgentLook(), paired = AgentLook()
        original.hat = "cap"
        paired.hat = "chef"
        for local in [original, paired] {
            var draft = CreatorDraft(original)
            draft.edit(local)
            draft.confirmingRestore = true
            draft.receive(original)
            XCTAssertTrue(draft.confirmingRestore)

            draft.receive(paired)
            XCTAssertFalse(draft.confirmingRestore)
            XCTAssertEqual(draft.saved, paired)
            XCTAssertEqual(draft.look, paired)
            XCTAssertFalse(draft.conflict)
            XCTAssertFalse(draft.saving)
        }
    }

    func testLateReceiptKeepsThePreviewAndRebasesRetryOnThePairedEdit() {
        var draft = CreatorDraft(AgentLook())
        var mine = draft.look, paired = draft.look
        mine.hat = "cap"
        paired.hat = "chef"
        draft.edit(mine)
        draft.beginSave()
        draft.receive(paired)

        XCTAssertEqual(draft.finishSave(.saved(mine)), .changed(paired))
        XCTAssertEqual(draft.saved, paired)
        XCTAssertEqual(draft.look, mine)
        XCTAssertTrue(draft.conflict)
        XCTAssertTrue(draft.dirty)
        XCTAssertFalse(draft.saving)

        draft.resolve(keepDraft: true)
        XCTAssertEqual(draft.saved, paired)
        XCTAssertFalse(draft.conflict)
        draft.beginSave()
        XCTAssertEqual(draft.finishSave(.saved(mine)), .saved(mine))
        XCTAssertFalse(draft.dirty)
        XCTAssertEqual(draft.saved, mine)
    }

    func testOwnEchoBeforeANewerEditDoesNotDiscardTheDraft() {
        var mine = AgentLook(), paired = AgentLook()
        mine.mark = "star"
        paired.mark = "leaf"
        for reply in [CreatorSave.saved(mine), .changed(paired)] {
            var draft = CreatorDraft(AgentLook())
            draft.edit(mine)
            draft.beginSave()
            draft.receive(mine)
            draft.receive(paired)
            XCTAssertEqual(draft.look, mine)
            XCTAssertEqual(draft.finishSave(reply), .changed(paired))
            XCTAssertEqual(draft.look, mine)
            XCTAssertTrue(draft.conflict)
            draft.resolve(keepDraft: false)
            XCTAssertEqual(draft.look, paired)
            XCTAssertFalse(draft.dirty)
        }
    }

    func testPairedRevertToStartingLookIsStillNewerThanTheReceipt() {
        let original = AgentLook()
        var mine = original
        mine.wear = "cape"
        var draft = CreatorDraft(original)
        draft.edit(mine)
        draft.beginSave()
        draft.receive(mine)
        draft.receive(original)
        XCTAssertEqual(draft.finishSave(.saved(mine)), .changed(original))
        XCTAssertEqual(draft.saved, original)
        XCTAssertEqual(draft.look, mine)
        XCTAssertTrue(draft.conflict)
    }

    func testNormalizedEchoAndConfirmedResetAreNotConflicts() {
        var draft = CreatorDraft(AgentLook())
        var mine = draft.look
        mine.color = "#FFAA00"
        var actual = mine
        actual.color = "#ffe100"
        draft.edit(mine)
        draft.beginSave()
        draft.receive(actual)
        XCTAssertFalse(draft.conflict)
        XCTAssertEqual(draft.finishSave(.saved(actual)), .saved(actual))
        XCTAssertEqual(draft.look, actual)
        XCTAssertFalse(draft.dirty)

        draft.edit(mine)
        draft.beginSave()
        draft.receive(AgentLook())
        XCTAssertEqual(draft.finishSave(.saved(AgentLook())), .saved(AgentLook()))
        XCTAssertFalse(draft.conflict)
        XCTAssertFalse(draft.dirty)
        XCTAssertEqual(draft.look, AgentLook())
    }

    func testFailedSaveStillOffersTheLatestPairedEditWithoutLosingWork() {
        var draft = CreatorDraft(AgentLook())
        var mine = draft.look, paired = draft.look
        mine.desk = "lamp"
        paired.desk = "mug"
        draft.edit(mine)
        draft.beginSave()
        draft.receive(paired)
        XCTAssertEqual(draft.finishSave(.failed("Offline")), .failed("Offline"))
        XCTAssertEqual(draft.look, mine)
        XCTAssertEqual(draft.saved, paired)
        XCTAssertTrue(draft.conflict)
        XCTAssertFalse(draft.saving)
    }
}
