import AppKit
import Observation
import SwiftUI
import HeronCore
import HeronUI

/// The bar on top of everything while the owner shows Heron a task. It takes clicks but never the focus, so it doesn't get
/// between the owner and the app they work in.
@MainActor
final class ShowPillPanel {
    private let store: ShowStore
    private var panel: NSPanel?

    init(store: ShowStore) {
        self.store = store
        follow()
    }

    /// Shows or hides the bar, now and at each change.
    private func follow() {
        withObservationTracking {
            if store.isShowing { show() } else { panel?.orderOut(nil) }
            // Its width goes with its words.
            _ = (store.statusText, store.clockText)
        } onChange: { [weak self] in
            Task { @MainActor in self?.follow() }
        }
    }

    private func show() {
        let panel = self.panel ?? make()
        guard let size = panel.contentView?.fittingSize else { return }
        if panel.isVisible {
            // Where the owner dragged it.
            panel.setFrame(NSRect(x: panel.frame.midX - size.width / 2, y: panel.frame.maxY - size.height, width: size.width, height: size.height), display: true)
        } else if let screen = NSScreen.main?.visibleFrame {
            panel.setFrame(NSRect(x: screen.midX - size.width / 2, y: screen.maxY - size.height - 8, width: size.width, height: size.height), display: true)
            panel.orderFrontRegardless()
        }
    }

    private func make() -> NSPanel {
        let panel = OverlayPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        var spec = OverlayPanelSpec()
        spec.ignoresMouseEvents = false
        spec.hasShadow = true
        spec.apply(to: panel)
        panel.isMovableByWindowBackground = true
        panel.contentView = PillHost(rootView: ShowPillView(store: store))
        self.panel = panel
        return panel
    }
}

/// The panel is never the key window, so without this its buttons would ignore the click.
private final class PillHost: NSHostingView<ShowPillView> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
