import Foundation
import HeronAvatar

/// Routes under /api. Both apps supply their own authenticated transport.
public enum PracticeRequest: Sendable, Equatable {
    case room, prep, one(String)
    case start(PracticeSetup)
    case compare(String, line: Int, text: String, revision: UInt64)
    case cardReply(objection: String, context: String, answer: String)
    case say(String, text: String, after: Int, cutIn: Bool, turnID: String, revision: UInt64? = nil)
    case finish(String, revision: UInt64? = nil), discardEmpty(String), delete(String)

    private struct Comparison: Encodable {
        let line: Int
        let text: String
        let revision: UInt64
    }

    private struct Say: Encodable {
        let text: String
        let after: Int
        let cutIn: Bool
        let turnId: String
        let revision: UInt64?
    }

    public var wire: (method: String, path: String, body: Data?) {
        get throws {
            func path(_ id: String) throws -> String {
                guard !id.isEmpty, let segment = id.addingPercentEncoding(withAllowedCharacters: .alphanumerics) else {
                    throw URLError(.badURL)
                }
                return "/practice/" + segment
            }
            switch self {
            case .room: return ("GET", "/practice", nil)
            case .prep: return ("GET", "/practice/prep", nil)
            case .one(let id): return ("GET", try path(id), nil)
            case .start(let setup):
                let encoder = JSONEncoder()
                encoder.keyEncodingStrategy = .convertToSnakeCase
                return ("POST", "/practice", try encoder.encode(setup))
            case let .cardReply(objection, context, answer):
                let body = ["objection": objection, "context": context, "answer": answer]
                return ("POST", "/practice/cards/reply", try JSONEncoder().encode(body))
            case let .compare(id, line, text, revision):
                let body = Comparison(line: line, text: text, revision: revision)
                return ("POST", try path(id) + "/compare", try JSONEncoder().encode(body))
            case let .say(id, text, after, cutIn, turnID, revision):
                let encoder = JSONEncoder()
                encoder.keyEncodingStrategy = .convertToSnakeCase
                let body = Say(text: text, after: after, cutIn: cutIn, turnId: turnID, revision: revision)
                return ("POST", try path(id) + "/say", try encoder.encode(body))
            case .finish(let id, let revision):
                let body = revision.map { ["revision": $0] } ?? [:]
                return ("POST", try path(id) + "/finish", try JSONEncoder().encode(body))
            case .discardEmpty(let id): return ("POST", try path(id) + "/discard-empty", Data("{}".utf8))
            case .delete(let id): return ("DELETE", try path(id), nil)
            }
        }
    }

    /// The core waits up to a minute for an answer and three minutes for feedback.
    public var timeout: TimeInterval {
        switch self {
        case .start, .say, .cardReply: 75
        case .finish: 200
        case .room, .prep, .one, .compare, .discardEmpty, .delete: 60
        }
    }
}

public struct PracticeSetup: Sendable, Equatable, Encodable {
    public var kind: String
    public var person: String
    public var about: String
    public var minutes: Int

    var startId: String?

    public init(kind: String, person: String, about: String, minutes: Int) {
        self.kind = kind
        self.person = person
        self.about = about
        self.minutes = minutes
    }
}

public struct PracticeKind: Sendable, Equatable, Decodable, Identifiable {
    public var id: String
    public var title: String
    public var ask: String
    public var example: String
}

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

    public var voiceID: String { voice.voiceId }
    public var voiceEngine: String { voice.engine }
}

public struct PracticeLine: Sendable, Equatable, Decodable {
    public var you: Bool
    public var text: String
}

public struct PracticePoint: Sendable, Equatable, Decodable {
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

/// Counts and checks come from the saved transcript. Coaching comes separately.
public struct PracticeNumbers: Sendable, Equatable, Decodable {
    public var yourWords: Int
    public var yourShare: Int
    public var longestAnswer: Int
    public var questions: Int
    public var hedges: Int
    public var cutIn: Int
}

public struct PracticeCriterion: Sendable, Equatable, Decodable, Identifiable {
    public var id: String
    public var title: String
    public var met: Bool
    public var tip: String
    public var evidence: String?
}

public struct PracticeRubric: Sendable, Equatable, Decodable {
    public var earned: Int
    public var possible: Int
    public var criteria: [PracticeCriterion]
}

public struct PracticeSummary: Sendable, Equatable, Decodable, Identifiable {
    public var id: String
    public var kind: String
    public var person: String
    public var about: String
    public var minutes: Int
    public var startedAt: Int
    public var endedAt: Int?
    public var hasFeedback: Bool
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
    public var revision: UInt64?
    public var lines: [PracticeLine]
    public var feedback: PracticeFeedback?
    public var numbers: PracticeNumbers
    public var rubric: PracticeRubric

    public var hasSpoken: Bool { lines.contains(where: \.you) }
    public var timeIsUpAt: Date { Date(timeIntervalSince1970: TimeInterval(startedAt) + TimeInterval(max(0, minutes)) * 60) }
}

public struct PracticeRoom: Sendable, Equatable, Decodable {
    public var kinds: [PracticeKind] = []
    public var people: [PracticePerson] = []
    public var practices: [PracticeSummary] = []
    public var unavailable: Int?
    public var readOnly: Bool?

    public init() {}
}

public enum PracticeMode: Sendable, Equatable {
    case text, voice
}

public enum PracticeVoiceEvent: Sendable {
    case partial(String)
    case phrase(String, cutIn: Bool, marks: [SpeechMark] = [])
    case goodbye(String, cutIn: Bool = false, marks: [SpeechMark] = [])
    case lost(String)
}

/// The app filters echo and nods and reports interruptions. Closing stops capture and playback.
@MainActor public protocol PracticeVoice: AnyObject {
    func open(for person: PracticePerson, listening: PracticeListening, receive: @escaping @MainActor (PracticeVoiceEvent) -> Void) async throws
    func setMuted(_ on: Bool)
    func stopSpeaking()
    func close()
    func speak(_ text: String, as person: PracticePerson) async throws
    var mouthLevel: Float { get }
}
