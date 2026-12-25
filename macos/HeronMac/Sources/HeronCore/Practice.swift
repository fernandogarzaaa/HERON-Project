import Foundation
import HeronAvatar

/// The practice room: the routes under `/api/practice`.
public enum PracticeRequest: Sendable, Equatable {
    case room, one(String)
    case start(PracticeSetup)
    /// `after` is how many lines the app has: later ones are answers it did not wait for.
    case say(String, text: String, after: Int, cutIn: Bool)
    case finish(String), delete(String)

    var wire: (method: String, path: String, body: IntelligenceJSON?) {
        func practice(_ id: String, _ rest: String = "") -> String {
            "/practice/" + (id.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "") + rest
        }
        switch self {
        case .room: return ("GET", "/practice", nil)
        case .one(let id): return ("GET", practice(id), nil)
        case .start(let setup):
            return ("POST", "/practice", .object(["kind": .string(setup.kind), "person": .string(setup.person), "about": .string(setup.about),
                                                  "minutes": .number(Double(setup.minutes))]))
        case let .say(id, text, after, cutIn):
            return ("POST", practice(id, "/say"), .object(["text": .string(text), "after": .number(Double(after)), "cut_in": .bool(cutIn)]))
        case .finish(let id): return ("POST", practice(id, "/finish"), .object([:]))
        case .delete(let id): return ("DELETE", practice(id), nil)
        }
    }

    /// A little longer than the core waits for the model.
    var timeout: TimeInterval {
        switch self {
        case .start, .say: 75
        case .finish: 200
        case .room, .one, .delete: 60
        }
    }
}

/// What the owner chose to practice.
public struct PracticeSetup: Sendable, Equatable {
    public var kind: String
    public var person: String
    public var about: String
    public var minutes: Int

    public init(kind: String, person: String, about: String, minutes: Int) {
        self.kind = kind
        self.person = person
        self.about = about
        self.minutes = minutes
    }
}

/// An interview, a pitch or a hard talk.
public struct PracticeKind: Sendable, Equatable, Decodable, Identifiable {
    public var id: String
    public var title: String
    /// What the owner is asked to write, and an example of it.
    public var ask: String
    public var example: String
}

/// An invented character to practice with.
public struct PracticePerson: Sendable, Equatable, Decodable, Identifiable {
    private struct Voice: Decodable, Equatable, Sendable {
        var engine: String
        var voiceId: String
    }

    public var id: String
    public var name: String
    public var manner: String
    public var look: AgentLook
    private var voice: Voice

    public var speaksWith: AgentVoice { AgentVoice(engine: voice.engine, voiceID: voice.voiceId) }
}

public struct PracticeLine: Sendable, Equatable, Decodable {
    public var you: Bool
    public var text: String
}

/// Something the owner said, and what to make of it.
public struct PracticePoint: Sendable, Equatable, Decodable {
    /// Always the owner's own words: the core drops a point it can't find in what was said.
    public var quote: String
    public var note: String
    public var instead: String
}

public struct PracticeFeedback: Sendable, Equatable, Decodable {
    public var summary: String
    public var good: [PracticePoint]
    public var better: [PracticePoint]
    public var next: String
}

/// Counted by the core, not judged by a model.
public struct PracticeNumbers: Sendable, Equatable, Decodable {
    public var yourWords: Int
    /// Percent of all words.
    public var yourShare: Int
    public var longestAnswer: Int
    public var questions: Int
    public var hedges: Int
    public var cutIn: Int
}

/// A practice in the list of past ones.
public struct PracticeSummary: Sendable, Equatable, Decodable, Identifiable {
    public var id: String
    public var kind: String
    public var person: String
    public var about: String
    public var startedAt: Int
    public var headline: String?
}

public struct Practice: Sendable, Equatable, Decodable, Identifiable {
    public var id: String
    public var kind: String
    public var person: String
    public var about: String
    public var minutes: Int
    public var startedAt: Int
    public var endedAt: Int?
    public var lines: [PracticeLine]
    public var feedback: PracticeFeedback?
    public var numbers: PracticeNumbers

    public var hasSpoken: Bool { lines.contains(where: \.you) }
    /// When the time the owner chose is over.
    public var timeIsUpAt: Date { Date(timeIntervalSince1970: TimeInterval(startedAt + minutes * 60)) }
}

public struct PracticeRoom: Sendable, Equatable, Decodable {
    public var kinds: [PracticeKind]
    public var people: [PracticePerson]
    public var practices: [PracticeSummary]

    public init() {
        kinds = []
        people = []
        practices = []
    }
}

public extension CoreClientProtocol {
    private func practice<T: Decodable>(_ request: PracticeRequest, as type: T.Type) async throws -> T {
        try CoreWire.decoder().decode(type, from: try await practice(request))
    }

    func practiceRoom() async throws -> PracticeRoom { try await practice(.room, as: PracticeRoom.self) }
    func practice(id: String) async throws -> Practice { try await practice(.one(id), as: Practice.self) }
    func startPractice(_ setup: PracticeSetup) async throws -> Practice { try await practice(.start(setup), as: Practice.self) }
    func say(_ text: String, in practice: Practice, cutIn: Bool) async throws -> Practice {
        try await self.practice(.say(practice.id, text: text, after: practice.lines.count, cutIn: cutIn), as: Practice.self)
    }
    func finishPractice(id: String) async throws -> Practice { try await practice(.finish(id), as: Practice.self) }
}
