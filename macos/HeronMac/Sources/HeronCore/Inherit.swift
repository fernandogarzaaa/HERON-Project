import Foundation

/// Sessions other AI tools keep on this Mac: the routes under `/api/inherit`.
public enum InheritRequest: Sendable, Equatable {
    /// `all`: the finished ones too.
    case sessions(all: Bool = false)
    /// Nil leaves that switch as it is.
    case set(enabled: Bool?, onLimit: InheritedSessions.OnLimit?)
    /// `account`: a model account's id, or "settings" for Heron's own model. Nil: Heron chooses.
    /// `copy`: work in a new copy of the session's project, from its branch.
    case resume(key: String, account: String?, copy: Bool = false, sessionRef: String? = nil)

    var wire: (method: String, path: String, query: [URLQueryItem], body: IntelligenceJSON?) {
        switch self {
        case .sessions(let all): return ("GET", "/inherit", all ? [URLQueryItem(name: "all", value: "true")] : [], nil)
        case let .set(enabled, onLimit):
            var body: [String: IntelligenceJSON] = [:]
            if let enabled { body["enabled"] = .bool(enabled) }
            if let onLimit { body["on_limit"] = .string(onLimit.rawValue) }
            return ("POST", "/inherit", [], .object(body))
        case let .resume(key, account, copy, sessionRef):
            var body: [String: IntelligenceJSON] = ["key": .string(key)]
            if let account { body["account"] = .string(account) }
            if copy { body["copy"] = .bool(true) }
            if let sessionRef { body["session_ref"] = .string(sessionRef) }
            return ("POST", "/inherit/continue", [], .object(body))
        }
    }
}

/// The switches, the tools Heron knows, and their unfinished sessions. No session is read while `enabled` is false.
public struct InheritedSessions: Sendable, Equatable, Decodable {
    /// What happens when a model account reaches its usage limit.
    public enum OnLimit: String, Sendable, Decodable { case auto, ask }

    public struct Tool: Sendable, Equatable, Decodable, Identifiable {
        public var id: String
        public var name: String
        /// Its session folder is on this Mac.
        public var present: Bool
        /// Heron can read its sessions, not only find them.
        public var readable: Bool
        public var partial: Bool?
        public var partialReason: String?
    }

    public var enabled: Bool
    /// Sessions older than this are left out.
    public var days: Int
    public var onLimit: OnLimit
    public var tools: [Tool]
    public var sessions: [InheritedSession]
}

public struct InheritedSession: Sendable, Equatable, Decodable, Identifiable {
    /// How it ended. `why` is `limited`, `interrupted` or `failed` for a session with work left, and
    /// `finished`, `running` or `refused` for the others.
    public struct Stop: Sendable, Equatable, Decodable {
        public var why: String
        public var resetsAt: Int?
        public var detail: String?
    }

    public var key: String
    public var sessionRef: String?
    public var tool: String
    public var title: String
    public var folder: String
    public var branch: String
    public var model: String
    public var stop: Stop
    public var lastActivity: Int

    public var id: String { key }
    /// Heron doesn't take over from a tool that still works, or what a provider declined.
    public var canContinue: Bool { !["running", "refused"].contains(stop.why) }
    public var changed: Date { CoreWire.date(lastActivity) }
    /// When a usage limit ends, if the tool recorded it.
    public var resets: Date? { stop.resetsAt.map(CoreWire.date) }
}

/// The conversation that goes on with a session, and the account it uses.
public struct ContinuedSession: Sendable, Equatable, Decodable {
    public var sessionId: String
    public var account: String
}

public extension CoreClientProtocol {
    func inheritedSessions(all: Bool = false) async throws -> InheritedSessions {
        try CoreWire.decode(InheritedSessions.self, try await inherit(.sessions(all: all)))
    }
    func setInherit(enabled: Bool? = nil, onLimit: InheritedSessions.OnLimit? = nil) async throws {
        _ = try await inherit(.set(enabled: enabled, onLimit: onLimit))
    }
    /// The run's events arrive on `events(since:)`.
    func continueInherited(key: String, account: String?, copy: Bool = false, sessionRef: String? = nil) async throws -> ContinuedSession {
        try CoreWire.decode(ContinuedSession.self, try await inherit(.resume(key: key, account: account, copy: copy, sessionRef: sessionRef)))
    }
}
