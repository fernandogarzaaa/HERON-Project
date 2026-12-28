import Foundation
import HeronAvatar
import XCTest
@testable import HeronPhone

final class VisitIntentTests: VisitPhoneTestCase {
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
