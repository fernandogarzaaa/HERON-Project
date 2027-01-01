import Foundation

/// The keys that stop Heron driving the Mac. Another app can hold them, so they are named only when they work.
@MainActor
public final class StopKey {
    public private(set) var works = false
    private var listens = false
    private let addHandler: () -> Bool
    private let addKey: () -> Bool

    public init(addHandler: @escaping () -> Bool, addKey: @escaping () -> Bool) {
        self.addHandler = addHandler
        self.addKey = addKey
    }

    /// Asks macOS for the keys, unless they work already. Call it again to try again.
    @discardableResult
    public func install() -> Bool {
        if works { return true }
        if !listens { listens = addHandler() }
        guard listens else { return false }
        works = addKey()
        return works
    }

    /// The line on the pill while Heron drives.
    public nonisolated static func pill(apps: [String], step: Int, of steps: Int, keyWorks: Bool) -> String {
        "Heron is driving \(apps.joined(separator: ", ")) · step \(step)/\(steps) · \(keyWorks ? "⌃⌥⌘. to stop" : "⌃⌥⌘. isn't available")"
    }
}
