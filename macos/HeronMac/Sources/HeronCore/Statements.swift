import Foundation

/// A bank or e-wallet statement on its way to the core. It holds a password, so printing it says only
/// what it is.
public struct StatementFile: Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var data: Data
    public var name: String
    public var password: String
    /// Which account it is, when the owner said so.
    public var account: String

    public init(data: Data, name: String, password: String = "", account: String = "") {
        self.data = data
        self.name = name
        self.password = password
        self.account = account
    }

    public var description: String { "StatementFile" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: []) }
}

/// What came in and went out in one month.
public struct StatementMonth: Sendable, Equatable, Decodable, Identifiable {
    /// YYYY-MM.
    public var month: String
    /// Hundredths.
    public var moneyIn: Int
    public var moneyOut: Int
    public var rows: Int

    public var id: String { month }
    public var title: String {
        BillDay.date(month + "-15")?.formatted(.dateTime.month(.wide).year()) ?? month
    }
}

public struct StatementAccount: Sendable, Equatable, Decodable, Identifiable {
    public var id: String
    public var name: String
    public var currency: String
    /// The newest first.
    public var months: [StatementMonth]
    public var from: String?
    public var to: String?
    /// Payments that are in no sum, because the file does not say which way they went.
    public var unsure: Int

    public func text(_ cents: Int) -> String { BillMoney(cents: cents, currency: currency).text }
}

/// One payment. Its words come from the statement.
public struct StatementRow: Sendable, Equatable, Decodable {
    public var day: String
    /// Above zero came in, below zero went out.
    public var cents: Int
    public var what: String
    public var sure: Bool
}

public struct StatementRows: Sendable, Equatable, Decodable {
    public var rows: [StatementRow]
}

public struct StatementList: Sendable, Equatable, Decodable {
    public var accounts: [StatementAccount]
    /// Conversations may look at them.
    public var inChat: Bool
    /// Why they can't be shown, when they can't.
    public var problem: String?
}

/// What came of a file.
public struct StatementAdded: Sendable, Equatable, Decodable {
    public var account: String
    public var added: Int
    public var known: Int
    public var skipped: Int
    public var addsUp: Bool

    public var text: String {
        var parts = [added == 0 ? "\(account) had all these payments already." : "Added \(added) \(added == 1 ? "payment" : "payments") to \(account)."]
        if added > 0, known > 0 { parts.append("\(known) \(known == 1 ? "was" : "were") there already.") }
        if addsUp { parts.append("The balances add up from start to end.") }
        if skipped > 0 { parts.append("\(skipped) \(skipped == 1 ? "line" : "lines") could not be read, so check the sums against the file.") }
        return parts.joined(separator: " ")
    }
}

public extension CoreClientProtocol {
    func addStatement(_ file: StatementFile) async throws -> StatementAdded {
        struct Answer: Decodable { var added: StatementAdded }
        return try CoreWire.decoder().decode(Answer.self, from: try await bills(.addStatement(file))).added
    }

    func statementRows(_ account: String, month: String) async throws -> [StatementRow] {
        try CoreWire.decoder().decode(StatementRows.self, from: try await bills(.statementRows(account, month: month))).rows
    }
}
