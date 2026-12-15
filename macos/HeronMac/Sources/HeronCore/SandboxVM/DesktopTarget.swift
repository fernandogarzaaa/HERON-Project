import CoreGraphics
import Foundation

/// Where the driver acts: the owner's desktop, or one sandbox Mac (§5.3). A permit is made for
/// one target; switching the target ends it, so a permit for the VM never acts on the host and
/// the reverse.
public enum DesktopTarget: Sendable, Equatable {
    case host
    case sandbox(String)

    public static let key = "heron.copilot.target"

    public init(stored: String?) {
        if let s = stored, s.hasPrefix("vm:"), s.count > 3 { self = .sandbox(String(s.dropFirst(3))) } else { self = .host }
    }

    public var stored: String {
        switch self {
        case .host: return "host"
        case .sandbox(let name): return "vm:\(name)"
        }
    }
}

/// Guest helpers that are connected, by sandbox name. The app's sandbox Macs fill it in.
public final class GuestDesktops: @unchecked Sendable {
    public static let shared = GuestDesktops()
    private let lock = NSLock()
    private var desktops: [String: Desktop] = [:]

    public init() {}

    public func set(_ name: String, _ desktop: Desktop?) {
        lock.lock()
        desktops[name] = desktop
        lock.unlock()
    }

    public func desktop(_ name: String) -> Desktop? {
        lock.lock()
        defer { lock.unlock() }
        return desktops[name]
    }
}

/// The desktop the driver holds. Each call goes to the current target's desktop, read fresh;
/// with no desktop (the sandbox Mac is stopped or its guest helper isn't connected) it reads
/// nothing, does nothing, and reports Secure Input on and the owner present, so nothing runs
/// blind. When the target changes, `onSwitch` runs so the app can end the live permit.
public final class SwitchableDesktop: Desktop, @unchecked Sendable {
    private let lock = NSLock()
    // Called from the driver actor's executor, so every closure here is Sendable.
    private let targetSource: @Sendable () -> DesktopTarget
    private let resolve: @Sendable (DesktopTarget) -> Desktop?
    private var last: DesktopTarget?
    private var switchHandler: (@Sendable (DesktopTarget) -> Void)?
    /// Set from the main actor, read from the driver: kept under the lock.
    public var onSwitch: (@Sendable (DesktopTarget) -> Void)? {
        get { lock.lock(); defer { lock.unlock() }; return switchHandler }
        set { lock.lock(); switchHandler = newValue; lock.unlock() }
    }

    public init(targetSource: @escaping @Sendable () -> DesktopTarget, resolve: @escaping @Sendable (DesktopTarget) -> Desktop?) {
        self.targetSource = targetSource
        self.resolve = resolve
    }

    /// The target from the app's own settings; the host desktop or a connected guest.
    public convenience init(host: Desktop, defaults: UserDefaults = .standard, guests: GuestDesktops = .shared) {
        self.init(targetSource: { DesktopTarget(stored: defaults.string(forKey: DesktopTarget.key)) },
                  resolve: { target in
                      switch target {
                      case .host: return host
                      case .sandbox(let name): return guests.desktop(name)
                      }
                  })
    }

    public var target: DesktopTarget { targetSource() }

    private var d: Desktop? {
        let target = targetSource()
        lock.lock()
        let changed = last != nil && last != target
        last = target
        lock.unlock()
        if changed { onSwitch?(target) }
        return resolve(target)
    }

    public func frontmostBundleID() -> String? { d?.frontmostBundleID() }
    public func appInfo(bundleID: String) -> AppInfo? { d?.appInfo(bundleID: bundleID) }
    public func isRunning(bundleID: String) -> Bool { d?.isRunning(bundleID: bundleID) ?? false }
    public func observe(bundleID: String) -> ElementTree? { d?.observe(bundleID: bundleID) }
    public func perform(_ action: AXAction, element: Int, bundleID: String) -> Bool { d?.perform(action, element: element, bundleID: bundleID) ?? false }
    public func insertText(_ text: String, element: Int, bundleID: String) -> Bool { d?.insertText(text, element: element, bundleID: bundleID) ?? false }
    public func scroll(element: Int, bundleID: String, direction: ScrollDirection, amount: Int) -> Bool {
        d?.scroll(element: element, bundleID: bundleID, direction: direction, amount: amount) ?? false
    }
    public func open(bundleID: String, activate: Bool) -> Bool { d?.open(bundleID: bundleID, activate: activate) ?? false }
    public func hitTest(_ point: CGPoint) -> ElementInfo? { d?.hitTest(point) }
    public func postClick(at point: CGPoint, right: Bool) -> Bool { d?.postClick(at: point, right: right) ?? false }
    public func postKey(_ chord: KeyChord, bundleID: String) -> Bool { d?.postKey(chord, bundleID: bundleID) ?? false }
    public func secureInputOn() -> Bool { d?.secureInputOn() ?? true }
    public func secondsSinceUserInput() -> TimeInterval { d?.secondsSinceUserInput() ?? 0 }
    public func moveWindow(bundleID: String, to frame: CGRect) -> Bool { d?.moveWindow(bundleID: bundleID, to: frame) ?? false }
}

/// An overlay that applies only while a condition holds: the ghost cursor and the dedicated
/// display are drawn in the host's coordinates, so they apply only while Heron drives the host.
/// The sandbox Mac's own window is its display (§5.3).
public final class GatedOverlay: DriverOverlay, @unchecked Sendable {
    private let inner: DriverOverlay
    /// Called from the driver actor's executor.
    private let active: @Sendable () -> Bool

    public init(_ inner: DriverOverlay, active: @escaping @Sendable () -> Bool) {
        self.inner = inner
        self.active = active
    }

    public func willAct(on frame: CGRect, bundleID: String) async {
        if active() { await inner.willAct(on: frame, bundleID: bundleID) }
    }

    public func refusal(forWindow frame: CGRect, bundleID: String) -> DriverError? {
        active() ? inner.refusal(forWindow: frame, bundleID: bundleID) : nil
    }

    public func didFirstObserve(bundleID: String, windowFrame: CGRect) -> Bool {
        active() ? inner.didFirstObserve(bundleID: bundleID, windowFrame: windowFrame) : false
    }
}
