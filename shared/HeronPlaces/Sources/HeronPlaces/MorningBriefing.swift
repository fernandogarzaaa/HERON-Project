import Foundation

/// Spoken morning briefing, built from what the day already holds. No model is called.
public struct MorningBriefing: Equatable, Sendable {
    public var greeting: String
    public var lines: [String]

    public init(greeting: String, lines: [String]) {
        (self.greeting, self.lines) = (greeting, lines)
    }

    public var spoken: String {
        ([greeting] + lines).joined(separator: " ")
    }

    public static func mailPreviewCount(_ count: Int) -> String {
        count == 1 ? "1 recent mail preview" : "\(count) recent mail previews"
    }

    /// `events` are meeting titles, `tasks` due work, `mail` unread count, `waiting` inbox items.
    public static func compose(owner: String = "", events: [String] = [], tasks: [String] = [], mail: Int = 0, mailPending: Bool = false, waiting: Int = 0,
                               hour: Int = Calendar.current.component(.hour, from: Date())) -> MorningBriefing {
        let name = owner.trimmingCharacters(in: .whitespacesAndNewlines)
        let hello: String
        switch hour {
        case 5..<12: hello = name.isEmpty ? "Good morning." : "Good morning, \(name)."
        case 12..<17: hello = name.isEmpty ? "Good afternoon." : "Good afternoon, \(name)."
        default: hello = name.isEmpty ? "Good evening." : "Good evening, \(name)."
        }
        var lines: [String] = []
        if events.isEmpty {
            lines.append("Nothing is on the calendar.")
        } else if events.count == 1 {
            lines.append("One thing on the calendar: \(events[0]).")
        } else {
            lines.append("\(events.count) things on the calendar, first \(events[0]).")
        }
        if tasks.isEmpty {
            lines.append("No tasks are due.")
        } else if tasks.count == 1 {
            lines.append("One task is due: \(tasks[0]).")
        } else {
            lines.append("\(tasks.count) tasks are due, first \(tasks[0]).")
        }
        if mailPending { lines.append("Mail is still catching up.") }
        else if mail > 0 { lines.append("I found \(mailPreviewCount(mail)).") }
        if waiting > 0 { lines.append(waiting == 1 ? "One thing needs your answer." : "\(waiting) things need your answer.") }
        if !mailPending && mail == 0 && waiting == 0 { lines.append("No recent mail previews.") }
        return MorningBriefing(greeting: hello, lines: lines)
    }
}
