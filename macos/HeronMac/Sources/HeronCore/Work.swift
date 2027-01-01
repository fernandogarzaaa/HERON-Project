import Foundation

/// Who leads the work of a bot or a conversation, and the check that says when it is done:
/// `/api/agents/{id}/work` and `/api/sessions/{id}/work`.
public enum WorkRequest: Sendable, Equatable {
    case agent(String)
    case setAgent(String, WorkChoice)
    case session(String)
    /// `agent`: the bot a conversation without messages is about to start with.
    case setSession(String, WorkChoice, agent: String?)

    var wire: (method: String, path: String, body: [String: Any]?) {
        func at(_ kind: String, _ id: String) -> String { "/\(kind)/" + (id.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "") + "/work" }
        switch self {
        case .agent(let id): return ("GET", at("agents", id), nil)
        case let .setAgent(id, choice): return ("POST", at("agents", id), choice.body)
        case .session(let id): return ("GET", at("sessions", id), nil)
        case let .setSession(id, choice, agent):
            var body = choice.body
            if let agent { body["agent"] = agent }
            return ("POST", at("sessions", id), body)
        }
    }
}

/// A command that has to pass before work counts as done.
public struct WorkCheck: Sendable, Equatable, Decodable {
    public var command: String
    /// How often the work may be sent back before Heron stops.
    public var tries: Int

    public init(command: String, tries: Int) {
        self.command = command
        self.tries = tries
    }
}

/// What the owner chose. Nil: a conversation does as its bot does, and a bot has Heron lead and no check.
public struct WorkChoice: Sendable, Equatable {
    public var harness: String?
    public var check: WorkCheck?

    public init(harness: String?, check: WorkCheck?) {
        self.harness = harness
        self.check = check
    }

    var body: [String: Any] {
        let check = check.map { ["command": $0.command, "tries": $0.tries] as [String: Any] }
        return ["harness": harness as Any? ?? NSNull(), "check": check as Any? ?? NSNull()]
    }
}

public struct WorkSettings: Sendable, Equatable, Decodable {
    public struct Harness: Sendable, Equatable, Decodable, Identifiable {
        public var id: String
        public var name: String
        /// Why it can't lead with the account in use.
        public var blocked: String?
    }

    /// How the last check of the conversation ended.
    public struct Receipt: Sendable, Equatable, Decodable {
        public enum Outcome: String, Sendable, Decodable { case passed, failed, notRun = "not_run" }
        public var outcome: Outcome
        public var command: String
        public var at: Int

        public var text: String {
            switch outcome {
            case .passed: "Checked: \(command) passed."
            case .failed: "Not done yet: \(command) failed."
            case .notRun: "Not checked: \(command) was not run."
            }
        }
    }

    public var harness: String?
    /// For a conversation: what its bot does.
    public var agentHarness: String?
    public var harnesses: [Harness]
    /// A named agent cannot use Auto by default. Its next conversation can.
    public var sessionAuto: Harness?
    public var check: WorkCheck?
    public var agentCheck: WorkCheck?
    public var lastCheck: Receipt?
}

public extension CoreClientProtocol {
    func workSettings(_ request: WorkRequest) async throws -> WorkSettings { try CoreWire.decode(WorkSettings.self, try await work(request)) }
}
