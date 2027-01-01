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

    /// Focus together: Heron fishes while the owner works, and days in a row make the lake grow.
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

        /// When the one going on is over, in seconds since 1970. nil while there is none.
        public var until: Double?
        /// How many were finished today.
        public var today: Int
        /// Days in a row. A weekend off does not end it.
        public var streak: Int
        public var grown: [Grown]
        public var next: Next?

        public init(until: Double? = nil, today: Int = 0, streak: Int = 0, grown: [Grown] = [], next: Next? = nil) {
            (self.until, self.today, self.streak, self.grown, self.next) = (until, today, streak, grown, next)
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

    private enum CodingKeys: String, CodingKey {
        case season, seasonName = "season_name", weather, weatherName = "weather_name", why, visitors, wind, place, choices, focus
    }

    public init(season: String, weather: String, seasonName: String = "", weatherName: String = "", why: String = "", visitors: [Visitor] = [],
                wind: Double = 0, place: String = "north", choices: Choices = Choices(), focus: Focus = Focus()) {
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
    }
}
