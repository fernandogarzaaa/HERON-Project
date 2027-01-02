import Foundation

/// A job's cron expression in words, such as "Weekdays at 08:30". Only shapes that can be said exactly are put in
/// words; any other expression is shown as it is.
public enum CronWords {
    private static let days = ["Sundays", "Mondays", "Tuesdays", "Wednesdays", "Thursdays", "Fridays", "Saturdays"]

    public static func describe(_ cron: String) -> String {
        let f = cron.split(whereSeparator: \.isWhitespace).map(String.init)
        guard f.count == 5, f[3] == "*", let words = words(f) else { return "On a timetable: \(cron)" }
        return words
    }

    private static func words(_ f: [String]) -> String? {
        let daily = f[2] == "*" && f[4] == "*"
        if daily, f[1] == "*" {
            if let n = step(f[0], of: 60) { return n == 1 ? "Every minute" : "Every \(n) minutes" }
            return number(f[0], 0...59).map { $0 == 0 ? "Every hour" : "Every hour, \($0) min past" }
        }
        guard let minute = number(f[0], 0...59) else { return nil }
        if daily, let n = step(f[1], of: 24) {
            let every = n == 1 ? "Every hour" : "Every \(n) hours"
            return minute == 0 ? every : "\(every), \(minute) min past"
        }
        let hours = f[1].split(separator: ",", omittingEmptySubsequences: false).map { number(String($0), 0...23) }
        guard !hours.contains(nil) else { return nil }
        let at = list(hours.compactMap { $0 }.map { String(format: "%02d:%02d", $0, minute) })
        if f[2] == "*" { return which(f[4]).map { "\($0) at \(at)" } }
        guard f[4] == "*", let day = number(f[2], 1...31) else { return nil }
        return "On day \(day) of each month at \(at)"
    }

    /// The days of the week, each as 0 to 7 with Sunday at both ends, alone, in a list or as a range.
    private static func which(_ field: String) -> String? {
        if field == "*" { return "Every day" }
        var on = Set<Int>()
        for part in field.split(separator: ",", omittingEmptySubsequences: false) {
            let ends = part.split(separator: "-", omittingEmptySubsequences: false).map { number(String($0), 0...7) }
            guard (1...2).contains(ends.count), let first = ends[0], let last = ends[ends.count - 1], first <= last else { return nil }
            on.formUnion((first...last).map { $0 % 7 })
        }
        if on == Set(0...6) { return "Every day" }
        if on == Set(1...5) { return "Weekdays" }
        if on == Set([0, 6]) { return "Weekends" }
        // Sunday last, as people say it.
        return list(on.sorted { ($0 + 6) % 7 < ($1 + 6) % 7 }.map { days[$0] })
    }

    /// The `n` of `*/n`, when it divides the hour or the day evenly. Any other step is uneven at the turn.
    private static func step(_ field: String, of whole: Int) -> Int? {
        guard field.hasPrefix("*/"), let n = number(String(field.dropFirst(2)), 1...(whole - 1)), whole % n == 0 else { return nil }
        return n
    }

    private static func number(_ text: String, _ range: ClosedRange<Int>) -> Int? {
        guard !text.isEmpty, text.allSatisfy({ $0.isASCII && $0.isNumber }), let n = Int(text), range.contains(n) else { return nil }
        return n
    }

    private static func list(_ parts: [String]) -> String {
        guard parts.count > 1, let last = parts.last else { return parts.first ?? "" }
        return "\(parts.dropLast().joined(separator: ", ")) and \(last)"
    }
}
