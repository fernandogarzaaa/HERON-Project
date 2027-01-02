import XCTest
import SwiftUI
import Metal
import HeronAvatar
import HeronCore
@testable import HeronUI

/// The lake on Today: its sky, what the heron does, and what touches the water.
@MainActor
final class LakeViewTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_795_003_200)

    func test_skyFollowsTheHour() {
        XCTAssertEqual([4, 5, 8, 9, 16, 17, 20, 21, 0].map(LakeSky.at(hour:)),
                       [.night, .dawn, .dawn, .day, .day, .dusk, .dusk, .night, .night])
    }

    func test_catchDipsThenLiftsAFishThenStandsAgain() {
        XCTAssertEqual(LakePose.at(sinceCatch: nil, sinceLook: nil), LakePose())
        let down = LakePose.at(sinceCatch: 0.4, sinceLook: nil)
        XCTAssertEqual(down.neckDegrees, -100, accuracy: 0.01)
        XCTAssertEqual(down.fishOpacity, 1, accuracy: 0.01)
        let up = LakePose.at(sinceCatch: 1, sinceLook: nil)
        XCTAssertEqual(up.neckDegrees, 0, accuracy: 0.01)
        XCTAssertEqual(up.fishOpacity, 1, accuracy: 0.01)
        XCTAssertEqual(LakePose.at(sinceCatch: LakePose.catchDuration, sinceLook: nil), LakePose())
    }

    func test_onlyWaterMakesRings() {
        let scene = LakeScene()
        scene.tap(at: CGPoint(x: 300, y: 60), now: now)
        XCTAssertTrue(scene.rings.isEmpty, "the sky does not ripple")
        scene.tap(at: CGPoint(x: 300, y: 180), now: now)
        XCTAssertEqual(scene.rings.count, 2)
        XCTAssertEqual(scene.lookedAt, now)
        scene.hover(at: CGPoint(x: 310, y: 180), now: now.addingTimeInterval(0.2))
        scene.hover(at: CGPoint(x: 320, y: 180), now: now.addingTimeInterval(0.25))
        XCTAssertEqual(scene.rings.count, 3, "rings under a moving pointer keep their distance")
        scene.hover(at: CGPoint(x: 330, y: 180), now: now.addingTimeInterval(10))
        XCTAssertEqual(scene.rings.count, 1, "finished rings are dropped")
    }

    func test_aPointInTheViewMapsToTheScene() {
        let view = CGSize(width: 450, height: 180)
        let corner = LakeGeometry.scenePoint(CGPoint(x: 450, y: 180), in: view)
        XCTAssertEqual(corner.x, 900, accuracy: 0.01)
        XCTAssertEqual(corner.y, 220, accuracy: 0.01)
    }

    func test_finishingADueTaskFromTodayMarksItDone() async throws {
        let client = PreviewCoreClient(endpoint: CoreEndpoint(port: 1, token: "t", backgroundOwner: true, version: "test"), now: now)
        let model = AppModel(client: client, preferences: DisplayPreferences(defaults: TestDefaults.make()), userFirstName: "Sam")
        await model.today.load()
        let due = try XCTUnwrap(model.today.summary?.dueTasks.first)
        XCTAssertTrue(model.tasks.tasks.isEmpty, "Tasks was never opened")
        let finished = await model.finishDueTask(due.id)
        XCTAssertTrue(finished)
        XCTAssertEqual(model.tasks.tasks.first { $0.id == due.id }?.status, "done")
        let again = await model.finishDueTask(due.id)
        XCTAssertFalse(again, "a finished task is not opened again")
        XCTAssertEqual(model.tasks.tasks.first { $0.id == due.id }?.status, "done")
    }

    private func lake(until: Double? = nil, days: Int = 0) -> LakeDay {
        LakeDay(season: "autumn", weather: "rain", seasonName: "Autumn", weatherName: "Rain", why: "Six meetings today.",
                visitors: [.init(id: "ducks", count: 2, name: "A duck with two ducklings", why: "Two meetings are left.")], wind: 0.5,
                focus: .init(until: until, today: days > 0 ? 1 : 0, days: days, next: .init(name: "Water lilies", days: 2)))
    }

    func test_theLakeIsReadAndAChoiceIsSent() async throws {
        let client = PreviewCoreClient(endpoint: CoreEndpoint(port: 1, token: "t", backgroundOwner: true, version: "test"), now: now)
        let store = LakeStore(client: client)
        await store.load()
        XCTAssertNil(store.day, "an older core has no day, and the lake is plain")
        XCTAssertNil(store.failure)
        let rainy = lake()
        client.interceptLake { request in
            if request == .cheerful(true) {
                var day = rainy
                day.weather = "clear"
                day.choices.cheerful = true
                return day
            }
            if case .place = request { throw CoreError.failed("disk full") }
            return rainy
        }
        await store.load()
        XCTAssertEqual(store.day, rainy)
        await store.send(.cheerful(true))
        XCTAssertEqual(store.day?.weather, "clear")
        await store.send(.place("south"))
        XCTAssertNotNil(store.failure)
        XCTAssertEqual(store.day?.weather, "clear", "what was not saved changes nothing")
    }

    func test_aFocusThatRanItsTimeIsFinishedAndAStoppedOneIsNot() async throws {
        let client = PreviewCoreClient(endpoint: CoreEndpoint(port: 1, token: "t", backgroundOwner: true, version: "test"), now: now)
        let start = now.timeIntervalSince1970, clock = Clock(now), running = lake(until: start + 1500), done = lake(days: 1), rest = lake()
        let store = LakeStore(client: client, now: { clock.now })
        client.interceptLake { request in
            if case .focus = request { return running }
            return request == .now ? done : rest
        }
        await store.send(.focus(minutes: 25))
        XCTAssertEqual(store.day?.focus.until, start + 1500)
        await store.send(.stopFocus)
        XCTAssertEqual(store.finished, 0)
        await store.send(.focus(minutes: 25))
        clock.now = now.addingTimeInterval(1501)
        await store.load()
        XCTAssertEqual(store.finished, 1)
        XCTAssertEqual(store.day?.focus.days, 1)
    }

    func test_focusIsSaidInWords() {
        XCTAssertEqual(FocusWords.left(until: now.timeIntervalSince1970 + 61, now: now, agentName: "Pip"), "Pip is reading beside you while you work. 2 minutes left.")
        XCTAssertEqual(FocusWords.left(until: now.timeIntervalSince1970 + 5, now: now, agentName: "Heron"), "Heron is reading beside you while you work. Less than a minute left.")
        XCTAssertEqual(FocusWords.resting(.init(), agentName: "Pip"), "Pip reads quietly beside you while you work.")
        XCTAssertEqual(FocusWords.resting(lake(days: 1).focus, agentName: "Pip"), "Done for today: one day. “Water lilies” comes after 2 days. They add up, and a day off costs nothing.")
        XCTAssertEqual(FocusWords.resting(.init(days: 21), agentName: "Pip"), "So far: 21 days.")
    }

    func test_the3DLakeShowsTheDayAndWhoWaits() throws {
        let stage = LakeStage3D(framing: .banner, shown: .init(look: AgentLook(), hour: 13, day: lake(), waiting: true), now: true)
        stage.fit(CGSize(width: 900, height: 205))
        XCTAssertGreaterThan(stage.scene.fogEndDistance, 0, "the place stands around, with its air")
        XCTAssertEqual(stage.camera.camera?.wantsDepthOfField, true)
        XCTAssertEqual(stage.guestNames, ["ducks"])
        XCTAssertTrue(stage.isWaiting)
        XCTAssertNil(stage.water(at: CGPoint(x: 450, y: 20)), "the sky does not ripple")
        stage.tap(at: CGPoint(x: 300, y: 190))
        XCTAssertEqual(stage.ringsOnWater, 2)
        XCTAssertTrue(stage.show(.init(look: AgentLook(), hour: 13, day: lake(until: 1))))
        XCTAssertEqual(stage.pose, .reading, "it keeps the owner company")
        XCTAssertFalse(stage.isWaiting)
        var working = lake(until: 1)
        working.heron = "working"
        XCTAssertTrue(stage.show(.init(look: AgentLook(), hour: 13, day: working)))
        XCTAssertEqual(stage.pose, .fishing, "real work is shown first")
        XCTAssertNotEqual(LakeStage3D.colors(sky: .day, day: lake()), LakeStage3D.colors(sky: .day, day: nil), "rain greys the place")
    }

    func test_the3DLakeIsDarkAtNight() throws {
        let grown = LakeDay(season: "summer", weather: "clear", focus: .init(grown: [.init(id: "lantern"), .init(id: "hut")]))
        func stage(_ hour: Int) -> LakeStage3D { LakeStage3D(framing: .banner, shown: .init(look: AgentLook(), hour: hour, day: grown), now: true) }
        func lamps(_ stage: LakeStage3D) -> CGFloat {
            stage.scene.rootNode.childNodes.compactMap(\.light).filter { $0.type == .directional }.reduce(0) { $0 + $1.intensity }
        }
        func glows(_ stage: LakeStage3D) -> Int { stage.scene.rootNode.childNodes { node, _ in node.name == "glow" }.count }
        let day = stage(13), night = stage(23)
        let water = try XCTUnwrap(night.scene.rootNode.childNode(withName: "water", recursively: true)?.geometry?.firstMaterial)
        let kept = try XCTUnwrap((water.multiply.contents as? NSColor)?.usingColorSpace(.sRGB))
        XCTAssertLessThan(kept.redComponent, 0.5, "the place itself is darker, not only its sky")
        XCTAssertLessThan(lamps(night), lamps(day) * 0.7)
        XCTAssertEqual(glows(day), 0)
        XCTAssertEqual(glows(night), 2, "the lantern and the window are lit")
    }

    /// The Today strip and the guide, painted as before and in 3D. Only when `HERON_PROOF_DIR` names a folder.
    func test_proofPicturesOfThe3DLake() throws {
        guard let path = ProcessInfo.processInfo.environment["HERON_PROOF_DIR"], !path.isEmpty else { throw XCTSkip("HERON_PROOF_DIR is not set") }
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("no graphics chip to draw with") }
        let dir = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { LakeStage3D.isOn = true }
        func write(_ image: NSImage?, _ name: String) throws {
            let cg = try XCTUnwrap(image?.cgImage(forProposedRect: nil, context: nil, hints: nil), name)
            try Snapshot.pngData(cg).write(to: dir.appendingPathComponent(name))
        }
        let guests = [LakeDay.Visitor(id: "ducks", count: 3), .init(id: "otter"), .init(id: "turtle"), .init(id: "deer"), .init(id: "owl")]
        let grown = ["lilies", "lantern", "boat", "hut", "balloon"].map { LakeDay.Focus.Grown(id: $0) }
        let full = LakeDay(season: "summer", weather: "rainbow", visitors: guests, focus: .init(grown: grown))
        let strips: [(String, Int, LakeDay?, CGSize)] = [
            ("dawn", 7, nil, CGSize(width: 900, height: 205)), ("day", 13, nil, CGSize(width: 900, height: 205)),
            ("dusk", 19, nil, CGSize(width: 900, height: 205)), ("night", 23, nil, CGSize(width: 900, height: 205)),
            ("night-lit", 23, full, CGSize(width: 900, height: 205)),
            ("visitors", 13, full, CGSize(width: 900, height: 205)), ("wide", 13, full, CGSize(width: 1600, height: 300)),
            ("narrow", 13, full, CGSize(width: 500, height: 180)),
        ]
        var timed: Set<Int> = []
        for (name, hour, day, size) in strips {
            LakeStage3D.isOn = false
            let old = LakeView(scene: LakeScene(), hour: hour, waiting: true, day: day)
                .environment(\.heronSnapshotMode, true)
                .frame(width: size.width, height: size.height)
            try Snapshot.pngData(Snapshot.render(old, width: size.width, height: size.height))
                .write(to: dir.appendingPathComponent("lake-\(name)-before.png"))
            LakeStage3D.isOn = true
            let first = timed.insert(hour).inserted
            if first { LakeStage3D.forgetPlaces() }
            let stage = LakeStage3D(framing: .banner, shown: .init(look: AgentLook(), hour: hour, day: day, waiting: true), now: true)
            if first, let ms = stage.buildMilliseconds { print("TIMING lake \(hour) \(Int(ms.rounded()))") }
            try write(stage.picture(CGSize(width: size.width * 2, height: size.height * 2)), "lake-\(name)-after.png")
        }
        let window = CGSize(width: 1180, height: 820), covered: CGFloat = 488
        LakeStage3D.isOn = false
        let old = GuideLakeView(scene: GuideScene(mood: .idle, line: "", progress: 1), look: AgentLook(), covered: covered)
            .environment(\.heronSnapshotMode, true)
            .frame(width: window.width, height: window.height)
        try Snapshot.pngData(Snapshot.render(old, width: window.width, height: window.height))
            .write(to: dir.appendingPathComponent("lake-guide-before.png"))
        LakeStage3D.isOn = true
        let guide = LakeStage3D(framing: .guide(covered: covered), shown: .init(look: AgentLook(), hour: 13), now: true)
        try write(guide.picture(window), "lake-guide-after.png")
    }

    /// The seasons, weather and visitors on the Mac's lake. Pictures when `HERON_PROOF_DIR` names a folder.
    func test_everyDayDraws() throws {
        var dir: URL?
        if let path = ProcessInfo.processInfo.environment["HERON_PROOF_DIR"], !path.isEmpty { dir = URL(fileURLWithPath: path, isDirectory: true) }
        if let dir { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }
        let guests = [LakeDay.Visitor(id: "ducks", count: 3), .init(id: "otter"), .init(id: "turtle"), .init(id: "deer"), .init(id: "owl")]
        let grown = ["lilies", "lantern", "boat", "hut", "balloon"].map { LakeDay.Focus.Grown(id: $0) }
        var pictures: Set<Data> = []
        for (season, weather, hour) in [("spring", "clear", 13), ("summer", "rainbow", 13), ("autumn", "rain", 15), ("winter", "snow", 8), ("dry", "fog", 7), ("rainy", "clouds", 22)] {
            let day = LakeDay(season: season, weather: weather, visitors: guests, wind: 0.5, focus: .init(until: 1, grown: grown))
            let painter = TodayLakePainter(palette: LakeSky.at(hour: hour).palette(on: day), day: day, hour: hour, now: now, still: false, rings: [],
                                           lookedAt: nil, caughtAt: nil, legRing: .white)
            let image = try Snapshot.render(Canvas { ctx, size in painter.draw(ctx, size) }.frame(width: 900, height: 204), width: 900, height: 204)
            let png = try Snapshot.pngData(image)
            pictures.insert(png)
            if let dir { try png.write(to: dir.appendingPathComponent("lake-\(season)-\(weather)-\(hour).png")) }
        }
        XCTAssertEqual(pictures.count, 6, "each day looks different")
    }

    private final class Clock {
        var now: Date
        init(_ now: Date) { self.now = now }
    }

    /// Pictures for a reviewer when `HERON_PROOF_DIR` names a folder; otherwise it checks that each frame draws.
    func test_everySkyDraws() throws {
        var dir: URL?
        if let path = ProcessInfo.processInfo.environment["HERON_PROOF_DIR"], !path.isEmpty { dir = URL(fileURLWithPath: path, isDirectory: true) }
        if let dir { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }
        var pictures: [Data] = []
        for (hour, sinceCatch) in [(7, 0.4), (13, 1.0), (19, 5.0), (23, 5.0)] {
            let painter = TodayLakePainter(palette: LakeSky.at(hour: hour).palette, hour: hour, now: now, still: false,
                                      rings: [LakeScene.Ring(center: CGPoint(x: 400, y: 180), width: 80, start: now.addingTimeInterval(-0.6))],
                                      lookedAt: nil, caughtAt: now.addingTimeInterval(-sinceCatch), legRing: .white)
            let image = try Snapshot.render(Canvas { ctx, size in painter.draw(ctx, size) }.frame(width: 900, height: 204), width: 900, height: 204)
            let png = try Snapshot.pngData(image)
            XCTAssertGreaterThan(png.count, 5_000)
            pictures.append(png)
            if let dir { try png.write(to: dir.appendingPathComponent("lake-\(hour).png")) }
        }
        XCTAssertEqual(Set(pictures).count, 4, "each sky looks different")
    }

    func test_aTaskThatCouldNotBeFinishedSaysWhy() async throws {
        let client = PreviewCoreClient(endpoint: CoreEndpoint(port: 1, token: "t", backgroundOwner: true, version: "test"), now: now)
        let model = AppModel(client: client, preferences: DisplayPreferences(defaults: TestDefaults.make()), userFirstName: "Sam")
        await model.today.load()
        let due = try XCTUnwrap(model.today.summary?.dueTasks.first)
        client.failWrites(with: .failed("disk full"))
        let finished = await model.finishDueTask(due.id)
        XCTAssertFalse(finished)
        XCTAssertEqual(model.dueProblem?.task, due.id)
        XCTAssertEqual(model.dueProblem?.text.contains("disk full"), true)
        client.failWrites(with: nil)
        let again = await model.finishDueTask(due.id)
        XCTAssertTrue(again)
        XCTAssertNil(model.dueProblem)
    }
}
