import AppKit
import SwiftUI
import XCTest
@testable import HeronUI

final class AvatarTimelineTests: XCTestCase {
    // Keep the panels off screen. The window server on CI can cover even a frontmost panel.
    private final class Panel: NSPanel {
        private var ordered = false
        private var covered = false
        override var isVisible: Bool { ordered }
        override var occlusionState: NSWindow.OcclusionState { covered ? [] : [.visible] }

        func show(_ ordered: Bool, covered: Bool = false) {
            self.ordered = ordered
            self.covered = covered
            NotificationCenter.default.post(name: NSWindow.didChangeOcclusionStateNotification, object: self)
        }
    }

    @MainActor
    func testWindowAndAncestorVisibilityPauseAndResumeTheCanvasClock() async {
        _ = NSApplication.shared
        let bounds = NSRect(x: 0, y: 0, width: 32, height: 32)
        func panel() -> Panel {
            let panel = Panel(contentRect: bounds, styleMask: [.borderless, .nonactivatingPanel],
                              backing: .buffered, defer: false)
            panel.isReleasedWhenClosed = false
            panel.isRestorable = false
            return panel
        }
        let first = panel()
        let second = panel()
        defer {
            for window in [first, second] {
                window.show(false)
                window.contentView = nil
                window.close()
            }
        }

        var time: TimeInterval?
        let host = NSHostingView(rootView: AvatarTimeline { t in
            time = t
            return Color.clear
        })
        host.frame = bounds
        let container = NSView(frame: bounds)
        container.addSubview(host)
        first.contentView = container

        func checkClock(running: Bool, line: UInt = #line) async {
            // A busy machine can take a few turns to pass the change on, so wait for it, at most 5 seconds.
            let end = Date().addingTimeInterval(5)
            repeat {
                host.layoutSubtreeIfNeeded()
                await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                    DispatchQueue.main.async { continuation.resume() }
                }
                host.needsLayout = true
                host.layoutSubtreeIfNeeded()
            } while time.map({ $0 > 0 }) != running && Date() < end
            XCTAssertEqual(time.map { $0 > 0 }, running, line: line)
        }

        await checkClock(running: false)
        first.show(true)
        await checkClock(running: true)
        first.show(true, covered: true)
        await checkClock(running: false)
        first.show(true)
        await checkClock(running: true)
        first.show(false)
        await checkClock(running: false)
        first.show(true)
        await checkClock(running: true)
        container.isHidden = true
        await checkClock(running: false)
        container.isHidden = false
        await checkClock(running: true)

        first.contentView = nil
        second.contentView = container
        await checkClock(running: false)
        second.show(true)
        await checkClock(running: true)
        first.show(false)
        await checkClock(running: true)
        second.show(false)
        second.show(true)
        await checkClock(running: true)
    }
}
