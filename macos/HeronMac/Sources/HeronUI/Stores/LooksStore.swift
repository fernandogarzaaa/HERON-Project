import Foundation
import Observation
import HeronAvatar
import HeronCore

/// How Heron and the saved agents look, and changing that: by choosing, or by describing it. A described look is only
/// shown until the owner keeps it.
@MainActor
@Observable
public final class LooksStore {
    /// A described look, not saved yet.
    public struct Preview: Equatable, Sendable {
        public var agent: String
        public var look: AgentLook
        /// What could not be drawn as asked.
        public var note: String
    }

    public struct Failure: Equatable, Sendable {
        public var agent: String
        public var text: String
    }

    public let client: any CoreClientProtocol
    public private(set) var rows: [AgentLooks.Row] = []
    public private(set) var preview: Preview?
    /// The agent whose description is with the model now.
    public private(set) var asking: String?
    /// Why the last description or save did not work, and for whom.
    public private(set) var failure: Failure?

    @ObservationIgnored private var question = 0
    @ObservationIgnored private var revision = 0
    @ObservationIgnored private var creatorBusy = false
    @ObservationIgnored private var refreshPending = false
    @ObservationIgnored private var saves = 0
    @ObservationIgnored private var lastSave: Task<Data, Error>?

    public init(client: any CoreClientProtocol) { self.client = client }

    /// The saved look. nil until the core has answered, and for a model that is not a saved agent.
    public func look(of agent: String) -> AgentLook? { rows.first { $0.id == agent }?.look }

    /// The saved looks, for the views that draw an agent.
    public var shown: AgentFaces { AgentFaces(rows: rows) }

    public func failure(for agent: String) -> String? { failure?.agent == agent ? failure?.text : nil }

    /// A failure keeps the looks known so far: they are not worth a message of their own.
    public func load() async {
        guard !creatorBusy else { refreshPending = true; return }
        revision += 1
        let request = revision
        guard let data = try? await client.office(.looks), let answer = try? JSONDecoder().decode(AgentLooks.self, from: data) else { return }
        // A look being saved is newer than what the core just said.
        if request == revision, saves == 0, answer.looks != rows { rows = answer.looks }
    }


    func saveCreator(agent: String, expected: AgentLook, next: AgentLook?) async -> CreatorSave {
        guard !creatorBusy, saves == 0 else { return .failed("Another look is saving. Try again in a moment.") }
        creatorBusy = true
        revision += 1
        defer {
            creatorBusy = false
            if refreshPending {
                refreshPending = false
                Task { await load() }
            }
        }
        do {
            let data = try await client.office(.looks)
            let current = try JSONDecoder().decode(AgentLooks.self, from: data)
            guard let row = current.looks.first(where: { $0.id == agent }) else {
                return .failed("This character is no longer available.")
            }
            rows = current.looks
            guard row.look == expected else { return .changed(row.look) }
            let reply = try await client.office(.replaceLook(agent: agent, expected: expected, next: next))
            let actual = try CreatorReceipt.read(reply, agent: agent, requested: next)
            set(actual, for: agent)
            if failure?.agent == agent { failure = nil }
            return .saved(actual)
        } catch CoreError.lookChanged {
            guard let data = try? await client.office(.looks),
                  let latest = try? JSONDecoder().decode(AgentLooks.self, from: data),
                  let remote = latest.looks.first(where: { $0.id == agent }) else {
                refreshPending = true
                return .failed("The character changed. Reload it before saving again.")
            }
            rows = latest.looks
            return .changed(remote.look)
        } catch {
            refreshPending = true
            return .failed("Couldn’t confirm the save. Check the connection and try again.")
        }
    }

    // MARK: Describing
    public func describe(_ words: String, for agent: String) async {
        let words = words.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty, asking == nil else { return }
        question += 1
        let mine = question
        asking = agent
        failure = nil
        // "Now give it a hat" goes on from what is being tried on.
        let base = preview?.agent == agent ? preview?.look : nil
        do {
            let data = try await client.office(.describe(agent: agent, words: words, from: base))
            let answer = try JSONDecoder().decode(DescribedLook.self, from: data)
            guard mine == question else { return }
            preview = Preview(agent: agent, look: answer.look, note: answer.note)
        } catch {
            guard mine == question else { return }
            failure = Failure(agent: agent, text: "That look could not be made. " + error.localizedDescription)
        }
        asking = nil
    }

    /// Drops the described look, and an answer that is still on its way.
    public func undo() {
        question += 1
        asking = nil
        preview = nil
        failure = nil
    }

    // MARK: Saving

    /// Wears a look now, then saves it. nil goes back to the agent's first one. Returns false when it was not saved.
    @discardableResult
    public func wear(_ look: AgentLook?, agent: String) async -> Bool {
        guard !creatorBusy else { return false }
        revision += 1
        if preview?.agent == agent { preview = nil }
        failure = nil
        let before = self.look(of: agent)
        if let look { set(look, for: agent) }
        saves += 1
        let previous = lastSave
        let save = Task { [client] in
            // One at a time, in order, so the last choice is the one that stays.
            _ = await previous?.result
            return try await client.office(.wear(agent: agent, look))
        }
        lastSave = save
        var saved = true
        do {
            let data = try await save.value
            // A newer choice may be on its way already.
            if saves == 1, let row = try? JSONDecoder().decode(AgentLooks.Row.self, from: data) { set(row.look, for: agent) }
        } catch {
            saved = false
            failure = Failure(agent: agent, text: "The look was not saved. " + error.localizedDescription)
            if let before { set(before, for: agent) }
        }
        saves -= 1
        if !saved, saves == 0 { await load() }
        return saved
    }

    private func set(_ look: AgentLook, for agent: String) {
        guard let i = rows.firstIndex(where: { $0.id == agent }) else { return }
        rows[i].look = look
    }
}

/// The saved looks as the views read them from the environment, so nothing has to be handed down to every avatar.
public struct AgentFaces: Equatable, Sendable {
    private var byID: [String: AgentLook] = [:]
    private var byName: [String: AgentLook] = [:]

    public init(rows: [AgentLooks.Row] = []) {
        for row in rows {
            byID[row.id] = row.look
            byName[row.name] = row.look
        }
    }

    /// Heron before the core has answered is the first Heron.
    public var heron: AgentLook { byID[NamedAgent.defaultID] ?? AgentLook() }
    public func look(id: String) -> AgentLook? { byID[id] }
    /// A team chat knows its members by name only.
    public func look(named name: String) -> AgentLook? { byName[name] }
}
