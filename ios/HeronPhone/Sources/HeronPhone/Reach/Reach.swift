import Foundation

/// One kind of thing on this phone that an agent may ask for. Each is off until the owner switches it on.
public enum ReachKind: String, CaseIterable, Identifiable, Codable, Sendable {
    case places, reminders, calendar, here, people
    public var id: String { rawValue }

    var name: String {
        switch self {
        case .places: "Places"
        case .reminders: "Reminders"
        case .calendar: "Calendar"
        case .here: "Where I am"
        case .people: "People"
        }
    }

    var symbol: String {
        switch self {
        case .places: "mappin.and.ellipse"
        case .reminders: "checklist"
        case .calendar: "calendar"
        case .here: "location"
        case .people: "person"
        }
    }

    /// The question before it is first used.
    var question: String {
        switch self {
        case .places: "Start jobs when you arrive or leave?"
        case .reminders: "Let Heron use your reminders?"
        case .calendar: "Let Heron look at your calendar?"
        case .here: "Tell Heron roughly where you are?"
        case .people: "Look people up with you?"
        }
    }

    var what: String {
        switch self {
        case .places: "You choose a place and write the job. This iPhone notices when you arrive or leave, also when the app is closed."
        case .reminders: "Heron can read your open reminders, and add one after you say yes to it."
        case .calendar: "Heron can read what your events are called, when and where they are, and add one after you say yes to it."
        case .here: "Heron can ask where you are while the app is open. It gets the part of town, never your exact spot."
        case .people: "When Heron needs to know who somebody is, your contacts open and you pick the person."
        }
    }

    /// Where it goes. `readers` are the companies whose AI the computer uses, and nobody in the demo.
    func goes(to readers: String) -> String {
        guard !readers.isEmpty else { return "In this demo it stays on the phone." }
        return switch self {
        case .places: "The job you wrote goes to your computer at that moment, and from there to \(readers). The place's coordinates stay on this iPhone. If you ask for a job or reminder in a chat, the place you name is part of that chat. The app keeps only when each job last started. Your computer keeps the conversation each job starts, until you delete it."
        case .people: "Only the name, numbers and email addresses of the person you pick go to your computer, and from there to \(readers)."
        case .reminders, .calendar, .here: "It goes to your computer, and from there to \(readers), only when an answer needs it."
        }
    }

    /// What iOS will ask next. Nil when it has nothing to ask.
    var next: String? {
        switch self {
        case .reminders: "Next, iOS asks for your reminders. Without them you can still tell Heron yourself."
        case .calendar: "Next, iOS asks for your calendar. Without it you can still tell Heron yourself."
        case .here: "Next, iOS asks for your location while you use the app. Without it you can still type where you are."
        case .places, .people: nil
        }
    }

    /// Said beside its switch.
    var whenOn: String {
        switch self {
        case .places: "Jobs that start at a place"
        case .reminders, .calendar: "Reads, and adds when you say yes"
        case .here: "Part of town, while the app is open"
        case .people: "You pick each person"
        }
    }
}

/// What an agent asks of this phone. A field it doesn't need is missing or empty.
public struct PhoneAsk: Decodable, Equatable, Sendable {
    public var id: String
    public var what: String
    public var title: String?
    public var notes: String?
    public var name: String?
    public var from: String?
    public var to: String?
    public var place: String?
    public var when: String?
    public var agent: String?
    /// The agent had read something from outside before it asked.
    public var outside: Bool?

    var kind: ReachKind? {
        switch what {
        case "calendar", "add_event": .calendar
        case "reminders", "add_reminder": .reminders
        case "place": .here
        case "person": .people
        case "place_job": .places
        default: nil
        }
    }
}

public struct PhoneAnswer: Encodable, Equatable, Sendable {
    public enum Why: String, Encodable, Error, Sendable { case off, blocked, unknown, failed }
    public var id: String
    public var state: String
    public var text: String?
    public var why: Why?

    static func asking(_ id: String) -> Self { Self(id: id, state: "asking") }
    static func done(_ id: String, _ text: String) -> Self { Self(id: id, state: "done", text: text) }
    static func no(_ id: String, _ why: Why) -> Self { Self(id: id, state: "no", why: why) }
}

/// An event or a reminder, as it is read.
public struct Entry: Equatable, Sendable {
    public var title: String
    public var start: Date?
    public var end: Date?
    public var allDay = false
    public var place: String?
    /// The calendar or list it is in.
    public var list: String?
}

/// Something to add. `ring` is for a reminder at a place.
public struct Addition: Equatable, Sendable {
    public struct Ring: Equatable, Sendable { public var spot: Spot; public var leaving: Bool }
    public var title: String
    public var notes: String?
    public var start: PhoneTime?
    public var end: PhoneTime?
    public var place: String?
    public var ring: Ring?
}

/// A place that was found.
public struct Spot: Codable, Equatable, Sendable {
    public var name: String
    public var address: String
    public var latitude: Double
    public var longitude: Double

    /// The name with its address, once.
    var line: String { address.isEmpty || address == name ? name : name.isEmpty ? address : "\(name), \(address)" }
}

public struct Person: Equatable, Sendable {
    public var name: String
    public var numbers: [String]
    public var emails: [String]
}

/// A day, or a moment on it, in this phone's time.
public struct PhoneTime: Equatable, Sendable {
    public var date: Date
    public var wholeDay: Bool

    /// Reads `2027-01-07` and `2027-01-07 10:00`.
    init?(_ text: String?, calendar: Calendar = .current) {
        guard let text else { return nil }
        for (format, wholeDay) in [("yyyy-MM-dd HH:mm", false), ("yyyy-MM-dd", true)] {
            if let date = Self.format(format, calendar).date(from: text) {
                (self.date, self.wholeDay) = (date, wholeDay)
                return
            }
        }
        return nil
    }

    static func format(_ pattern: String, _ calendar: Calendar) -> DateFormatter {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.calendar = Calendar(identifier: .gregorian)
        format.timeZone = calendar.timeZone
        format.dateFormat = pattern
        return format
    }
}

/// The words that go to the computer.
enum ReachWords {
    static let most = 150

    private static func flat(_ text: String) -> String { String(text.split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(300)) }

    static func line(_ entry: Entry, calendar: Calendar = .current) -> String {
        let day = PhoneTime.format("EEE yyyy-MM-dd", calendar), hour = PhoneTime.format("HH:mm", calendar)
        var out = ""
        if let start = entry.start {
            out = day.string(from: start)
            if entry.allDay {
                // The last day itself counts, so a trip from Monday to Wednesday says so.
                if let end = entry.end, !calendar.isDate(end, inSameDayAs: start), end > start { out += " to \(day.string(from: end))" }
                out += ", all day"
            } else {
                out += " \(hour.string(from: start))"
                if let end = entry.end { out += calendar.isDate(end, inSameDayAs: start) ? " to \(hour.string(from: end))" : " to \(day.string(from: end)) \(hour.string(from: end))" }
            }
            out += ": "
        }
        out += flat(entry.title)
        if let place = entry.place.map(flat), !place.isEmpty { out += ", at \(place)" }
        if let list = entry.list.map(flat), !list.isEmpty { out += " (\(list))" }
        return out
    }

    static func list(_ entries: [Entry], none: String, calendar: Calendar = .current) -> String {
        guard !entries.isEmpty else { return none }
        var lines = entries.prefix(most).map { "- " + line($0, calendar: calendar) }
        if entries.count > most { lines.append("There are \(entries.count - most) more.") }
        return (["Times are in \(calendar.timeZone.identifier)."] + lines).joined(separator: "\n")
    }

    static func person(_ person: Person) -> String {
        ([flat(person.name)] + person.numbers.map { "Phone: \(flat($0))" } + person.emails.map { "Email: \(flat($0))" }).joined(separator: "\n")
    }

    /// About a kilometre, which is what leaves this phone.
    static func roughly(_ degrees: Double) -> String { String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), degrees) }

    static func here(_ spot: Spot) -> String {
        "The owner is around \(spot.line.isEmpty ? "here" : flat(spot.line)) (near \(roughly(spot.latitude)), \(roughly(spot.longitude)), to about a kilometre)."
    }
}
