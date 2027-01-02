import Foundation

/// Bills and subscriptions: the routes under `/api/bills`.
public enum BillRequest: Sendable, Equatable {
    /// What the owner says about a row.
    public enum Said: String, Sendable {
        case mine, notMine = "not_mine", settled, active, askedToCancel = "asked_to_cancel", ended, resumed
    }

    case list
    case settings(on: Bool?, days: Int?)
    /// Removes every bill, once the switch is off.
    case forget
    case mark(String, Said)
    case draft(String)
    /// Whether conversations may look at the statements.
    case statementsInChat(Bool)
    /// Whether Heron looks for statements in the mail.
    case statementsFromMail(Bool)
    /// Opens what waits from one bank.
    case openStatements(bank: String, password: StatementPassword)
    case dismissStatement(String)
    case addStatement(StatementFile)
    /// The payments of one account in one month, `YYYY-MM`.
    case statementRows(String, month: String)
    case removeStatements(String)

    var wire: (method: String, path: String, body: IntelligenceJSON?) {
        func item(_ id: String, _ rest: String) -> String {
            "/bills/" + (id.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "") + rest
        }
        func statement(_ id: String) -> String { "/statements/" + (id.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "") }
        switch self {
        case .list: return ("GET", "/bills", nil)
        case let .settings(on, days):
            var body: [String: IntelligenceJSON] = [:]
            if let on { body["on"] = .bool(on) }
            if let days { body["days"] = .number(Double(days)) }
            return ("POST", "/bills", .object(body))
        case .forget: return ("POST", "/bills", .object(["forget": .bool(true)]))
        case let .mark(id, said): return ("POST", item(id, "/mark"), .object(["said": .string(said.rawValue)]))
        case .draft(let id): return ("POST", item(id, "/draft"), .object([:]))
        case .statementsInChat(let on): return ("POST", "/bills", .object(["statements": .bool(on)]))
        case .statementsFromMail(let on): return ("POST", "/bills", .object(["statements_mail": .bool(on)]))
        case let .openStatements(bank, password): return ("POST", "/statement-mail", .object(["bank": .string(bank), "password": .string(password.text)]))
        case .dismissStatement(let id): return ("DELETE", "/statement-mail/" + (id.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""), nil)
        case .addStatement(let file):
            return ("POST", "/statements", .object(["data": .string(file.data.base64EncodedString()), "file": .string(file.name), "password": .string(file.password), "account": .string(file.account)]))
        case let .statementRows(id, month): return ("GET", statement(id) + "/" + month.filter { $0.isNumber || $0 == "-" }, nil)
        case .removeStatements(let id): return ("DELETE", statement(id), nil)
        }
    }
}

public struct BillMoney: Sendable, Equatable, Decodable {
    /// Hundredths, whatever the currency.
    public var cents: Int
    public var currency: String

    public var text: String { (Decimal(cents) / 100).formatted(.currency(code: currency)) }
}

/// Something about a bill that may need the owner.
public struct BillEvent: Sendable, Equatable, Decodable {
    /// `renews`, `trial_ends`, `due`, `dearer`, `charged_after_end` or `says_cancelled`.
    public var what: String
    /// YYYY-MM-DD.
    public var day: String
    public var amount: BillMoney?
    public var before: BillMoney?
    /// Counted on from the last payment; no mail named the day.
    public var guessed: Bool

    public func text(now: Date = Date()) -> String {
        let on = BillDay.text(day), price = amount.map { ", \($0.text)" } ?? ""
        switch what {
        case "renews": return "Renews \(guessed ? "about" : "on") \(on)\(price)."
        case "trial_ends": return "The free trial ends on \(on)" + (amount.map { ", then \($0.text)." } ?? ".")
        case "due": return "Due \(on)\(price)."
        case "charged_after_end": return "Charged you on \(on), after you cancelled\(price)."
        case "says_cancelled": return "A mail from \(on) says this is cancelled, but Heron could not check who sent it. Is it?"
        default:
            let past = BillDay.date(day).map { $0 < Calendar.current.startOfDay(for: now) } ?? false
            guard let before, let amount else { return "Costs more from \(on)." }
            return "\(past ? "Went" : "Goes") from \(before.text) to \(amount.text) on \(on)."
        }
    }
}

public enum BillDay {
    static func date(_ day: String) -> Date? {
        let parts = day.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return Calendar(identifier: .gregorian).date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2], hour: 12))
    }
    public static func text(_ day: String) -> String { date(day)?.formatted(date: .abbreviated, time: .omitted) ?? day }
}

/// One subscription or bill. The name and the quote are outside content.
public struct Bill: Sendable, Equatable, Decodable, Identifiable {
    public var id: String
    public var name: String
    /// Where its mail comes from.
    public var address: String
    /// Where a cancellation could go. Empty when nobody reads that address.
    public var writeTo: String
    public var subscription: Bool
    public var amount: BillMoney?
    /// `week`, `month`, `quarter` or `year`.
    public var every: String?
    public var lastPaid: String?
    public var next: BillEvent?
    public var events: [BillEvent]
    /// One mail is all Heron has, and the owner has not said it is theirs.
    public var isNew: Bool
    public var askedToCancel: Int?
    public var ended: Int?
    public var draft: String
    public var quote: String?
    public var whereToCancel: String?

    public func has(_ what: String) -> Bool { events.contains { $0.what == what } }

    public var title: String {
        guard subscription, let amount else { return name }
        let period = ["week": " a week", "month": " a month", "quarter": " every 3 months", "year": " a year"][every ?? ""] ?? ""
        return "\(name), \(amount.text)\(period)"
    }

    /// A new mail in the owner's own mail app, with `text` in it. Nil without an address.
    public func mailLink(text: String) -> URL? {
        // Everything but letters and digits is encoded, so neither an address nor a name can add a field.
        func encoded(_ s: String) -> String { s.addingPercentEncoding(withAllowedCharacters: CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")) ?? "" }
        guard !writeTo.isEmpty else { return nil }
        return URL(string: "mailto:\(writeTo.split(separator: "@").map { encoded(String($0)) }.joined(separator: "@"))?subject=\(encoded("Cancel my \(name) subscription"))&body=\(encoded(text))")
    }
}

public struct BillList: Sendable, Equatable, Decodable {
    public var bills: [Bill] = []
    /// What the subscriptions come to in a month, for each currency.
    public var aMonth: [BillMoney] = []
    public var on = false
    public var days = 3
    public var canReadMail = false
    public var lookedAt = 0
    public var note = ""
    /// Missing from a core that can't read statements yet.
    public var statements: StatementList?

    public init() {}
}

public extension CoreClientProtocol {
    /// Any request that answers with the whole list: `list`, `settings` and `forget`.
    func billList(_ request: BillRequest = .list) async throws -> BillList {
        try CoreWire.decoder().decode(BillList.self, from: try await bills(request))
    }
}
