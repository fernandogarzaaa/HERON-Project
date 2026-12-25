import AppKit
import Carbon
import SwiftUI
import HeronUI

/// The Quick Heron window: it floats over the app in front and takes the keyboard, while that app stays the active one and
/// keeps its selection.
@MainActor
final class QuickPanel: NSObject, NSWindowDelegate {
    private let model: AppModel
    private var panel: NSPanel?
    /// Opens the main window. The window's own view sets it, because only a scene can open one.
    var openWindow: (() -> Void)?

    init(model: AppModel) {
        self.model = model
        super.init()
        let quick = model.quick
        quick.onShown = { [weak self] shown in
            guard let self else { return }
            if shown { self.show() } else { self.panel?.orderOut(nil) }
        }
        quick.register = { [weak quick] shortcut in
            guard let (key, modifiers) = shortcut.keys else { GlobalHotKeys.remove(.quick); return true }
            return GlobalHotKeys.set(.quick, key: key, modifiers: modifiers) { Task { await quick?.toggle() } }
        }
        quick.installShortcut()
    }

    private func show() {
        let panel = self.panel ?? make()
        let mouse = NSEvent.mouseLocation
        if let screen = (NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main)?.visibleFrame {
            let width = QuickView.width + QuickView.margin * 2, height = min(640, screen.height)
            // The card starts a fifth of the way down.
            let top = screen.maxY - screen.height * 0.2 + QuickView.margin
            panel.setFrame(NSRect(x: screen.midX - width / 2, y: max(screen.minY, top - height), width: width, height: height), display: true)
        }
        panel.makeKeyAndOrderFront(nil)
    }

    private func make() -> NSPanel {
        let panel = KeyPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        // The card draws its own shadow: the window is larger than the card.
        panel.hasShadow = false
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.title = "Quick Heron"
        panel.onCancel = { [weak model] in model?.quick.close() }
        panel.delegate = self
        let host = NSHostingView(rootView: QuickView(model: model) { [weak self] in
            NSApp.activate(ignoringOtherApps: true)
            self?.openWindow?()
        })
        // The window keeps its size: the card grows inside it.
        host.sizingOptions = []
        panel.contentView = host
        self.panel = panel
        return panel
    }

    func windowDidResignKey(_ notification: Notification) { model.quick.lostFocus() }
}

private final class KeyPanel: NSPanel {
    var onCancel: (() -> Void)?
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func cancelOperation(_ sender: Any?) { onCancel?() }
}

private extension QuickShortcut {
    var keys: (key: Int, modifiers: Int)? {
        switch self {
        case .controlOptionH: (kVK_ANSI_H, controlKey | optionKey)
        case .optionSpace: (kVK_Space, optionKey)
        case .controlShiftSpace: (kVK_Space, controlKey | shiftKey)
        case .off: nil
        }
    }
}

/// Gives the panel a way to open the main window, also after that window was closed.
struct MainWindowOpener: ViewModifier {
    let panel: QuickPanel
    @Environment(\.openWindow) private var openWindow

    func body(content: Content) -> some View {
        content.onAppear { panel.openWindow = { openWindow(id: "main") } }
    }
}
