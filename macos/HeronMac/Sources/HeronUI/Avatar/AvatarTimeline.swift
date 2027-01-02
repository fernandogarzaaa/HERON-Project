import AppKit
import SwiftUI

struct AvatarTimeline<Content: View>: View {
    let draw: (TimeInterval) -> Content
    @State private var visible = false
    @Environment(\.scenesRest) private var rests

    var body: some View {
        ZStack {
            if visible {
                TimelineView(.animation(paused: rests)) { draw($0.date.timeIntervalSinceReferenceDate) }
            } else {
                draw(0)
            }
        }
        .background(AvatarVisibility(visible: $visible).allowsHitTesting(false))
    }
}

private struct AvatarVisibility: NSViewRepresentable {
    let visible: Binding<Bool>

    func makeNSView(context: Context) -> Observer { Observer() }

    func updateNSView(_ view: Observer, context: Context) {
        view.visible = visible
    }

    static func dismantleNSView(_ view: Observer, coordinator: ()) {
        view.visible = nil
    }

    final class Observer: NSView {
        var visible: Binding<Bool>?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            let center = NotificationCenter.default
            for name in [NSWindow.didChangeOcclusionStateNotification, NSWindow.didMiniaturizeNotification,
                         NSWindow.didDeminiaturizeNotification] {
                center.removeObserver(self, name: name, object: nil)
                if let window {
                    center.addObserver(self, selector: #selector(refresh), name: name, object: window)
                }
            }
            refresh()
        }

        override func viewDidHide() {
            super.viewDidHide()
            refresh()
        }

        override func viewDidUnhide() {
            super.viewDidUnhide()
            refresh()
        }

        private var canAnimate: Bool {
            guard let window, window.isVisible, !window.isMiniaturized else { return false }
            return window.occlusionState.contains(.visible) && !isHiddenOrHasHiddenAncestor
        }

        @objc private func refresh() {
            // AppKit can move the view during a SwiftUI update. Read the current window after the move.
            DispatchQueue.main.async { [weak self] in
                guard let self, let visible = self.visible else { return }
                let next = self.canAnimate
                if visible.wrappedValue != next { visible.wrappedValue = next }
            }
        }
    }
}
