import Foundation
import HeronInspector

/// What Heron's models cost, and the owner's limits (`spending` in `GET /api/usage`). US dollars, worked out by the
/// core from the providers' published prices, so every amount is an estimate.
public struct Spending: Sendable, Equatable, Decodable {
    public struct Bot: Sendable, Equatable, Decodable, Identifiable {
        public var id: String
        public var name: String
        /// Spent this month.
        public var month: Double
        public var unpricedCalls: Int?
        public var monthEstimate: String { Spending.estimate(month, unpricedCalls) }
        /// Per month. nil is no limit.
        public var limit: Double?

        public init(id: String, name: String, month: Double, limit: Double? = nil) {
            self.id = id
            self.name = name
            self.month = month
            self.limit = limit
        }
    }

    /// A price the owner entered, for a million tokens.
    public struct OwnPrice: Sendable, Equatable, Decodable {
        public var model: String
        public var input: Double
        public var output: Double

        public init(model: String, input: Double, output: Double) {
            self.model = model
            self.input = input
            self.output = output
        }
    }

    public var today: Double
    public var todayUnpricedCalls: Int?
    public var month: Double
    public var dayLimit: Double?
    public var monthLimit: Double?
    public var bots: [Bot]
    /// Models in use whose price Heron doesn't know. With a limit set, they don't run until the owner enters one.
    public var unpriced: [String]
    /// Calls this month the amounts leave out, because their price was unknown.
    public var unpricedCalls: Int
    public var ownPrices: [OwnPrice]
    /// The day the published prices were read, such as `2026-12-24`.
    public var pricesRead: String
    public var modelChanges: [ModelChange]?

    public init(today: Double, month: Double, dayLimit: Double? = nil, monthLimit: Double? = nil, bots: [Bot] = [],
                unpriced: [String] = [], unpricedCalls: Int = 0, ownPrices: [OwnPrice] = [], pricesRead: String = "") {
        self.today = today
        self.month = month
        self.dayLimit = dayLimit
        self.monthLimit = monthLimit
        self.bots = bots
        self.unpriced = unpriced
        self.unpricedCalls = unpricedCalls
        self.ownPrices = ownPrices
        self.pricesRead = pricesRead
    }

    public var todayEstimate: String { Self.estimate(today, todayUnpricedCalls) }
    public var monthEstimate: String { Self.estimate(month, unpricedCalls) }

    private static func estimate(_ amount: Double, _ missing: Int?) -> String {
        guard let missing else { return dollars(amount) + " (priced only)" }
        guard missing > 0 else { return dollars(amount) }
        return amount == 0 ? "Cost unknown" : "\(dollars(amount)) (partial)"
    }

    /// "$4.20", or "under $0.01" for a little.
    public static func dollars(_ amount: Double) -> String {
        amount > 0 && amount < 0.01 ? "under $0.01" : String(format: "$%.2f", amount)
    }
}

/// `POST /api/usage/spending`: every limit and price on the screen. nil removes one.
public struct SpendingChange: Sendable, Equatable {
    public struct Price: Sendable, Equatable {
        public var input: Double
        public var output: Double

        public init(input: Double, output: Double) {
            self.input = input
            self.output = output
        }
    }

    public var day: Double?
    public var month: Double?
    /// By bot id.
    public var bots: [String: Double?]
    /// By model.
    public var prices: [String: Price?]

    public init(day: Double?, month: Double?, bots: [String: Double?] = [:], prices: [String: Price?] = [:]) {
        self.day = day
        self.month = month
        self.bots = bots
        self.prices = prices
    }

    var body: [String: Any] {
        func json(_ amount: Double?) -> Any { amount.map { $0 as Any } ?? NSNull() }
        return [
            "day": json(day),
            "month": json(month),
            "bots": bots.mapValues { json($0) },
            "prices": prices.mapValues { price -> Any in price.map { ["input": $0.input, "output": $0.output] as Any } ?? NSNull() }
        ]
    }
}
