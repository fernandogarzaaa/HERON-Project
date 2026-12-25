import Foundation

/// Agents in video calls: the routes under `/api/calls`.
public enum CallRequest: Sendable, Equatable {
    case calls, call(String)
    case join(link: String, agent: String, brief: String)
    case say(String, String), leave(String), writeNotes(String), delete(String), addTask(String, Int)
    /// A nil key keeps the saved one.
    case server(address: String, key: String?)
    case checkServer, setupCommand

    var wire: (method: String, path: String, body: IntelligenceJSON?) {
        func call(_ id: String, _ rest: String = "") -> String {
            "/calls/" + (id.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "") + rest
        }
        let nothing = IntelligenceJSON.object([:])
        switch self {
        case .calls: return ("GET", "/calls", nil)
        case .call(let id): return ("GET", call(id), nil)
        case let .join(link, agent, brief):
            return ("POST", "/calls", .object(["link": .string(link), "agent_id": .string(agent), "brief": .string(brief)]))
        case let .say(id, text): return ("POST", call(id, "/say"), .object(["text": .string(text)]))
        case .leave(let id): return ("POST", call(id, "/leave"), nothing)
        case .writeNotes(let id): return ("POST", call(id, "/notes"), nothing)
        case .delete(let id): return ("DELETE", call(id), nil)
        case let .addTask(id, index): return ("POST", call(id, "/tasks/\(index)"), nothing)
        case let .server(address, key):
            var body: [String: IntelligenceJSON] = ["address": .string(address)]
            if let key { body["key"] = .string(key) }
            return ("POST", "/calls/server", .object(body))
        case .checkServer: return ("POST", "/calls/server/check", nothing)
        case .setupCommand: return ("POST", "/calls/server/setup", nothing)
        }
    }
}

/// One line of a call. Everything but the agent's own words is outside content.
public struct CallLine: Sendable, Equatable, Decodable {
    public var speaker: String
    public var text: String
    /// `said` or `written`.
    public var how: String
    public var own: Bool

    public var label: String { how == "written" ? "\(speaker) (chat)" : speaker }
}

public struct CallSuggestion: Sendable, Equatable, Decodable {
    public var text: String
    /// The task it became, once the owner added it.
    public var task: Int?
}

/// An agent in a call, or a call that is over.
public struct AgentCall: Sendable, Equatable, Decodable, Identifiable {
    public var id: String
    public var agentName: String
    /// The name the people in the call see. It always says that it is an AI.
    public var shownName: String
    public var place: String
    /// `joining`, `listening`, `leaving`, `finishing`, `done` or `failed`.
    public var phase: String
    public var note: String
    public var startedAt: Int
    public var meetingId: String?
    public var notes: String
    public var suggestions: [CallSuggestion]
    public var serverCopyDeleted: Bool
    /// Present while the call goes on, and when one call is asked for.
    public var lines: [CallLine]?

    public var isOver: Bool { phase == "done" || phase == "failed" }
    public var canLeave: Bool { phase == "joining" || phase == "listening" }
    public var canSay: Bool { phase == "listening" }

    public var phaseTitle: String {
        switch phase {
        case "joining": "On its way in"
        case "listening": "In the call, listening"
        case "leaving": "Leaving"
        case "finishing": "Writing the notes"
        case "failed": "It did not take part"
        default: "Over"
        }
    }
}

/// The owner's own Attendee server, which puts agents in calls.
public struct MeetingServer: Sendable, Equatable, Decodable {
    public var address: String
    public var hasKey: Bool

    public init(address: String = "", hasKey: Bool = false) {
        self.address = address
        self.hasKey = hasKey
    }
}

public struct CallList: Sendable, Equatable, Decodable {
    public var server: MeetingServer
    public var calls: [AgentCall]

    public init(server: MeetingServer = MeetingServer(), calls: [AgentCall] = []) {
        self.server = server
        self.calls = calls
    }
}

public struct MeetingServerCheck: Sendable, Equatable, Decodable {
    public var ready: Bool
    public var note: String
    public var server: MeetingServer
}

// At file level: Swift allows no types inside a protocol extension's methods.
private struct DeletedCall: Decodable { var serverCopyDeleted: Bool }
private struct SetupCommandAnswer: Decodable { var command: String }

public extension CoreClientProtocol {
    private func calls<T: Decodable>(_ request: CallRequest, as type: T.Type) async throws -> T {
        try CoreWire.decoder().decode(type, from: try await calls(request))
    }

    func callList() async throws -> CallList { try await calls(.calls, as: CallList.self) }
    func call(id: String) async throws -> AgentCall { try await calls(.call(id), as: AgentCall.self) }
    func joinCall(link: String, agent: String, brief: String) async throws -> AgentCall {
        try await calls(.join(link: link, agent: agent, brief: brief), as: AgentCall.self)
    }
    /// Deletes a finished call. False when the meeting server may still have its own copy.
    func deleteCall(id: String) async throws -> Bool { try await calls(.delete(id), as: DeletedCall.self).serverCopyDeleted }
    func checkMeetingServer() async throws -> MeetingServerCheck { try await calls(.checkServer, as: MeetingServerCheck.self) }
    /// The Terminal command that sets up a meeting server on this Mac.
    func meetingServerSetupCommand() async throws -> String { try await calls(.setupCommand, as: SetupCommandAnswer.self).command }
}
