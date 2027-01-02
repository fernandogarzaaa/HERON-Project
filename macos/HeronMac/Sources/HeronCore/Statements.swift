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

/// The password of a statement file. Printing it shows nothing of it.
public struct StatementPassword: Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var text: String
    public init(_ text: String) { self.text = text }
    public var description: String { "StatementPassword" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: []) }
}

/// Locked files of one bank, found in the mail.
public struct StatementsWaiting: Sendable, Equatable, Decodable, Identifiable {
    public var bank: String
    public var files: Int
    /// When the newest was sent.
    public var at: Int
    public var id: String { bank }
}

/// A file Heron found and did not add.
public struct StatementLeft: Sendable, Equatable, Decodable, Identifiable {
    public var id: String
    public var bank: String
    public var at: Int
    public var why: String
}

/// Statements found in the mail.
public struct StatementMail: Sendable, Equatable, Decodable {
    public var on: Bool
    /// An account whose attached files Heron can read is connected.
    public var ready: Bool
    public var lookedAt: Int
    public var note: String
    public var waiting: [StatementsWaiting]
    public var left: [StatementLeft]

    /// Says how many files wait for a password, if any do.
    public var lockedText: String? {
        let files = waiting.reduce(0) { $0 + $1.files }
        if files == 0 { return nil }
        return files == 1 ? "1 statement needs its password." : "\(files) statements need their password."
    }
}

/// What came of opening locked files.
public struct StatementsOpened: Sendable, Equatable, Decodable {
    public var files: Int
    public var payments: Int
    public var left: Int
    public var wrong: Int
    public var more: Int

    public func text(_ bank: String) -> String {
        func count(_ n: Int, _ one: String) -> String { "\(n) \(one)\(n == 1 ? "" : "s")" }
        var parts: [String] = []
        if files > 0 { parts.append("Opened \(count(files, "statement")) from \(bank) and added \(count(payments, "payment")).") }
        if wrong > 0 { parts.append("\(count(wrong, "file")) \(wrong == 1 ? "needs" : "need") another password.") }
        if left > 0 { parts.append("\(count(left, "file")) could not be read as a statement.") }
        if more > 0 { parts.append("\(count(more, "more file")) \(more == 1 ? "waits" : "wait"). Type the password again to open \(more == 1 ? "it" : "them").") }
        return parts.joined(separator: " ")
    }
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
    /// Missing from a core that can't look for them in the mail yet.
    public var mail: StatementMail?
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

private struct AddedAnswer: Decodable { var added: StatementAdded }
private struct OpenedAnswer: Decodable { var opened: StatementsOpened }

public extension CoreClientProtocol {
    func addStatement(_ file: StatementFile) async throws -> StatementAdded {
        try CoreWire.decoder().decode(AddedAnswer.self, from: try await bills(.addStatement(file))).added
    }

    func openStatements(_ bank: String, password: String) async throws -> StatementsOpened {
        try CoreWire.decoder().decode(OpenedAnswer.self, from: try await bills(.openStatements(bank: bank, password: StatementPassword(password)))).opened
    }

    func statementRows(_ account: String, month: String) async throws -> [StatementRow] {
        try CoreWire.decoder().decode(StatementRows.self, from: try await bills(.statementRows(account, month: month))).rows
    }
}
