import Foundation

/// "How well I know you": the routes under `/api/stand-in`.
public enum StandInRequest: Sendable, Equatable {
    case show
    case settings(on: Bool?, daily: Int?)
    /// The next few guesses: one call to the owner's AI model.
    case guess
    /// Deletes every guess, once guessing is off.
    case forget

    var wire: (method: String, path: String, body: IntelligenceJSON?) {
        switch self {
        case .show: return ("GET", "/stand-in", nil)
        case let .settings(on, daily):
            var body: [String: IntelligenceJSON] = [:]
            if let on { body["on"] = .bool(on) }
            if let daily { body["daily"] = .number(Double(daily)) }
            return ("POST", "/stand-in", .object(body))
        case .guess: return ("POST", "/stand-in/guess", .object([:]))
        case .forget: return ("POST", "/stand-in", .object(["forget": .bool(true)]))
        }
    }
}

/// How often Heron guessed the owner's answer, and what it got wrong.
public struct StandInReport: Sendable, Equatable, Decodable {
    public enum Verdict: String, Sendable, Decodable {
        case early, noBetter = "no_better", ahead, better
    }

    public struct Score: Sendable, Equatable, Decodable {
        public var total = 0, right = 0
        /// The answers that were yes, and how many of them were guessed. Then the same for no.
        public var yes = 0, yesRight = 0
        public var no = 0, noRight = 0
        public var verdict = Verdict.early
    }

    /// The newest guesses for one kind of task.
    public struct Kind: Sendable, Equatable, Decodable, Identifiable {
        public var kind: String
        public var last: Int, right: Int
        public var no: Int, noRight: Int
        public var id: String { kind }
    }

    /// A guess the owner's answer is known for.
    public struct Guess: Sendable, Equatable, Decodable, Identifiable {
        public var id: String
        public var kind: String
        public var title: String
        public var asked: Int
        /// The question came from something outside, such as a mail.
        public var outside: Bool
        public var answer: Bool
        public var guess: Bool
        public var sure: Int
        public var why: String
        /// Made while the question was still open. Otherwise it was made later, without the answer.
        public var before: Bool
        public var isRight: Bool { answer == guess }
    }

    public var on = false
    public var daily = 100
    public var leftToday = 0
    public var answered = 0
    public var toGuess = 0
    public var calls = 0
    /// Nil when nothing is billed for each call, or the price is not known.
    public var dollars: Double?
    public var hasGuesses = false
    /// Guesses about questions that are still open. What they say comes with the answer.
    public var waiting = 0
    public var before = 0
    public var score = Score()
    public var kinds: [Kind] = []
    public var guesses: [Guess] = []
    public var note: String?

    public init() {}
}

public extension CoreClientProtocol {
    func standInReport(_ request: StandInRequest = .show) async throws -> StandInReport {
        try CoreWire.decoder().decode(StandInReport.self, from: try await standIn(request))
    }
}
