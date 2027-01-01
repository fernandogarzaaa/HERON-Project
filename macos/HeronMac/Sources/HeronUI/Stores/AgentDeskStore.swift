import Foundation
import Observation
import HeronCore

/// The Agents page: the box that starts work, who Heron would give it to, the two AI pickers of a profile,
/// an agent's recent work and the agents put away.
@MainActor
@Observable
public final class AgentDeskStore {
    /// Who does what is typed in the box.
    public enum Who: Equatable, Hashable, Sendable { case auto, team, ask, agent(String) }

    public enum Sheet: Identifiable, Equatable, Sendable {
        case profile(String), add, accounts
        public var id: String {
            switch self {
            case .profile(let agent): "profile " + agent
            case .add: "add"
            case .accounts: "accounts"
            }
        }
    }

    public enum Saving: Equatable, Sendable { case idle, saving, saved, failed(String) }

    /// One agent's state as its card and profile say it.
    public struct Status: Equatable, Sendable {
        /// In the order the page lists them: who needs the owner, what just ended, who is working, who is free.
        public enum Kind: Int, Equatable, Sendable { case waiting, stopped, finished, working, ready, unknown }
        public var kind: Kind
        public var words: String
        public var session: String?
    }

    public let client: any CoreClientProtocol
    private let agents: AgentsStore
    private let teams: TeamsStore

    public var sheet: Sheet?

    public var goal = "" {
        didSet {
            guard goal != oldValue else { return }
            error = nil
            if words != pickedFor { pick = nil }
        }
    }
    public var who: Who = .auto
    /// Who Heron would give the words to, for the words as they are now.
    public private(set) var pick: AgentPick?
    public private(set) var isStarting = false
    /// Why nothing was started.
    public private(set) var error: String?

    /// The last choice of provider or model, and whose it was.
    public private(set) var saving: Saving = .idle
    public private(set) var savingFor = ""

    /// What the owner wants changed about the open profile.
    public var changeWords = "" {
        didSet {
            guard changeWords != oldValue else { return }
            forgetSuggestion()
        }
    }
    /// Shown in words until the owner says "Use it". Nothing is saved before.
    public private(set) var suggestion: AgentSuggestion?
    public private(set) var isLooking = false
    public private(set) var changeError: String?
    @ObservationIgnored private var looked = 0
    @ObservationIgnored private var suggestedFor = ""

    public private(set) var recent: [String: [AgentRecent]] = [:]
    public private(set) var archived: [ArchivedAgent] = []
    public private(set) var archiveError: String?

    @ObservationIgnored private var pickedFor = ""
    @ObservationIgnored private var asked = 0

    public init(client: any CoreClientProtocol, agents: AgentsStore, teams: TeamsStore) {
        self.client = client
        self.agents = agents
        self.teams = teams
    }

    private var words: String { goal.trimmingCharacters(in: .whitespacesAndNewlines) }

    public func openProfile(_ id: String) {
        changeWords = ""
        forgetSuggestion()
        forgetSaving()
        sheet = .profile(id)
    }

    // MARK: "Tell it what to change"

    private func forgetSuggestion() {
        looked += 1
        suggestion = nil
        isLooking = false
        changeError = nil
    }

    public func previewChange(for agent: NamedAgent, desktop: PermissionMode) async {
        let typed = changeWords.trimmingCharacters(in: .whitespacesAndNewlines)
        forgetSuggestion()
        guard !typed.isEmpty else { return }
        let mine = looked
        isLooking = true
        do {
            var answer = try await client.suggestChange(agent: agent.id, words: typed)
            guard mine == looked else { return }
            // Someone else's agent keeps its limits, and no ceiling goes above the desktop mode.
            answer.change.modeCeiling = agent.borrowed ? nil : answer.change.modeCeiling?.clamped(to: desktop)
            suggestedFor = agent.id
            suggestion = answer
        } catch {
            guard mine == looked else { return }
            changeError = describe(error)
        }
        isLooking = false
    }

    /// "Use it". True once it is saved.
    @discardableResult
    public func useSuggestion(desktop: PermissionMode) async -> Bool {
        guard let shown = suggestion else { return false }
        if let problem = await agents.accept(shown.change, for: suggestedFor, desktop: desktop) {
            changeError = "Not saved. \(problem)"
            return false
        }
        changeWords = ""
        forgetSuggestion()
        return true
    }

    public func declineSuggestion() { forgetSuggestion() }

    // MARK: Who does it

    /// Asks who would do it. An answer for older words is dropped.
    private func askPick() async throws -> AgentPick? {
        let sent = words
        asked += 1
        let mine = asked
        guard !sent.isEmpty else { return nil }
        let answer = try await client.agentPick(goal: sent)
        guard mine == asked, sent == words else { return nil }
        pickedFor = sent
        pick = answer
        return answer
    }

    /// While the owner types. A pick that fails here is asked for again at Start, which says why.
    public func refreshPick() async {
        guard who == .auto, !words.isEmpty, pick == nil || pickedFor != words else { return }
        _ = try? await askPick()
    }

    /// "Change": the shown members and roles, now for the owner to change.
    public func changePick() async {
        guard let pick else { return }
        who = .team
        let members = pick.members.map(\.pick)
        await teams.use(members.isEmpty ? [.heron] : members, roles: pick.roles)
    }

    // MARK: Start

    /// Sends the words once, to whoever was chosen.
    public func start(on model: AppModel) async {
        guard !isStarting else { return }
        let sent = words
        error = nil
        if who == .ask {
            await model.opinions.ask(question: sent)
            return
        }
        guard !sent.isEmpty else { error = "Say what you want done."; return }
        guard !model.practice.isActive else { error = "End your rehearsal first. Nothing was started."; return }
        isStarting = true
        defer { isStarting = false }
        do {
            switch who {
            case .ask:
                return
            case .team:
                teams.goal = sent
                guard teams.canStart else { error = "Choose two to four bots first."; return }
                if let chat = await teams.start() {
                    clear(sent)
                    await model.openTeam(chat)
                } else {
                    error = "Nothing was started. \(teams.teamError ?? "")"
                }
            case .agent(let id):
                await chat(with: id, sent, model)
            case .auto:
                let shown = pickedFor == sent ? pick : nil
                let chosen: AgentPick?
                if let shown { chosen = shown } else { chosen = try await askPick() }
                // The words changed while it was being asked: nothing starts with words nobody pressed Start on.
                guard let chosen else { return }
                if chosen.kind == .team {
                    let started = try await client.startTeam(goal: sent, picks: chosen.members.map(\.pick), roles: chosen.roles, copy: nil)
                    clear(sent)
                    await model.openTeam(started)
                } else {
                    let id = chosen.kind == .agent ? chosen.members.first?.agent : nil
                    await chat(with: id ?? NamedAgent.defaultID, sent, model)
                }
            }
        } catch {
            self.error = "Nothing was started. \(describe(error))"
        }
    }

    /// A new conversation with that agent. If the words can't be sent, they wait in its message box.
    private func chat(with id: String, _ sent: String, _ model: AppModel) async {
        let agent = model.agents.agents.first { $0.id == id }
        guard id == NamedAgent.defaultID || agent != nil else { error = "That agent is no longer here. Nothing was started."; return }
        clear(sent)
        model.newConversation()
        if let agent, !agent.isDefault { model.chat.select(agent) } else { model.chat.selectMainAgent() }
        await model.chat.send(ahead: sent)
    }

    private func clear(_ sent: String) {
        guard words == sent else { return }
        goal = ""
        pick = nil
    }

    // MARK: The two pickers

    /// Saves where an agent's AI comes from and which model, at once. `account` empty is "Same as Heron" for a
    /// named agent; for Heron it keeps the provider. A save that fails puts the old choice back.
    public func chooseAI(account: String, model: String, for id: String, mainChanged: @MainActor () async -> Void = {}) async {
        guard saving != .saving else { return }
        savingFor = id
        if id == NamedAgent.defaultID {
            let was = teams.accounts.main
            guard account != (was?.account ?? "") || model != (was?.model ?? "") else { return }
            saving = .saving
            teams.setMain(MainAI(account: account.isEmpty ? nil : account, name: was?.name ?? "", model: model))
            do {
                // No account named: the provider stays and only the model changes.
                let named = account != (was?.account ?? "") || model.isEmpty
                teams.setMain(try await client.chooseMainAI(account: named ? account : "", model: model))
                saving = .saved
                await mainChanged()
            } catch {
                teams.setMain(was)
                saving = .failed(describe(error))
            }
        } else {
            guard let was = agents.agents.first(where: { $0.id == id }),
                  account != (was.account ?? "") || model != (was.model ?? "") else { return }
            saving = .saving
            var shown = was
            shown.account = account.isEmpty ? nil : account
            shown.model = model.isEmpty ? nil : model
            agents.put(shown)
            do {
                agents.put(try await client.changeAgent(id: id, AgentChange(model: model, account: account)))
                saving = .saved
            } catch {
                agents.put(was)
                saving = .failed(describe(error))
            }
        }
    }

    public func forgetSaving() {
        if saving != .saving { saving = .idle }
    }

    // MARK: Recent work and the agents put away

    public func loadRecent(_ agent: String) async {
        guard let rows = try? await client.recentWork(agent: agent) else { return }
        recent[agent] = Array(rows.prefix(5))
    }

    public func loadArchived() async {
        // A core without an archive has nothing to show here.
        archived = (try? await client.archivedAgents()) ?? []
    }

    public func bringBack(_ agent: ArchivedAgent) async {
        archiveError = nil
        do {
            try await client.restoreAgent(id: agent.id)
            await agents.load()
        } catch {
            archiveError = describe(error)
        }
        await loadArchived()
    }

    public func deleteForGood(_ agent: ArchivedAgent) async {
        archiveError = nil
        do { try await client.deleteArchivedAgent(id: agent.id) } catch { archiveError = describe(error) }
        await loadArchived()
    }

    // MARK: Words

    public struct ChangeLine: Equatable, Sendable, Identifiable {
        public var what: String
        public var before: String
        public var after: String
        public var id: String { what }
    }

    public static func mayWords(_ mode: PermissionMode) -> String {
        switch mode {
        case .readonly: "Only looks and reads, never changes anything"
        case .ask: "Asks you before it changes anything"
        case .auto: "Changes files on its own, asks before risky things"
        case .yolo: "Rarely asks"
        }
    }

    /// A suggested change, old and new, in words. A look is shown as pictures instead.
    public static func changeLines(_ change: AgentChange, for agent: NamedAgent) -> [ChangeLine] {
        var lines: [ChangeLine] = []
        func add(_ what: String, _ before: String, _ after: String) {
            guard before != after else { return }
            lines.append(ChangeLine(what: what, before: before.isEmpty ? "nothing" : before, after: after.isEmpty ? "nothing" : after))
        }
        if let name = change.name { add("Name", agent.name, name) }
        if let identity = change.identity {
            add("Job title", agent.identity.title, identity.title)
            add("Character", agent.identity.personality, identity.personality)
            add("Good at", agent.identity.expertise.joined(separator: ", "), identity.expertise.joined(separator: ", "))
        }
        if let instructions = change.instructions { add("How it works", agent.instructions, instructions) }
        if let ceiling = change.modeCeiling { add("What it may do", mayWords(agent.modeCeiling), mayWords(ceiling)) }
        return lines
    }

    public static func status(of agent: NamedAgent, office: OfficeNow, voices: [String: AgentVoiceState],
                              sessions: [SessionSummary], accounts: [ModelAccount]) -> Status {
        let now = office.agents.first { $0.id == agent.id }
        if let now, now.state == .waiting { return Status(kind: .waiting, words: "Waiting for your yes", session: now.sessionID) }
        if let voice = voices[agent.id], voice != .idle {
            return Status(kind: .working, words: voice == .speaking ? "Speaking" : "Listening", session: now?.sessionID)
        }
        switch now?.state {
        case .working?, .thinking?, .talking?, .listening?:
            let title = sessions.first { $0.id == now?.sessionID }?.title
            return Status(kind: .working, words: title.map { "Working on “\($0)”" } ?? "Working", session: now?.sessionID)
        case .error?:
            return Status(kind: .stopped, words: "Stopped on a problem", session: now?.sessionID)
        case .done?:
            let title = sessions.first { $0.id == now?.sessionID }?.title
            return Status(kind: .finished, words: title.map { "Finished “\($0)”" } ?? "Finished", session: now?.sessionID)
        default:
            break
        }
        if accounts.first(where: { $0.id == agent.account })?.blocked != nil {
            return Status(kind: .stopped, words: "Its AI account needs attention", session: nil)
        }
        // Never "Ready" before the core has said so.
        guard now != nil else { return Status(kind: .unknown, words: "Not known yet", session: nil) }
        return Status(kind: .ready, words: "Ready", session: nil)
    }

    /// The accounts in one line, and whether all of them work.
    public static func accountsLine(_ accounts: [ModelAccount], mainName: String) -> (words: String, isFine: Bool) {
        let count = accounts.count
        guard count > 0 else { return ("No AI accounts yet. \(mainName) uses the model in Settings.", false) }
        let trouble: [String] = accounts.compactMap { account in
            if let blocked = account.blocked { return "\(account.name): \(blocked)" }
            if let until = account.limitedUntil {
                return "\(account.name) is at its limit until \(Fmt.time(Date(timeIntervalSince1970: TimeInterval(until))))."
            }
            return account.trouble.map { "\(account.name) \($0)." }
        }
        let connected = "\(count) AI \(count == 1 ? "account" : "accounts") connected."
        if let first = trouble.first {
            return ("\(connected) \(first)\(trouble.count > 1 ? " And \(trouble.count - 1) more." : "")", false)
        }
        return ("\(connected) \(count == 1 ? "It works." : count == 2 ? "Both work." : "All work.")", true)
    }
}
