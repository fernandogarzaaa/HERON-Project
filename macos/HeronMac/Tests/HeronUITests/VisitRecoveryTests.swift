import XCTest
import Observation
import HeronCore
import HeronVisit
@testable import HeronUI

@MainActor
final class VisitRecoveryTests: XCTestCase {
    private func core() -> PreviewCoreClient {
        PreviewCoreClient(endpoint: CoreEndpoint(port: 1, token: "test", backgroundOwner: true, version: "test"))
    }

    func testDressUpCannotReplaceAnUnseenFinishAndReloadsTheWinner() async {
        let client = core()
        let mac = VisitCompanionStore(client: client)
        let paired = VisitCompanionStore(client: client)
        let original = mac.wardrobe
        var local = original
        local.finish = .glass
        var remote = original
        remote.finish = .wood
        await paired.travel(VisitPlace(kind: .office, id: "loft"))
        await paired.feed(.berryTart)
        await paired.dress(remote)
        XCTAssertNil(paired.failure)
        await mac.dress(local, from: original)
        XCTAssertNotNil(mac.failure)
        XCTAssertEqual(mac.wardrobe.finish, .wood)
        XCTAssertEqual(mac.record, paired.record)
        await paired.load()
        XCTAssertEqual(paired.wardrobe.finish, .wood)
        await mac.dress(local, from: mac.wardrobe)
        XCTAssertNil(mac.failure)
        await paired.load()
        XCTAssertEqual(paired.wardrobe.finish, .glass)
        XCTAssertEqual(paired.record.visit.id, "loft")
        XCTAssertEqual(paired.record.fedCount, 1)
    }

    func testDressUpCannotReportSuccessOnAnIncompleteFinishReceipt() async {
        let client = core()
        client.interceptOffice { _ in Data(#"{"visit":{}}"#.utf8) }
        let store = VisitCompanionStore(client: client)
        var draft = store.wardrobe
        draft.finish = .wood
        await store.dress(draft)
        XCTAssertNotNil(store.failure)
        XCTAssertEqual(store.record.finish, .satin)
    }

    func testDressUpCannotReplaceAnUnseenCreatorEdit() async throws {
        let client = core()
        let store = VisitCompanionStore(client: client)
        var draft = store.wardrobe
        draft.look.hat = "crown"
        draft.finish = .wood
        var other = AgentLook()
        other.mark = "leaf"
        other.build = "tall"
        let editor = LooksStore(client: client)
        let saved = await editor.saveCreator(agent: "heron", expected: AgentLook(), next: other)
        XCTAssertEqual(saved, .saved(other))
        await store.dress(draft)
        XCTAssertEqual(store.wardrobe.look, other)
        XCTAssertEqual(store.record.finish, .satin)
        XCTAssertNotNil(store.failure)
        await editor.load()
        XCTAssertEqual(editor.look(of: "heron"), other)
        var reviewed = store.wardrobe
        reviewed.look.hat = "crown"
        await store.dress(reviewed)
        await editor.load()
        XCTAssertEqual(editor.look(of: "heron"), reviewed.look)
        XCTAssertNil(store.failure)
    }

    func testDressUpDoesNotAcceptAnEmptySaveReceipt() async {
        let client = core()
        let store = VisitCompanionStore(client: client)
        client.interceptOffice { _ in Data("{}".utf8) }
        var draft = store.wardrobe
        draft.look.hat = "graduate"
        await store.dress(draft)
        XCTAssertEqual(store.wardrobe.look, AgentLook())
        XCTAssertNotNil(store.failure)
    }

    func testPhoneEditAfterDressCommitSurvivesADelayedReply() async throws {
        let client = core()
        let office = OfficeStore(client: client)
        var draft = office.visit.wardrobe
        draft.look.hat = "chef"
        var other = draft.look
        other.wear = "cape"
        client.interceptOffice { [weak client, weak office, other] request in
            guard let client else { return nil }
            client.interceptOffice(nil)
            let accepted = try await client.office(request)
            _ = try await client.office(.wear(agent: "heron", other))
            await office?.load()
            return accepted
        }
        await office.visit.dress(draft)
        XCTAssertEqual(office.now.agents.first?.look, other)
        XCTAssertEqual(office.visit.wardrobe.look, other)
        XCTAssertNotNil(office.visit.failure)
    }

    func testFinishTapCannotRestoreAnOutdatedLookBeforeDispatch() async throws {
        let client = core()
        let office = OfficeStore(client: client)
        let original = office.visit.wardrobe
        var draft = original
        draft.finish = .wood
        var newer = original.look
        newer.hat = "chef"
        _ = try await client.office(.wear(agent: "heron", newer))
        await office.load()
        await office.visit.dress(draft, from: original)
        XCTAssertEqual(office.visit.wardrobe.look, newer)
        XCTAssertEqual(office.visit.record.finish, .wood)
        XCTAssertNil(office.visit.failure)
        await office.load()
        XCTAssertEqual(office.now.agents.first?.look, newer)
    }

    func testRoomEditingKeepsThePlanVisibleAcrossPhoneTravel() async {
        let client = core()
        let office = OfficeStore(client: client)
        let phone = VisitCompanionStore(client: client)
        let loft = VisitPlace(kind: .office, id: "loft")
        let terrace = VisitPlace(kind: .outdoor, id: "terrace")
        await phone.travel(loft)
        let loaded = expectation(description: "The Mac opened the loft")
        withObservationTracking { _ = office.visit.record } onChange: { loaded.fulfill() }
        let watch = Task { await office.watch() }
        defer { watch.cancel() }
        await fulfillment(of: [loaded], timeout: 5)
        // A Mobile Office room is the team's own office in that style, so the page stays the office.
        XCTAssertNil(office.visibleVisit)
        XCTAssertEqual(office.visit.record.visit, loft)
        await office.room.load()
        XCTAssertEqual(office.plan?.style, "loft")
        office.edit()
        XCTAssertEqual(office.room.plan?.style, "loft")
        XCTAssertTrue(office.room.isEditing)
        XCTAssertNil(office.visibleVisit)
        office.room.style("cabin")

        await phone.travel(terrace)
        let changed = expectation(description: "The Mac received the phone's travel update")
        withObservationTracking { _ = office.visit.record } onChange: { changed.fulfill() }
        office.handle(CoreEvent(kind: .visitChanged))
        await fulfillment(of: [changed], timeout: 5)
        XCTAssertEqual(office.visit.record.visit, terrace)
        XCTAssertNil(office.visibleVisit)
        XCTAssertEqual(office.room.plan?.style, "cabin")
        XCTAssertTrue(office.room.canUndo)
        office.room.finish()
        await office.room.settle()
        XCTAssertNil(office.room.failure)
        XCTAssertEqual(office.visibleVisit, terrace)
        await phone.load()
        XCTAssertEqual(phone.record.visit, terrace)
    }

    func testRejectedTravelAndFeedingDoNotLeaveAnUnconfirmedRoomOrAnimation() async {
        let client = core()
        client.interceptOffice { _ in throw CoreError.failed("Check the connection.") }
        let store = VisitCompanionStore(client: client)
        let before = store.record
        await store.travel(VisitPlace(kind: .office, id: "cabin"))
        XCTAssertEqual(store.failure, "Check the connection.")
        XCTAssertEqual(store.record, before)
        await store.feed(.goldenFish)
        XCTAssertEqual(store.failure, "Check the connection.")
        XCTAssertEqual(store.feedTick, 0)
        XCTAssertNil(store.lastTreat)
        XCTAssertEqual(store.record, before)
    }

    func testPhoneLookArrivingDuringFeedAppearsWithoutAnotherPoll() async throws {
        let client = core()
        let office = OfficeStore(client: client)
        let opened = expectation(description: "The office read the initial visit")
        client.interceptOffice { request in
            if case .visit = request { opened.fulfill() }
            return nil
        }
        let watch = Task { await office.watch() }
        defer { watch.cancel() }
        await fulfillment(of: [opened], timeout: 5)

        let started = expectation(description: "The feed reached the computer")
        let (wait, release) = AsyncStream<Void>.makeStream()
        defer { release.finish() }
        client.interceptOffice { request in
            if case .feed = request {
                started.fulfill()
                for await _ in wait {}
            }
            return nil
        }
        let feed = Task { await office.visit.feed(.berryTart) }
        await fulfillment(of: [started], timeout: 5)
        var phone = AgentLook()
        phone.hat = "beanie"
        _ = try await client.office(.wear(agent: "heron", phone))
        let changed = expectation(description: "The office received the phone's hat")
        withObservationTracking { _ = office.now } onChange: { changed.fulfill() }
        office.handle(CoreEvent(kind: .visitChanged))
        await fulfillment(of: [changed], timeout: 5)
        XCTAssertEqual(office.now.agents.first?.look, phone)

        release.finish()
        await feed.value
        XCTAssertEqual(office.visit.wardrobe.look, phone)
        XCTAssertEqual(office.visit.record.fedCount, 1)
        XCTAssertEqual(office.visit.feedTick, 1)
    }

    func testPhoneLookDuringDressWinsOnlyIfTheMacLookFails() async throws {
        for rejected in [false, true] {
            let client = core()
            let office = OfficeStore(client: client)
            var phone = AgentLook()
            phone.hat = "beanie"
            _ = try await client.office(.wear(agent: "heron", phone))
            let oldRead = try await client.office(.now)
            if !rejected { _ = try await client.office(.wear(agent: "heron", AgentLook())) }
            client.interceptOffice { [weak office] request in
                if case .now = request { return oldRead }
                if case .replaceLook = request {
                    await office?.load()
                    if rejected { throw CoreError.failed("Look refused") }
                }
                return nil
            }
            var local = office.visit.wardrobe
            local.look.hat = "crown"
            await office.visit.dress(local)
            XCTAssertEqual(office.visit.wardrobe.look, rejected ? phone : local.look)
            XCTAssertEqual(office.visit.failure, rejected ? "Look refused" : nil)
        }
    }

    func testAnOlderOfficeReadCannotUndoAConfirmedMacLook() async throws {
        let client = core()
        let office = OfficeStore(client: client)
        let earlier = try await client.office(.now)
        var local = office.visit.wardrobe
        local.look.hat = "crown"
        client.interceptOffice { [weak office, local] request in
            guard case .now = request else { return nil }
            await office?.visit.dress(local)
            return earlier
        }
        await office.load()
        XCTAssertEqual(office.visit.wardrobe.look, local.look)
        XCTAssertEqual(office.now.agents.first?.look, local.look)
    }

    func testAnOlderReadCannotOverwriteTheResultOfTravel() async {
        let client = core()
        let requested = expectation(description: "The initial read arrived")
        let (ready, allow) = AsyncStream<Void>.makeStream()
        defer { allow.finish() }
        client.interceptOffice { request in
            if case .visit = request {
                requested.fulfill()
                for await _ in ready { break }
                return Data(#"{"visit":{"visit":{"kind":"lake","id":"lake"},"finish":"satin"}}"#.utf8)
            }
            if case .keepVisit = request {
                return Data(#"{"visit":{"visit":{"kind":"office","id":"cabin"},"finish":"wood"}}"#.utf8)
            }
            return nil
        }
        let store = VisitCompanionStore(client: client)
        let first = Task { await store.load() }
        await fulfillment(of: [requested], timeout: 5)
        await store.travel(VisitPlace(kind: .office, id: "cabin"))
        allow.yield()
        await first.value
        XCTAssertEqual(store.record.visit.id, "cabin")
        XCTAssertEqual(store.wardrobe.finish, .wood)
    }

    func testChangeFinishAndLookCanFailIndependentlyWithoutAFalsePreview() async {
        let client = core()
        client.interceptOffice { request in
            switch request {
            case .replaceLook: throw CoreError.failed("Could not save the hat.")
            case .replaceFinish: throw CoreError.failed("Could not save the finish.")
            default: return nil
            }
        }
        let store = VisitCompanionStore(client: client)
        let initial = store.wardrobe
        var next = initial
        next.look.hat = "crown"
        next.finish = .wood
        await store.dress(next)
        await store.load()
        XCTAssertEqual(store.wardrobe, initial)
        XCTAssertTrue(store.failure?.contains("hat") == true)
        XCTAssertTrue(store.failure?.contains("finish") == true)
    }

    func testChangingTheLookDoesNotResendTheRoomOrFinish() async {
        let client = core()
        client.interceptOffice { request in
            if case .keepVisit = request { throw CoreError.failed("Unexpected stage change.") }
            if case .replaceFinish = request { throw CoreError.failed("Unexpected finish change.") }
            return nil
        }
        let store = VisitCompanionStore(client: client)
        var next = store.wardrobe
        next.look.hat = "crown"
        await store.dress(next)
        XCTAssertEqual(store.wardrobe.look.hat, "crown")
        XCTAssertNil(store.failure)
    }
}
