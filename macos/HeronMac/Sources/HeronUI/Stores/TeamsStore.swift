import Foundation
import Observation
import HeronCore

/// The Agents screen's teams and model accounts: who can join a team, which role each bot gets and why,
/// and adding, signing in to, checking and removing accounts.
@MainActor
@Observable
public final class TeamsStore {
    public struct Candidate: Identifiable, Equatable {
        public var pick: TeamPick
        public var name: String
        public var note: String
        public var blocked: String?
        public var id: TeamPick { pick }
    }

    public let client: any CoreClientProtocol
    public private(set) var teams: [TeamInfo] = []
    public private(set) var accounts = ModelAccounts()
    public private(set) var loadError: String?

    // A new team
    public var goal = ""
    public private(set) var picks: [TeamPick] = []
    public private(set) var plan: TeamPlan?
    public var roles: TeamRoles?
    /// The next team gets a copy of a project to work in.
    public var startsInCopy = false
    /// The project it copies. Nil is Heron's working folder.
    public var copyFolder: URL?
    public private(set) var teamError: String?
    public private(set) var isStarting = false
    @ObservationIgnored private var picksChosen = false
    /// The roles shown with a pick, kept while the same bots are ticked in the same order.
    @ObservationIgnored private var wanted: (picks: [TeamPick], roles: TeamRoles)?

    // A new account
    /// `cli:<id>`, `key:<preset id>` or `key:other`.
    public var draftKind = "" { didSet { if draftKind != oldValue { draftKindChanged() } } }
    public var draftName = ""
    public var draftModel = ""
    public var draftKey = ""
    public var draftURL = ""
    public var draftSeparateLogin = false
    public private(set) var accountError: String?

    // An API key alone
    /// A preset's id.
    public var keyProvider = "" {
        didSet {
            guard keyProvider != oldValue else { return }
            keyModel = ""
            keyChanged()
        }
    }
    public var key = "" {
        didSet {
            guard key != oldValue else { return }
            let typed = key.trimmingCharacters(in: .whitespacesAndNewlines)
            if let owner = accounts.presets.first(where: { ($0.keyStarts ?? []).contains { typed.hasPrefix($0) } }) { keyProvider = owner.id }
            keyChanged()
        }
    }
    /// The models of the key being typed.
    public let keyMenu: ModelMenuStore
    /// Empty: Heron picks a good one.
    public var keyModel = ""
    public private(set) var isConnectingKey = false
    public private(set) var keyNote: String?
    public private(set) var keyError: String?

    /// One line under an account: the last check, sign-in or skill check.
    public private(set) var notes: [String: String] = [:]
    public private(set) var busyAccounts: Set<String> = []
    /// The open sign-in, with the page and the code to show.
    public private(set) var signIn: ModelSignIn?
    public var signInCode = ""
    /// The models for the account being added.
    public let draftMenu: ModelMenuStore

    public init(client: any CoreClientProtocol) {
        self.client = client
        keyMenu = ModelMenuStore(client: client)
        draftMenu = ModelMenuStore(client: client)
    }

    public func load() async {
        do {
            accounts = try await client.modelAccounts()
            teams = try await client.teamList()
            loadError = nil
        } catch {
            if !calledOff(error) { loadError = describe(error) }
        }
        if draftKind.isEmpty, let first = accounts.clis.first { draftKind = "cli:" + first.id }
        if keyProvider.isEmpty, let first = keyPresets.first { keyProvider = first.id }
    }

    // MARK: A new team

    public func candidates(agents: [NamedAgent], heronModel: String) -> [Candidate] {
        let mainName = agents.first(where: \.isDefault)?.name ?? FirstRunStore.defaultBotName
        let named = agents.filter { !$0.isDefault }.map { agent in
            let account = accounts.accounts.first { $0.id == agent.account }
            let model = agent.model ?? account?.model ?? ""
            let provider = account?.name ?? "\(mainName)'s provider"
            return Candidate(pick: .agent(agent.id), name: agent.name,
                             note: "\(model.isEmpty ? "its default model" : model) · \(provider)", blocked: account?.blocked)
        }
        let own = accounts.accounts.map {
            Candidate(pick: .account($0.id), name: $0.name, note: "\($0.model.isEmpty ? "its default model" : $0.model) · \($0.providerName)", blocked: $0.blocked)
        }
        return named + [Candidate(pick: .heron, name: "\(mainName)'s model", note: heronModel, blocked: nil)] + own
    }

    /// Keeps the picks among who is there now. The first time, it picks the owner's model accounts.
    public func keepPicks(among candidates: [Candidate]) async {
        let usable = candidates.filter { $0.blocked == nil }.map(\.pick)
        if !picksChosen {
            picks = Array(usable.filter { if case .account = $0 { true } else { false } }.prefix(4))
        } else {
            picks = picks.filter(usable.contains)
        }
        await replan()
    }

    public func setPicked(_ pick: TeamPick, _ on: Bool) async {
        picksChosen = true
        picks.removeAll { $0 == pick }
        if on { picks.append(pick) }
        await replan()
    }

    /// Ticks these bots, with the roles they were shown with.
    public func use(_ chosen: [TeamPick], roles shown: TeamRoles?) async {
        picksChosen = true
        picks = chosen
        wanted = shown.map { (picks: chosen, roles: $0) }
        await replan()
    }

    public var canStart: Bool {
        (2...4).contains(picks.count) && !goal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !isStarting
    }

    private func replan() async {
        let asked = picks
        plan = nil
        roles = nil
        teamError = nil
        guard (2...4).contains(asked.count) else { return }
        do {
            let answer = try await client.planTeam(asked)
            guard asked == picks else { return }
            plan = answer
            if let wanted, wanted.picks == asked { roles = wanted.roles } else { roles = answer.roles }
        } catch {
            if asked == picks { teamError = describe(error) }
        }
    }

    /// Starts the team and returns its chat.
    public func start() async -> String? {
        guard canStart else { return nil }
        isStarting = true
        defer { isStarting = false }
        do {
            let id = try await client.startTeam(goal: goal.trimmingCharacters(in: .whitespacesAndNewlines), picks: picks, roles: roles,
                                                copy: startsInCopy ? TeamCopy(folder: copyFolder?.path) : nil)
            goal = ""
            startsInCopy = false
            teamError = nil
            return id
        } catch {
            teamError = describe(error)
            return nil
        }
    }

    // MARK: Accounts

    /// Whose models a bot on this account can use. Empty is the provider in Settings.
    public func question(for account: String) -> ModelQuestion? {
        guard !account.isEmpty else { return .settings }
        guard let found = accounts.accounts.first(where: { $0.id == account }) else { return nil }
        return found.cli ? .known(accounts.clis.first { $0.id == found.provider }?.models ?? []) : .account(account)
    }

    public var draftCLI: ModelAccounts.CLI? { accounts.clis.first { "cli:" + $0.id == draftKind } }
    public var draftPreset: ModelAccounts.Preset? { accounts.presets.first { "key:" + $0.id == draftKind } }
    /// A provider on this Mac, or one Heron has no preset for, needs its address.
    public var draftNeedsURL: Bool { draftCLI == nil && (draftPreset?.keyPage.isEmpty ?? true) }

    private func draftKindChanged() {
        draftURL = draftPreset?.baseUrl ?? ""
        draftModel = ""
        draftSeparateLogin = false
        accountError = nil
    }

    /// Whose models the form lists. Nil until there is a key, or an address where one is needed.
    public var draftQuestion: ModelQuestion? {
        if let cli = draftCLI { return .known(cli.models) }
        let key = draftKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let address = draftURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !address.isEmpty, draftNeedsURL || !key.isEmpty else { return nil }
        return .key(provider: draftPreset?.provider ?? "http", baseURL: address, key: key)
    }

    public func addAccount() async {
        let typed = draftName.trimmingCharacters(in: .whitespacesAndNewlines)
        let model = draftModel.trimmingCharacters(in: .whitespacesAndNewlines)
        let draft: ModelAccountDraft
        if let cli = draftCLI {
            draft = ModelAccountDraft(name: typed.isEmpty ? cli.name : typed, provider: cli.id, model: model, separateLogin: draftSeparateLogin)
        } else {
            draft = ModelAccountDraft(name: typed.isEmpty ? (draftPreset?.name ?? "") : typed, provider: draftPreset?.provider ?? "http", model: model,
                                      baseURL: draftURL.trimmingCharacters(in: .whitespacesAndNewlines), key: draftKey)
        }
        do {
            _ = try await client.teams(.addAccount(draft))
            draftName = ""
            draftModel = ""
            draftKey = ""
            accountError = nil
            await load()
        } catch {
            accountError = describe(error)
        }
    }

    /// What the main agent answers with, as shown. Set ahead of the core's answer, and put back if it says no.
    func setMain(_ main: MainAI?) { accounts.main = main }

    /// Subscription apps on this Mac that are not accounts yet.
    public var foundCLIs: [ModelAccounts.CLI] {
        accounts.clis.filter { cli in cli.installed && !accounts.accounts.contains { $0.cli && $0.provider == cli.id } }
    }

    /// "Claude Code (subscription)" is "Claude Code".
    public static func shortName(_ cli: ModelAccounts.CLI) -> String {
        cli.name.components(separatedBy: " (").first ?? cli.name
    }

    public func connect(_ cli: ModelAccounts.CLI) async {
        do {
            _ = try await client.teams(.addAccount(ModelAccountDraft(name: Self.shortName(cli), provider: cli.id, model: "")))
            accountError = nil
            await load()
        } catch {
            accountError = describe(error)
        }
    }

    /// The providers a key can be from.
    public var keyPresets: [ModelAccounts.Preset] { accounts.presets.filter { !$0.keyPage.isEmpty } }

    private func keyChanged() {
        keyError = nil
        keyNote = nil
    }

    /// A key that names its provider is sent there for its models at once. Any other waits until the owner asks.
    public var keyLoadsModels: Bool { names(key, accounts.presets.first { $0.id == keyProvider }) }
    public var draftLoadsModels: Bool { draftCLI != nil || !draftNeedsURL && names(draftKey, draftPreset) }

    private func names(_ key: String, _ preset: ModelAccounts.Preset?) -> Bool {
        let typed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        return (preset?.keyStarts ?? []).contains { typed.hasPrefix($0) }
    }

    public var keyQuestion: ModelQuestion? {
        let typed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !typed.isEmpty, let preset = keyPresets.first(where: { $0.id == keyProvider }) else { return nil }
        return .key(provider: preset.provider, baseURL: preset.baseUrl, key: typed)
    }

    /// Returns true when Heron itself uses the new account from now on.
    @discardableResult
    public func connectKey() async -> Bool {
        guard !isConnectingKey else { return false }
        isConnectingKey = true
        defer { isConnectingKey = false }
        keyError = nil
        keyNote = nil
        do {
            let answer = try await client.connectModelKey(key, provider: keyProvider, model: keyModel)
            guard let account = answer.account else {
                keyMenu.put(answer.models)
                keyModel = answer.models.first ?? ""
                if answer.models.isEmpty { keyError = "This key opens no models." } else { keyNote = "Choose a model, then connect." }
                return false
            }
            key = ""
            keyModel = ""
            keyNote = "\(account.name) works, with \(account.model)." + (answer.main ? " Heron uses it from now on." : "")
            await load()
            return answer.main
        } catch {
            keyError = describe(error)
            return false
        }
    }

    public func removeAccount(_ account: ModelAccount) async {
        await work(on: account.id) {
            _ = try await self.client.teams(.removeAccount(account.id))
            await self.load()
            return nil
        }
    }

    public func check(_ account: ModelAccount) async {
        await work(on: account.id) { try await self.client.checkModelAccount(id: account.id).sentence }
    }

    /// Asks the model Heron's eight short questions and waits for the marks.
    public func testSkills(_ account: ModelAccount) async {
        notes[account.id] = "Asking eight short questions…"
        await work(on: account.id) {
            var state = try await self.client.startSkillCheck(account: account.id)
            while state.running {
                try await Task.sleep(for: .seconds(2))
                state = try await self.client.skillCheck(account: account.id)
            }
            if let error = state.error { throw CoreError.failed(error) }
            await self.replan()
            return state.sentence
        }
    }

    /// Runs the provider's own sign-in and follows it until it ends.
    public func signIn(to account: ModelAccount, method: ModelAccounts.SignInMethod) async {
        signInCode = ""
        await work(on: account.id) {
            defer { self.signIn = nil }
            var state = try await self.client.startModelSignIn(account: account.id, method: method.id)
            while !state.isOver {
                if self.signIn != state { self.signIn = state }
                try await Task.sleep(for: .seconds(1))
                do { state = try await self.client.modelSignIn(account: account.id) } catch CoreError.notFound {
                    return "The sign-in was cancelled."
                }
            }
            if state.phase == "failed" { throw CoreError.failed(state.error ?? "The sign-in did not finish.") }
            return "Signed in."
        }
    }

    public func sendSignInCode() async {
        guard let account = signIn?.account else { return }
        do {
            _ = try await client.teams(.signInCode(account, signInCode.trimmingCharacters(in: .whitespacesAndNewlines)))
            signInCode = ""
        } catch {
            notes[account] = describe(error)
        }
    }

    public func cancelSignIn() async {
        guard let account = signIn?.account else { return }
        _ = try? await client.teams(.cancelSignIn(account))
    }

    /// One thing at a time for each account. What it returns, or why it failed, shows under the account.
    private func work(on account: String, _ body: @MainActor () async throws -> String?) async {
        guard busyAccounts.insert(account).inserted else { return }
        defer { busyAccounts.remove(account) }
        do { notes[account] = try await body() } catch { notes[account] = describe(error) }
    }
}
