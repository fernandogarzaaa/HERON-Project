import Foundation

/// What the Agents page asks of the core: who should do a piece of work, filling in and changing an agent,
/// what an agent did lately, and the ones put away.
public enum AgentDeskRequest: Sendable, Equatable {
    /// Who the main agent would give these words to. Starts nothing.
    case pick(goal: String)
    /// Turns the owner's words into a new agent. Saves nothing.
    case draft(words: String)
    /// What the owner's words would change about an agent. Saves nothing.
    case suggest(agent: String, words: String)
    /// Saves only the fields that are set.
    case change(agent: String, AgentChange)
    case recent(agent: String)
    case archived
    case restore(String)
    case deleteArchived(String)

    var wire: (method: String, path: String, body: IntelligenceJSON?) {
        func segment(_ id: String) -> String { id.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "" }
        switch self {
        case .pick(let goal): return ("POST", "/agent-picks", .object(["goal": .string(goal)]))
        case .draft(let words): return ("POST", "/agent-drafts", .object(["words": .string(words)]))
        case let .suggest(agent, words): return ("POST", "/agents/" + segment(agent) + "/suggest", .object(["words": .string(words)]))
        case let .change(agent, change): return ("POST", "/agents/" + segment(agent), change.json)
        case .recent(let agent): return ("GET", "/agents/" + segment(agent) + "/recent", nil)
        case .archived: return ("GET", "/archived-agents", nil)
        case .restore(let id): return ("POST", "/archived-agents/" + segment(id) + "/restore", .object([:]))
        case .deleteArchived(let id): return ("DELETE", "/archived-agents/" + segment(id), nil)
        }
    }

    /// A model may need a while to answer.
    var timeout: TimeInterval? {
        switch self {
        case .draft, .suggest: return 180
        default: return nil
        }
    }
}

/// A change to a named agent. A field that is nil stays as it is. An empty model or account clears it.
public struct AgentChange: Sendable, Equatable {
    public var name: String?
    public var identity: AgentIdentity?
    public var instructions: String?
    public var modeCeiling: PermissionMode?
    public var look: AgentLook?
    public var voice: AgentVoice?
    public var model: String?
    public var account: String?

    public init(name: String? = nil, identity: AgentIdentity? = nil, instructions: String? = nil, modeCeiling: PermissionMode? = nil,
                look: AgentLook? = nil, voice: AgentVoice? = nil, model: String? = nil, account: String? = nil) {
        self.name = name
        self.identity = identity
        self.instructions = instructions
        self.modeCeiling = modeCeiling
        self.look = look
        self.voice = voice
        self.model = model
        self.account = account
    }

    var json: IntelligenceJSON {
        var fields: [String: IntelligenceJSON] = [:]
        if let name { fields["name"] = .string(name) }
        if let identity {
            fields["identity"] = .object(["title": .string(identity.title), "personality": .string(identity.personality),
                                          "expertise": .array(identity.expertise.map(IntelligenceJSON.string))])
        }
        if let instructions { fields["instructions"] = .string(instructions) }
        if let modeCeiling { fields["mode_ceiling"] = .string(modeCeiling.rawValue) }
        if let look { fields["look"] = look.json }
        if let voice {
            fields["voice_engine"] = .string(voice.engine)
            fields["voice_id"] = .string(voice.voiceID)
        }
        if let model { fields["model"] = .string(model) }
        if let account { fields["account"] = .string(account) }
        return .object(fields)
    }
}

/// `POST /api/agent-picks`: the main agent, one agent, or a team with its roles.
public struct AgentPick: Sendable, Equatable, Decodable {
    public enum Kind: String, Sendable, Decodable { case main, agent, team }
    public struct Member: Sendable, Equatable, Decodable {
        public var agent: String?
        public var account: String?

        public init(agent: String? = nil, account: String? = nil) {
            self.agent = agent
            self.account = account
        }

        public var pick: TeamPick {
            if let agent { return .agent(agent) }
            return account.map { TeamPick.account($0) } ?? .heron
        }
    }

    public var kind: Kind
    public var members: [Member]
    public var names: [String]
    public var roles: TeamRoles?
    /// Who does what, in one line.
    public var line: String

    public init(kind: Kind, members: [Member] = [], names: [String] = [], roles: TeamRoles? = nil, line: String) {
        self.kind = kind
        self.members = members
        self.names = names
        self.roles = roles
        self.line = line
    }
}

/// `POST /api/agent-drafts`: a new agent filled in from the owner's words. Nothing is saved yet.
public struct AgentDraft: Sendable, Equatable, Decodable {
    public var name: String
    public var identity: AgentIdentity
    public var look: AgentLook?
    public var instructions: String
    public var modeCeiling: String
    public var starter: String?
    public var note: String?
}

/// `POST /api/agents/{id}/suggest`: what would change, and a line about it.
public struct AgentSuggestion: Sendable, Equatable, Decodable {
    public var change: AgentChange
    public var note: String

    public init(change: AgentChange, note: String = "") {
        self.change = change
        self.note = note
    }

    private enum Key: String, CodingKey { case change, note }
    private struct Wire: Decodable {
        var name: String?
        var identity: AgentIdentity?
        var instructions: String?
        var modeCeiling: String?
        var look: AgentLook?
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        let wire = try c.decode(Wire.self, forKey: .change)
        change = AgentChange(name: wire.name, identity: wire.identity, instructions: wire.instructions,
                             modeCeiling: wire.modeCeiling.flatMap(PermissionMode.init(rawValue:)), look: wire.look)
        note = try c.decodeIfPresent(String.self, forKey: .note) ?? ""
    }
}

/// One conversation an agent led, from `GET /api/agents/{id}/recent`.
public struct AgentRecent: Sendable, Equatable, Identifiable, Decodable {
    public var id: String
    public var title: String
    /// Seconds since 1970.
    public var at: Int
    public var busy: Bool
}

/// An agent that was put away, from `GET /api/archived-agents`.
public struct ArchivedAgent: Sendable, Equatable, Identifiable, Decodable {
    public var id: String
    public var name: String
    public var title: String
    public var look: AgentLook?
    public var at: Int
}

private struct RecentAnswer: Decodable { var sessions: [AgentRecent] }
private struct ArchivedAnswer: Decodable { var agents: [ArchivedAgent] }

public extension CoreClientProtocol {
    private func desk<T: Decodable>(_ request: AgentDeskRequest, as type: T.Type) async throws -> T {
        try CoreWire.decoder().decode(type, from: try await agentDesk(request))
    }

    func agentPick(goal: String) async throws -> AgentPick { try await desk(.pick(goal: goal), as: AgentPick.self) }
    func draftAgent(words: String) async throws -> AgentDraft { try await desk(.draft(words: words), as: AgentDraft.self) }
    func suggestChange(agent: String, words: String) async throws -> AgentSuggestion {
        try await desk(.suggest(agent: agent, words: words), as: AgentSuggestion.self)
    }
    func changeAgent(id: String, _ change: AgentChange) async throws -> NamedAgent {
        try CoreWire.agent(try await agentDesk(.change(agent: id, change)))
    }
    func recentWork(agent: String) async throws -> [AgentRecent] { try await desk(.recent(agent: agent), as: RecentAnswer.self).sessions }
    func archivedAgents() async throws -> [ArchivedAgent] { try await desk(.archived, as: ArchivedAnswer.self).agents }
    func restoreAgent(id: String) async throws { _ = try await agentDesk(.restore(id)) }
    func deleteArchivedAgent(id: String) async throws { _ = try await agentDesk(.deleteArchived(id)) }
}
