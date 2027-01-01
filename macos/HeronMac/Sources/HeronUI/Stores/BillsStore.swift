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
            loadError = describe(error)
        }
        hasLoaded = true
        return loadError == nil
    }

    public func setOn(_ on: Bool) async { await save(.settings(on: on, days: nil)) }
    public func setDays(_ days: Int) async { await save(.settings(on: nil, days: days)) }
    public func forget() async { await save(.forget) }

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
