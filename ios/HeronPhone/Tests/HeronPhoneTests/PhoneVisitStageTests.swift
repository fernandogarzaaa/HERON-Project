#if os(iOS) && canImport(RealityKit)
import HeronAvatar
import UIKit
import Observation
import HeronVisit
import Metal
import RealityKit
import SceneKit
import XCTest
@testable import HeronPhone

final class PhoneVisitStageTests: XCTestCase {
    @MainActor
    func testStaticLabelsFollowNewVisitorsAndPagesWithoutAFrameLoop() async {
        let world = LakeWorld(heron: .init(), sky: .day)
        let visitor = expectation(description: "Visitor labels changed")
        let page = expectation(description: "Page labels changed")
        withObservationTracking { _ = world.here } onChange: { visitor.fulfill() }
        withObservationTracking { _ = world.afloat } onChange: { page.fulfill() }
        world.show(sky: .day, place: .init(), heron: .init(), mood: .idle,
                   bots: [LakeBot(id: "guest", look: .init(), mood: .idle)])
        world.float([LakeBoat(id: 4, isDone: false)])
        await fulfillment(of: [visitor, page], timeout: 2)
        XCTAssertEqual(world.here, ["guest"])
        XCTAssertEqual(world.afloat, ["page-4"])
        world.show(sky: .day, place: .init(), heron: .init(), mood: .idle, bots: [])
        world.float([])
        XCTAssertTrue(world.here.isEmpty)
        XCTAssertTrue(world.afloat.isEmpty)
    }

    /// The lake shows the food too. Pictures of it go to `HERON_PROOF_DIR`, where that names a folder.
    @MainActor
    func testHeronEatsOnTheLake() async throws {
        let world = LakeWorld(heron: .init(), sky: .day)
        for _ in 0..<200 where !world.heron.isReady { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertTrue(world.heron.isReady)
        world.fit(CGSize(width: 390, height: 844))
        world.show(sky: .day, place: .init(), heron: .init(), mood: .idle, bots: [])
        for _ in 0..<60 { world.step(1 / 30) }
        func plate() -> SCNNode? { world.scene.rootNode.childNode(withName: "treat:golden-fish", recursively: true) }
        XCTAssertNil(plate())
        world.feed(.goldenFish)
        XCTAssertNotNil(plate())
        XCTAssertTrue(world.isServing)
        let folder = ProcessInfo.processInfo.environment["HERON_PROOF_DIR"].map { URL(fileURLWithPath: $0, isDirectory: true) }
        let renderer = SCNRenderer(device: MTLCreateSystemDefaultDevice(), options: nil)
        renderer.scene = world.scene
        renderer.pointOfView = world.camera
        for frame in 0..<60 {
            for _ in 0..<3 { world.step(1 / 30) }
            guard let folder else { continue }
            let picture = renderer.snapshot(atTime: 0, with: CGSize(width: 780, height: 1688), antialiasingMode: .multisampling4X)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try XCTUnwrap(picture.pngData()).write(to: folder.appendingPathComponent(String(format: "eat-lake-%02d.png", frame)))
        }
        XCTAssertNil(plate())
        XCTAssertFalse(world.isServing)
        world.still = true
        world.feed(.goldenFish)
        for _ in 0..<150 { world.step(1 / 30) }
        XCTAssertNil(plate())
    }

    @MainActor
    func testDressingKeepsTheRoomAndTreatUntilTravel() async throws {
        try XCTSkipUnless(MTLCreateSystemDefaultDevice() != nil, "RealityKit needs a Metal device")
        let office = VisitPlace(kind: .office, id: "lakeside")
        let plain = StageWardrobe()
        var crowned = plain
        crowned.look.hat = "crown"
        let canvas = RealityVisitCanvas(visit: office, wardrobe: plain, night: false, still: false,
                                        typing: false, sheet: false, tapped: {})
        let view = try XCTUnwrap(canvas.subviews.compactMap { $0 as? ARView }.first)
        let root = try XCTUnwrap(view.scene.anchors.first)
        let room = try XCTUnwrap(root.findEntity(named: "office:lakeside"))
        let plane = try XCTUnwrap(room.findEntity(named: "paper_airplane"))
        let camera = try XCTUnwrap(root.children.compactMap { $0 as? PerspectiveCamera }.first)
        let eye = camera.position
        XCTAssertNil(root.findEntity(named: "hat:crown"))

        canvas.serve(treat: .berryTart, tick: 1)
        let snack = try XCTUnwrap(root.findEntity(named: "treat:berry-tart"))

        canvas.show(visit: office, wardrobe: crowned, night: false, still: false, typing: false, sheet: false)
        canvas.serve(treat: .berryTart, tick: 1)
        XCTAssertTrue(root.findEntity(named: "office:lakeside") === room)
        XCTAssertTrue(root.findEntity(named: "paper_airplane") === plane)
        XCTAssertTrue(camera.parent === root)
        XCTAssertEqual(camera.position, eye)
        XCTAssertTrue(snack.parent === root)
        let figures = root.children.filter { $0.name == "heron" }
        XCTAssertEqual(figures.count, 1)
        let figure = try XCTUnwrap(figures.first)
        XCTAssertTrue(figure.isEnabled)
        let body = try XCTUnwrap(figure.findEntity(named: "Performance") as? ModelEntity)
        let joints = Set(body.jointNames.compactMap { $0.split(separator: "/").last.map(String.init) })
        XCTAssertTrue(Set(["body", "head", "brim", "jaw"]).isSubset(of: joints))
        XCTAssertEqual(body.jointTransforms.count, body.jointNames.count)
        XCTAssertGreaterThan(body.visualBounds(relativeTo: figure).extents.y, 0)
        let brim = try XCTUnwrap(figure.findEntity(named: "companion-brim"))
        let crown = try XCTUnwrap(figure.findEntity(named: "hat:crown"))
        XCTAssertTrue(crown.parent === brim)
        let bounds = crown.visualBounds(relativeTo: figure)
        XCTAssertGreaterThan(bounds.extents.y, 0)
        XCTAssertGreaterThan(bounds.max.y, VisitDressing.crestTopY)

        canvas.show(visit: office, wardrobe: crowned, night: false, still: false, typing: false, sheet: false)
        XCTAssertTrue(figure.parent === root)
        figure.isEnabled = false
        canvas.show(visit: office, wardrobe: plain, night: false, still: false, typing: false, sheet: false)
        let hidden = try XCTUnwrap(root.children.first { $0.name == "heron" })
        XCTAssertFalse(hidden.isEnabled)
        hidden.isEnabled = true
        XCTAssertNil(hidden.findEntity(named: "hat:crown"))
        XCTAssertTrue(snack.parent === root)

        let terrace = VisitPlace(kind: .outdoor, id: "terrace")
        canvas.show(visit: terrace, wardrobe: plain, night: false, still: false, typing: false, sheet: false)
        XCTAssertNil(room.parent)
        XCTAssertNil(snack.parent)
        XCTAssertNil(root.findEntity(named: "sparkle"))
        XCTAssertNotNil(root.findEntity(named: "outdoor:terrace"))
        XCTAssertEqual(root.children.filter { $0.name == "heron" }.count, 1)
        let visitor = try XCTUnwrap(root.findEntity(named: "heron"))
        XCTAssertEqual(visitor.position.z, 0.35, accuracy: 0.001)

        canvas.show(visit: terrace, wardrobe: crowned, night: false, still: true, typing: false, sheet: false)
        XCTAssertNotNil(root.findEntity(named: "hat:crown"))
        XCTAssertNil(root.findEntity(named: "sparkle"))
    }

    @MainActor
    func testTheOtherAgentsStandOnTheFloorWithNamesAboveThem() async throws {
        try XCTSkipUnless(MTLCreateSystemDefaultDevice() != nil, "RealityKit needs a Metal device")
        func guest(_ id: String, _ body: String) -> VisitGuest {
            var look = AgentLook()
            look.body = body
            return VisitGuest(id: id, wardrobe: StageWardrobe(look: look))
        }
        let canvas = RealityVisitCanvas(visit: VisitPlace(kind: .outdoor, id: "deck"), wardrobe: StageWardrobe(), night: false, still: true,
                                        typing: false, sheet: false, tapped: {})
        // Small, because the floor is drawn all the while the others arrive. At full size that was too much for the graphics of
        // GitHub's virtual Mac, which gave up and took the test with it.
        canvas.frame = CGRect(x: 0, y: 0, width: 118, height: 256)
        canvas.layoutIfNeeded()
        let marks = VisitMarks()
        canvas.marks = marks
        let root = try XCTUnwrap(canvas.subviews.compactMap { $0 as? ARView }.first?.scene.anchors.first)
        func names() -> [String] { root.children.map(\.name).filter { $0.hasPrefix("guest:") }.sorted() }
        func wait(for expected: [String]) async throws {
            for _ in 0..<400 where names() != expected { try await Task.sleep(for: .milliseconds(50)) }
            XCTAssertEqual(names(), expected)
        }

        canvas.seat([guest("cloudy", "robot"), guest("reed", "frog")])
        try await wait(for: ["guest:cloudy", "guest:reed"])
        canvas.tick(1.0 / 60)
        XCTAssertEqual(Set(marks.heads.keys), ["heron", "cloudy", "reed"])
        let cloudy = try XCTUnwrap(root.findEntity(named: "guest:cloudy"))
        let spot = cloudy.position

        // Another floor keeps them. One who leaves makes room, and the other stays put.
        canvas.show(visit: VisitPlace(kind: .outdoor, id: "lawn"), wardrobe: StageWardrobe(), night: false, still: true, typing: false, sheet: false)
        XCTAssertEqual(names(), ["guest:cloudy", "guest:reed"])
        canvas.seat([guest("cloudy", "robot")])
        XCTAssertEqual(names(), ["guest:cloudy"])
        XCTAssertEqual(cloudy.position, spot)
        canvas.inCall = true
        XCTAssertFalse(cloudy.isEnabled)
        canvas.inCall = false
        XCTAssertTrue(cloudy.isEnabled)
    }

    @MainActor
    func testRainAndLensMatchOnFirstFrameAndDressingKeepsTheLightRig() async throws {
        try XCTSkipUnless(MTLCreateSystemDefaultDevice() != nil, "RealityKit needs a Metal device")
        let office = VisitPlace(kind: .office, id: "lakeside")
        let plain = StageWardrobe()
        let canvas = RealityVisitCanvas(visit: office, wardrobe: plain, night: false, still: false,
                                        typing: false, sheet: false, weather: "rain", tapped: {})
        let view = try XCTUnwrap(canvas.subviews.compactMap { $0 as? ARView }.first)
        let root = try XCTUnwrap(view.scene.anchors.first)
        let lights = try XCTUnwrap(root.children.first { $0.name == "lights" })
        XCTAssertEqual(lights.children.filter { $0 is DirectionalLight }.count, 3)
        XCTAssertEqual(lights.children.filter { $0 is PointLight }.count, 1)
        XCTAssertNil(root.findEntity(named: "living-lights"))
        XCTAssertNotNil(root.findEntity(named: "rain"))
        XCTAssertNil(root.findEntity(named: "mote"))
        let lens = try XCTUnwrap(root.children.compactMap { $0 as? PerspectiveCamera }.first)
        XCTAssertEqual(lens.camera.fieldOfViewInDegrees, 38, accuracy: 0.01)

        var dressed = plain
        dressed.look.hat = "crown"
        canvas.show(visit: office, wardrobe: dressed, night: false, still: false, typing: false, sheet: false, weather: "rain")
        XCTAssertTrue(lights.parent === root)
        XCTAssertTrue(lens.parent === root)
        let deck = VisitPlace(kind: .outdoor, id: "deck")
        canvas.show(visit: deck, wardrobe: dressed, night: false, still: false, typing: false, sheet: false, weather: "clear")
        XCTAssertNil(root.findEntity(named: "rain"))
        let nextLens = try XCTUnwrap(root.children.compactMap { $0 as? PerspectiveCamera }.first)
        XCTAssertEqual(nextLens.camera.fieldOfViewInDegrees, 34, accuracy: 0.01)
    }

    @MainActor
    func testOfficeHasPlaneHitTargetAndCelebratesEachOutfitOnce() async throws {
        try XCTSkipUnless(MTLCreateSystemDefaultDevice() != nil, "RealityKit needs a Metal device")
        let office = VisitPlace(kind: .office, id: "lakeside")
        let plain = StageWardrobe()
        var crowned = plain
        crowned.look.hat = "crown"
        let canvas = RealityVisitCanvas(visit: office, wardrobe: plain, night: false, still: false,
                                        typing: false, sheet: false, tapped: {})
        let view = try XCTUnwrap(canvas.subviews.compactMap { $0 as? ARView }.first)
        let root = try XCTUnwrap(view.scene.anchors.first)
        let plane = try XCTUnwrap(root.findEntity(named: "paper_airplane"))
        XCTAssertNotNil(plane.components[CollisionComponent.self])

        canvas.show(visit: office, wardrobe: crowned, night: false, still: false, typing: false, sheet: false)
        let burst = root.children.filter { $0.name == "sparkle" }
        XCTAssertFalse(burst.isEmpty)
        canvas.show(visit: office, wardrobe: crowned, night: false, still: false, typing: false, sheet: false)
        XCTAssertEqual(root.children.filter { $0.name == "sparkle" }.count, burst.count)
        for _ in 0..<60 { canvas.tick(1.0 / 60) }
        XCTAssertNil(root.findEntity(named: "sparkle"))
    }

    @MainActor
    func testPhoneReduceMotionPreservesAnActiveTreatAndItsDeadline() async throws {
        try XCTSkipUnless(MTLCreateSystemDefaultDevice() != nil, "RealityKit needs a Metal device")
        let office = VisitPlace(kind: .office, id: "lakeside")
        let plain = StageWardrobe()
        let canvas = RealityVisitCanvas(visit: office, wardrobe: plain, night: false, still: false,
                                        typing: false, sheet: false, weather: "rain", tapped: {})
        let view = try XCTUnwrap(canvas.subviews.compactMap { $0 as? ARView }.first)
        let root = try XCTUnwrap(view.scene.anchors.first)
        let plane = try XCTUnwrap(root.findEntity(named: "paper_airplane"))
        let lens = try XCTUnwrap(root.children.first { $0 is PerspectiveCamera })
        let lights = try XCTUnwrap(root.findEntity(named: "lights"))
        let rain = root.children.filter { $0.name == "rain" }.count
        XCTAssertGreaterThan(rain, 0)
        func refresh(still: Bool) {
            canvas.show(visit: office, wardrobe: plain, night: false, still: still,
                        typing: false, sheet: false, weather: "rain")
            canvas.serve(treat: .berryTart, tick: 1)
        }

        refresh(still: false)
        let name = "treat:" + VisitTreat.berryTart.rawValue
        let snack = try XCTUnwrap(root.findEntity(named: name))
        let dt: Float = 1 / 60
        for _ in 0..<24 { canvas.tick(dt) }
        let coming = snack.position
        refresh(still: true)
        canvas.tick(dt)
        let resting = snack.position
        XCTAssertNotEqual(resting, coming)
        XCTAssertTrue(root.findEntity(named: name) === snack)
        XCTAssertTrue(root.findEntity(named: "paper_airplane") === plane)
        XCTAssertTrue(lens.parent === root)
        XCTAssertTrue(lights.parent === root)
        XCTAssertNil(root.findEntity(named: "rain"))
        for _ in 0..<30 { canvas.tick(dt) }
        XCTAssertEqual(snack.position, resting)
        refresh(still: false)
        refresh(still: false)
        XCTAssertEqual(root.children.filter { $0.name == "rain" }.count, rain)
        // Pausing neither stops nor restarts the meal.
        for _ in 0..<180 { canvas.tick(dt) }
        XCTAssertTrue(root.findEntity(named: name) === snack)
        XCTAssertNil(root.findEntity(named: "sparkle"))
        for _ in 0..<10 { canvas.tick(dt) }
        XCTAssertNotNil(root.findEntity(named: "sparkle"))
        for _ in 0..<40 { canvas.tick(dt) }
        XCTAssertNil(root.findEntity(named: name))
        XCTAssertNil(root.findEntity(named: "crumb"))
    }

    @MainActor
    func testReducedMotionFramesTypingWithoutAnAnimatedPan() async throws {
        try XCTSkipUnless(MTLCreateSystemDefaultDevice() != nil, "RealityKit needs a Metal device")
        let office = VisitPlace(kind: .office, id: "lakeside")
        let plain = StageWardrobe()
        let canvas = RealityVisitCanvas(visit: office, wardrobe: plain, night: false, still: true,
                                        typing: false, sheet: false, tapped: {})
        let view = try XCTUnwrap(canvas.subviews.compactMap { $0 as? ARView }.first)
        let root = try XCTUnwrap(view.scene.anchors.first)
        let camera = try XCTUnwrap(root.children.compactMap { $0 as? PerspectiveCamera }.first)
        let initial = camera.position
        canvas.show(visit: office, wardrobe: plain, night: false, still: true, typing: true, sheet: false)
        canvas.tick(1.0 / 60)
        let typing = camera.position
        XCTAssertNotEqual(typing, initial)
        for _ in 0..<12 { canvas.tick(1.0 / 60) }
        XCTAssertEqual(camera.position, typing)
    }

    @MainActor
    func testDeskMovesBetweenFramesAndTreatsExpireWithReducedMotionToo() async throws {
        try XCTSkipUnless(MTLCreateSystemDefaultDevice() != nil, "RealityKit needs a Metal device")
        let office = VisitPlace(kind: .office, id: "lakeside")
        let plain = StageWardrobe()
        let canvas = RealityVisitCanvas(visit: office, wardrobe: plain, night: false, still: false,
                                        typing: false, sheet: false, tapped: {})
        let view = try XCTUnwrap(canvas.subviews.compactMap { $0 as? ARView }.first)
        let root = try XCTUnwrap(view.scene.anchors.first)
        let plane = try XCTUnwrap(root.findEntity(named: "paper_airplane"))
        let mug = try XCTUnwrap(root.findEntity(named: "mug-steam"))
        let steam = mug.children.filter { $0.name == "steam" }
        XCTAssertEqual(steam.count, 3)
        let initial = steam.map { $0.position.y }
        let dt: Float = 1 / 60
        for _ in 0..<10 { canvas.tick(dt) }
        let height = plane.position.y
        let turn = plane.orientation
        for _ in 0..<10 { canvas.tick(dt) }
        XCTAssertNotEqual(plane.position.y, height)
        XCTAssertNotEqual(plane.orientation.vector, turn.vector)
        XCTAssertNotEqual(steam.map { $0.position.y }, initial)
        canvas.tick(10)
        XCTAssertEqual(Set(steam.map { $0.position.y }).count, 3)

        canvas.serve(treat: .berryTart, tick: 1)
        let snack = try XCTUnwrap(root.findEntity(named: "treat:berry-tart"))
        for _ in 0..<270 { canvas.tick(dt) }
        XCTAssertTrue(snack.parent === root)
        for _ in 0..<70 { canvas.tick(dt) }
        XCTAssertNil(snack.parent)
        XCTAssertEqual(Set(steam.map { $0.position.y }).count, 3)

        canvas.show(visit: office, wardrobe: plain, night: false, still: true, typing: false, sheet: false)
        let resting = try XCTUnwrap(root.findEntity(named: "paper_airplane"))
        let restingSteam = try XCTUnwrap(root.findEntity(named: "steam"))
        let pose = resting.position
        let mist = restingSteam.position
        canvas.serve(treat: .espressoBean, tick: 3)
        let bean = try XCTUnwrap(root.findEntity(named: "treat:espresso-bean"))
        let position = bean.position
        for _ in 0..<60 { canvas.tick(dt) }
        canvas.serve(treat: .goldenFish, tick: 2)
        canvas.serve(treat: .espressoBean, tick: 3)
        XCTAssertTrue(bean.parent === root)
        XCTAssertEqual(bean.position, position)
        XCTAssertNil(root.findEntity(named: "sparkle"))
        for _ in 0..<220 { canvas.tick(dt) }
        XCTAssertNil(bean.parent)
        XCTAssertEqual(resting.position, pose)
        XCTAssertEqual(restingSteam.position, mist)
    }
}
#endif
