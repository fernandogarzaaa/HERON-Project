#if os(macOS) && canImport(RealityKit)
import AppKit
import HeronVisit
import RealityKit
import XCTest
@testable import HeronUI

final class MacVisitMeasurementTests: XCTestCase {
    @MainActor
    func testLakesideCanvas() async throws {
        try VisitMeasurement.requireOptIn()
        _ = NSApplication.shared
        let size = NSRect(x: 0, y: 0, width: 960, height: 640)
        let panel = NSPanel(contentRect: size, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.isRestorable = false
        panel.hidesOnDeactivate = false
        panel.ignoresMouseEvents = true
        defer {
            panel.orderOut(nil)
            panel.contentView = nil
            panel.close()
        }

        let place = VisitMeasurement.place
        let usage = try MacUsage()
        let start = VisitMeasurement.nowMS()
        let canvas = MacVisitCanvas(visit: place, wardrobe: StageWardrobe(), still: false)
        let buildMS = VisitMeasurement.nowMS() - start
        canvas.frame = size
        panel.contentView = canvas
        panel.orderBack(nil)
        canvas.layoutSubtreeIfNeeded()
        let view = try XCTUnwrap(canvas.subviews.compactMap { $0 as? ARView }.first)
        try await VisitMeasurement.canvas(view, buildMS: buildMS, screenHz: panel.screen?.maximumFramesPerSecond) {
            canvas.show(visit: place, wardrobe: $0, still: false, weather: nil)
        }
        try usage.report("lakeside")
        try VisitMeasurement.animateCopy(in: view)
    }
}
#endif
