import AppKit
import HeronCore

/// The dedicated display's frame (heron-copilot-display.md §4): a thin click-through border
/// around the whole display while Heron drives, and a small Stop button, the only part that
/// takes a click.
@MainActor
final class DisplayFramePanel: NSObject {
    private var border: NSPanel?
    private var stopPanel: NSPanel?
    private let displayID: CGDirectDisplayID
    var onStop: (@MainActor () -> Void)?

    init(displayID: CGDirectDisplayID) {
        self.displayID = displayID
    }

    /// The `NSScreen` for a display id, when it is connected.
    static func screen(for id: CGDirectDisplayID) -> NSScreen? {
        NSScreen.screens.first { ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == id }
    }

    func show(_ driving: Bool) {
        guard driving, let screen = Self.screen(for: displayID) else {
            border?.orderOut(nil)
            stopPanel?.orderOut(nil)
            return
        }
        let border = self.border ?? makeBorder()
        border.setFrame(screen.frame, display: true)
        border.orderFrontRegardless()
        let stop = stopPanel ?? makeStop()
        let size = NSSize(width: 150, height: 32)
        stop.setFrame(NSRect(x: screen.visibleFrame.maxX - size.width - 12, y: screen.visibleFrame.maxY - size.height - 12,
                             width: size.width, height: size.height), display: true)
        stop.orderFrontRegardless()
    }

    private func makeBorder() -> NSPanel {
        let panel = OverlayPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        GhostCursorPanel.apply(.border, to: panel)
        panel.contentView = BorderView()
        border = panel
        return panel
    }

    private func makeStop() -> NSPanel {
        let panel = OverlayPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        GhostCursorPanel.apply(.border, to: panel)
        // The one control on Heron's display that takes a click. It still never takes focus.
        panel.ignoresMouseEvents = false
        let button = NSButton(title: "Stop Heron  ⌃⌥⌘.", target: self, action: #selector(stopPressed))
        button.bezelStyle = .rounded
        button.controlSize = .regular
        panel.contentView = button
        stopPanel = panel
        return panel
    }

    @objc private func stopPressed() { onStop?() }
}

/// 3 points, accent colour, 70% opacity (Draft parameters).
final class BorderView: NSView {
    override func draw(_ dirtyRect: NSRect) {
        NSColor.controlAccentColor.withAlphaComponent(0.7).setStroke()
        let path = NSBezierPath(rect: bounds.insetBy(dx: 1.5, dy: 1.5))
        path.lineWidth = 3
        path.stroke()
    }
}
