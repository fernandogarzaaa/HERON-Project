import Foundation
#if !HERON_SHARE_EXTENSION
import HeronInspector
#endif

// Jobs, quiet hours and "ask me first" rules, as `src/server/phone_jobs.rs` sends them.

/// Everything at work at the computer now, and every job still to come.
public struct Jobs: Decodable, Equatable, Sendable {
    /// A conversation in which something is being done.
    public struct Now: Decodable, Equatable, Identifiable, Sendable {
        public var sessionId: String
        public var title: String
        public var agent: String
        /// The job it belongs to, when it is one of those below.
        public var job: Int?
        public var id: String { sessionId }
    }

    public struct Job: Decodable, Equatable, Identifiable, Sendable, Hashable {
        public enum Kind: String, Decodable, Sendable {
            case repeats, once, event
            public init(from decoder: Decoder) throws { self = Kind(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .repeats }
        }
        public var id: Int
        public var name: String
        public var kind: Kind
        /// How often or after what, in words and without the hour.
        public var when: String
        public var on: Bool
        public var next: Double?
        public var last: Double?
        /// What it said last.
        public var result: String?
        /// A phone paused it, so a phone may go on with it.
        public var mayResume: Bool
        public var running: Bool
        /// Running it from here takes a signed yes: it acts without asking, or its AI waits for the owner.
        public var needsFace = false
        #if !HERON_SHARE_EXTENSION
        public var modelPolicy: JobModelPolicy? = nil
        #endif
    }

    /// Heron starts nothing by itself. That is switched at the computer.
    public var paused: Bool
    public var readOnly: Bool? = nil
    public var now: [Now]
    public var jobs: [Job]

    /// Those with a time, the soonest first.
    public var next: [Job] { jobs.filter { $0.on && $0.kind != .event }.sorted { ($0.next ?? .infinity) < ($1.next ?? .infinity) } }
    public var onEvents: [Job] { jobs.filter { $0.on && $0.kind == .event } }
    public var off: [Job] { jobs.filter { !$0.on } }
}

/// When Heron makes no sound for ordinary news and doesn't call. The hours are the computer's own.
public struct QuietHours: Decodable, Equatable, Sendable {
    /// Both nil when there are none.
    public var from: String?
    public var to: String?
    /// How far the computer's clock is from UTC, in seconds.
    public var utcOffset: Int?
    public var readOnly: Bool? = nil

    public init(from: String?, to: String?, utcOffset: Int? = nil) { (self.from, self.to, self.utcOffset) = (from, to, utcOffset) }

    static let viewOnlyMessage = "Quiet hours are view only here. Your Mac controls access. Only phones with permission to make changes can edit this schedule."

    private enum CodingKeys: String, CodingKey { case from, to, utcOffset, readOnly }

    public init(from decoder: Decoder) throws {
        let data = try decoder.container(keyedBy: CodingKeys.self)
        from = try data.decode(String?.self, forKey: .from)
        to = try data.decode(String?.self, forKey: .to)
        utcOffset = try data.decodeIfPresent(Int.self, forKey: .utcOffset)
        readOnly = try data.decodeIfPresent(Bool.self, forKey: .readOnly)
        guard (from == nil && to == nil) || QuietDay(self) != nil else {
            throw DecodingError.dataCorruptedError(forKey: .from, in: data, debugDescription: "Invalid quiet hours.")
        }
    }
}

/// Quiet hours on a bar that begins at four in the morning, so a usual night is at both of its ends.
/// Both ends are minutes from the bar's beginning.
struct QuietDay: Equatable, Sendable {
    static let whole = 24 * 60, begins = 4 * 60
    /// A drag goes in steps of a quarter of an hour, and neither part gets shorter than half an hour.
    static let step = 15, least = 30
    static let usual = QuietDay(wake: 3 * 60, sleep: 18 * 60)

    /// Where the quiet hours end and the day begins.
    private(set) var wake: Int
    /// Where they begin.
    private(set) var sleep: Int

    private init(wake: Int, sleep: Int) { (self.wake, self.sleep) = (wake, sleep) }

    init?(_ hours: QuietHours) {
        guard let from = hours.from.flatMap(Self.minutes), let to = hours.to.flatMap(Self.minutes), from != to else { return nil }
        let place = { (minute: Int) in (minute - Self.begins + Self.whole) % Self.whole }
        (wake, sleep) = (place(to), place(from))
        // The bar's end is the same time as its beginning.
        if sleep == 0 { sleep = Self.whole }
    }

    private static func minutes(_ text: String) -> Int? {
        let parts = text.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2, parts.allSatisfy({ $0.count == 2 && $0.allSatisfy { $0.isASCII && $0.isNumber } }),
              let hour = Int(parts[0]), hour < 24, let minute = Int(parts[1]), minute < 60 else { return nil }
        return hour * 60 + minute
    }

    /// The parts of the bar in which Heron may make a sound.
    var day: [Range<Int>] { wake < sleep ? [wake..<sleep] : [0..<sleep, wake..<Self.whole].filter { !$0.isEmpty } }

    var from: String { Self.clock(sleep) }
    var to: String { Self.clock(wake) }

    /// `22:30`, as the computer reads it.
    private static func clock(_ place: Int) -> String {
        let minute = (place + begins) % whole
        return String(format: "%02d:%02d", minute / 60, minute % 60)
    }

    /// The time at a place on the bar, as this phone writes times.
    static func words(_ place: Int) -> String {
        Date(timeIntervalSinceReferenceDate: Double((place + begins) % whole * 60)).formatted(Date.FormatStyle(date: .omitted, time: .shortened, timeZone: .gmt))
    }

    /// Nil when hours written at the computer leave no room to move.
    private static func snapped(_ place: Int, _ least: Int, _ most: Int) -> Int? {
        guard least <= most else { return nil }
        return min(max(Int((Double(place) / Double(step)).rounded()) * step, least), most)
    }

    /// The two ends never pass each other.
    mutating func moveWake(to place: Int) {
        wake = (wake < sleep ? Self.snapped(place, max(0, sleep - Self.whole + Self.least), sleep - Self.least)
            : Self.snapped(place, sleep + Self.least, min(Self.whole - Self.step, sleep + Self.whole - Self.least))) ?? wake
    }

    mutating func moveSleep(to place: Int) {
        sleep = (wake < sleep ? Self.snapped(place, wake + Self.least, min(Self.whole, wake + Self.whole - Self.least))
            : Self.snapped(place, max(Self.step, wake - Self.whole + Self.least), wake - Self.least)) ?? sleep
    }
}

/// A rule that can be added from here.
public struct RuleOffer: Decodable, Equatable, Identifiable, Sendable {
    public var id: String
    public var words: String
    public init(id: String, words: String) { (self.id, self.words) = (id, words) }
}

/// What Heron always asks about, whatever else it is allowed. The phone adds rules and takes none away.
public struct AskRules: Decodable, Equatable, Sendable {
    public var rules: [String]
    public var offers: [RuleOffer]
    public init(rules: [String], offers: [RuleOffer]) { (self.rules, self.offers) = (rules, offers) }
}

/// The rule to add: one that was offered, or a word to ask about.
public enum NewRule: Equatable, Sendable {
    case offer(String), mentions(String)
}
