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
    /// What went wrong with the last thing asked of a row.
    public private(set) var problems: [String: String] = [:]
    public private(set) var busy: Set<String> = []
    /// Cancellations the owner has changed, by row.
    public var typed: [String: String] = [:]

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

    public func load() async {
        do {
            list = try await client.billList()
            loadError = nil
        } catch {
            loadError = describe(error)
        }
        hasLoaded = true
    }

    public func setOn(_ on: Bool) async { await save(.settings(on: on, days: nil)) }
    public func setDays(_ days: Int) async { await save(.settings(on: nil, days: days)) }
    public func forget() async { await save(.forget) }

    private func save(_ request: BillRequest) async {
        do {
            list = try await client.billList(request)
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
        await ask(bill) {
            _ = try await self.client.bills(.draft(bill.id))
            self.typed[bill.id] = nil
        }
    }

    /// One thing at a time for each row.
    private func ask(_ bill: Bill, _ body: @MainActor () async throws -> Void) async {
        guard busy.insert(bill.id).inserted else { return }
        defer { busy.remove(bill.id) }
        do {
            try await body()
            problems[bill.id] = nil
        } catch {
            problems[bill.id] = describe(error)
        }
        await load()
    }
}
