import AppKit
import QuartzCore
import HeronCore

/// The ghost cursor's window: borderless, non-activating, click-through, above everything and
/// left out of captures, set from `OverlayPanelSpec.ghost` (heron-copilot-display.md §3, D1).
final class GhostCursorPanel: GhostCursorView, @unchecked Sendable {
    @MainActor private var panel: NSPanel?
    @MainActor private var fade: Task<Void, Never>?

    @MainActor
    static func apply(_ spec: OverlayPanelSpec, to panel: NSPanel) {
        panel.ignoresMouseEvents = spec.ignoresMouseEvents
        panel.hasShadow = spec.hasShadow
        panel.isOpaque = spec.isOpaque
        panel.backgroundColor = .clear
        panel.sharingType = spec.excludedFromCapture ? .none : .readOnly
        var behaviour: NSWindow.CollectionBehavior = []
        if spec.joinsAllSpaces { behaviour.insert(.canJoinAllSpaces) }
        if spec.stationary { behaviour.insert(.stationary) }
        if spec.fullScreenAuxiliary { behaviour.insert(.fullScreenAuxiliary) }
        if spec.ignoresCycle { behaviour.insert(.ignoresCycle) }
        panel.collectionBehavior = behaviour
        if spec.aboveEverything { panel.level = .screenSaver }
        panel.hidesOnDeactivate = false
    }

    @MainActor
    private func make() -> NSPanel {
        let size = GhostCursor.size + 16
        let panel = OverlayPanel(contentRect: NSRect(x: 0, y: 0, width: size, height: size), styleMask: [.borderless, .nonactivatingPanel],
                                 backing: .buffered, defer: false)
        Self.apply(.ghost, to: panel)
        panel.contentView = GhostArrowView(frame: NSRect(x: 0, y: 0, width: size, height: size))
        self.panel = panel
        return panel
    }

    func glide(to point: CGPoint, seconds: Double) async {
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            Task { @MainActor in
                let panel = self.panel ?? self.make()
                self.fade?.cancel()
                // The arrow's tip sits on the point.
                let origin = NSPoint(x: point.x - 8, y: point.y - panel.frame.height + 8)
                if !panel.isVisible {
                    panel.setFrameOrigin(origin)
                    panel.alphaValue = 1
                    panel.orderFrontRegardless()
                    done.resume()
                } else {
                    NSAnimationContext.runAnimationGroup({ ctx in
                        ctx.duration = seconds
                        ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                        panel.animator().setFrameOrigin(origin)
                    }, completionHandler: { done.resume() })
                }
                // Fades after the last action. A main-actor task, not a DispatchWorkItem, whose
                // Sendable block could not touch the panel.
                self.fade = Task { @MainActor [weak panel] in
                    try? await Task.sleep(for: GhostCursor.fadeAfter)
                    guard !Task.isCancelled else { return }
                    panel?.orderOut(nil)
                }
            }
        }
    }

    func hide() {
        Task { @MainActor in self.panel?.orderOut(nil) }
    }
}

/// A panel that can never become key or main, so it can't take focus even by accident.
final class OverlayPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// A 22-point arrow in the accent colour with a soft halo, unlike the system pointer.
final class GhostArrowView: NSView {
    override func draw(_ dirtyRect: NSRect) {
        let s = GhostCursor.size
        let top = bounds.height - 8
        let path = NSBezierPath()
        path.move(to: NSPoint(x: 8, y: top))
        path.line(to: NSPoint(x: 8, y: top - s))
        path.line(to: NSPoint(x: 8 + s * 0.3, y: top - s * 0.72))
        path.line(to: NSPoint(x: 8 + s * 0.68, y: top - s * 0.72))
        path.close()
        NSGraphicsContext.current?.saveGraphicsState()
        let halo = NSShadow()
        halo.shadowColor = NSColor.controlAccentColor.withAlphaComponent(0.6)
        halo.shadowBlurRadius = 6
        halo.set()
        NSColor.controlAccentColor.setFill()
        path.fill()
        NSGraphicsContext.current?.restoreGraphicsState()
        NSColor.white.setStroke()
        path.lineWidth = 1.5
        path.stroke()
    }
}
