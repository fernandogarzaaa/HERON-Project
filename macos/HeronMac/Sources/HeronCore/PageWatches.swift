import Foundation

/// The page a schedule watches, from `page` in `GET /api/schedules`.
public struct PageWatch: Sendable, Equatable {
    public var url: String
    public var title: String
    /// "every hour"
    public var howOften: String
    public var once: Bool
    /// Heron only tells the owner; there is no job to run.
    public var tellsOnly: Bool
    public var checkedAt: Date?
    /// One look differed, and Heron is about to look again to be sure.
    public var lookingAgain: Bool
    /// The price now ("$45.00"), or empty.
    public var shows: String
    /// Prices seen so far, oldest first.
    public var history: [Point]
    /// Why the last look failed, or empty.
    public var problem: String
    public var hitAt: Date?
    public var finished: Bool
    /// The page did what the owner waits for, and the job waits for them to start it.
    public var owed: Bool

    public struct Point: Sendable, Equatable {
        public var at: Date
        public var amount: Double
        public init(at: Date, amount: Double) { self.at = at; self.amount = amount }
    }

    public init(url: String, title: String = "", howOften: String = "every hour", once: Bool = false, tellsOnly: Bool = true, checkedAt: Date? = nil, lookingAgain: Bool = false,
                shows: String = "", history: [Point] = [], problem: String = "", hitAt: Date? = nil, finished: Bool = false, owed: Bool = false) {
        self.url = url
        self.title = title
        self.howOften = howOften
        self.once = once
        self.tellsOnly = tellsOnly
        self.checkedAt = checkedAt
        self.lookingAgain = lookingAgain
        self.shows = shows
        self.history = history
        self.problem = problem
        self.hitAt = hitAt
        self.finished = finished
        self.owed = owed
    }

    /// The page's address, only when a browser may open it.
    public var link: URL? {
        guard let url = URL(string: url), ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return nil }
        return url
    }
}

/// What Heron can read on a page, from `POST /api/page-watches/look`.
public struct PagePreview: Sendable, Equatable {
    public var title: String
    public var text: String
    /// The page is long, and only its first part is watched.
    public var cut: Bool
    public var prices: [PagePrice]

    public init(title: String, text: String, cut: Bool, prices: [PagePrice]) {
        self.title = title
        self.text = text
        self.cut = cut
        self.prices = prices
    }
}

public struct PagePrice: Sendable, Equatable {
    public var shown: String
    public var currency: String
    /// Where the price stands on the page. It is sent back as it came.
    public var from: String
    public var label: String
    public var nth: Int

    public init(shown: String, currency: String, from: String, label: String, nth: Int) {
        self.shown = shown
        self.currency = currency
        self.from = from
        self.label = label
        self.nth = nth
    }

    /// "$45.00, after "Our price""
    public var choice: String {
        if from == "tag" { return "\(shown), the page's own price" }
        return label.isEmpty ? "\(shown), on the page" : "\(shown), after \"\(label)\""
    }
}

/// A watch the owner is setting up, for `POST /api/page-watches`.
public struct PageWatchDraft: Sendable, Equatable {
    public enum Condition: String, CaseIterable, Sendable {
        case changes, about, says
        case stopsSaying = "stops_saying"
        case priceAtMost = "price_at_most"
        case priceDrops = "price_drops"
        case priceChanges = "price_changes"

        public var words: String {
            switch self {
            case .changes: "anything on the page changes"
            case .about: "a line about certain words changes"
            case .says: "the page says certain words"
            case .stopsSaying: "the page stops saying certain words"
            case .priceAtMost: "the price is at or under an amount"
            case .priceDrops: "the price drops"
            case .priceChanges: "the price changes"
            }
        }

        public var needsWords: Bool { [.about, .says, .stopsSaying].contains(self) }
        public var needsPrice: Bool { [.priceAtMost, .priceDrops, .priceChanges].contains(self) }
        /// Such a watch is normally over once it has happened.
        public var onceByDefault: Bool { [.says, .stopsSaying, .priceAtMost].contains(self) }
    }

    public var url: String
    public var condition: Condition
    public var words: String
    /// As typed: "50", "49,90".
    public var amount: String
    public var price: PagePrice?
    /// Minutes between checks.
    public var every: Int
    public var once: Bool
    /// What Heron does then. Empty: it only tells the owner.
    public var prompt: String

    public init(url: String = "", condition: Condition = .changes, words: String = "", amount: String = "", price: PagePrice? = nil, every: Int = 60, once: Bool = false, prompt: String = "") {
        self.url = url
        self.condition = condition
        self.words = words
        self.amount = amount
        self.price = price
        self.every = every
        self.once = once
        self.prompt = prompt
    }

    public var isComplete: Bool {
        func filled(_ s: String) -> Bool { !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        return filled(url) && (!condition.needsWords || filled(words)) && (!condition.needsPrice || price != nil) && (condition != .priceAtMost || filled(amount))
    }

    var body: [String: Any] {
        var when: [String: Any] = ["kind": condition == .about ? "changes" : condition.rawValue]
        if condition == .about { when["about"] = words }
        if condition == .says || condition == .stopsSaying { when["text"] = words }
        if condition == .priceAtMost {
            when["amount"] = amount
            when["currency"] = price?.currency ?? ""
        }
        var body: [String: Any] = ["url": url, "when": when, "every": every, "once": once, "prompt": prompt]
        if condition.needsPrice, let price {
            body["price"] = ["from": price.from, "label": price.label, "nth": price.nth] as [String: Any]
        }
        return body
    }
}

extension CoreWire {
    struct PageWatchDTO: Decodable {
        var url: String; var title: String; var howOften: String; var once: Bool; var tellsOnly: Bool
        var checkedAt: Int?; var lookingAgain: Bool; var shows: String; var history: [[Double]]
        var problem: String; var hitAt: Int?; var finished: Bool; var owed: Bool

        var watch: PageWatch {
            PageWatch(url: url, title: title, howOften: howOften, once: once, tellsOnly: tellsOnly, checkedAt: checkedAt.map(CoreWire.date), lookingAgain: lookingAgain,
                      shows: shows, history: history.filter { $0.count == 2 }.map { PageWatch.Point(at: Date(timeIntervalSince1970: $0[0]), amount: $0[1]) },
                      problem: problem, hitAt: hitAt.map(CoreWire.date), finished: finished, owed: owed)
        }
    }

    public static func pagePreview(_ data: Data) throws -> PagePreview {
        struct DTO: Decodable {
            struct Price: Decodable {
                struct Pick: Decodable { var from: String; var label: String; var nth: Int }
                var shown: String; var currency: String; var pick: Pick
            }
            var title: String; var text: String; var cut: Bool; var prices: [Price]
        }
        let seen = try decode(DTO.self, data)
        return PagePreview(title: seen.title, text: seen.text, cut: seen.cut,
                           prices: seen.prices.map { PagePrice(shown: $0.shown, currency: $0.currency, from: $0.pick.from, label: $0.pick.label, nth: $0.pick.nth) })
    }
}
