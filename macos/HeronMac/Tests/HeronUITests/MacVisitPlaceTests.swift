#if os(macOS) && canImport(RealityKit)
import AppKit
import HeronPlaces
import HeronVisit
import ImageIO
import Metal
import RealityKit
import UniformTypeIdentifiers
import XCTest
@testable import HeronUI

final class MacVisitPlaceTests: XCTestCase {
    @MainActor
    func testEveryOutdoorFloorHasAPlaceAndWaterIsNeverUnderfoot() {
        for floor in VisitCatalog.outdoors {
            let match = MacVisitPlace.match(floor.id)
            XCTAssertNotNil(match, floor.id)
            if match?.scene == "lake" || match?.scene == "garden" {
                XCTAssertNotEqual(match?.ground, .own, "\(floor.id) would stand Heron in water")
            }
        }
        XCTAssertNil(MacVisitPlace.match("nowhere"))
    }

    @MainActor
    func testALaidFloorReachesHeronsFeetAndNoHigher() throws {
        let colors = MacVisitPlace.colors("garden", hour: "day")
        XCTAssertNil(MacVisitPlace.floor(.own, colors: colors))
        for ground in [MacVisitPlace.Ground.boards, .lawn, .tiles] {
            let floor = try XCTUnwrap(MacVisitPlace.floor(ground, colors: colors))
            let top = Float(floor.boundingBox.max.y)
            XCTAssertLessThan(top, 0.08, "\(ground) would bury Heron's feet")
            XCTAssertGreaterThan(top, -0.01, "\(ground) would leave Heron floating")
        }
    }

    @MainActor
    func testAVisitShowsTheRealPlaceAndLeavesItBehind() async throws {
        try XCTSkipUnless(MTLCreateSystemDefaultDevice() != nil, "RealityKit needs a Metal device")
        _ = NSApplication.shared
        let canvas = MacVisitCanvas(visit: VisitPlace(kind: .outdoor, id: "sand"), wardrobe: StageWardrobe(), still: true)
        let view = try XCTUnwrap(canvas.subviews.compactMap { $0 as? ARView }.first)
        let root = try XCTUnwrap(view.scene.anchors.first)
        await canvas.placeShown()
        XCTAssertNotNil(root.findEntity(named: "place:desert"))

        canvas.show(visit: VisitPlace(kind: .outdoor, id: "deck"), wardrobe: StageWardrobe(), still: true)
        XCTAssertNil(root.findEntity(named: "place:desert"))
        await canvas.placeShown()
        XCTAssertNotNil(root.findEntity(named: "place:lake"))
        XCTAssertNil(root.findEntity(named: "ground"), "the old flat deck is gone; its boards are in the picture")
        XCTAssertNil(root.findEntity(named: "lake"), "and so is its strip of water")
    }

    /// How long the first picture of each outdoor floor takes, from nothing kept.
    @MainActor
    func testTimingOfTheFirstPictureForEachOutdoorFloor() async throws {
        try XCTSkipUnless(MTLCreateSystemDefaultDevice() != nil, "SceneKit needs a Metal device")
        _ = NSApplication.shared
        let hour = MacVisitPlace.hour(PlaceAtmosphere.live(weather: nil))
        for floor in VisitCatalog.outdoors {
            let match = try XCTUnwrap(MacVisitPlace.match(floor.id))
            let shot = VisitLighting.camera(visit: VisitPlace(kind: .outdoor, id: floor.id), typing: false, sheet: false, closeUp: false)
            MacVisitPlace.forget()
            let clock = ContinuousClock()
            let start = clock.now
            let made = await MacVisitPlace.make(match, hour: hour, eye: shot.eye, aim: shot.aim, fov: shot.fov)
            let took = clock.now - start
            let ms: Int64 = took.components.seconds * 1000 + took.components.attoseconds / 1_000_000_000_000_000
            print("TIMING visit \(floor.id) \(ms)")
            let first = try XCTUnwrap(made, floor.id)
            let again = MacVisitPlace.picture(match, hour: hour, eye: shot.eye, aim: shot.aim, fov: shot.fov)
            XCTAssertTrue(again === first, "\(floor.id) was drawn twice")
        }
    }

    /// Someone of each kind eating in a room, when `HERON_PROOF_DIR` names a folder.
    @MainActor
    func test_renderEatingOnAVisit() async throws {
        guard let path = ProcessInfo.processInfo.environment["HERON_PROOF_DIR"], !path.isEmpty else { throw XCTSkip("HERON_PROOF_DIR is not set") }
        try XCTSkipUnless(MTLCreateSystemDefaultDevice() != nil, "RealityKit needs a Metal device")
        _ = NSApplication.shared
        let dir = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let size = NSRect(x: 0, y: 0, width: 960, height: 640)
        for (body, treat) in [("heron", VisitTreat.goldenFish), ("bear", .warmCroissant), ("robot", .espressoBean), ("person", .berryTart)] {
            var wardrobe = StageWardrobe()
            wardrobe.look.body = body
            let panel = NSPanel(contentRect: size, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.isReleasedWhenClosed = false
            let canvas = MacVisitCanvas(visit: VisitPlace(kind: .office, id: "lakeside"), wardrobe: wardrobe, still: false)
            canvas.frame = size
            panel.contentView = canvas
            panel.alphaValue = 0.01 // It draws only on a screen, but nobody should see it there.
            panel.orderBack(nil)
            canvas.layoutSubtreeIfNeeded()
            let view = try XCTUnwrap(canvas.subviews.compactMap { $0 as? ARView }.first)
            try await Task.sleep(for: .seconds(3))
            canvas.serve(treat: treat, tick: 1)
            // The stage runs on its own clock, so these are moments of the real thing.
            let clock = ContinuousClock(), start = clock.now
            while clock.now - start < .seconds(5) {
                let at = clock.now - start
                let shot: NSImage? = await withCheckedContinuation { done in
                    view.snapshot(saveToHDR: false) { done.resume(returning: $0) }
                }
                let image = try XCTUnwrap(shot?.cgImage(forProposedRect: nil, context: nil, hints: nil))
                let ms: Int64 = at.components.seconds * 1000 + at.components.attoseconds / 1_000_000_000_000_000
                let url = dir.appendingPathComponent(String(format: "eat-\(body)-%04lld.png", ms)) as CFURL
                let file = try XCTUnwrap(CGImageDestinationCreateWithURL(url, UTType.png.identifier as CFString, 1, nil))
                CGImageDestinationAddImage(file, image, nil)
                XCTAssertTrue(CGImageDestinationFinalize(file))
                try await Task.sleep(for: .milliseconds(60))
            }
            panel.orderOut(nil)
            panel.contentView = nil
            panel.close()
        }
    }

    /// Every outdoor floor on the stage as it was (a flat sky and painted hills) and with its real place, Heron and all,
    /// when `HERON_PROOF_DIR` names a folder.
    @MainActor
    func test_renderEveryOutdoorVisit() async throws {
        guard let path = ProcessInfo.processInfo.environment["HERON_PROOF_DIR"], !path.isEmpty else { throw XCTSkip("HERON_PROOF_DIR is not set") }
        try XCTSkipUnless(MTLCreateSystemDefaultDevice() != nil, "RealityKit needs a Metal device")
        _ = NSApplication.shared
        let dir = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let size = NSRect(x: 0, y: 0, width: 960, height: 640)
        defer { MacVisitPlace.isOn = true }
        for floor in VisitCatalog.outdoors {
            for (phase, on) in [("before", false), ("after", true)] {
                MacVisitPlace.isOn = on
                let panel = NSPanel(contentRect: size, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
                panel.isReleasedWhenClosed = false
                let canvas = MacVisitCanvas(visit: VisitPlace(kind: .outdoor, id: floor.id), wardrobe: StageWardrobe(), still: true)
                canvas.frame = size
                panel.contentView = canvas
                panel.alphaValue = 0.01 // It draws only on a screen, but nobody should see it there.
                panel.orderBack(nil)
                canvas.layoutSubtreeIfNeeded()
                let view = try XCTUnwrap(canvas.subviews.compactMap { $0 as? ARView }.first)
                await canvas.placeShown()
                // Long enough for the figure, its textures and the room's light to arrive.
                try await Task.sleep(for: .seconds(3))
                let shot: NSImage? = await withCheckedContinuation { done in
                    view.snapshot(saveToHDR: false) { done.resume(returning: $0) }
                }
                let image = try XCTUnwrap(shot?.cgImage(forProposedRect: nil, context: nil, hints: nil))
                let url = dir.appendingPathComponent("visit-\(floor.id)-\(phase).png") as CFURL
                let file = try XCTUnwrap(CGImageDestinationCreateWithURL(url, UTType.png.identifier as CFString, 1, nil))
                CGImageDestinationAddImage(file, image, nil)
                XCTAssertTrue(CGImageDestinationFinalize(file))
                panel.orderOut(nil)
                panel.contentView = nil
                panel.close()
            }
        }
    }
}
#endif
