import Foundation
import Observation
import HeronCore

/// The Bills screen: subscriptions and bills found in the mail.
@MainActor
@Observable
public final class BillsStore {
    public let client: any CoreClientProtocol
    public private(set) var list = BillList()
    public private(set) var hasLoaded = false
    public private(set) var loadError: String?
    public private(set) var settingsError: String?
    public private(set) var saving = false
    @ObservationIgnored private var generation = 0
    /// What went wrong with the last thing asked of a row.
    public private(set) var problems: [String: String] = [:]
    public private(set) var busy: Set<String> = []
    /// Cancellations the owner has changed, by row.
    public var typed: [String: String] = [:]

    /// A statement being chosen: its account and its password, until it is read.
    public var statementAccount = ""
    public var statementPassword = ""
    public private(set) var addingStatement = false
    public private(set) var statementNote: String?
    public private(set) var statementError: String?
    /// The payments of the months the owner opened, by account and month.
    public private(set) var statementRows: [String: [StatementRow]] = [:]
    /// Passwords of locked files from the mail while they are typed, by bank.
    public var filePasswords: [String: String] = [:]
    public private(set) var openingStatements: String?
    public private(set) var mailNote: String?
    /// What went wrong with the locked files, by bank.
    public private(set) var fileProblems: [String: String] = [:]
    public static let largestStatement = 15_000_000

    public init(client: any CoreClientProtocol) { self.client = client }

    /// What needs the owner, the soonest first.
    public var near: [Bill] {
        list.bills.filter { !$0.isNew && !$0.events.isEmpty }.sorted { ($0.events[0].day, $0.name) < ($1.events[0].day, $1.name) }
    }
    /// What someone may only have made up stands apart until the owner says it is theirs.
    public var unknown: [Bill] { list.bills.filter { $0.isNew && $0.ended == nil } }
    public var subscriptions: [Bill] { quiet.filter(\.subscription) }
    public var bills: [Bill] { quiet.filter { !$0.subscription } }
    public var ended: [Bill] { list.bills.filter { $0.ended != nil && ($0.isNew || $0.events.isEmpty) } }
    private var quiet: [Bill] {
        list.bills.filter { !$0.isNew && $0.ended == nil && $0.events.isEmpty }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    public func load() async { _ = await refresh() }

    private func refresh() async -> Bool {
        generation += 1
        let request = generation
        do {
            let updated = try await client.billList()
            guard request == generation else { return false }
            list = updated
            loadError = nil
        } catch {
            guard request == generation else { return false }
            if !calledOff(error) { loadError = describe(error) }
        }
        hasLoaded = true
        return loadError == nil
    }

    public func setOn(_ on: Bool) async { await save(.settings(on: on, days: nil)) }
    public func setDays(_ days: Int) async { await save(.settings(on: nil, days: days)) }
    public func forget() async { await save(.forget) }
    public func setStatementsInChat(_ on: Bool) async { await save(.statementsInChat(on)) }

    public func setStatementsFromMail(_ on: Bool) async {
        mailNote = nil
        fileProblems = [:]
        if !on { filePasswords = [:] }
        await save(.statementsFromMail(on))
    }

    /// Opens the locked files of one bank. The password is forgotten once it opened something.
    public func openStatements(_ bank: String) async {
        guard openingStatements == nil else { return }
        openingStatements = bank
        mailNote = nil
        fileProblems[bank] = nil
        defer { openingStatements = nil }
        do {
            let opened = try await client.openStatements(bank, password: filePasswords[bank] ?? "")
            filePasswords[bank] = nil
            mailNote = opened.text(bank)
            statementRows = [:]
            _ = await refresh()
        } catch {
            fileProblems[bank] = describe(error)
        }
    }

    public func dismissStatement(_ file: StatementLeft) async { await save(.dismissStatement(file.id)) }

    public func addStatement(_ file: URL) async {
        guard !addingStatement else { return }
        addingStatement = true
        statementNote = nil
        statementError = nil
        defer { addingStatement = false }
        do {
            let about = try file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            guard about.isRegularFile == true else { throw CoreError.failed("Choose a PDF or a CSV file.") }
            guard about.fileSize ?? 0 <= Self.largestStatement else { throw CoreError.failed("This file is too large. Choose a shorter period.") }
            let data = try Data(contentsOf: file)
            let added = try await client.addStatement(StatementFile(data: data, name: file.lastPathComponent, password: statementPassword, account: statementAccount))
            statementNote = added.text
            statementPassword = ""
            statementAccount = ""
            statementRows = [:]
            _ = await refresh()
        } catch {
            statementError = describe(error)
        }
    }

    public static func rowsKey(_ account: StatementAccount, _ month: StatementMonth) -> String { account.id + " " + month.month }

    public func loadRows(_ account: StatementAccount, _ month: StatementMonth) async {
        let key = Self.rowsKey(account, month)
        guard statementRows[key] == nil else { return }
        do {
            statementRows[key] = try await client.statementRows(account.id, month: month.month)
        } catch {
            if !calledOff(error) { statementError = describe(error) }
        }
    }

    public func removeStatements(_ account: StatementAccount) async {
        statementNote = nil
        statementError = nil
        do {
            _ = try await client.bills(.removeStatements(account.id))
            statementRows = [:]
            _ = await refresh()
        } catch {
            statementError = describe(error)
        }
    }

    private func save(_ request: BillRequest) async {
        guard !saving else { return }
        saving = true
        defer { saving = false }
        do {
            let saved = try await client.billList(request)
            generation += 1
            list = saved
            hasLoaded = true
            loadError = nil
            settingsError = nil
        } catch {
            settingsError = describe(error)
        }
    }

    public func draft(for bill: Bill) -> String { typed[bill.id] ?? bill.draft }

    public func mark(_ bill: Bill, _ said: BillRequest.Said) async {
        await ask(bill) { _ = try await self.client.bills(.mark(bill.id, said)) }
    }

    public func writeCancellation(_ bill: Bill) async {
        await ask(bill, writing: true) { _ = try await self.client.bills(.draft(bill.id)) }
    }

    /// One thing at a time for each row.
    private func ask(_ bill: Bill, writing: Bool = false, _ body: @MainActor () async throws -> Void) async {
        guard busy.insert(bill.id).inserted else { return }
        defer { busy.remove(bill.id) }
        let before = typed[bill.id]
        do {
            try await body()
            problems[bill.id] = nil
        } catch {
            problems[bill.id] = describe(error)
        }
        let refreshed = await refresh()
        if writing, refreshed, problems[bill.id] == nil, typed[bill.id] == before {
            typed[bill.id] = nil
        }
    }
}
