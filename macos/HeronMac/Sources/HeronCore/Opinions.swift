import Foundation

/// Second opinions: several AIs answer one question, argue, and Heron shows where they disagree. The
/// routes under `/api/opinions`, sent as `TeamRequest.opinion`.
public enum OpinionRequest: Sendable, Equatable {
    case all, one(String), plan(OpinionAsk), start(OpinionAsk), stop(String), remove(String), toChat(String)

    var wire: (method: String, path: String, body: IntelligenceJSON?) {
        func path(_ id: String, _ rest: String = "") -> String {
            "/opinions/" + (id.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "") + rest
        }
        switch self {
        case .all: return ("GET", "/opinions", nil)
        case .one(let id): return ("GET", path(id), nil)
        case .plan(let ask): return ("POST", "/opinions/plan", ask.json)
        case .start(let ask): return ("POST", "/opinions", ask.json)
        case .stop(let id): return ("POST", path(id, "/stop"), .object([:]))
        case .remove(let id): return ("DELETE", path(id), nil)
        case .toChat(let id): return ("POST", path(id, "/chat"), .object([:]))
        }
    }
}

/// What the owner asks for. In a plan, no members means that Heron chooses.
public struct OpinionAsk: Sendable, Equatable {
    public var question: String
    public var members: [TeamPick]
    /// The conversation whose last answer is judged.
    public var session: String?
    public var rounds: Int

    public init(question: String, members: [TeamPick], session: String? = nil, rounds: Int = 1) {
        self.question = question
        self.members = members
        self.session = session
        self.rounds = rounds
    }

    var json: IntelligenceJSON {
        var body: [String: IntelligenceJSON] = ["question": .string(question), "members": .array(members.map(\.json)), "rounds": .number(Double(rounds))]
        if let session { body["session_id"] = .string(session) }
        return .object(body)
    }
}

/// What one would cost, before anything is asked.
public struct OpinionPlan: Decodable, Sendable, Equatable {
    public struct Voice: Decodable, Sendable, Equatable {
        public var name: String
        public var agent: String?
        public var account: String
        /// It answered already, in the conversation.
        public var given: Bool
        public var pick: TeamPick { agent.map(TeamPick.agent) ?? .account(account) }
    }

    public struct Forecast: Decodable, Sendable, Equatable {
        public var calls: Int
        public var likely: Double
        public var most: Double
        public var paidCalls: Int
        public var unpriced: [String]
        /// Why a spending limit doesn't allow it.
        public var blocked: String?
    }

    public var question: String
    public var voices: [Voice]
    public var forecast: Forecast
    public var sameModel: String?

    /// The cost in words.
    public var price: String {
        let often = "\(forecast.calls) calls to AI models, where one answer takes one."
        var parts: [String] = []
        if forecast.paidCalls == 0 {
            parts = [often, "None of them is paid by use: they go to your subscriptions or to models on this Mac."]
        } else {
            if forecast.most > 0 { parts.append("About \(Spending.dollars(forecast.likely)), at most \(Spending.dollars(forecast.most)).") }
            parts.append(often)
            if forecast.paidCalls < forecast.calls { parts.append("\(forecast.paidCalls) of them are paid by use.") }
            if !forecast.unpriced.isEmpty { parts.append("Heron doesn't know the price of \(forecast.unpriced.joined(separator: " and ")), so that is not in the amount.") }
            parts.append("It counts towards your spending limits.")
        }
        if let sameModel { parts.append(sameModel) }
        return parts.joined(separator: " ")
    }
}

public enum OpinionStage: String, Decodable, Sendable {
    case answering, arguing, comparing, done, stopped, failed

    public var isOver: Bool { self == .done || self == .stopped || self == .failed }
    public var title: String {
        switch self {
        case .answering: "Answering"
        case .arguing: "Arguing"
        case .comparing: "Comparing"
        case .done: "Finished"
        case .stopped: "Stopped"
        case .failed: "Not finished"
        }
    }
    /// What is happening, while it is.
    public var sentence: String {
        switch self {
        case .answering: "Each AI is answering on its own…"
        case .arguing: "They have read each other's answers and are arguing…"
        case .comparing: "Comparing the answers…"
        case .stopped: "Stopped. What was said so far is below."
        case .done, .failed: ""
        }
    }
}

/// One line in the list.
public struct OpinionSummary: Decodable, Sendable, Equatable, Identifiable {
    public var id: String
    public var question: String
    public var stage: OpinionStage
    public var voices: [String]
    /// Points they still disagree on. Nil without a comparison.
    public var differ: Int?
    /// When it was asked, in seconds since 1970.
    public var at: Int?

    public var line: String {
        let outcome = switch differ {
        case nil: stage.title
        case 0?: "No disagreement that matters"
        case 1?: "1 open point"
        case let n?: "\(n) open points"
        }
        return "\(outcome) · \(voices.joined(separator: ", "))"
    }
}

public struct Opinion: Decodable, Sendable, Equatable, Identifiable {
    public struct Said: Decodable, Sendable, Equatable {
        public var text: String
        /// What it changed after reading the others. Empty: nothing.
        public var changed: String
    }

    public struct Voice: Decodable, Sendable, Equatable {
        public var name: String
        public var model: String
        public var said: [Said]
        /// Why it said no more.
        public var left: String?
    }

    public struct Side: Decodable, Sendable, Equatable {
        public var who: [String]
        public var says: String
    }

    public struct Difference: Decodable, Sendable, Equatable {
        public var about: String
        public var sides: [Side]
        public var settle: String
    }

    public struct Comparison: Decodable, Sendable, Equatable {
        public var answer: String
        public var agree: [String]
        public var differ: [Difference]
        public var by: String
    }

    public var id: String
    public var question: String
    public var stage: OpinionStage
    public var voices: [Voice]
    public var comparison: Comparison?
    public var notes: [String]
    public var error: String?
    public var cost: Double

    /// "Gemini: what it changed", in the order they spoke.
    public var changes: [String] { voices.flatMap { voice in voice.said.filter { !$0.changed.isEmpty }.map { "\(voice.name): \($0.changed)" } } }

    /// How it went and what it cost.
    public var footnote: String {
        var parts = notes
        if let comparison { parts.append("\(comparison.by) wrote the comparison.") }
        if cost > 0 { parts.append("\(stage.isOver ? "It cost" : "So far") about \(Spending.dollars(cost)).") }
        return parts.joined(separator: " ")
    }

    /// How the comparison begins when it is a message in a conversation.
    public static let messageStart = "**Second opinion**"
}

private struct OpinionListAnswer: Decodable { var opinions: [OpinionSummary] }
private struct OpinionChatAnswer: Decodable { var sessionId: String }

public extension CoreClientProtocol {
    private func opinion<T: Decodable>(_ request: OpinionRequest, as type: T.Type) async throws -> T {
        try CoreWire.decoder().decode(type, from: try await teams(.opinion(request)))
    }

    func opinions() async throws -> [OpinionSummary] { try await opinion(.all, as: OpinionListAnswer.self).opinions }
    func opinion(id: String) async throws -> Opinion { try await opinion(.one(id), as: Opinion.self) }
    func planOpinion(_ ask: OpinionAsk) async throws -> OpinionPlan { try await opinion(.plan(ask), as: OpinionPlan.self) }
    func startOpinion(_ ask: OpinionAsk) async throws -> Opinion { try await opinion(.start(ask), as: Opinion.self) }
    func stopOpinion(id: String) async throws -> Opinion { try await opinion(.stop(id), as: Opinion.self) }
    func removeOpinion(id: String) async throws { _ = try await teams(.opinion(.remove(id))) }
    /// Puts the comparison into a conversation and returns that conversation's id.
    func opinionToChat(id: String) async throws -> String { try await opinion(.toChat(id), as: OpinionChatAnswer.self).sessionId }
}
