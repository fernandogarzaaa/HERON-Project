import Foundation

/// The office: `GET /api/office`, and an agent's look, which is part of its record on `/api/agents`.
public enum OfficeRequest: Sendable, Equatable {
    case now
    /// Saves a look. nil puts back the agent's first one.
    case wear(agent: String, AgentLook?)

    var wire: (method: String, path: String, body: IntelligenceJSON?) {
        switch self {
        case .now: return ("GET", "/office", nil)
        case let .wear(agent, look):
            let id = agent.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
            return ("POST", "/agents/" + id, .object(["look": look?.json ?? .null]))
        }
    }
}

/// How an agent looks: one choice from each list. The lists are the core's (`src/looks.rs`).
public struct AgentLook: Sendable, Equatable, Hashable, Decodable {
    public var body = "heron"
    public var color = "slate"
    public var outfit = "clay"
    public var skin = "s2"
    public var hat = "none"
    public var glasses = "none"
    public var desk = "plant"

    public init() {}

    private enum Key: String, CodingKey { case body, color, outfit, skin, hat, glasses, desk }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        body = try c.decodeIfPresent(String.self, forKey: .body) ?? body
        color = try c.decodeIfPresent(String.self, forKey: .color) ?? color
        outfit = try c.decodeIfPresent(String.self, forKey: .outfit) ?? outfit
        skin = try c.decodeIfPresent(String.self, forKey: .skin) ?? skin
        hat = try c.decodeIfPresent(String.self, forKey: .hat) ?? hat
        glasses = try c.decodeIfPresent(String.self, forKey: .glasses) ?? glasses
        desk = try c.decodeIfPresent(String.self, forKey: .desk) ?? desk
    }

    var json: IntelligenceJSON {
        .object(["body": .string(body), "color": .string(color), "outfit": .string(outfit), "skin": .string(skin),
                 "hat": .string(hat), "glasses": .string(glasses), "desk": .string(desk)])
    }

    public static let bodies = ["heron", "robot", "cat", "person"]
    public static let colors = ["slate", "sky", "lagoon", "reed", "rose", "clay", "cream", "night"]
    public static let skins = ["s1", "s2", "s3", "s4", "s5"]
    public static let hats = ["none", "cap", "beanie", "headphones", "party", "flower", "tophat"]
    public static let glassesKinds = ["none", "round", "shades"]
    public static let desks = ["plant", "lamp", "mug", "books", "duck"]

    /// "Surprise me".
    public static func random() -> AgentLook {
        var look = AgentLook()
        look.body = bodies.randomElement() ?? look.body
        look.color = colors.randomElement() ?? look.color
        look.outfit = colors.filter { $0 != look.color }.randomElement() ?? look.outfit
        look.skin = skins.randomElement() ?? look.skin
        look.hat = hats.randomElement() ?? look.hat
        look.glasses = glassesKinds.randomElement() ?? look.glasses
        look.desk = desks.randomElement() ?? look.desk
        return look
    }
}

/// Who is in the office, and what each one is really doing.
public struct OfficeNow: Sendable, Equatable, Decodable {
    public enum State: String, Sendable, Decodable {
        case waiting, working, talking, thinking, listening, error, done, idle

        /// A state this app does not know yet shows as free.
        public init(from decoder: Decoder) throws {
            self = State(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .idle
        }
    }

    public struct Agent: Sendable, Equatable, Identifiable, Decodable {
        public var id: String
        public var name: String
        public var look: AgentLook
        /// A saved agent can be dressed. A bare model on a team can't.
        public var saved: Bool
        public var state: State
        public var sessionID: String?
        public var tool: String?
        public var detail: String?
        public var team: Bool
        public var outside: Bool
        /// Set while the agent speaks out loud or is being spoken to. It comes from `agent_voice`, not from the office answer.
        public var voice: AgentVoiceState?

        private enum CodingKeys: String, CodingKey { case id, name, look, saved, state, sessionID = "session_id", tool, detail, team, outside }

        public init(id: String, name: String, look: AgentLook = AgentLook(), saved: Bool = true, state: State = .idle, sessionID: String? = nil,
                    tool: String? = nil, detail: String? = nil, team: Bool = false, outside: Bool = false) {
            self.id = id
            self.name = name
            self.look = look
            self.saved = saved
            self.state = state
            self.sessionID = sessionID
            self.tool = tool
            self.detail = detail
            self.team = team
            self.outside = outside
        }
    }

    public struct Board: Sendable, Equatable, Decodable {
        public struct Item: Sendable, Equatable, Decodable {
            public var title: String
            public var owner: String
            public var state: String
            public init(title: String, owner: String, state: String) {
                self.title = title
                self.owner = owner
                self.state = state
            }
        }
        public var sessionID: String
        public var title: String
        public var tasks: [Item]
        private enum CodingKeys: String, CodingKey { case sessionID = "session_id", title, tasks }
        public init(sessionID: String, title: String, tasks: [Item]) {
            self.sessionID = sessionID
            self.title = title
            self.tasks = tasks
        }
    }

    public var agents: [Agent]
    public var board: Board?

    public init(agents: [Agent] = [], board: Board? = nil) {
        self.agents = agents
        self.board = board
    }

    /// The same office, with who is speaking out loud or being spoken to. Waiting for the owner still comes first.
    public func hearing(_ voices: [String: AgentVoiceState]) -> OfficeNow {
        guard !voices.isEmpty else { return self }
        var heard = self
        for i in heard.agents.indices where heard.agents[i].state != .waiting {
            guard let voice = voices[heard.agents[i].id], voice != .idle else { continue }
            heard.agents[i].voice = voice
            heard.agents[i].state = voice == .speaking ? .talking : .listening
        }
        return heard
    }
}
