import Foundation
import Observation
import HeronCore

/// The Follow-ups screen: what others owe the owner, and what the owner promised.
@MainActor
@Observable
public final class FollowUpsStore {
    public let client: any CoreClientProtocol
    public private(set) var list = FollowUpList()
    public private(set) var hasLoaded = false
    public private(set) var loadError: String?
    public private(set) var settingsError: String?
    public private(set) var saving = false
    @ObservationIgnored private var generation = 0
    /// What went wrong with the last thing asked of a row.
    public private(set) var problems: [String: String] = [:]
    public private(set) var busy: Set<String> = []
    /// Nudges the owner has changed, by row.
    public var typed: [String: String] = [:]

    public init(client: any CoreClientProtocol) { self.client = client }

    public var theirs: [FollowUp] { sorted(list.open.filter { !$0.isMine }) }
    public var mine: [FollowUp] { sorted(list.open.filter(\.isMine)) }
    public func from(call: String) -> [FollowUp] { (list.open + list.closed).filter { $0.call == call } }

    /// Due first, then the oldest.
    private func sorted(_ items: [FollowUp]) -> [FollowUp] {
        items.sorted { $0.isDue == $1.isDue ? $0.at < $1.at : $0.isDue }
    }

    public func load() async { _ = await refresh() }

    private func refresh() async -> Bool {
        generation += 1
        let request = generation
        do {
            let updated = try await client.followUpList()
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

    public func setMail(_ on: Bool) async { await save(.settings(mail: on, waitDays: nil)) }
    public func setWaitDays(_ days: Int) async { await save(.settings(mail: nil, waitDays: days)) }

    public func forgetMail() async { await save(.forgetMail) }

    private func save(_ request: FollowUpRequest) async {
        guard !saving else { return }
        saving = true
        defer { saving = false }
        do {
            let saved = try await client.followUpList(request)
            generation += 1
            list = saved
            hasLoaded = true
            loadError = nil
            settingsError = nil
        } catch {
            settingsError = describe(error)
        }
    }

    public func draft(for item: FollowUp) -> String { typed[item.id] ?? item.draft }

    public func done(_ item: FollowUp) async { await ask(item) { _ = try await self.client.followUps(.close(item.id, state: "done")) } }
    public func drop(_ item: FollowUp) async { await ask(item) { _ = try await self.client.followUps(.close(item.id, state: "dropped")) } }
    public func later(_ item: FollowUp, days: Int) async { await ask(item) { _ = try await self.client.followUps(.later(item.id, days: days)) } }
    /// The owner sent the nudge, so the wait starts again.
    public func nudged(_ item: FollowUp) async { await later(item, days: list.waitDays) }
    public func setMe(_ item: FollowUp, _ isMe: Bool) async { 
        guard let call = item.call else { return }
        await ask(item) { _ = try await self.client.followUps(.me(call: call, name: item.who, isMe)) }
     }

    public func writeNudge(_ item: FollowUp) async {
        await ask(item, writing: true) { _ = try await self.client.followUps(.draft(item.id)) }
    }

    /// Starts on one of the owner's own promises. Gives back the conversation.
    public func start(_ item: FollowUp) async -> String? {
        var session: String?
        await ask(item) { session = try await self.client.startFollowUp(id: item.id) }
        return session
    }

    /// One thing at a time for each row.
    private func ask(_ item: FollowUp, writing: Bool = false, _ body: @MainActor () async throws -> Void) async {
        guard busy.insert(item.id).inserted else { return }
        defer { busy.remove(item.id) }
        let before = typed[item.id]
        do {
            try await body()
            problems[item.id] = nil
        } catch {
            problems[item.id] = describe(error)
        }
        let refreshed = await refresh()
        if writing, refreshed, problems[item.id] == nil, typed[item.id] == before {
            typed[item.id] = nil
        }
    }
}
