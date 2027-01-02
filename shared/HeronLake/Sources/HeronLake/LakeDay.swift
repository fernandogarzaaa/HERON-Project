import Foundation

/// The lake of today (`GET /api/lake`): the season, the weather and who visits, each with its reason. The core decides
/// all of it; the apps only draw it.
public struct LakeDay: Sendable, Equatable, Decodable {
    public struct Visitor: Sendable, Equatable, Identifiable, Decodable {
        /// `ducks`, `deer`, `turtle`, `otter` or `owl`.
        public var id: String
        /// How many ducklings swim behind the duck. 1 for the others.
        public var count: Int
        public var name: String
        public var why: String

        public init(id: String, count: Int = 1, name: String = "", why: String = "") {
            (self.id, self.count, self.name, self.why) = (id, count, name, why)
        }
    }

    /// What the owner chose for the lake and the office.
    public struct Choices: Sendable, Equatable, Decodable {
        /// `north`, `south`, `rain_from_may` or `rain_from_november`. nil: worked out from the time zone.
        public var place: String?
        /// No rain, clouds or fog, however full the day is.
        public var cheerful: Bool
        /// Free agents chat in the office.
        public var smallTalk: Bool

        private enum CodingKeys: String, CodingKey { case place, cheerful, smallTalk = "small_talk" }

        public init(place: String? = nil, cheerful: Bool = false, smallTalk: Bool = true) {
            (self.place, self.cheerful, self.smallTalk) = (place, cheerful, smallTalk)
        }
    }

    /// Focus together: Heron reads while the owner works, and every day with a focus makes the lake grow.
    public struct Focus: Sendable, Equatable, Decodable {
        public struct Grown: Sendable, Equatable, Identifiable, Decodable {
            /// `lilies`, `lantern`, `boat`, `hut` or `balloon`.
            public var id: String
            public var name: String
            public var why: String

            public init(id: String, name: String = "", why: String = "") { (self.id, self.name, self.why) = (id, name, why) }
        }

        public struct Next: Sendable, Equatable, Decodable {
            public var name: String
            public var days: Int

            public init(name: String, days: Int) { (self.name, self.days) = (name, days) }
        }

        /// The one timer, as the apps share it. HeronPlaces says what its words mean (`SharedFocus`).
        public struct Session: Sendable, Equatable, Codable {
            public var phase: String
            public var until: Int?
            public var left: Int
            public var minutes: Int
            public var rest: Int
            public var from: String?
            public var at: Double

            public init(phase: String, until: Int? = nil, left: Int = 0, minutes: Int = 0, rest: Int = 0, from: String? = nil, at: Double = 0) {
                (self.phase, self.until, self.left, self.minutes, self.rest, self.from, self.at) = (phase, until, left, minutes, rest, from, at)
            }
        }

        /// When the one going on is over, in seconds since 1970. nil while there is none.
        public var until: Double?
        /// How many were finished today.
        public var today: Int
        /// Days with a focus, all together. A day off takes nothing away.
        public var days: Int
        public var grown: [Grown]
        public var next: Next?
        /// nil from an older core.
        public var session: Session?

        public init(until: Double? = nil, today: Int = 0, days: Int = 0, grown: [Grown] = [], next: Next? = nil, session: Session? = nil) {
            (self.until, self.today, self.days, self.grown, self.next, self.session) = (until, today, days, grown, next, session)
        }
    }

    /// `spring`, `summer`, `autumn`, `winter`, `dry` or `rainy`.
    public var season: String
    public var seasonName: String
    /// `clear`, `clouds`, `rain`, `snow`, `fog` or `rainbow`.
    public var weather: String
    public var weatherName: String
    /// The reason for the weather.
    public var why: String
    public var visitors: [Visitor]
    /// 0 to 1: more jobs at work, more wind.
    public var wind: Double
    /// Which seasons the lake has, chosen or worked out.
    public var place: String
    public var choices: Choices
    public var focus: Focus
    /// What Heron is doing, in the office's words: `idle`, `working`, `thinking` and so on. nil from an older core.
    public var heron: String?

    private enum CodingKeys: String, CodingKey {
        case season, seasonName = "season_name", weather, weatherName = "weather_name", why, visitors, wind, place, choices, focus, heron
    }

    public init(season: String, weather: String, seasonName: String = "", weatherName: String = "", why: String = "", visitors: [Visitor] = [],
                wind: Double = 0, place: String = "north", choices: Choices = Choices(), focus: Focus = Focus(), heron: String? = nil) {
        self.season = season
        self.seasonName = seasonName
        self.weather = weather
        self.weatherName = weatherName
        self.why = why
        self.visitors = visitors
        self.wind = wind
        self.place = place
        self.choices = choices
        self.focus = focus
        self.heron = heron
    }
}
