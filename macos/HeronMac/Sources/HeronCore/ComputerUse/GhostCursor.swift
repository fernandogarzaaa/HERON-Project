import CoreGraphics
import Foundation

/// Heron's own cursor (heron-copilot-display.md §3). macOS has one system pointer, and the
/// driver never moves it; the ghost cursor shows the owner where Heron is about to act.
/// This file is the pure part: the panel's settings, the coordinate change and the glide.
public enum GhostCursor {
    /// D1: size of the arrow, and how long it lingers after the last action.
    public static let size: CGFloat = 22
    public static let fadeAfter: Duration = .milliseconds(1_500)
    /// Glide speed and bounds (Draft parameters).
    public static let pointsPerSecond: Double = 1_800
    public static let minGlide: Double = 0.18
    public static let maxGlide: Double = 0.45

    public static let enabledKey = "heron.copilot.ghostCursor"

    /// On unless the owner turned it off.
    public static func enabled(_ defaults: UserDefaults) -> Bool {
        defaults.object(forKey: enabledKey) == nil ? true : defaults.bool(forKey: enabledKey)
    }

    /// Accessibility frames are global with a top-left origin on the primary display; AppKit's
    /// are bottom-left. `primaryHeight` is the primary display's height.
    public static func cocoaPoint(fromAX point: CGPoint, primaryHeight: CGFloat) -> CGPoint {
        CGPoint(x: point.x, y: primaryHeight - point.y)
    }

    /// Where the ghost goes for an element: its centre, in AppKit coordinates.
    public static func target(forAXFrame frame: CGRect, primaryHeight: CGFloat) -> CGPoint {
        cocoaPoint(fromAX: CGPoint(x: frame.midX, y: frame.midY), primaryHeight: primaryHeight)
    }

    /// Seconds a glide of this length takes.
    public static func duration(from a: CGPoint, to b: CGPoint) -> Double {
        let distance = hypot(Double(b.x - a.x), Double(b.y - a.y))
        return min(max(distance / pointsPerSecond, minGlide), maxGlide)
    }

    /// Smoothstep easing, 0 to 1.
    public static func ease(_ t: Double) -> Double {
        let t = min(max(t, 0), 1)
        return t * t * (3 - 2 * t)
    }

    /// The points of a glide at `fps`, ending exactly on `b`.
    public static func path(from a: CGPoint, to b: CGPoint, fps: Double = 60) -> [CGPoint] {
        let frames = max(1, Int((duration(from: a, to: b) * fps).rounded(.up)))
        return (1...frames).map { i in
            let k = CGFloat(ease(Double(i) / Double(frames)))
            return CGPoint(x: a.x + (b.x - a.x) * k, y: a.y + (b.y - a.y) * k)
        }
    }
}

/// How the ghost cursor's window is set up. The app applies exactly this to its `NSPanel`, and a
/// test checks it, so the overlay can never take a click, keyboard focus or appear in a capture.
public struct OverlayPanelSpec: Sendable, Equatable {
    public var borderless = true
    public var nonactivating = true
    public var ignoresMouseEvents = true
    public var canBecomeKey = false
    public var canBecomeMain = false
    public var hasShadow = false
    public var isOpaque = false
    /// `NSWindow.SharingType.none`: left out of screen captures.
    public var excludedFromCapture = true
    public var joinsAllSpaces = true
    public var stationary = true
    public var fullScreenAuxiliary = true
    public var ignoresCycle = true
    /// `NSWindow.Level.screenSaver`.
    public var aboveEverything = true

    public init() {}

    public static let ghost = OverlayPanelSpec()
    /// The dedicated display's border: the same, it's drawn and never clicked.
    public static let border = OverlayPanelSpec()
}

/// Glides the ghost to each target before the action, then the driver acts. Sendable: the
/// overlay calls it from the driver actor's executor.
public protocol GhostCursorView: AnyObject, Sendable {
    /// Moves the ghost to `point` (AppKit coordinates) over `seconds` and returns when it arrives.
    func glide(to point: CGPoint, seconds: Double) async
    func hide()
}

/// The overlay the driver calls. It only draws; it never refuses an action.
public final class GhostCursorOverlay: DriverOverlay, @unchecked Sendable {
    private let view: GhostCursorView
    /// Called from the driver actor, never the main actor, so it must be Sendable.
    private let primaryHeight: @Sendable () -> CGFloat
    private let lock = NSLock()
    private var last: CGPoint?

    public init(view: GhostCursorView, primaryHeight: @escaping @Sendable () -> CGFloat) {
        self.view = view
        self.primaryHeight = primaryHeight
    }

    public func willAct(on frame: CGRect, bundleID: String) async {
        let target = GhostCursor.target(forAXFrame: frame, primaryHeight: primaryHeight())
        let seconds = moved(to: target)
        await view.glide(to: target, seconds: seconds)
    }

    /// Records the new target under the lock and answers how long the glide there takes.
    private func moved(to target: CGPoint) -> Double {
        lock.lock()
        defer { lock.unlock() }
        let seconds = last.map { GhostCursor.duration(from: $0, to: target) } ?? GhostCursor.minGlide
        last = target
        return seconds
    }
}
