#if os(macOS) && canImport(RealityKit)
import AppKit
import HeronVisit
import ImageIO
import Metal
import RealityKit
import UniformTypeIdentifiers
import XCTest
@testable import HeronUI

final class MacVisitPlaceTests: XCTestCase {
    @MainActor
    func testEveryOutdoorFloorHasAPlaceAndOnlyDryOnesAreStoodOn() {
        for floor in VisitCatalog.outdoors {
            XCTAssertNotNil(MacVisitPlace.match(floor.id), floor.id)
        }
        for floor in VisitCatalog.outdoors where MacVisitPlace.match(floor.id)?.standsOnIt == true {
            let scene = MacVisitPlace.match(floor.id)?.scene ?? ""
            XCTAssertTrue(["city", "desert", "snow"].contains(scene), "\(floor.id) would stand Heron in the water of \(scene)")
        }
        XCTAssertNil(MacVisitPlace.match("nowhere"))
    }

    @MainActor
    func testAVisitShowsTheRealPlaceAndLeavesItBehind() throws {
        try XCTSkipUnless(MTLCreateSystemDefaultDevice() != nil, "RealityKit needs a Metal device")
        _ = NSApplication.shared
        let canvas = MacVisitCanvas(visit: VisitPlace(kind: .outdoor, id: "sand"), wardrobe: StageWardrobe(), still: true)
        let view = try XCTUnwrap(canvas.subviews.compactMap { $0 as? ARView }.first)
        let root = try XCTUnwrap(view.scene.anchors.first)
        XCTAssertNotNil(root.findEntity(named: "place:desert"))
        XCTAssertNil(root.findEntity(named: "ground"), "Heron stands on the desert's own sand")

        canvas.show(visit: VisitPlace(kind: .outdoor, id: "deck"), wardrobe: StageWardrobe(), still: true)
        XCTAssertNil(root.findEntity(named: "place:desert"))
        XCTAssertNotNil(root.findEntity(named: "place:lake"))
        XCTAssertNotNil(root.findEntity(named: "ground"), "the deck keeps its boards")
        XCTAssertNil(root.findEntity(named: "sky"))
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
                panel.orderBack(nil)
                canvas.layoutSubtreeIfNeeded()
                let view = try XCTUnwrap(canvas.subviews.compactMap { $0 as? ARView }.first)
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
