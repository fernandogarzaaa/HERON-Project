import Foundation
import HeronAvatar
import XCTest
@testable import HeronPhone

final class VisitIntentTests: VisitPhoneTestCase {
    func testConditionalFinishCannotBeDecodedAsAnUnconditionalSave() throws {
        let data = try ComputerLink.finishBody(expected: .satin, next: .glass)
        let fields = try JSONDecoder().decode([String: [String: String]].self, from: data)
        XCTAssertEqual(fields, ["replaceFinish": ["expected": "satin", "next": "glass"]])
        XCTAssertThrowsError(try JSONDecoder().decode(ComputerLink.VisitHome.self, from: data))
    }

    @MainActor
    func testAPlaceThatWasOnlyTriedGoesWithItsPanel() {
        func draft(_ place: VisitPlace) -> VisitDraft<VisitPlace> { VisitDraft(selection: UUID(), original: .lake, choice: place) }
        var trial = TravelTrial()
        trial.show(draft(deck))
        XCTAssertEqual(trial.draft?.choice, deck)
        trial.panelClosed()
        XCTAssertNil(trial.draft)
        trial.show(draft(deck))
        trial.stay(draft(deck))
        trial.panelClosed()
        XCTAssertEqual(trial.draft?.choice, deck, "the place stays in sight while it is saved")
        trial.answered()
        XCTAssertNil(trial.draft)
        trial.stay(draft(deck))
        trial.show(draft(loft))
        trial.answered()
        XCTAssertEqual(trial.draft?.choice, loft)
    }

    func testTravelAndFinishSendOnlyTheirIntentBesideACompleteVisit() throws {
        let record = VisitRecord(visit: deck, finish: .ceramic, care: VisitCare(lastFedAt: 3, favoriteTreat: "berry-tart", fedCount: 4))
        let intents: [(VisitChange?, String?)] = [(.travel, "travel"), (.finish, "finish"), (nil, nil)]
        for (change, expected) in intents {
            let data = try JSONEncoder().encode(ComputerLink.VisitHome(visit: record, change: change))
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            let inner = try XCTUnwrap(body["visit"] as? [String: Any])
            XCTAssertEqual(Set(body.keys), change == nil ? ["visit"] : ["visit", "change"])
            XCTAssertEqual(body["change"] as? String, expected)
            XCTAssertEqual((inner["visit"] as? [String: Any])?["id"] as? String, "deck")
            XCTAssertEqual(inner["finish"] as? String, "ceramic")
            XCTAssertEqual(inner["fedCount"] as? Int, 4)
            XCTAssertEqual(inner["favoriteTreat"] as? String, "berry-tart")
            XCTAssertEqual(inner["lastFedAt"] as? Double, 3)
        }
    }

    func testOnlyMissingVisitRoutesCountAsAnOlderComputer() throws {
        for (path, status, old) in [("/visit", 404, true), ("/visit/feed", 405, true), ("/looks/heron", 404, false),
                                   ("/visit", 400, false), ("/visit", 401, false), ("/visit", 500, false)] {
            let url = try XCTUnwrap(URL(string: "https://computer.invalid/api" + path))
            let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil))
            XCTAssertThrowsError(try ComputerLink.check(response, Data())) { error in
                XCTAssertEqual((error as? LinkError) == .tooOld, old, path)
                if status == 401, case LinkError.notPaired = error { return }
                XCTAssertNotEqual(status, 401)
            }
        }
    }

    func testAComputerFinishChangeDuringSaveKeepsTheWinningVisit() async throws {
        let model = phone()
        let remote = VisitRecord(visit: loft, finish: .wood, care: VisitCare(lastFedAt: 1, favoriteTreat: "golden-fish", fedCount: 1))
        await link.before(.save) { [link] in await link.setRecord(remote) }
        let kept = await model.keepWardrobe(StageWardrobe(finish: .glass), from: model.visitWardrobe)
        XCTAssertFalse(kept)
        XCTAssertNotNil(model.problem)
        XCTAssertEqual(model.visitRecord, remote)
        XCTAssertEqual(phone().visitRecord, remote)
        let after = try await link.visit()
        XCTAssertEqual(after, remote)
        let reviewed = await model.keepWardrobe(StageWardrobe(finish: .glass), from: model.visitWardrobe)
        XCTAssertTrue(reviewed)
        XCTAssertEqual(model.visitRecord.care, remote.care)
        XCTAssertEqual(model.visitRecord.visit, loft)
        XCTAssertNil(model.problem)
    }

    func testOfflineFinishKeepsTheObservedValueAcrossReopeningAndRefresh() async throws {
        let model = phone()
        await link.fail(.save, .unreachable)
        let queued = await model.keepWardrobe(StageWardrobe(finish: .matte), from: model.visitWardrobe)
        XCTAssertFalse(queued)
        let remote = VisitRecord(visit: deck, finish: .wood)
        await link.setRecord(remote)
        let reopened = phone()
        await reopened.pullVisit()
        let draft = try XCTUnwrap(reopened.visitRetry.wardrobe(over: reopened.visitWardrobe))
        XCTAssertEqual(draft.finish, .matte)
        let saved = await reopened.keepWardrobe(draft, from: reopened.visitWardrobe)
        XCTAssertFalse(saved)
        XCTAssertNotNil(reopened.problem)
        let after = try await link.visit()
        XCTAssertEqual(after, remote)
        XCTAssertEqual(phone().visitRecord, remote)
    }

    func testOfflineLookAlsoKeepsTheOriginalFinishWhenRetried() async throws {
        let model = phone()
        var draft = model.visitWardrobe
        draft.look.hat = "flower"
        draft.finish = .wood
        await link.fail(.wear, .unreachable)
        let saved = await model.keepWardrobe(draft, from: model.visitWardrobe)
        XCTAssertFalse(saved)
        let remote = VisitRecord(visit: loft, finish: .ceramic)
        await link.setRecord(remote)
        let reopened = phone()
        let pending = try XCTUnwrap(reopened.visitRetry.wardrobe(over: reopened.visitWardrobe))
        let kept = await reopened.keepWardrobe(pending, from: reopened.visitWardrobe)
        XCTAssertFalse(kept)
        XCTAssertEqual(reopened.visitRecord, remote)
        let after = try await link.visit()
        XCTAssertEqual(after, remote)
        XCTAssertNil(reopened.visitRetry.outfit)
        XCTAssertEqual(reopened.visitWardrobe.look, draft.look)
    }

    func testLegacyFinishWithoutAnOriginalCannotReplaceTheMacFinish() async throws {
        var pending = VisitRetry()
        pending.finish = .glass
        pending.save(mac.id, settings: settings)
        VisitStore.saveWardrobe(StageWardrobe(finish: .glass), computer: mac.id, settings: settings)
        let remote = VisitRecord(visit: loft, finish: .wood)
        await link.setRecord(remote)
        let reopened = phone()
        let draft = try XCTUnwrap(reopened.visitRetry.wardrobe(over: reopened.visitWardrobe))
        let saved = await reopened.keepWardrobe(draft, from: reopened.visitWardrobe)
        XCTAssertFalse(saved)
        XCTAssertEqual(reopened.visitRecord, remote)
        let after = try await link.visit()
        XCTAssertEqual(after, remote)
    }

    func testLostFinishReplyReadsBackTheConfirmedVisitAfterAConflict() async {
        let model = phone()
        let remote = VisitRecord(visit: deck, finish: .wood)
        await link.before(.save) { [link] in await link.setRecord(remote) }
        await link.fail(.save, .unreachable)
        let queued = await model.keepWardrobe(StageWardrobe(finish: .wood), from: model.visitWardrobe)
        XCTAssertFalse(queued)
        let reopened = phone()
        await link.fail(.save, .changed)
        let kept = await reopened.keepWardrobe(StageWardrobe(finish: .wood), from: reopened.visitWardrobe)
        XCTAssertTrue(kept)
        XCTAssertNil(reopened.problem)
        XCTAssertNil(phone().visitRetry.finish)
        XCTAssertEqual(reopened.visitRecord, remote)
        let attempts = await link.records
        XCTAssertEqual(attempts.count, 2)
    }

    func testAnOldComputerCannotDowngradeAConditionalFinishSave() async throws {
        let model = phone()
        await link.fail(.save, .tooOld)
        let kept = await model.keepWardrobe(StageWardrobe(finish: .wood), from: model.visitWardrobe)
        XCTAssertFalse(kept)
        XCTAssertNotNil(model.problem)
        XCTAssertEqual(model.visitWardrobe.finish, .satin)
        let after = try await link.visit()
        XCTAssertEqual(after.finish, .satin)
        let attempts = await link.records
        XCTAssertEqual(attempts.count, 1)
    }

    func testVisitConflictIsTypedForFinishReconciliation() throws {
        let url = try XCTUnwrap(URL(string: "https://computer.invalid/api/visit"))
        let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 409, httpVersion: nil, headerFields: nil))
        XCTAssertThrowsError(try ComputerLink.check(response, Data())) { error in
            XCTAssertEqual(error as? LinkError, .changed)
        }
    }

    func testDressUpStopsWhenTheComputerChangesTheCharacterDuringSave() async {
        let model = phone()
        var draft = model.visitWardrobe
        draft.look.hat = "graduate"
        draft.finish = .glass
        var remote = AgentLook()
        remote.mark = "leaf"
        await link.before(.wear) { [link, remote] in await link.setLook(remote) }
        let saved = await model.keepWardrobe(draft, from: model.visitWardrobe)
        XCTAssertFalse(saved)
        XCTAssertNotNil(model.problem)
        XCTAssertEqual(model.visitWardrobe.look, remote)
        XCTAssertEqual(phone().visitWardrobe.look, remote)
        let computer = try? await link.looks()
        XCTAssertEqual(computer?["heron"], remote)
        let visits = await link.records
        XCTAssertTrue(visits.isEmpty)
        var reviewed = model.visitWardrobe
        reviewed.look.hat = "graduate"
        let again = await model.keepWardrobe(reviewed, from: model.visitWardrobe)
        XCTAssertTrue(again)
        XCTAssertEqual(model.visitWardrobe, reviewed)
        XCTAssertNil(model.problem)
    }

    func testOfflineOutfitKeepsItsOriginalAcrossReopeningAndRefresh() async throws {
        let model = phone()
        let original = model.visitWardrobe
        var local = original
        local.look.hat = "crown"
        await link.fail(.wear, .unreachable)
        let queued = await model.keepWardrobe(local, from: original)
        XCTAssertFalse(queued)
        var remote = original.look
        remote.build = "tall"
        remote.face = "freckles"
        await link.setLook(remote)
        let reopened = phone()
        await reopened.take(HeronEvent("visit_changed"))
        XCTAssertEqual(reopened.visitWardrobe.look, remote)
        let draft = try XCTUnwrap(reopened.visitRetry.wardrobe(over: reopened.visitWardrobe))
        XCTAssertEqual(draft, local)
        let kept = await reopened.keepWardrobe(draft, from: reopened.visitWardrobe)
        XCTAssertFalse(kept)
        let computer = try await link.looks()
        XCTAssertEqual(computer["heron"], remote)
        XCTAssertEqual(phone().visitWardrobe.look, remote)
        XCTAssertNotNil(reopened.problem)
        XCTAssertEqual(reopened.visitRetry.wardrobe(over: reopened.visitWardrobe), local)
        let discard = await reopened.keepWardrobe(reopened.visitWardrobe, from: reopened.visitWardrobe)
        XCTAssertTrue(discard)
        XCTAssertNil(phone().visitRetry.wardrobe(over: StageWardrobe()))
    }

    func testLegacyRetryWithoutAnOriginalCannotRewriteTheMacLook() async {
        var pending = VisitRetry()
        var old = StageWardrobe()
        old.look.glasses = "shades"
        pending.outfit = old
        pending.save(mac.id, settings: settings)
        VisitStore.saveWardrobe(old, computer: mac.id, settings: settings)
        var remote = AgentLook()
        remote.hat = "wizard"
        await link.setLook(remote)
        let reopened = phone()
        let kept = await reopened.keepWardrobe(old, from: reopened.visitWardrobe)
        XCTAssertFalse(kept)
        let after = try? await link.looks()
        XCTAssertEqual(after?["heron"], remote)
        XCTAssertEqual(reopened.visitWardrobe.look, remote)
    }

    func testLostDressReplyAcceptsAnAlreadyConfirmedLookBeforeSavingFinish() async throws {
        let model = phone()
        var local = model.visitWardrobe
        local.look.glasses = "round"
        local.finish = .ceramic
        await link.before(.wear) { [link, local] in await link.setLook(local.look) }
        await link.fail(.wear, .unreachable)
        let queued = await model.keepWardrobe(local, from: model.visitWardrobe)
        XCTAssertFalse(queued)
        let reopened = phone()
        let retry = try XCTUnwrap(reopened.visitRetry.wardrobe(over: reopened.visitWardrobe))
        await link.fail(.wear, .changed)
        let kept = await reopened.keepWardrobe(retry, from: reopened.visitWardrobe)
        XCTAssertTrue(kept)
        XCTAssertNil(reopened.problem)
        XCTAssertNil(reopened.visitRetry.wardrobe(over: reopened.visitWardrobe))
        let records = await link.records
        XCTAssertEqual(records.map(\.finish), [.ceramic])
        XCTAssertEqual(reopened.visitWardrobe, local)
    }

    func testAnOfflineRetryWithoutARefreshCanStillSaveTheOutfitAfterRelaunch() async throws {
        let model = phone()
        var draft = model.visitWardrobe
        draft.look.hat = "chef"
        await link.fail(.wear, .unreachable)
        let queued = await model.keepWardrobe(draft, from: model.visitWardrobe)
        XCTAssertFalse(queued)
        let reopened = phone()
        let pending = try XCTUnwrap(reopened.visitRetry.wardrobe(over: reopened.visitWardrobe))
        let kept = await reopened.keepWardrobe(pending, from: reopened.visitWardrobe)
        XCTAssertTrue(kept)
        XCTAssertNil(phone().visitRetry.outfit)
        let saved = try await link.looks()
        XCTAssertEqual(saved["heron"], draft.look)
    }

    func testOldComputerCannotDowngradeAConditionalOutfitSave() async throws {
        let model = phone()
        var draft = model.visitWardrobe
        draft.look.hat = "chef"
        await link.fail(.wear, .tooOld)
        let conditional = await model.keepWardrobe(draft, from: model.visitWardrobe)
        XCTAssertFalse(conditional)
        XCTAssertNotNil(model.problem)
        XCTAssertEqual(model.visitWardrobe, StageWardrobe())
        XCTAssertNil(model.visitRetry.outfit)
        let before = try await link.looks()
        XCTAssertEqual(before["heron"], AgentLook())
        let legacy = await model.wear(draft.look, agent: "heron")
        XCTAssertTrue(legacy)
        let after = try await link.looks()
        XCTAssertEqual(after["heron"], draft.look)
    }

    func testTravelPreservesALaterMacFinishAndFeedAndStayingTwiceSavesOnce() async {
        let model = phone()
        let care = VisitCare(lastFedAt: 5, favoriteTreat: "berry-tart", fedCount: 7)
        await link.setRecord(VisitRecord(visit: loft, finish: .glass, care: care))
        let saved = await model.travel(to: deck)
        XCTAssertTrue(saved)
        XCTAssertEqual(model.visitRecord, VisitRecord(visit: deck, finish: .glass, care: care))
        _ = await model.travel(to: deck)
        let records = await link.records
        XCTAssertEqual(records.count, 1)
    }

    func testFinishOnlyKeepsANewerRoomAndDoesNotResendTheLook() async {
        let model = phone()
        let original = model.visitWardrobe
        var outfit = original
        outfit.finish = .ceramic
        var look = AgentLook()
        look.hat = "beanie"
        await link.setRecord(VisitRecord(visit: loft))
        await link.setLook(look)
        await model.take(HeronEvent("visit_changed"))
        await link.setRecord(VisitRecord(visit: deck))
        let saved = await model.keepWardrobe(outfit, from: original)
        XCTAssertTrue(saved)
        XCTAssertEqual(model.visitRecord, VisitRecord(visit: deck, finish: .ceramic))
        XCTAssertEqual(model.visitWardrobe.look, look)
        let wears = await link.outfits
        XCTAssertTrue(wears.isEmpty)
    }

    func testStalePreviewCannotOverrideAChangedLookOrAnotherSelection() async {
        let model = phone()
        var outfit = model.visitWardrobe
        outfit.look.wear = "cape"
        let draft = VisitDraft(selection: model.visitSelection, original: model.visitWardrobe, choice: outfit)
        XCTAssertEqual(draft.preview(on: model.visitSelection, saved: model.visitWardrobe), outfit)
        var look = AgentLook()
        look.hat = "crown"
        await link.setLook(look)
        await model.take(HeronEvent("visit_changed"))
        XCTAssertNil(draft.preview(on: model.visitSelection, saved: model.visitWardrobe))
        let saved = await model.keepWardrobe(outfit, from: draft.original)
        XCTAssertFalse(saved)
        XCTAssertEqual(model.visitWardrobe.look, look)
        let writes = await link.outfits
        XCTAssertTrue(writes.isEmpty)
        model.choose(PhoneModel.demoID)
        XCTAssertNil(draft.preview(on: model.visitSelection, saved: draft.original))
    }

    func testRefusedLookDoesNotWriteFinishOrReportSuccessAndCanBeRetried() async {
        let model = phone()
        var draft = StageWardrobe(finish: .wood)
        draft.look.hat = "beanie"
        await link.fail(.wear, .refused("Try another hat"))
        let failed = await model.keepWardrobe(draft, from: model.visitWardrobe)
        XCTAssertFalse(failed)
        XCTAssertEqual(model.problem, "Try another hat")
        XCTAssertEqual(model.visitWardrobe, StageWardrobe())
        let sent = await link.records
        XCTAssertTrue(sent.isEmpty)
        let retry = await model.keepWardrobe(draft, from: model.visitWardrobe)
        XCTAssertTrue(retry)
        XCTAssertNil(model.problem)
        XCTAssertEqual(model.visitWardrobe, draft)
        XCTAssertEqual(VisitStore.loadWardrobe(computer: mac.id, settings: settings), draft)
    }

    func testPartialSaveRetriesOnlyFinishEvenAfterAReopenAndRoomChange() async throws {
        let model = phone()
        var next = StageWardrobe(finish: .wood)
        next.look.hat = "beanie"
        await link.fail(.save, .unreachable)
        let saved = await model.keepWardrobe(next, from: model.visitWardrobe)
        XCTAssertFalse(saved)
        XCTAssertNotNil(model.problem)
        XCTAssertEqual(model.visitWardrobe, next)
        model.choose(PhoneModel.demoID)
        XCTAssertNil(model.visitRetry.wardrobe(over: model.visitWardrobe))
        let again = phone()
        await link.setRecord(VisitRecord(visit: deck))
        await again.take(HeronEvent("visit_changed"))
        XCTAssertEqual(again.visitRecord.visit, deck)
        let retry = try XCTUnwrap(again.visitRetry.wardrobe(over: again.visitWardrobe))
        XCTAssertEqual(retry, next)
        let kept = await again.keepWardrobe(retry, from: again.visitWardrobe)
        XCTAssertTrue(kept)
        XCTAssertEqual(again.visitRecord, VisitRecord(visit: deck, finish: .wood))
        XCTAssertNil(again.visitRetry.wardrobe(over: again.visitWardrobe))
        let writes = await link.outfits, records = await link.records
        XCTAssertEqual(writes, [next.look])
        XCTAssertEqual(records.count, 2)
    }

    func testOfflineOutfitWaitsForATapAndForgettingRemovesTheRetry() async {
        let model = phone()
        var next = StageWardrobe(finish: .glass)
        next.look.glasses = "round"
        await link.fail(.wear, .unreachable)
        let kept = await model.keepWardrobe(next, from: model.visitWardrobe)
        XCTAssertFalse(kept)
        XCTAssertEqual(VisitStore.loadWardrobe(computer: mac.id, settings: settings), next)
        XCTAssertEqual(model.visitRetry.wardrobe(over: model.visitWardrobe), next)
        await model.take(HeronEvent("visit_changed"))
        let writes = await link.outfits, saves = await link.records
        XCTAssertTrue(saves.isEmpty)
        XCTAssertEqual(writes.count, 1)
        XCTAssertEqual(model.visitRetry.wardrobe(over: model.visitWardrobe), next)
        model.forget(mac.id)
        XCTAssertNil(phone().visitRetry.wardrobe(over: StageWardrobe()))
    }

    func testChangingThePairingDuringWearDoesNotSendItsFinishToTheReplacement() async {
        let model = phone()
        var next = StageWardrobe(finish: .glass)
        next.look.glasses = "round"
        await link.before(.wear) { [mac] in await model.choose(mac.id) }
        let kept = await model.keepWardrobe(next, from: model.visitWardrobe)
        XCTAssertFalse(kept)
        XCTAssertEqual(model.visitWardrobe, StageWardrobe())
        let records = await link.records
        XCTAssertTrue(records.isEmpty)
    }

    func testOnlyANewerSameRoomEventPlaysATreatAndAnEchoDoesNotReplayIt() async {
        let model = phone()
        var remote = VisitRecord(visit: loft, care: VisitCare(lastFedAt: 1, favoriteTreat: "golden-fish", fedCount: 2))
        await link.setRecord(remote)
        await model.pullVisit()
        XCTAssertEqual(model.visitFeedTick, 0)
        remote.visit = deck
        remote.care = remote.care.fed(.berryTart, at: 3)
        await link.setRecord(remote)
        await model.take(HeronEvent("visit_changed"))
        XCTAssertEqual(model.visitFeedTick, 0)
        remote.care = remote.care.fed(.warmCroissant, at: 4)
        await link.setRecord(remote)
        await model.take(HeronEvent("visit_changed"))
        await model.take(HeronEvent("visit_changed"))
        XCTAssertEqual(model.visitFeedTick, 1)
        XCTAssertEqual(model.visitRecord.favoriteTreat, "warm-croissant")
        await link.before(.feed) { await model.take(HeronEvent("visit_changed")) }
        _ = await model.feedHeron(.goldenFish, at: 5)
        XCTAssertEqual(model.visitFeedTick, 2)
        XCTAssertEqual(model.visitRecord.fedCount, 5)
        let sent = await link.treats
        XCTAssertEqual(sent, [.goldenFish])
    }

    func testAnotherTapWhileTravelIsSavingKeepsBothTheRoomAndTheTreat() async {
        let model = phone()
        let started = expectation(description: "Travel reached the computer")
        let (wait, finish) = AsyncStream<Void>.makeStream()
        await link.before(.save) {
            started.fulfill()
            for await _ in wait {}
        }
        let travel = Task { await model.travel(to: deck) }
        await fulfillment(of: [started], timeout: 3)
        let feed = Task { await model.feedHeron(.goldenFish, at: 12) }
        await Task.yield()
        finish.finish()
        let moved = await travel.value, fed = await feed.value
        XCTAssertTrue(moved && fed)
        let result = VisitRecord(visit: deck, care: VisitCare(lastFedAt: 12, favoriteTreat: "golden-fish", fedCount: 1))
        XCTAssertEqual(model.visitRecord, result)
        XCTAssertEqual(VisitStore.loadRecord(computer: mac.id, settings: settings), result)
        let remote = try? await link.visit()
        XCTAssertEqual(remote, result)
    }

    func testTravelRetryFollowsOnlyItsComputerAndAConfirmationClearsIt() async {
        let model = phone()
        await link.fail(.save, .unreachable)
        let moved = await model.travel(to: deck)
        XCTAssertFalse(moved)
        XCTAssertEqual(model.visitRetry.travel, deck)
        model.choose(PhoneModel.demoID)
        XCTAssertNil(model.visitRetry.travel)
        model.choose(mac.id)
        await link.setRecord(VisitRecord(visit: loft, finish: .wood))
        await model.take(HeronEvent("visit_changed"))
        XCTAssertEqual(model.visitRecord.visit, loft)
        XCTAssertEqual(model.visitRetry.travel, deck)
        let records = await link.records
        XCTAssertEqual(records.count, 1)
        await link.setRecord(VisitRecord(visit: deck, finish: .wood))
        await model.take(HeronEvent("visit_changed"))
        XCTAssertNil(model.visitRetry.travel)
        XCTAssertNil(phone().visitRetry.travel)
    }

    func testAComputerWithoutFeedingStillSyncsTravelAndKeepsTheLocalCount() async {
        let model = phone()
        await link.fail(.feed, .tooOld)
        _ = await model.feedHeron(.warmCroissant, at: 9)
        let reopened = phone()
        await link.setRecord(VisitRecord(visit: loft, finish: .wood))
        await reopened.take(HeronEvent("visit_changed"))
        XCTAssertEqual(reopened.visitRecord.visit, loft)
        XCTAssertEqual(reopened.visitRecord.finish, .wood)
        XCTAssertEqual(reopened.visitRecord.care, VisitCare(lastFedAt: 9, favoriteTreat: "warm-croissant", fedCount: 1))
        XCTAssertTrue(reopened.visitRetry.careIsLocal)
        let sent = await link.treats
        XCTAssertEqual(sent, [.warmCroissant])
    }

    func testKeepingTheComputersChoiceDiscardsOnlyThatPendingEdit() async {
        let model = phone()
        await link.fail(.save, .unreachable)
        _ = await model.travel(to: deck)
        await link.fail(.save, .unreachable)
        _ = await model.keepWardrobe(StageWardrobe(finish: .glass), from: model.visitWardrobe)
        await model.take(HeronEvent("visit_changed"))
        _ = await model.travel(to: model.visitRecord.visit)
        XCTAssertNil(model.visitRetry.travel)
        XCTAssertEqual(model.visitRetry.finish, .glass)
        _ = await model.keepWardrobe(model.visitWardrobe, from: model.visitWardrobe)
        XCTAssertNil(model.visitRetry.finish)
        let writes = await link.records
        XCTAssertEqual(writes.count, 2)
    }

    func testLostTreatResponseDoesNotTriggerAnotherRequest() async {
        let model = phone()
        await link.fail(.feed, .unreachable)
        let kept = await model.feedHeron(.espressoBean, at: 8)
        XCTAssertFalse(kept)
        XCTAssertNotNil(model.problem)
        XCTAssertEqual(model.visitRecord.care, VisitCare(lastFedAt: 8, favoriteTreat: "espresso-bean", fedCount: 1))
        await model.take(HeronEvent("visit_changed"))
        let sent = await link.treats, saves = await link.records
        XCTAssertEqual(sent, [.espressoBean])
        XCTAssertTrue(saves.isEmpty)
    }
}

extension VisitTestLink {
    func keepVisit(_ next: VisitRecord, change: VisitChange) async throws -> VisitRecord {
        var current = try await visit()
        switch change {
        case .travel: current.visit = next.visit
        case .finish: current.finish = next.finish
        }
        return try await keepVisit(current)
    }
}
