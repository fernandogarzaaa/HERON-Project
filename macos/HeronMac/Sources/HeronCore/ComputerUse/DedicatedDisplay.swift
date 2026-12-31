import CoreGraphics
import Foundation

/// The dedicated display (heron-copilot-display.md §4): the owner gives Heron one display, Heron
/// moves only the windows it drives there, and refuses to act on a window outside it.
public struct DisplayPolicy: Sendable, Equatable {
    /// The display's bounds, global with a top-left origin (`CGDisplayBounds`), as AX frames are.
    public var bounds: CGRect
    /// Where windows may be placed: the bounds less the menu bar.
    public var usable: CGRect
    /// The share of a window's area that must be on the display.
    public static let inside: CGFloat = 0.9

    public init(bounds: CGRect, menuBar: CGFloat = 28) {
        self.bounds = bounds
        usable = CGRect(x: bounds.minX, y: bounds.minY + menuBar, width: bounds.width, height: max(0, bounds.height - menuBar))
    }

    /// At least 90% of the window is on the display.
    public func contains(window: CGRect) -> Bool {
        let area = window.width * window.height
        guard area > 0 else { return bounds.contains(CGPoint(x: window.midX, y: window.midY)) }
        let overlap = window.intersection(bounds)
        guard !overlap.isNull else { return false }
        return overlap.width * overlap.height >= area * Self.inside
    }

    /// Where a window goes: its size clamped to the usable area, centred in it.
    public func placement(for window: CGRect) -> CGRect {
        let w = min(window.width, usable.width)
        let h = min(window.height, usable.height)
        return CGRect(x: usable.midX - w / 2, y: usable.midY - h / 2, width: w, height: h).integral
    }
}

/// The owner's choice, kept in the app's own settings.
public enum DisplayChoice {
    public static let key = "heron.copilot.displayID"

    /// The chosen display id, or nil for the whole desktop (the default).
    public static func chosen(_ defaults: UserDefaults) -> CGDirectDisplayID? {
        guard let n = defaults.object(forKey: key) as? NSNumber, n.uint32Value != 0 else { return nil }
        return n.uint32Value
    }
}

/// D2: `CGVirtualDisplay` is private API, so it is looked up at run time and never required.
public enum VirtualDisplaySupport {
    public static func available(lookup: (String) -> AnyClass? = { NSClassFromString($0) }) -> Bool {
        lookup("CGVirtualDisplay") != nil
    }
}

/// The overlay the driver calls for the dedicated display.
public final class DedicatedDisplayOverlay: DriverOverlay, @unchecked Sendable {
    private let desktop: Desktop
    public let policy: DisplayPolicy

    public init(desktop: Desktop, policy: DisplayPolicy) {
        self.desktop = desktop
        self.policy = policy
    }

    public func refusal(forWindow frame: CGRect, bundleID: String) -> DriverError? {
        policy.contains(window: frame) ? nil : .windowOutsideDisplay
    }

    /// The driver calls this only for an app in the live permit that it opens or the owner asks back, so nothing else on the desktop moves.
    public func place(bundleID: String, windowFrame: CGRect) -> Bool {
        guard !policy.contains(window: windowFrame) else { return false }
        return desktop.moveWindow(bundleID: bundleID, to: policy.placement(for: windowFrame))
    }
}

/// Several overlays at once (the ghost cursor and the dedicated display).
public final class CompositeOverlay: DriverOverlay, @unchecked Sendable {
    private let overlays: [DriverOverlay]

    public init(_ overlays: [DriverOverlay]) { self.overlays = overlays }

    public func willAct(on frame: CGRect, bundleID: String) async {
        for o in overlays { await o.willAct(on: frame, bundleID: bundleID) }
    }

    public func refusal(forWindow frame: CGRect, bundleID: String) -> DriverError? {
        overlays.lazy.compactMap { $0.refusal(forWindow: frame, bundleID: bundleID) }.first
    }

    public func place(bundleID: String, windowFrame: CGRect) -> Bool {
        var moved = false
        for o in overlays where o.place(bundleID: bundleID, windowFrame: windowFrame) { moved = true }
        return moved
    }
}
