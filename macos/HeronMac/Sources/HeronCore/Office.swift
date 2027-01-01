import Foundation
import HeronVisit
// The looks and the characters. Whoever imports HeronCore has them too.
@_exported import HeronAvatar
// Who is in the office. The iPhone reads the same answer, so it lives with the office both apps draw.
@_exported import struct HeronVisit.OfficeNow
@_exported import enum HeronVisit.AgentVoiceState

/// The office (`GET /api/office`) and everyone's looks (`/api/looks`).
public enum OfficeRequest: Sendable, Equatable {
    case now
    case looks
    /// Asks the owner's model to turn words into a look, starting from the one being tried on, or from the saved one.
    /// Saves nothing.
    case describe(agent: String, words: String, from: AgentLook? = nil)
    /// Saves a look. nil puts back the agent's first one.
    case wear(agent: String, AgentLook?)
    case replaceLook(agent: String, expected: AgentLook, next: AgentLook?)
    /// How an agent makes small talk. It changes nothing about its work.
    case manner(agent: String, String)
    /// The office as its owner arranged it.
    case room
    /// Saves how the office is arranged: a plan as JSON (`OfficePlanner.brief`).
    case arrange(plan: Data)
    /// Asks the owner's model to turn words into a change to the room `plan`. Saves nothing.
    case redecorate(words: String, plan: Data)
    /// Travel, Dress-Up finish, and feeding (`GET /api/visit`).
    case visit
    /// Select a field to update it alone. Omit the selection to save both room and finish.
    case keepVisit(Data, change: VisitChange? = nil)
    case replaceFinish(expected: PBRFinish, next: PBRFinish)
    /// Gives Heron a treat.
    case feed(treat: String, at: Double)

    var wire: (method: String, path: String, body: IntelligenceJSON?) {
        switch self {
        case .now: return ("GET", "/office", nil)
        case .looks: return ("GET", "/looks", nil)
        case let .describe(agent, words, base):
            var body: [String: IntelligenceJSON] = ["words": .string(words)]
            if let base { body["look"] = base.json }
            return ("POST", Self.path(agent) + "/describe", .object(body))
        case let .wear(agent, look): return ("POST", Self.path(agent), .object(["look": look?.json ?? .null]))
        case let .replaceLook(agent, expected, next):
            return ("POST", Self.path(agent), .object(["expected": expected.json, "next": next?.json ?? .null]))
        case let .manner(agent, manner): return ("POST", "/office/manner/" + Self.segment(agent), .object(["manner": .string(manner)]))
        case .room: return ("GET", "/office/room", nil)
        case let .arrange(plan): return ("POST", "/office/room", .object(["plan": Self.json(plan)]))
        case let .redecorate(words, plan): return ("POST", "/office/room/describe", .object(["words": .string(words), "plan": Self.json(plan)]))
        case .visit: return ("GET", "/visit", nil)
        case let .replaceFinish(expected, next):
            return ("POST", "/visit", .object(["replaceFinish": .object([
                "expected": .string(expected.rawValue), "next": .string(next.rawValue)
            ])]))
        case let .keepVisit(data, change):
            var body = ["visit": Self.json(data)]
            if let change { body["change"] = .string(change.rawValue) }
            return ("POST", "/visit", .object(body))
        case let .feed(treat, at): return ("POST", "/visit/feed", .object(["treat": .string(treat), "at": .number(at)]))
        }
    }

    private static func json(_ data: Data) -> IntelligenceJSON { (try? JSONDecoder().decode(IntelligenceJSON.self, from: data)) ?? .null }

    private static func path(_ agent: String) -> String { "/looks/" + segment(agent) }

    private static func segment(_ agent: String) -> String { agent.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "" }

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
