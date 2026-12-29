#if os(macOS) && canImport(RealityKit)
import AppKit
import HeronVisit
import Metal
import RealityKit
import XCTest
@testable import HeronUI

final class MacVisitStageTests: XCTestCase {
    @MainActor
    func testDressingKeepsTheRoomAndTreatUntilTravel() async throws {
        try XCTSkipUnless(MTLCreateSystemDefaultDevice() != nil, "RealityKit needs a Metal device")
        let office = VisitPlace(kind: .office, id: "lakeside")
        let plain = StageWardrobe()
        var crowned = plain
        crowned.look.hat = "crown"
        _ = NSApplication.shared
        let canvas = MacVisitCanvas(visit: office, wardrobe: plain, still: false)
        let view = try XCTUnwrap(canvas.subviews.compactMap { $0 as? ARView }.first)
        let root = try XCTUnwrap(view.scene.anchors.first)
        let room = try XCTUnwrap(root.findEntity(named: "office:lakeside"))
        let plane = try XCTUnwrap(room.findEntity(named: "paper_airplane"))
        let camera = try XCTUnwrap(root.children.compactMap { $0 as? PerspectiveCamera }.first)
        let eye = camera.position
        XCTAssertNil(root.findEntity(named: "hat:crown"))

        let beforeFeed = Set(root.children.map { ObjectIdentifier($0) })
        canvas.serve(treat: .berryTart, tick: 1)
        let snack = try XCTUnwrap(root.children.first {
            !beforeFeed.contains(ObjectIdentifier($0)) && $0.name != "sparkle"
        })
        let sparkles = root.children.filter { $0.name == "sparkle" }
        XCTAssertFalse(sparkles.isEmpty)

        canvas.show(visit: office, wardrobe: crowned, still: false)
        canvas.serve(treat: .berryTart, tick: 1)
        XCTAssertTrue(root.findEntity(named: "office:lakeside") === room)
        XCTAssertTrue(root.findEntity(named: "paper_airplane") === plane)
        XCTAssertTrue(camera.parent === root)
        XCTAssertEqual(camera.position, eye)
        XCTAssertTrue(snack.parent === root)
        XCTAssertTrue(sparkles.allSatisfy { $0.parent === root })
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

        canvas.show(visit: office, wardrobe: crowned, still: false)
        XCTAssertTrue(figure.parent === root)
        figure.isEnabled = false
        canvas.show(visit: office, wardrobe: plain, still: false)
        let hidden = try XCTUnwrap(root.children.first { $0.name == "heron" })
        XCTAssertFalse(hidden.isEnabled)
        hidden.isEnabled = true
        XCTAssertNil(hidden.findEntity(named: "hat:crown"))
        XCTAssertTrue(snack.parent === root)

        let terrace = VisitPlace(kind: .outdoor, id: "terrace")
        canvas.show(visit: terrace, wardrobe: plain, still: false)
        XCTAssertNil(room.parent)
        XCTAssertNil(snack.parent)
        XCTAssertNil(root.findEntity(named: "sparkle"))
        XCTAssertNotNil(root.findEntity(named: "outdoor:terrace"))
        XCTAssertEqual(root.children.filter { $0.name == "heron" }.count, 1)
        let visitor = try XCTUnwrap(root.findEntity(named: "heron"))
        XCTAssertEqual(visitor.position.z, 0.35, accuracy: 0.001)

        canvas.show(visit: terrace, wardrobe: crowned, still: true)
        XCTAssertNotNil(root.findEntity(named: "hat:crown"))
        XCTAssertNil(root.findEntity(named: "sparkle"))
    }

    @MainActor
    func testRainAndLensMatchOnFirstFrameAndDressingKeepsTheLightRig() async throws {
        try XCTSkipUnless(MTLCreateSystemDefaultDevice() != nil, "RealityKit needs a Metal device")
        let office = VisitPlace(kind: .office, id: "lakeside")
        let plain = StageWardrobe()
        _ = NSApplication.shared
        let canvas = MacVisitCanvas(visit: office, wardrobe: plain, still: false, weather: "rain")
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
        canvas.show(visit: office, wardrobe: dressed, still: false, weather: "rain")
        XCTAssertTrue(lights.parent === root)
        XCTAssertTrue(lens.parent === root)
        let deck = VisitPlace(kind: .outdoor, id: "deck")
        canvas.show(visit: deck, wardrobe: dressed, still: false, weather: "clear")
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
        let canvas = MacVisitCanvas(visit: office, wardrobe: plain, still: false)
        let view = try XCTUnwrap(canvas.subviews.compactMap { $0 as? ARView }.first)
        let root = try XCTUnwrap(view.scene.anchors.first)
        let plane = try XCTUnwrap(root.findEntity(named: "paper_airplane"))
        XCTAssertNotNil(plane.components[CollisionComponent.self])

        canvas.show(visit: office, wardrobe: crowned, still: false)
        let burst = root.children.filter { $0.name == "sparkle" }
        XCTAssertFalse(burst.isEmpty)
        canvas.show(visit: office, wardrobe: crowned, still: false)
        XCTAssertEqual(root.children.filter { $0.name == "sparkle" }.count, burst.count)
        for _ in 0..<60 { canvas.tick(1.0 / 60) }
        XCTAssertNil(root.findEntity(named: "sparkle"))
    }

    @MainActor
    func testMacReduceMotionPreservesAnActiveTreatAndItsDeadline() async throws {
        try XCTSkipUnless(MTLCreateSystemDefaultDevice() != nil, "RealityKit needs a Metal device")
        let office = VisitPlace(kind: .office, id: "lakeside")
        let plain = StageWardrobe()
        _ = NSApplication.shared
        let canvas = MacVisitCanvas(visit: office, wardrobe: plain, still: false, weather: "rain")
        let view = try XCTUnwrap(canvas.subviews.compactMap { $0 as? ARView }.first)
        let root = try XCTUnwrap(view.scene.anchors.first)
        let plane = try XCTUnwrap(root.findEntity(named: "paper_airplane"))
        let lens = try XCTUnwrap(root.children.first { $0 is PerspectiveCamera })
        let lights = try XCTUnwrap(root.findEntity(named: "lights"))
        let rain = root.children.filter { $0.name == "rain" }.count
        XCTAssertGreaterThan(rain, 0)
        func refresh(still: Bool) {
            canvas.show(visit: office, wardrobe: plain, still: still, weather: "rain")
            canvas.serve(treat: .berryTart, tick: 1)
        }

        refresh(still: false)
        let name = "treat:" + VisitTreat.berryTart.rawValue
        let snack = try XCTUnwrap(root.findEntity(named: name))
        XCTAssertNotNil(root.findEntity(named: "sparkle"))
        let dt: Float = 1 / 60
        for _ in 0..<24 { canvas.tick(dt) }
        let paused = snack.position
        refresh(still: true)
        XCTAssertTrue(root.findEntity(named: name) === snack)
        XCTAssertTrue(root.findEntity(named: "paper_airplane") === plane)
        XCTAssertTrue(lens.parent === root)
        XCTAssertTrue(lights.parent === root)
        XCTAssertNil(root.findEntity(named: "sparkle"))
        XCTAssertNil(root.findEntity(named: "rain"))
        for _ in 0..<30 { canvas.tick(dt) }
        XCTAssertEqual(snack.position, paused)
        refresh(still: false)
        refresh(still: false)
        XCTAssertEqual(root.children.filter { $0.name == "rain" }.count, rain)
        XCTAssertNil(root.findEntity(named: "sparkle"))
        for _ in 0..<24 { canvas.tick(dt) }
        XCTAssertTrue(root.findEntity(named: name) === snack)
        XCTAssertGreaterThan(snack.position.y, paused.y)
        for _ in 0..<12 { canvas.tick(dt) }
        XCTAssertNil(root.findEntity(named: name))
    }

    @MainActor
    func testDeskMovesBetweenFramesAndTreatsExpireWithReducedMotionToo() async throws {
        try XCTSkipUnless(MTLCreateSystemDefaultDevice() != nil, "RealityKit needs a Metal device")
        let office = VisitPlace(kind: .office, id: "lakeside")
        let plain = StageWardrobe()
        _ = NSApplication.shared
        let canvas = MacVisitCanvas(visit: office, wardrobe: plain, still: false)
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

        let previous = Set(root.children.map { ObjectIdentifier($0) })
        canvas.serve(treat: .berryTart, tick: 1)
        let snack = try XCTUnwrap(root.children.first {
            !previous.contains(ObjectIdentifier($0)) && $0.name != "sparkle"
        })
        for _ in 0..<60 { canvas.tick(dt) }
        XCTAssertTrue(snack.parent === root)
        for _ in 0..<36 { canvas.tick(dt) }
        XCTAssertNil(snack.parent)
        XCTAssertEqual(Set(steam.map { $0.position.y }).count, 3)

        canvas.show(visit: office, wardrobe: plain, still: true)
        let resting = try XCTUnwrap(root.findEntity(named: "paper_airplane"))
        let restingSteam = try XCTUnwrap(root.findEntity(named: "steam"))
        let pose = resting.position
        let mist = restingSteam.position
        let existing = Set(root.children.map { ObjectIdentifier($0) })
        canvas.serve(treat: .espressoBean, tick: 3)
        let bean = try XCTUnwrap(root.children.first { !existing.contains(ObjectIdentifier($0)) })
        let position = bean.position
        for _ in 0..<60 { canvas.tick(dt) }
        canvas.serve(treat: .goldenFish, tick: 2)
        canvas.serve(treat: .espressoBean, tick: 3)
        XCTAssertTrue(bean.parent === root)
        XCTAssertEqual(bean.position, position)
        XCTAssertNil(root.findEntity(named: "sparkle"))
        for _ in 0..<36 { canvas.tick(dt) }
        XCTAssertNil(bean.parent)
        XCTAssertEqual(resting.position, pose)
        XCTAssertEqual(restingSteam.position, mist)
    }
}
#endif
