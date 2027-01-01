import Foundation
import HeronAvatar
import XCTest
#if canImport(RealityKit) && os(macOS)
import RealityKit
#endif
@testable import HeronPhone

final class VisitWave2Tests: XCTestCase {
    func testFeedingUpdatesCareAndRespectsReduceMotion() {
        var care = VisitCare()
        XCTAssertEqual(care.fedCount, 0)
        care = care.fed(.goldenFish, at: 10)
        XCTAssertEqual(care.fedCount, 1)
        XCTAssertEqual(care.favoriteTreat, "golden-fish")
        XCTAssertEqual(care.lastFedAt, 10, accuracy: 0.001)
        care = care.fed(.berryTart, at: 20)
        XCTAssertEqual(care.fedCount, 2)
        XCTAssertEqual(care.favoriteTreat, "berry-tart")
        XCTAssertEqual(VisitTreat.allCases.map(\.rawValue), ["golden-fish", "espresso-bean", "berry-tart", "warm-croissant"])

        let moving = VisitFeedAct.animation(still: false)
        XCTAssertTrue(moving.hop && moving.peck && moving.sparkle)
        let still = VisitFeedAct.animation(still: true)
        XCTAssertFalse(still.hop || still.peck || still.sparkle)
    }

    func testCareAndVisitSurviveARelaunchAndForget() {
        let settings = UserDefaults(suiteName: "heron-wave2-\(UUID().uuidString)")!
        let computer = "mac-wave2"
        var worn = StageWardrobe()
        worn.look.hat = "beanie"
        worn.look.glasses = "round"
        worn.look.wear = "cape"
        worn.finish = .ceramic
        VisitStore.saveVisit(VisitPlace(kind: .office, id: "loft"), computer: computer, settings: settings)
        VisitStore.saveWardrobe(worn, computer: computer, settings: settings)
        VisitStore.saveCare(VisitCare(lastFedAt: 9, favoriteTreat: "warm-croissant", fedCount: 3), computer: computer, settings: settings)

        let record = VisitStore.loadRecord(computer: computer, settings: settings)
        XCTAssertEqual(record.visit.id, "loft")
        XCTAssertEqual(record.finish, .ceramic)
        XCTAssertEqual(record.fedCount, 3)
        XCTAssertEqual(VisitStore.loadWardrobe(computer: computer, settings: settings).look.hat, "beanie")
        XCTAssertEqual(VisitStore.loadWardrobe(computer: computer, settings: settings).look.glasses, "round")
        XCTAssertEqual(VisitStore.loadWardrobe(computer: computer, settings: settings).look.wear, "cape")

        VisitStore.forget(computer: computer, settings: settings)
        XCTAssertEqual(VisitStore.loadVisit(computer: computer, settings: settings), .lake)
        XCTAssertEqual(VisitStore.loadCare(computer: computer, settings: settings), VisitCare())
    }

    func testSyncFallsBackToThePhoneWhenTheComputerCannotKeepAVisit() {
        let local = VisitRecord(visit: VisitPlace(kind: .outdoor, id: "terrace"), finish: .wood, care: VisitCare(favoriteTreat: "espresso-bean", fedCount: 2))
        let remote = VisitRecord(visit: VisitPlace(kind: .office, id: "cabin"), finish: .glass)
        XCTAssertEqual(VisitSync.fallback(local: local, remote: remote, failed: false).visit.id, "cabin")
        XCTAssertEqual(VisitSync.fallback(local: local, remote: remote, failed: true).visit.id, "terrace")
        XCTAssertEqual(VisitSync.fallback(local: local, remote: nil, failed: true).finish, .wood)
        var look = StageWardrobe()
        look.look.hat = "crown"
        let synced = VisitSync.wardrobe(look: look, record: remote)
        XCTAssertEqual(synced.look.hat, "crown")
        XCTAssertEqual(synced.finish, .glass)
    }

    @MainActor
    func testPhoneRefreshUsesWeatherAndClearsItWhenSwitchingComputers() async throws {
        let identifier = "weather-\(UUID().uuidString)"
        let settings = try XCTUnwrap(UserDefaults(suiteName: identifier))
        defer { settings.removePersistentDomain(forName: identifier) }
        let computers = ["one", "two"].map { Computer(id: $0, name: $0, hosts: [], port: 7879, fingerprint: "A", key: "k") }
        let demo = DemoLink()
        let model = PhoneModel(vault: MemoryVault(computers), settings: settings, connect: { _ in demo })
        await model.refresh()
        XCTAssertEqual(model.lakeWeather, "clear")
        model.choose("two")
        XCTAssertNil(model.lakeWeather)
    }

    func testDemoComputerKeepsTravelFinishAndFeeding() async throws {
        let demo = DemoLink()
        var record = VisitRecord(visit: VisitPlace(kind: .office, id: "seaside"), finish: .anodized)
        record = try await demo.keepVisit(record)
        XCTAssertEqual(record.visit.id, "seaside")
        XCTAssertEqual(record.finish, .anodized)
        let fed = try await demo.feed(.goldenFish, at: 5)
        XCTAssertEqual(fed.fedCount, 1)
        XCTAssertEqual(fed.favoriteTreat, "golden-fish")
        XCTAssertEqual(fed.visit.id, "seaside")
        let again = try await demo.visit()
        XCTAssertEqual(again.fedCount, 1)
    }

    @MainActor
    func testVisitChangedUpdatesLiveVisitRecord() async throws {
        let demo = DemoLink()
        let computer = Computer(id: "one", name: "one", hosts: ["one.local"], port: 7879, fingerprint: "A", key: "k")
        let settings = UserDefaults(suiteName: "heron-wave2-live-\(UUID().uuidString)")!
        let model = PhoneModel(vault: MemoryVault([computer]), settings: settings, connect: { _ in demo })
        model.choose("one")
        model.resume()
        for _ in 0..<500 where model.status != .awake { try await Task.sleep(for: .milliseconds(10)) }
        let status = model.status
        XCTAssertEqual(status, .awake)
        _ = try await demo.keepVisit(VisitRecord(visit: VisitPlace(kind: .office, id: "loft"), finish: .ceramic, care: VisitCare(lastFedAt: 4, favoriteTreat: "berry-tart", fedCount: 2)))
        await model.take(HeronEvent("visit_changed"))
        let record = model.visitRecord
        XCTAssertEqual(record.visit.id, "loft")
        XCTAssertEqual(record.finish, .ceramic)
        XCTAssertEqual(record.fedCount, 2)
        XCTAssertEqual(record.favoriteTreat, "berry-tart")
    }

    #if os(iOS)
    @MainActor
    func testCallAndLookEditorShowTheSelectedAgentWithoutChangingTravel() async {
        let office = VisitPlace(kind: .office, id: "loft")
        let deck = VisitPlace(kind: .outdoor, id: "deck")
        for visit in [office, deck, .lake] {
            XCTAssertEqual(LakeHome.stage(visit, caller: "oak", mainBody: "heron", panel: nil), .lake)
            XCTAssertEqual(LakeHome.stage(visit, caller: "heron", mainBody: "bear", panel: nil), .lake)
            XCTAssertEqual(LakeHome.stage(visit, caller: "heron", mainBody: "heron", panel: nil), visit)
            XCTAssertEqual(LakeHome.stage(visit, caller: nil, mainBody: "heron", panel: .outfits("oak")), .lake)
            XCTAssertEqual(LakeHome.stage(visit, caller: nil, mainBody: "heron", panel: .outfits("heron")), .lake)
            XCTAssertEqual(LakeHome.stage(visit, caller: nil, mainBody: "heron", panel: .dressUp), visit)
            XCTAssertEqual(LakeHome.stage(visit, caller: nil, mainBody: "bear", panel: nil), visit)
        }
    }

    @MainActor
    func testATripAndATreatKeepTheMainCharacterInFrontOfTheCamera() {
        XCTAssertEqual(LakeHome.subject(of: .travel), "heron")
        XCTAssertEqual(LakeHome.subject(of: .feed), "heron")
        XCTAssertEqual(LakeHome.subject(of: .dressUp), "heron")
        XCTAssertEqual(LakeHome.subject(of: .bot("oak")), "oak")
        XCTAssertNil(LakeHome.subject(of: .place))
        XCTAssertNil(LakeHome.subject(of: nil))
    }

    @MainActor
    func testCallerOutsideTheFiveLakeSlotsReplacesOneBotEvenIfAllAreBusy() async throws {
        let busy = (1...LakeWorld.most).map { i in
            Worker(id: "a\(i)", name: "Agent \(i)", state: .working, saved: true, sessionId: nil, tool: nil, detail: nil)
        }
        let caller = Worker(id: "oak", name: "Orla", state: .idle, saved: true, sessionId: nil, tool: nil, detail: nil)
        let all = busy + [caller]
        let here = busy.map(\.id)
        let now = LakeHome.visibleBots(all, here: here, selected: "oak")
        XCTAssertEqual(now.count, LakeWorld.most)
        XCTAssertEqual(now.filter { $0 == caller }.count, 1)
        XCTAssertEqual(LakeHome.visibleBots(all, here: now.map(\.id), selected: nil), busy)
        XCTAssertEqual(LakeHome.visibleBots(all, here: here, selected: "heron"), busy)
    }

    @MainActor
    func testVisitBeakFollowsOnlyTheMainBotsPlayback() async {
        final class Voice: AvatarVoice {
            var ownerLevel: Float? { 0.9 }
            var reply: AvatarMouth? = AvatarMouth(open: 0.65)
            func mouth(at time: CFTimeInterval) -> AvatarMouth? { reply }
        }
        let voice = Voice()
        let office = VisitPlace(kind: .office, id: "loft")
        for phase in [PhoneCall.Phase.listening, .hearing, .muted, .thinking, .connecting] {
            XCTAssertEqual(LakeHome.visitLevel(agent: "heron", phase: phase, voice: voice, visit: office), 0)
        }
        XCTAssertEqual(LakeHome.visitLevel(agent: "oak", phase: .speaking, voice: voice, visit: office), 0)
        XCTAssertEqual(LakeHome.visitLevel(agent: "heron", phase: .speaking, voice: voice, visit: office), 0.65)
        XCTAssertEqual(LakeHome.visitLevel(agent: "heron", phase: .speaking, voice: voice, visit: .lake), 0)
        XCTAssertEqual(LakeHome.visitLevel(agent: nil, phase: .speaking, voice: voice, visit: office), 0)
        voice.reply = nil
        XCTAssertEqual(LakeHome.visitLevel(agent: "heron", phase: .speaking, voice: voice, visit: office), 0)
    }
    #endif

    func testVoicePollRunsOnlyWhileACallIsLive() {
        XCTAssertEqual(VisitSpeechPoll.intervalMs, 33)
        XCTAssertFalse(VisitSpeechPoll.shouldPoll(callIsOn: false))
        XCTAssertTrue(VisitSpeechPoll.shouldPoll(callIsOn: true))
        XCTAssertEqual(VisitSpeechPoll.amplitude(callIsOn: false, visitUsesReality: true, level: 0.8), 0)
        XCTAssertEqual(VisitSpeechPoll.amplitude(callIsOn: true, visitUsesReality: false, level: 0.8), 0)
        XCTAssertEqual(VisitSpeechPoll.amplitude(callIsOn: true, visitUsesReality: true, level: 0.8), 0.8, accuracy: 0.001)
    }

    func testAccessoryPlacementClearsTheHeadAndFace() {
        XCTAssertTrue(VisitDressing.hatSitsOnHead(hatY: VisitDressing.crownWorldY))
        XCTAssertTrue(VisitDressing.glassesClearFace(glassesZ: VisitDressing.glassesWorldZ))
        XCTAssertGreaterThan(VisitDressing.glassesWorldY, 0.9)
        XCTAssertTrue(VisitDressing.crownClearsHead(crownY: VisitDressing.crownWorldY))
        for hat in AgentLook.hats where hat != "none" {
            XCTAssertFalse(hat.isEmpty, hat)
        }
        XCTAssertEqual(AgentLook.hats.filter { $0 != "none" }.count, 13)
        XCTAssertEqual(AgentLook.glassesKinds.filter { $0 != "none" }.count, 5)
        XCTAssertEqual(AgentLook.wears.filter { $0 != "none" }.count, 5)
        XCTAssertEqual(AgentLook.bodies.filter { $0 != "heron" }.count, 10)
    }

    func testOnlyLiveAnimatedVisitFramesReadSpeech() {
        var reads = 0
        func sample() -> Float {
            reads += 1
            return 1
        }

        var mouth = LipSyncSmoother()
        func frames(_ count: Int, live: Bool, animated: Bool) {
            for _ in 0..<count {
                let level = VisitSpeechPoll.amplitude(callIsOn: live, visitUsesReality: animated, level: sample())
                mouth.step(level: level, dt: 1 / 60)
            }
        }

        frames(60, live: false, animated: true)
        frames(60, live: true, animated: false)
        XCTAssertEqual(reads, 0)
        XCTAssertEqual(mouth.open, 0)

        frames(30, live: true, animated: true)
        XCTAssertEqual(reads, 30)
        XCTAssertGreaterThan(mouth.open, 0.7)
        frames(60, live: true, animated: false)
        XCTAssertEqual(reads, 30)
        XCTAssertLessThan(mouth.open, 0.15)

        frames(30, live: true, animated: true)
        XCTAssertEqual(reads, 60)
        XCTAssertGreaterThan(mouth.open, 0.7)
        frames(60, live: false, animated: true)
        XCTAssertEqual(reads, 60)
        XCTAssertLessThan(mouth.open, 0.15)
    }

    func testWingSpringTrailsAndSettles() {
        var trail = VisitTrail()
        for _ in 0..<30 { trail.step(headYaw: 0.5, hop: 0.3, dt: 1 / 60) }
        XCTAssertGreaterThan(trail.wing.value, 0)
        for _ in 0..<180 { trail.step(headYaw: 0, hop: 0, dt: 1 / 60) }
        XCTAssertEqual(trail.wing.value, 0, accuracy: 0.05)
    }

    @MainActor
    func testEveryHatGlassesAndWearHasItsOwnMeshOnTheHeadOrBody() throws {
        #if canImport(RealityKit) && os(macOS)
        for hat in AgentLook.hats where hat != "none" {
            var look = AgentLook()
            look.hat = hat
            let figure = RealityFigure.make(StageWardrobe(look: look))
            let node = try XCTUnwrap(figure.findEntity(named: "hat:" + hat), hat)
            XCTAssertTrue(!node.children.isEmpty || node.components[ModelComponent.self] != nil, hat)
            let top = node.visualBounds(relativeTo: figure).max.y
            XCTAssertGreaterThan(top, VisitDressing.headTopY - 0.02, hat)
            XCTAssertGreaterThan(node.position.y, VisitDressing.headTopY - 0.05, hat)
        }
        for glasses in AgentLook.glassesKinds where glasses != "none" {
            var look = AgentLook()
            look.glasses = glasses
            let figure = RealityFigure.make(StageWardrobe(look: look))
            let node = try XCTUnwrap(figure.findEntity(named: "glasses:" + glasses), glasses)
            let bounds = node.visualBounds(relativeTo: figure)
            XCTAssertGreaterThan(bounds.max.z, VisitDressing.eyeFrontZ, glasses)
            XCTAssertGreaterThan(bounds.center.y, 0.85, glasses)
        }
        for wear in AgentLook.wears where wear != "none" && wear != "scarf" {
            var look = AgentLook()
            look.wear = wear
            let figure = RealityFigure.make(StageWardrobe(look: look))
            let node = try XCTUnwrap(figure.findEntity(named: "wear:" + wear), wear)
            XCTAssertFalse(node.children.isEmpty, wear)
            let y = node.visualBounds(relativeTo: figure).center.y
            XCTAssertGreaterThan(y, 0.3, wear)
            XCTAssertLessThan(y, 1.1, wear)
        }
        #endif
    }

    @MainActor
    func testNonHeronBodiesHaveDistinctSilhouettes() throws {
        #if canImport(RealityKit) && os(macOS)
        // The name is left out, so two bodies of the same shape are seen to be the same.
        func shape(_ body: String) throws -> String {
            var look = AgentLook()
            look.body = body
            look.wear = "none"
            look.hat = "none"
            let figure = RealityFigure.make(StageWardrobe(look: look))
            let node = try XCTUnwrap(figure.findEntity(named: "body:" + body), body)
            XCTAssertNotNil(figure.findEntity(named: "head"), body)
            let bounds = node.visualBounds(relativeTo: figure)
            XCTAssertGreaterThan(bounds.extents.y, 0.4, body)
            return "\(bounds.extents.x)-\(bounds.extents.y)-\(bounds.extents.z)-\(node.children.count)"
        }
        let bodies = AgentLook.bodies.filter { $0 != "heron" }, shapes = try bodies.map(shape)
        XCTAssertEqual(Set(shapes).count, bodies.count)
        XCTAssertEqual(try shape(bodies[0]), shapes[0], "the same body has the same shape")
        var heron = AgentLook()
        heron.body = "heron"
        let figure = RealityFigure.make(StageWardrobe(look: heron))
        XCTAssertNil(figure.findEntity(named: "body:cat"))
        #endif
    }
}
