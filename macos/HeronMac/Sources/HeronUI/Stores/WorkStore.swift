import Foundation
import Observation
import HeronCore

/// Who leads the work of one bot or conversation, and when it is done: what is set, and what the owner is choosing.
@MainActor
@Observable
public final class WorkStore {
    public enum Target: Equatable, Sendable {
        case agent(String)
        case session(String)
        /// A conversation without messages, for the bot it will start with.
        case new(agent: String)
    }

    public static let tries = 1...10

    public let client: any CoreClientProtocol
    public private(set) var target: Target?
    public private(set) var settings: WorkSettings?
    public private(set) var error: String?
    /// Empty: the same as the conversation's bot.
    public var harness = ""
    public var command = ""
    public var tries = 3
    @ObservationIgnored private var saved = WorkChoice(harness: nil, check: nil)

    public init(client: any CoreClientProtocol) { self.client = client }

    public var isConversation: Bool { if case .agent = target { false } else { true } }

    /// The ones that can lead here, and the one that is set.
    public var harnesses: [WorkSettings.Harness] { settings?.harnesses.filter { $0.blocked == nil || $0.id == harness } ?? [] }
    /// Why the others can't.
    public var blocked: [String] {
        (settings?.harnesses.compactMap(\.blocked) ?? []).reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
    }
    public var botsHarness: String { settings?.harnesses.first { $0.id == settings?.agentHarness }?.name ?? "Heron" }

    public var choice: WorkChoice {
        let command = command.trimmingCharacters(in: .whitespacesAndNewlines)
        return WorkChoice(harness: harness.isEmpty ? nil : harness, check: command.isEmpty ? nil : WorkCheck(command: command, tries: tries))
    }

    /// `chosen`: what was picked earlier for a conversation that has not started.
    public func load(_ target: Target, chosen: WorkChoice? = nil) async {
        self.target = target
        settings = nil
        error = nil
        do {
            var read: WorkSettings
            switch target {
            case .agent(let id): read = try await client.workSettings(.agent(id))
            case .session(let id): read = try await client.workSettings(.session(id))
            case .new(let agent):
                read = try await client.workSettings(.agent(agent))
                if let auto = read.sessionAuto { read.harnesses.append(auto) }
                read.agentHarness = read.harness
                read.agentCheck = read.check
                read.harness = chosen?.harness
                read.check = chosen?.check
            }
            guard self.target == target else { return }
            show(read)
        } catch {
            if self.target == target, !calledOff(error) { self.error = describe(error) }
        }
    }

    private func show(_ read: WorkSettings) {
        harness = read.harness ?? ""
        command = read.check?.command ?? ""
        tries = read.check?.tries ?? 3
        settings = read
        saved = choice
    }

    /// Saves what changed. False when it could not; `error` says why. A conversation that has not started keeps
    /// its choice in the chat, which saves it with the first message.
    @discardableResult
    public func save() async -> Bool {
        error = nil
        guard settings != nil, choice != saved else { return true }
        do {
            switch target {
            case .agent(let id): show(try await client.workSettings(.setAgent(id, choice)))
            case .session(let id): show(try await client.workSettings(.setSession(id, choice, agent: nil)))
            case .new, nil: break
            }
            return true
        } catch {
            self.error = describe(error)
            return false
        }
    }
}
