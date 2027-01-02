import Foundation
import HeronCore

/// The spending limits as the owner types them, in Settings › Usage and limits.
struct SpendingDraft: Equatable {
    struct Price: Equatable {
        var input = ""
        var output = ""
    }

    var day = ""
    var month = ""
    /// By bot id.
    var bots: [String: String] = [:]
    /// By model: the ones Heron has no price for, and the ones the owner gave a price.
    var prices: [String: Price] = [:]

    init(_ spending: Spending) {
        day = Self.text(spending.dayLimit)
        month = Self.text(spending.monthLimit)
        for bot in spending.bots { bots[bot.id] = Self.text(bot.limit) }
        for model in spending.unpriced { prices[model] = Price() }
        for own in spending.ownPrices { prices[own.model] = Price(input: Self.text(own.input), output: Self.text(own.output)) }
    }

    enum Problem: Error, Equatable {
        case notAnAmount
        case halfAPrice(String)

        var sentence: String {
            switch self {
            case .notAnAmount: "Enter an amount in dollars, such as 20 or 4.50, or leave it empty."
            case .halfAPrice(let model): "Enter both prices for \(model), or neither."
            }
        }
    }

    /// The boxes once Heron has `saved` instead of `shown`. A box the owner changed after `sent` went out keeps what they typed.
    func following(_ saved: SpendingDraft, from shown: SpendingDraft, sent: SpendingDraft?) -> SpendingDraft {
        func box(_ typed: String, _ old: String?, _ out: String?, _ new: String) -> String { typed == old || typed == out ? new : typed }
        var next = saved
        next.day = box(day, shown.day, sent?.day, saved.day)
        next.month = box(month, shown.month, sent?.month, saved.month)
        for (id, new) in saved.bots { next.bots[id] = bots[id].map { box($0, shown.bots[id], sent?.bots[id], new) } ?? new }
        for (model, new) in saved.prices {
            guard let typed = prices[model] else { continue }
            next.prices[model] = Price(input: box(typed.input, shown.prices[model]?.input, sent?.prices[model]?.input, new.input),
                                       output: box(typed.output, shown.prices[model]?.output, sent?.prices[model]?.output, new.output))
        }
        return next
    }

    func change() throws -> SpendingChange {
        var change = SpendingChange(day: try Self.amount(day), month: try Self.amount(month))
        for (id, text) in bots { change.bots.updateValue(try Self.amount(text), forKey: id) }
        for (model, price) in prices {
            switch (try Self.amount(price.input), try Self.amount(price.output)) {
            case let (input?, output?): change.prices.updateValue(SpendingChange.Price(input: input, output: output), forKey: model)
            case (nil, nil): change.prices.updateValue(nil, forKey: model)
            default: throw Problem.halfAPrice(model)
            }
        }
        return change
    }

    private static func text(_ amount: Double?) -> String {
        guard let amount else { return "" }
        return amount == amount.rounded() && amount < 1e9 ? String(Int(amount)) : String(amount)
    }

    /// Empty is no limit. "1,000" is a thousand and "4,50" is four and a half: both ways of writing an amount are common.
    private static func amount(_ typed: String) throws -> Double? {
        var text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { return nil }
        if text.hasPrefix("$") {
            text.removeFirst()
            text = text.trimmingCharacters(in: .whitespaces)
        }
        if text.contains(where: \.isWhitespace) {
            guard text.wholeMatch(of: #/[1-9][0-9]{0,2}(\p{Zs}[0-9]{3})+([.,][0-9]+)?/#) != nil else {
                throw Problem.notAnAmount
            }
            text.removeAll(where: \.isWhitespace)
        }
        let thousands = text.wholeMatch(of: #/[1-9][0-9]{0,2}(,[0-9]{3})+(\.[0-9]+)?/#) != nil
        text = text.replacing(",", with: thousands ? "" : ".")
        guard text.allSatisfy({ $0.isASCII && $0.isNumber || $0 == "." }),
              let amount = Double(text), amount.isFinite else { throw Problem.notAnAmount }
        return amount
    }
}
