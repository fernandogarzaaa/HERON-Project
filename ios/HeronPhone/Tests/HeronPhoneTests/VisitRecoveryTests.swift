import Foundation
import HeronAvatar
import HeronPush
import XCTest
@testable import HeronPhone

@MainActor
class VisitPhoneTestCase: XCTestCase {
    let mac = Computer(id: "mac", name: "Mac", hosts: [], port: 7879, fingerprint: "A", key: "test")
    let loft = VisitPlace(kind: .office, id: "loft")
    let deck = VisitPlace(kind: .outdoor, id: "deck")
    let link = VisitTestLink()
    private let suite = UUID().uuidString
    lazy var settings = UserDefaults(suiteName: suite)!

    override func tearDown() async throws {
        settings.removePersistentDomain(forName: suite)
    }

    func phone() -> PhoneModel {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        let reach = PhoneReach(data: NoPhoneData(), places: PlaceJobs(), settings: settings)
        return PhoneModel(vault: MemoryVault([mac]), pushKeys: NoVisitKeys(), signer: OpenSigner(), settings: settings,
                          outbox: Outbox(folder: folder), reach: reach, connect: { [link] _ in link })
    }
}

final class VisitRecoveryTests: VisitPhoneTestCase {
    func testLookOnlyEventUpdatesTheStageAndTheOfflineCopy() async {
        let model = phone()
        var look = AgentLook()
        look.hat = "beanie"
        await link.setLook(look)
        await model.take(HeronEvent("visit_changed"))
        XCTAssertEqual(model.visitRecord, VisitRecord())
        XCTAssertEqual(model.look(of: "heron"), look)
        XCTAssertEqual(VisitStore.loadWardrobe(computer: mac.id, settings: settings).look, look)
        XCTAssertEqual(phone().look(of: "heron"), look)
    }

    func testMacLookArrivingDuringFeedAppearsWithoutAnotherEvent() async {
        let model = phone()
        var look = AgentLook()
        look.hat = "beanie"
        await link.before(.feed) { [link, look] in
            await link.setLook(look)
            await model.take(HeronEvent("visit_changed"))
        }
        _ = await model.feedHeron(.berryTart, at: 1)
        XCTAssertEqual(model.visitWardrobe.look, look)
        XCTAssertEqual(VisitStore.loadWardrobe(computer: mac.id, settings: settings).look, look)
        XCTAssertEqual(model.visitRecord.fedCount, 1)
        XCTAssertEqual(model.visitFeedTick, 1)
    }

    func testAnOlderRefreshCannotUndoALookOnlyEvent() async {
        let model = phone()
        var next = AgentLook()
        next.glasses = "round"
        await link.before(.looks) { [link, next] in
            await link.setLook(next)
            await model.take(HeronEvent("visit_changed"))
        }
        await model.refresh()
        XCTAssertEqual(model.look(of: "heron"), next)
    }

    func testLookEventRefreshesTeamMemberFaces() async {
        let model = phone()
        let plain = TeamChat.Member(name: "Ada", character: "ada", look: AgentLook(), roles: [])
        await link.setTeams([TeamChat(sessionId: "t", title: nil, status: .done, busy: false, members: [plain])])
        await model.take(HeronEvent("team_tasks"))
        XCTAssertEqual(model.team("t")?.members.first?.look, AgentLook())
        var look = AgentLook()
        look.hat = "beanie"
        var dressed = plain
        dressed.look = look
        await link.setLook(look, agent: "ada")
        await link.setTeams([TeamChat(sessionId: "t", title: nil, status: .done, busy: false, members: [dressed])])
        await model.take(HeronEvent("visit_changed"))
        XCTAssertEqual(model.look(of: "ada"), look)
        XCTAssertEqual(model.team("t")?.members.first?.look, look)
    }

    func testAnOlderTeamsReplyOrErrorCannotUndoANewerFace() async {
        let model = phone()
        let plain = TeamChat.Member(name: "Ada", character: "ada", look: AgentLook(), roles: [])
        let original = TeamChat(sessionId: "t", title: nil, status: .done, busy: false, members: [plain])
        for lateError in [false, true] {
            var dressed = original
            dressed.members[0].look.hat = lateError ? "cap" : "beanie"
            await link.setTeams([original])
            if lateError { await link.fail(.teams, .refused("Late team read")) }
            await link.before(.teams) { [link, dressed] in
                await link.setLook(dressed.members[0].look, agent: "ada")
                await link.setTeams([dressed])
                await model.take(HeronEvent("visit_changed"))
            }
            await model.refresh()
            XCTAssertEqual(model.look(of: "ada"), dressed.members[0].look)
            XCTAssertEqual(model.team("t"), dressed)
            XCTAssertFalse(model.problem?.contains("Late team read") == true)
        }
    }

    func testAFailedNewTeamsReadKeepsTheLastConfirmedRoster() async {
        let model = phone()
        let ada = TeamChat.Member(name: "Ada", character: "ada", look: AgentLook(), roles: [])
        let team = TeamChat(sessionId: "t", title: nil, status: .done, busy: false, members: [ada])
        await link.setTeams([team])
        await model.take(HeronEvent("team_tasks"))
        await link.setTeams([])
        await link.before(.teams) { [link] in
            await link.fail(.teams, .unreachable)
            await model.take(HeronEvent("visit_changed"))
        }
        await model.refresh()
        XCTAssertEqual(model.teams, [team])
    }

    func testAnOlderTeamsReplyCannotUndoALiveTurn() async {
        let model = phone()
        let ada = TeamChat.Member(name: "Ada", character: "ada", look: AgentLook(), roles: [])
        let team = TeamChat(sessionId: "t", title: nil, status: .done, busy: false, members: [ada])
        await link.setTeams([team])
        await model.take(HeronEvent("team_tasks"))
        await link.before(.teams) {
            var event = HeronEvent("team_turn", session: "t")
            event.bot = "Ada"
            await model.take(event)
        }
        await model.refresh()
        XCTAssertEqual(model.team("t")?.speaker?.name, "Ada")
    }

    func testNamedWearConflictLeavesTheCompanionsPendingOutfitAndBaseIntact() async {
        let model = phone()
        let original = model.visitWardrobe
        var local = original
        local.look.hat = "beanie"
        await link.fail(.wear, .unreachable)
        let queued = await model.keepWardrobe(local, from: original)
        XCTAssertFalse(queued)
        XCTAssertEqual(model.visitRetry.outfit, local)
        var other = AgentLook()
        other.glasses = "round"
        var wanted = AgentLook()
        wanted.hat = "cap"
        for remote in [other, local.look] {
            await link.setLook(remote, agent: "ada")
            let worn = await model.wear(wanted, agent: "ada")
            XCTAssertFalse(worn)
            XCTAssertEqual(model.look(of: "ada"), remote)
            XCTAssertEqual(model.visitRetry.outfitBase, original)
            XCTAssertEqual(model.visitRetry.outfit, local)
            XCTAssertEqual(phone().visitRetry.outfit, local)
        }
    }

    func testWearCannotReplaceALookThePhoneHasNotSeen() async throws {
        let model = phone()
        var remote = AgentLook()
        remote.glasses = "round"
        await link.setLook(remote)
        var look = AgentLook()
        look.hat = "crown"
        let worn = await model.wear(look, agent: "heron")
        XCTAssertFalse(worn)
        let after = try await link.looks()
        XCTAssertEqual(after["heron"], remote)
        XCTAssertEqual(model.look(of: "heron"), remote)
    }

    func testFailedLookReadLeavesTheLastOutfitButStillShowsNewTravel() async {
        let model = phone()
        var look = AgentLook()
        look.wear = "cape"
        _ = await model.wear(look, agent: "heron")
        await link.setRecord(VisitRecord(visit: deck))
        await link.fail(.looks, .refused("Looks unavailable"))
        await model.take(HeronEvent("visit_changed"))
        XCTAssertEqual(model.look(of: "heron"), look)
        XCTAssertEqual(model.visitRecord.visit, deck)
        XCTAssertTrue(model.problem?.contains("Looks unavailable") == true)
        await model.take(HeronEvent("visit_changed"))
        XCTAssertNil(model.problem)
    }

    func testNewerFeedSurvivesALateVisitReadOrError() async {
        let model = phone()
        for count in [1, 2] {
            if count == 2 { await link.fail(.visit, .refused("Late read")) }
            await link.before(.visit) { _ = await model.feedHeron(.berryTart, at: Double(count)) }
            await model.pullVisit()
            XCTAssertEqual(model.visitRecord.fedCount, count)
            XCTAssertEqual(VisitStore.loadCare(computer: mac.id, settings: settings).fedCount, count)
            XCTAssertNil(model.problem)
        }
    }

    func testSelectionLoadsTheRightCopyBeforeAnAnswerAndForgetErasesOnlyThatCopy() async {
        let model = phone()
        _ = await model.keepVisit(VisitRecord(visit: loft, finish: .glass))
        _ = await model.feedHeron(.espressoBean, at: 5)
        var look = AgentLook()
        look.hat = "beanie"
        _ = await model.wear(look, agent: "heron")
        model.choose(PhoneModel.demoID)
        XCTAssertEqual(model.visitRecord, VisitRecord())
        XCTAssertEqual(model.look(of: "heron"), AgentLook())
        _ = await model.keepVisit(VisitRecord(visit: deck))
        model.choose(mac.id)
        XCTAssertEqual(model.visitRecord.visit, loft)
        XCTAssertEqual(model.visitRecord.fedCount, 1)
        XCTAssertEqual(model.look(of: "heron"), look)
        model.forget(mac.id)
        XCTAssertNil(model.chosen)
        XCTAssertEqual(model.visitRecord, VisitRecord())
        XCTAssertEqual(model.look(of: "heron"), AgentLook())
        for key in [VisitStore.visitKey(mac.id), VisitStore.careKey(mac.id), VisitStore.wardrobeKey(mac.id)] {
            XCTAssertNil(settings.data(forKey: key))
        }
        XCTAssertEqual(VisitStore.loadVisit(computer: PhoneModel.demoID, settings: settings), deck)
    }

    func testFailedReadCannotRestoreThePreviousComputer() async {
        let model = phone()
        _ = await model.keepVisit(VisitRecord(visit: deck))
        await link.fail(.visit, .unreachable)
        await link.before(.visit) {
            await model.choose(PhoneModel.demoID)
            await model.pullVisit()
        }
        await model.pullVisit()
        XCTAssertTrue(model.isDemo)
        XCTAssertEqual(model.visitRecord, VisitRecord())
        XCTAssertNil(model.problem)
    }

    func testLateWritesDoNotCelebrateOrRepopulateAForgottenPairing() async {
        let model = phone()
        await link.before(.feed) { [mac] in await model.forget(mac.id) }
        let fed = await model.feedHeron(.berryTart, at: 4)
        XCTAssertFalse(fed)
        XCTAssertNil(model.chosen)
        XCTAssertEqual(model.visitRecord, VisitRecord())
        XCTAssertNil(settings.data(forKey: VisitStore.careKey(mac.id)))
        let other = phone()
        await link.before(.wear) { [mac] in await other.choose(mac.id) }
        var look = AgentLook()
        look.hat = "crown"
        let dressed = await other.wear(look, agent: "heron")
        XCTAssertFalse(dressed)
        XCTAssertEqual(other.look(of: "heron"), AgentLook())
    }

    func testAnOlderComputerKeepsTheTreatLocalWithoutSendingAWholeVisit() async {
        let model = phone()
        await link.fail(.feed, .tooOld)
        let kept = await model.feedHeron(.goldenFish, at: 8)
        XCTAssertTrue(kept)
        XCTAssertEqual(model.visitRecord.care, VisitCare(lastFedAt: 8, favoriteTreat: "golden-fish", fedCount: 1))
        let saves = await link.records
        XCTAssertTrue(saves.isEmpty)
        XCTAssertNil(model.problem)
    }

    func testFailedSaveKeepsThePhoneCopyAndRetryClearsOnlyThatError() async {
        let model = phone()
        await link.fail(.save, .refused("Could not sync"))
        let failed = await model.keepVisit(VisitRecord(visit: deck))
        XCTAssertFalse(failed)
        XCTAssertTrue(model.problem?.contains("Could not sync") == true)
        XCTAssertEqual(VisitStore.loadVisit(computer: mac.id, settings: settings), deck)
        let retry = await model.keepVisit(model.visitRecord)
        XCTAssertTrue(retry)
        XCTAssertNil(model.problem)
        model.problem = "A different task failed."
        _ = await model.keepVisit(VisitRecord(visit: loft))
        XCTAssertEqual(model.problem, "A different task failed.")
    }

    func testDemoVisitAndLookSurviveReopeningAndRefresh() async {
        let model = phone()
        model.choose(PhoneModel.demoID)
        var look = AgentLook()
        look.hat = "beanie"
        _ = await model.wear(look, agent: "heron")
        _ = await model.keepVisit(VisitRecord(visit: deck, finish: .wood))
        _ = await model.feedHeron(.goldenFish, at: 10)
        let reopened = phone()
        reopened.choose(PhoneModel.demoID)
        await reopened.refresh()
        XCTAssertEqual(reopened.look(of: "heron"), look)
        XCTAssertEqual(reopened.visitRecord, model.visitRecord)
    }
}

private struct NoVisitKeys: PushKeys {
    func key(for computer: String) throws -> Data { throw LinkError.unreachable }
    func forget(_ computer: String) {}
}

actor VisitTestLink: HeronLink {
    enum Request { case visit, looks, save, feed, wear, teams }
    private var pending: [Request: @Sendable () async -> Void] = [:]
    private var failures: [Request: LinkError] = [:]
    private var record = VisitRecord()
    private var clothes = ["heron": AgentLook()]
    private(set) var records: [VisitRecord] = []
    private(set) var outfits: [AgentLook] = []
    private(set) var treats: [VisitTreat] = []

    func before(_ request: Request, _ action: @escaping @Sendable () async -> Void) { pending[request] = action }
    func fail(_ request: Request, _ error: LinkError) { failures[request] = error }
    func setRecord(_ next: VisitRecord) { record = next }
    private var completed: Finished?
    func setFinished(_ jobs: Finished) { completed = jobs }
    func finished() async throws -> Finished {
        guard let completed else { throw LinkError.unreachable }
        return completed
    }
    func setLook(_ look: AgentLook, agent: String = "heron") { clothes[agent] = look }
    private var crews: [TeamChat] = []
    func setTeams(_ next: [TeamChat]) { crews = next }
    func teams() async throws -> [TeamChat] {
        let snapshot = crews
        try await reply(.teams)
        return snapshot
    }
    private func reply(_ request: Request) async throws {
        let failure = failures.removeValue(forKey: request)
        if let action = pending.removeValue(forKey: request) { await action() }
        if let failure { throw failure }
    }

    func visit() async throws -> VisitRecord {
        let snapshot = record
        try await reply(.visit)
        return snapshot
    }
    func replaceFinish(expected: PBRFinish, next: PBRFinish) async throws -> VisitRecord {
        var attempt = record
        attempt.finish = next
        records.append(attempt)
        try await reply(.save)
        guard record.finish == expected else { throw LinkError.changed }
        record.finish = next
        return record
    }

    func keepVisit(_ next: VisitRecord) async throws -> VisitRecord {
        records.append(next)
        try await reply(.save)
        record = next
        return record
    }
    func looks() async throws -> [String: AgentLook] {
        let snapshot = clothes
        try await reply(.looks)
        return snapshot
    }
    func wearCreator(_ look: AgentLook, agent: String, expected: AgentLook) async throws -> AgentLook {
        outfits.append(look)
        try await reply(.wear)
        guard clothes[agent] == expected else { throw LinkError.changed }
        clothes[agent] = look
        return look
    }
    func wear(_ look: AgentLook, agent: String) async throws {
        outfits.append(look)
        try await reply(.wear)
        clothes[agent] = look
    }
    func feed(_ treat: VisitTreat, at: Double) async throws -> VisitRecord {
        treats.append(treat)
        try await reply(.feed)
        record.care = record.care.fed(treat, at: at)
        return record
    }

    func hello() -> Hello { Hello(computer: "Mac", hosts: [], ready: true) }
    func today() -> Today { Today() }
    func workers() -> [Worker] { [] }
    func conversations() -> [Conversation] { [] }
    func transcript(_ id: String) throws -> Transcript { throw LinkError.unreachable }
    func needs() -> [Need] { [] }
    func answer(_ need: Need, allow: Bool) throws { throw LinkError.unreachable }
    func send(_ message: Outgoing) throws -> String { throw LinkError.unreachable }
    func stop(_ session: String) {}
    func notify(at address: PushAddress?) {}
    nonisolated func events(since: Int?) -> AsyncThrowingStream<HeronEvent, Error> { AsyncThrowingStream { $0.finish() } }
}
