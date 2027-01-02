import Foundation

/// Bot teams and the model accounts they run on: the routes under `/api/teams` and `/api/accounts`.
public enum TeamRequest: Sendable, Equatable {
    case teams, team(String)
    case plan([TeamPick])
    case start(goal: String, [TeamPick], TeamRoles?, copy: TeamCopy? = nil)
    /// One step: a key makes a working account. An empty model lets Heron pick one.
    case connectKey(String, provider: String, model: String)
    /// The models on offer at an address. An empty key means the one saved for it; an empty address, the model in Settings.
    case offeredModels(provider: String, baseURL: String, key: String)
    /// The apps for models on this Mac (Ollama, LM Studio), and making Heron itself use one of their models.
    case localModels, useLocalModel(app: String, model: String)
    case accounts, addAccount(ModelAccountDraft), removeAccount(String), checkAccount(String)
    case signIn(String, method: String), signInStatus(String), signInCode(String, String), cancelSignIn(String)
    /// The same for a provider in Settings, which needs no account. The core starts it only where nobody is signed in.
    case providerSignIn(String), providerSignInStatus(String), providerSignInCode(String, String), cancelProviderSignIn(String)
    case startSkillCheck(String), skillCheck(String)
    /// Which account and model the main agent answers with. An empty account keeps the provider; an empty model takes the account's own.
    case chooseMain(account: String, model: String)
    case opinion(OpinionRequest)

    /// A large model on this Mac takes minutes to load before its first answer.
    var timeout: TimeInterval? { if case .useLocalModel = self { 600 } else { nil } }

    var wire: (method: String, path: String, body: IntelligenceJSON?) {
        func account(_ id: String, _ rest: String = "") -> String {
            "/accounts/" + (id.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "") + rest
        }
        func provider(_ id: String, _ rest: String = "") -> String {
            "/providers/" + (id.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-"))) ?? "") + "/login" + rest
        }
        func team(_ id: String) -> String { "/teams/" + (id.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "") }
        let nothing = IntelligenceJSON.object([:])
        switch self {
        case .teams: return ("GET", "/teams", nil)
        case .team(let id): return ("GET", team(id), nil)
        case .plan(let picks): return ("POST", "/teams/plan", .object(["members": .array(picks.map(\.json))]))
        case let .start(goal, picks, roles, copy):
            var body: [String: IntelligenceJSON] = ["goal": .string(goal), "members": .array(picks.map(\.json))]
            if let roles { body["roles"] = roles.json }
            if let copy {
                body["copy"] = .bool(true)
                if let folder = copy.folder { body["folder"] = .string(folder) }
            }
            return ("POST", "/teams", .object(body))
        case .accounts: return ("GET", "/accounts", nil)
        case .addAccount(let draft): return ("POST", "/accounts", draft.json)
        case let .connectKey(key, provider, model):
            return ("POST", "/accounts/key", .object(["key": .string(key), "provider": .string(provider), "model": .string(model)]))
        case let .offeredModels(provider, baseURL, key):
            return ("POST", "/accounts/models", .object(["provider": .string(provider), "base_url": .string(baseURL), "key": .string(key)]))
        case .localModels: return ("GET", "/accounts/local", nil)
        case let .useLocalModel(app, model): return ("POST", "/accounts/local", .object(["id": .string(app), "model": .string(model)]))
        case .removeAccount(let id): return ("DELETE", account(id), nil)
        case .checkAccount(let id): return ("POST", account(id, "/check"), nothing)
        case let .signIn(id, method): return ("POST", account(id, "/login"), .object(["method": .string(method)]))
        case .signInStatus(let id): return ("GET", account(id, "/login"), nil)
        case let .signInCode(id, code): return ("POST", account(id, "/login/code"), .object(["code": .string(code)]))
        case .cancelSignIn(let id): return ("DELETE", account(id, "/login"), nil)
        case .providerSignIn(let id): return ("POST", provider(id), nothing)
        case .providerSignInStatus(let id): return ("GET", provider(id), nil)
        case let .providerSignInCode(id, code): return ("POST", provider(id, "/code"), .object(["code": .string(code)]))
        case .cancelProviderSignIn(let id): return ("DELETE", provider(id), nil)
        case .startSkillCheck(let id): return ("POST", account(id, "/skill-check"), nothing)
        case .skillCheck(let id): return ("GET", account(id, "/skill-check"), nil)
        case let .chooseMain(account, model):
            return ("POST", "/accounts/main", .object(["account": .string(account), "model": .string(model)]))
        case .opinion(let request): return request.wire
        }
    }
}

/// A team that works in its own copy of a project, which stays as it is until the owner brings the changes in.
public struct TeamCopy: Sendable, Equatable {
    /// A folder in the git project. Nil is Heron's working folder.
    public var folder: String?

    public init(folder: String? = nil) { self.folder = folder }
}

/// Who the owner puts on a team: a named agent, or a model account on its own.
public enum TeamPick: Sendable, Hashable {
    case agent(String), account(String)
    /// The model Heron is set to.
    public static let heron = TeamPick.account("settings")

    var json: IntelligenceJSON {
        switch self {
        case .agent(let id): .object(["agent": .string(id)])
        case .account(let id): .object(["account": .string(id)])
        }
    }
}

public enum TeamRole: String, Sendable, CaseIterable, Decodable {
    case lead, builder, reviewer, researcher

    public var title: String { rawValue.prefix(1).uppercased() + rawValue.dropFirst() }
    public var sentence: String {
        switch self {
        case .lead: "Plans the work and gives the final answer"
        case .builder: "Makes the changes"
        case .reviewer: "Checks what the builder made"
        case .researcher: "Finds things out"
        }
    }
    /// The skill the core scores a bot on for this role.
    public var skill: String {
        switch self {
        case .lead: "planning"
        case .builder: "building"
        case .reviewer: "reviewing"
        case .researcher: "researching"
        }
    }
}

/// Which bot has each role, as positions in the list of picks.
public struct TeamRoles: Sendable, Equatable, Decodable {
    public var lead: Int
    public var builder: Int
    public var reviewer: Int
    public var researcher: Int

    public init(lead: Int, builder: Int, reviewer: Int, researcher: Int) {
        self.lead = lead
        self.builder = builder
        self.reviewer = reviewer
        self.researcher = researcher
    }

    public subscript(role: TeamRole) -> Int {
        get {
            switch role {
            case .lead: lead
            case .builder: builder
            case .reviewer: reviewer
            case .researcher: researcher
            }
        }
        set {
            switch role {
            case .lead: lead = newValue
            case .builder: builder = newValue
            case .reviewer: reviewer = newValue
            case .researcher: researcher = newValue
            }
        }
    }

    var json: IntelligenceJSON {
        .object(["lead": .number(Double(lead)), "builder": .number(Double(builder)),
                 "reviewer": .number(Double(reviewer)), "researcher": .number(Double(researcher))])
    }
}

/// What Heron knows of each picked bot, and the roles it would give them.
public struct TeamPlan: Sendable, Equatable, Decodable {
    public struct Evidence: Sendable, Equatable, Decodable {
        public var test: String
        public var score: Double
        /// Where the score was published. Empty for Heron's own check.
        public var source: String
        /// The model that was measured, when it is not the one in use.
        public var standsIn: String?
    }
    public struct Strength: Sendable, Equatable, Decodable {
        public var skill: String
        public var evidence: [Evidence]
    }
    public struct Bot: Sendable, Equatable, Decodable {
        public var name: String
        public var model: String
        public var strengths: [Strength]
    }
    public var members: [Bot]
    /// nil when the picks can't make a team (fewer than two, or more than four).
    public var roles: TeamRoles?
    /// The day the published scores were read.
    public var benchmarksRead: String

    /// Why the bot at `position` suits `role`, in one line.
    public func reason(for role: TeamRole, at position: Int) -> String {
        guard members.indices.contains(position),
              let strength = members[position].strengths.first(where: { $0.skill == role.skill }), !strength.evidence.isEmpty else {
            return "No published score for this model. Test its skills below to learn more."
        }
        return strength.evidence.map { e in
            let score = e.score == e.score.rounded() ? String(Int(e.score)) : String(e.score)
            return "\(score) on \(e.test)" + (e.standsIn.map { " (the score of \($0), the model before it)" } ?? "")
        }.joined(separator: ", ")
    }
}

/// One team: its chat, its bots and its tasks.
public struct TeamInfo: Sendable, Equatable, Decodable, Identifiable {
    public struct Member: Sendable, Equatable, Decodable, Identifiable {
        public var name: String
        public var roles: [TeamRole]
        public var model: String
        public var accountName: String
        /// Another account stands in while its own is at its limit.
        public var standingIn: Bool
        public var id: String { name }

        public init(name: String, roles: [TeamRole], model: String, accountName: String, standingIn: Bool = false) {
            self.name = name
            self.roles = roles
            self.model = model
            self.accountName = accountName
            self.standingIn = standingIn
        }

        /// "lead and builder · gpt-6.3-astra"
        public var line: String {
            roles.map(\.rawValue).joined(separator: " and ") + " · " + (model.isEmpty ? accountName : model) + (standingIn ? " (standing in)" : "")
        }
    }
    public struct Item: Sendable, Equatable, Decodable, Identifiable {
        public var id: Int
        public var title: String
        public var owner: String
        /// `open`, `review`, `done` or `dropped`.
        public var state: String
    }

    public var sessionId: String
    public var title: String?
    /// `working`, `waiting`, `done` or `stopped`.
    public var status: String
    public var busy: Bool
    /// Whose turn it is, as a position in `members`, while the team works.
    public var turn: Int?
    /// What that turn has said so far, up to the event `seq`.
    public var turnText: String?
    public var seq: Int?
    public var members: [Member]
    public var tasks: [Item]
    public var id: String { sessionId }

    public var statusTitle: String {
        switch status {
        case "working": "Working"
        case "waiting": "Waiting for you"
        case "done": "Finished"
        default: "Stopped"
        }
    }
    public var openTasks: Int { tasks.filter { $0.state == "open" || $0.state == "review" }.count }
}

/// A subscription login or an API key that a bot can run on.
public struct ModelAccount: Sendable, Equatable, Decodable, Identifiable {
    public var id: String
    public var name: String
    public var provider: String
    public var providerName: String
    public var model: String
    public var hasKey: Bool
    /// It runs through a provider's own command-line app.
    public var cli: Bool
    /// Why it can't be used now.
    public var blocked: String?
    /// It has reached its limit until then, in seconds since 1970.
    public var limitedUntil: Int?
    /// What keeps it from answering now, to follow its name: "did not accept its key". nil when nothing does.
    public var trouble: String?
}

/// Everything the Agents screen needs to add an account.
public struct ModelAccounts: Sendable, Equatable, Decodable {
    public struct Preset: Sendable, Equatable, Decodable, Identifiable {
        public var id: String
        public var name: String
        public var provider: String
        public var baseUrl: String
        /// Where the owner makes a key. Empty when none is needed.
        public var keyPage: String
        /// How this provider's keys begin, where that names it for certain. nil from an older core.
        public var keyStarts: [String]?
    }
    public struct SignInMethod: Sendable, Equatable, Decodable, Identifiable {
        public var id: String
        public var label: String
    }
    public struct CLI: Sendable, Equatable, Decodable, Identifiable {
        public var id: String
        public var name: String
        public var installed: Bool
        /// A second account of the same provider can have a login of its own.
        public var separateLogin: Bool
        public var signIn: [SignInMethod]
        public var models: [String]
    }
    public var accounts: [ModelAccount]
    public var presets: [Preset]
    public var clis: [CLI]
    /// What the main agent answers with. nil from an older core.
    public var main: MainAI?

    public init(accounts: [ModelAccount] = [], presets: [Preset] = [], clis: [CLI] = [], main: MainAI? = nil) {
        self.accounts = accounts
        self.presets = presets
        self.clis = clis
        self.main = main
    }
}

/// The provider and model in Settings, and the account that is, when it is one of them.
public struct MainAI: Sendable, Equatable, Decodable {
    public var account: String?
    public var name: String
    public var model: String

    public init(account: String? = nil, name: String = "", model: String = "") {
        self.account = account
        self.name = name
        self.model = model
    }
}

public struct ModelAccountDraft: Sendable, Equatable {
    public var name: String
    public var provider: String
    public var model: String
    public var baseURL: String
    public var separateLogin: Bool
    /// Written once. The core keeps it in the Keychain and never sends it back.
    public var key: String

    public init(name: String, provider: String, model: String, baseURL: String = "", separateLogin: Bool = false, key: String = "") {
        self.name = name
        self.provider = provider
        self.model = model
        self.baseURL = baseURL
        self.separateLogin = separateLogin
        self.key = key
    }

    var json: IntelligenceJSON {
        var fields: [String: IntelligenceJSON] = ["name": .string(name), "provider": .string(provider), "model": .string(model),
                                                  "base_url": .string(baseURL), "separate_login": .bool(separateLogin)]
        if !key.isEmpty { fields["key"] = .string(key) }
        return .object(fields)
    }
}

/// What came of a key.
public struct ConnectedKey: Sendable, Equatable, Decodable {
    /// The account, which has answered once. nil when the owner has to choose one of `models` first.
    public var account: ModelAccount?
    public var models: [String]
    /// Heron had no model before and uses this one now.
    public var main: Bool
}

/// An app that runs AI models on this Mac.
public struct LocalModelApp: Sendable, Equatable, Decodable, Identifiable {
    /// `ollama` or `lmstudio`.
    public var id: String
    public var name: String
    public var running: Bool
    /// The models that can do Heron's work.
    public var models: [String]
    /// It has models, but none that can use tools.
    public var noTools: Bool
    /// The one Heron itself uses now.
    public var inUse: String?
}

/// What came of using a model on this Mac. It has answered once.
public struct LocalModelStart: Sendable, Equatable, Decodable {
    public var account: ModelAccount
    /// What the owner can do for better answers, if anything.
    public var note: String?
}

private struct LocalModelApps: Decodable { var servers: [LocalModelApp] }

public extension CoreClientProtocol {
    func localModels() async throws -> [LocalModelApp] { try CoreWire.decode(LocalModelApps.self, try await teams(.localModels)).servers }
    func useLocalModel(app: String, model: String) async throws -> LocalModelStart {
        try CoreWire.decode(LocalModelStart.self, try await teams(.useLocalModel(app: app, model: model)))
    }
}

public struct ModelAccountCheck: Sendable, Equatable, Decodable {
    public var ready: Bool
    public var installed: Bool
    public var plan: String?
    public var models: [String]
    public var note: String?

    public var sentence: String {
        if ready { return plan.flatMap { $0.isEmpty ? nil : "Ready · \($0)." } ?? "Ready." }
        if let note, !note.isEmpty { return note }
        return installed ? "Not signed in yet." : "The provider's app is not installed."
    }
}

/// A sign-in that the provider's own command-line app runs. Heron shows its page and passes on the code.
public struct ModelSignIn: Sendable, Equatable, Decodable {
    public var account: String
    /// `starting`, `waiting`, `checking`, `done` or `failed`.
    public var phase: String
    public var url: String?
    /// The code to type into the page.
    public var code: String?
    /// The page gives a code to paste here.
    public var takesCode: Bool
    public var error: String?
    public var isOver: Bool { phase == "done" || phase == "failed" }
}

public struct SkillCheck: Sendable, Equatable, Decodable {
    public struct Result: Sendable, Equatable, Decodable { public var scores: [String: Double] }
    public var running: Bool
    public var error: String?
    public var last: Result?

    /// "building 90, planning 75 (out of 100)."
    public var sentence: String? {
        guard let last else { return nil }
        return last.scores.sorted { $0.key < $1.key }.map { "\($0.key) \(Int(($0.value * 100).rounded()))" }.joined(separator: ", ") + " (out of 100)."
    }
}

// At file level: Swift allows no types inside a protocol extension's methods.
private struct TeamListAnswer: Decodable { var teams: [TeamInfo] }
private struct OfferedModels: Decodable { var models: [String] }
private struct TeamStartAnswer: Decodable { var sessionId: String }

public extension CoreClientProtocol {
    private func teams<T: Decodable>(_ request: TeamRequest, as type: T.Type) async throws -> T {
        try CoreWire.decoder().decode(type, from: try await teams(request))
    }

    func teamList() async throws -> [TeamInfo] {
        try await teams(.teams, as: TeamListAnswer.self).teams
    }
    func team(id: String) async throws -> TeamInfo { try await teams(.team(id), as: TeamInfo.self) }
    func planTeam(_ picks: [TeamPick]) async throws -> TeamPlan { try await teams(.plan(picks), as: TeamPlan.self) }
    /// Returns the team chat's id. The run's events arrive on `events(since:)`.
    func startTeam(goal: String, picks: [TeamPick], roles: TeamRoles?, copy: TeamCopy? = nil) async throws -> String {
        try await teams(.start(goal: goal, picks, roles, copy: copy), as: TeamStartAnswer.self).sessionId
    }
    func modelAccounts() async throws -> ModelAccounts { try await teams(.accounts, as: ModelAccounts.self) }
    func connectModelKey(_ key: String, provider: String, model: String = "") async throws -> ConnectedKey {
        try await teams(.connectKey(key, provider: provider, model: model), as: ConnectedKey.self)
    }
    /// Asks the provider anew each time. The key goes to the core only, which never sends it back.
    func offeredModels(provider: String = "", baseURL: String = "", key: String = "") async throws -> [String] {
        try await teams(.offeredModels(provider: provider, baseURL: baseURL, key: key), as: OfferedModels.self).models
    }
    func checkModelAccount(id: String) async throws -> ModelAccountCheck { try await teams(.checkAccount(id), as: ModelAccountCheck.self) }
    func startModelSignIn(account: String, method: String) async throws -> ModelSignIn { try await teams(.signIn(account, method: method), as: ModelSignIn.self) }
    func modelSignIn(account: String) async throws -> ModelSignIn { try await teams(.signInStatus(account), as: ModelSignIn.self) }
    func startProviderSignIn(_ id: String) async throws -> ModelSignIn { try await teams(.providerSignIn(id), as: ModelSignIn.self) }
    func providerSignIn(_ id: String) async throws -> ModelSignIn { try await teams(.providerSignInStatus(id), as: ModelSignIn.self) }
    func chooseMainAI(account: String, model: String) async throws -> MainAI {
        try await teams(.chooseMain(account: account, model: model), as: MainAI.self)
    }
    func startSkillCheck(account: String) async throws -> SkillCheck { try await teams(.startSkillCheck(account), as: SkillCheck.self) }
    func skillCheck(account: String) async throws -> SkillCheck { try await teams(.skillCheck(account), as: SkillCheck.self) }
}
