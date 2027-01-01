import Foundation

/// Whether unrestricted mode is on, and the words of the notice that stays up while it is.
public enum UnrestrictedNotice {
    /// A fresh window belongs to one reply, even when another computer reports the same end.
    struct Window: Equatable {
        let until: Date
        let request: UUID
    }

    public static func isVisible(_ unrestricted: Bool?) -> Bool { unrestricted == true }

    /// The notice. Remaining time is shown only when the computer said when the mode ends.
    public static func text(until: Date? = nil, now: Date = .now) -> String {
        let active = "Unrestricted mode is on. Heron acts almost always without asking, and its commands run without the sandbox."
        guard let until else { return active }
        let left = until.timeIntervalSince(now)
        if left <= 0 { return active }
        return "\(active) \(remaining(left)) left."
    }

    static func unavailable(wasOn: Bool) -> String {
        wasOn
            ? "Unrestricted mode was on. Your Mac hasn't confirmed whether it ended."
            : "Can't check unrestricted mode. Check your Mac or try again."
    }

    static func remaining(_ seconds: TimeInterval) -> String {
        let total = Int(seconds.rounded(.down))
        let hours = total / 3600, minutes = (total % 3600) / 60
        if hours > 0 { return minutes > 0 ? "\(hours) h \(minutes) min" : "\(hours) h" }
        if minutes > 0 { return "\(minutes) min" }
        return "less than a minute"
    }
}
