import Foundation

/// The only authority for driving (heron-computer-use.md §1, §3). At most one live permit per
/// desktop. Locked rather than actor-isolated, so the stop shortcut on the main thread clears it
/// at once without waiting for the driver or the core (G5).
public final class PermitBook: @unchecked Sendable {
    public struct Live: Sendable, Equatable {
        public var permit: DrivingPermit
        public var sessionID: String
        public var runID: String
        public var steps: Int
    }

    private let lock = NSLock()
    private var live: Live?
    private let now: @Sendable () -> Date
    private var changeHandler: (@Sendable (Live?) -> Void)?
    /// Called with the permit (or nil) whenever it changes, for the pill and the overlays.
    /// Set from the main actor and read from the driver, so it is kept under the lock too.
    public var onChange: (@Sendable (Live?) -> Void)? {
        get { locked { changeHandler } }
        set { locked { changeHandler = newValue } }
    }

    public init(now: @escaping @Sendable () -> Date = { Date() }) {
        self.now = now
    }

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    /// The live permit with this id, when it hasn't expired.
    public func live(id: String?) -> Live? {
        let t = Int(now().timeIntervalSince1970)
        let (found, expired) = locked { () -> (Live?, Bool) in
            guard let l = live else { return (nil, false) }
            if l.permit.expiresAt <= t { live = nil; return (nil, true) }
            return (id == nil || l.permit.id == id) ? (l, false) : (nil, false)
        }
        if expired { onChange?(nil) }
        return found
    }

    public var current: Live? { live(id: nil) }

    /// Starts a permit. False when one is already live (`busy`).
    @discardableResult
    public func begin(_ permit: DrivingPermit, sessionID: String, runID: String) -> Bool {
        let started: Live? = locked {
            if let l = live, l.permit.expiresAt > Int(now().timeIntervalSince1970) { return nil }
            live = Live(permit: permit, sessionID: sessionID, runID: runID, steps: 0)
            return live
        }
        if let started { onChange?(started) }
        return started != nil
    }

    /// Counts one step and answers whether it was the last one the permit allows.
    public func countStep(id: String) -> (counted: Bool, last: Bool) {
        let result: (Bool, Bool, Live?) = locked {
            guard var l = live, l.permit.id == id else { return (false, false, nil) }
            l.steps += 1
            live = l
            return (true, l.steps >= l.permit.maxSteps, l)
        }
        if let l = result.2 { onChange?(l) }
        return (result.0, result.1)
    }

    /// Ends the permit with this id (or any, when nil).
    @discardableResult
    public func end(id: String? = nil) -> Bool {
        let ended: Bool = locked {
            guard let l = live, id == nil || l.permit.id == id else { return false }
            live = nil
            return true
        }
        if ended { onChange?(nil) }
        return ended
    }

    /// Ends whatever permit is live and answers its id, in one step under the lock, so the
    /// stop shortcut can't end one permit and report another.
    @discardableResult
    public func endAny() -> String? {
        let ended: String? = locked {
            guard let l = live else { return nil }
            live = nil
            return l.permit.id
        }
        if ended != nil { onChange?(nil) }
        return ended
    }

    /// The run that held the permit ended.
    public func runEnded(_ runID: String) {
        let ended: Bool = locked {
            guard let l = live, l.runID == runID, !runID.isEmpty else { return false }
            live = nil
            return true
        }
        if ended { onChange?(nil) }
    }

    /// The core restarted: every permit goes.
    public func dropAll() { end(id: nil) }
}
