import Foundation
// The looks and the characters. Whoever imports HeronCore has them too.
@_exported import HeronAvatar

/// The office (`GET /api/office`) and everyone's looks (`/api/looks`).
public enum OfficeRequest: Sendable, Equatable {
    case now
    case looks
    /// Asks the owner's model to turn words into a look, starting from the one being tried on, or from the saved one.
    /// Saves nothing.
    case describe(agent: String, words: String, from: AgentLook? = nil)
    /// Saves a look. nil puts back the agent's first one.
    case wear(agent: String, AgentLook?)
    /// The office as its owner arranged it.
    case room
    /// Saves how the office is arranged: a plan as JSON (`OfficePlanner.brief`).
    case arrange(plan: Data)
    /// Asks the owner's model to turn words into a change to the room `plan`. Saves nothing.
    case redecorate(words: String, plan: Data)

    var wire: (method: String, path: String, body: IntelligenceJSON?) {
        switch self {
        case .now: return ("GET", "/office", nil)
        case .looks: return ("GET", "/looks", nil)
        case let .describe(agent, words, base):
            var body: [String: IntelligenceJSON] = ["words": .string(words)]
            if let base { body["look"] = base.json }
            return ("POST", Self.path(agent) + "/describe", .object(body))
        case let .wear(agent, look): return ("POST", Self.path(agent), .object(["look": look?.json ?? .null]))
        case .room: return ("GET", "/office/room", nil)
        case let .arrange(plan): return ("POST", "/office/room", .object(["plan": Self.json(plan)]))
        case let .redecorate(words, plan): return ("POST", "/office/room/describe", .object(["words": .string(words), "plan": Self.json(plan)]))
        }
    }

    private static func json(_ data: Data) -> IntelligenceJSON { (try? JSONDecoder().decode(IntelligenceJSON.self, from: data)) ?? .null }

    private static func path(_ agent: String) -> String {
        "/looks/" + (agent.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "")
    }

    /// A model may need a while to answer.
    var timeout: TimeInterval? {
        switch self {
        case .describe, .redecorate: return 180
        default: return nil
        }
    }
}

extension AgentLook {
    var json: IntelligenceJSON {
        .object(["body": .string(body), "color": .string(color), "outfit": .string(outfit), "skin": .string(skin), "hair": .string(hair),
                 "hat": .string(hat), "glasses": .string(glasses), "face": .string(face), "wear": .string(wear), "mark": .string(mark),
                 "build": .string(build), "desk": .string(desk)])
    }
}

/// `GET /api/looks`: Heron first, then the saved agents. One of them alone is the answer to saving a look.
public struct AgentLooks: Sendable, Equatable, Decodable {
    public struct Row: Sendable, Equatable, Identifiable, Decodable {
        public var id: String
        public var name: String
        public var look: AgentLook

        public init(id: String, name: String, look: AgentLook) {
            self.id = id
            self.name = name
            self.look = look
        }
    }

    public var looks: [Row]
    public init(looks: [Row] = []) { self.looks = looks }
}

/// A look made from the owner's words. Nothing is saved yet.
public struct DescribedLook: Sendable, Equatable, Decodable {
    public var look: AgentLook
    /// What could not be drawn as asked, in words. Empty when everything could.
    public var note: String

    private enum CodingKeys: String, CodingKey { case look, note }

    public init(look: AgentLook, note: String = "") {
        self.look = look
        self.note = note
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        look = try c.decode(AgentLook.self, forKey: .look)
        note = try c.decodeIfPresent(String.self, forKey: .note) ?? ""
    }
}

/// `GET` and `POST /api/office/room`: how the office is arranged, for `OfficePlanner` to read.
public struct ArrangedOffice: Sendable, Decodable {
    public var plan: IntelligenceJSON
    public var data: Data { (try? JSONEncoder().encode(plan)) ?? Data("null".utf8) }
}

/// A change to the room made from the owner's words. Nothing is saved yet.
public struct DescribedRoom: Sendable, Decodable {
    /// For `OfficePlanner.apply`. null when there is nothing to change.
    public var change: IntelligenceJSON
    /// What could not be done as asked, in words. Empty when everything could.
    public var note: String

    private enum CodingKeys: String, CodingKey { case change, note }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        change = try c.decodeIfPresent(IntelligenceJSON.self, forKey: .change) ?? .null
        note = try c.decodeIfPresent(String.self, forKey: .note) ?? ""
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
        /// Who it is, such as "Careful code reviewer". Older cores leave it out.
        public var title: String?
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

        private enum CodingKeys: String, CodingKey { case id, name, title, look, saved, state, sessionID = "session_id", tool, detail, team, outside }

        public init(id: String, name: String, look: AgentLook = AgentLook(), saved: Bool = true, state: State = .idle, sessionID: String? = nil,
                    tool: String? = nil, detail: String? = nil, team: Bool = false, outside: Bool = false, title: String? = nil) {
            self.id = id
            self.name = name
            self.title = title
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
