import AppKit

/// A panel that can never become key or main, so it can't take focus even by accident.
public final class OverlayPanel: NSPanel {
    override public var canBecomeKey: Bool { false }
    override public var canBecomeMain: Bool { false }
}

public extension OverlayPanelSpec {
    /// Sets the panel up exactly as this spec says. Here rather than in the app, so a test can
    /// check a real panel and not just the spec's values.
    @MainActor
    func apply(to panel: NSPanel) {
        panel.ignoresMouseEvents = ignoresMouseEvents
        panel.hasShadow = hasShadow
        panel.isOpaque = isOpaque
        panel.backgroundColor = .clear
        panel.sharingType = excludedFromCapture ? .none : .readOnly
        var behaviour: NSWindow.CollectionBehavior = []
        if joinsAllSpaces { behaviour.insert(.canJoinAllSpaces) }
        if stationary { behaviour.insert(.stationary) }
        if fullScreenAuxiliary { behaviour.insert(.fullScreenAuxiliary) }
        if ignoresCycle { behaviour.insert(.ignoresCycle) }
        panel.collectionBehavior = behaviour
        if aboveEverything { panel.level = .screenSaver }
        panel.hidesOnDeactivate = false
    }
}
