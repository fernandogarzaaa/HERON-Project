import Foundation

/// A call from Heron to the owner, while it rings (`src/owner_call.rs`).
public struct IncomingCall: Decodable, Equatable, Identifiable, Sendable {
    /// How a call ended. `missed` is the core's word for nobody taking it.
    public enum End: String, Decodable, Sendable { case answered, declined, later, missed }

    static let usualSecs = 30

    public var id: String
    /// `morning`, `waiting`, `mail` or `test`.
    public var kind: String
    public var agentID: String
    public var name: String
    /// Why it rings, in words that may show on a locked screen.
    public var why: String
    /// How long it still rings.
    public var secs: Int

    public init(id: String, kind: String, agentID: String, name: String, why: String, secs: Int) {
        (self.id, self.kind, self.agentID, self.name, self.why, self.secs) = (id, kind, agentID, name, why, secs)
    }

    private enum CodingKeys: String, CodingKey { case id, kind, agentID = "agentId", name, why, secs }
}

/// What a call that was picked up begins with.
public struct AnsweredCall: Decodable, Equatable, Sendable {
    public var agent: String
    /// Empty when the owner calls back too late for it.
    public var text: String

    public init(agent: String, text: String) { (self.agent, self.text) = (agent, text) }
}

/// When Heron may call. All of it is off until the owner turns it on.
public struct IncomingCallChoices: Decodable, Equatable, Sendable {
    public var morning = false
    /// `HH:MM`, 24 hours.
    public var morningAt = "08:00"
    /// What quiet hours do to that time, when they cover it.
    public var morningNote: String?
    public var weekends = false
    public var waiting = false
    public var mail = false

    public init() {}

    private enum CodingKeys: String, CodingKey {
        case morning = "callMorning", morningAt = "callMorningAt", morningNote = "callMorningNote", weekends = "callWeekends", waiting = "callWaiting", mail = "callMail"
    }
}

/// The routes under `/api/ring`, and the settings about them.
public enum IncomingCallRequest: Sendable, Equatable {
    public enum Change: Sendable, Equatable {
        case morning(Bool), morningAt(String), weekends(Bool), waiting(Bool), mail(Bool)

        var wire: (key: String, value: PhoneAnswer) {
            switch self {
            case .morning(let on): ("call_morning", .flag(on))
            case .morningAt(let time): ("call_morning_at", .text(time))
            case .weekends(let on): ("call_weekends", .flag(on))
            case .waiting(let on): ("call_waiting", .flag(on))
            case .mail(let on): ("call_mail", .flag(on))
            }
        }
    }

    case settings
    case change(Change)
    /// The call that rings now, or null.
    case ringing
    /// "Call me now".
    case now
    case end(id: String, how: IncomingCall.End)
    /// The answer to `ringAsk` when the owner is on a call or in front of a camera.
    case busy(id: String)

    var wire: (method: String, path: String, body: [String: PhoneAnswer]?) {
        switch self {
        case .settings: ("GET", "/settings", nil)
        case .change(let change): ("POST", "/settings", [change.wire.key: change.wire.value])
        case .ringing: ("GET", "/ring", nil)
        case .now: ("POST", "/ring/now", [:])
        case .end(let id, let how): ("POST", Self.path(id), ["how": .text(how.rawValue)])
        case .busy(let id): ("POST", Self.path(id) + "/busy", [:])
        }
    }

    private static func path(_ id: String) -> String { "/ring/" + (id.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "") }
}

public extension CoreClientProtocol {
    func incomingCallChoices() async throws -> IncomingCallChoices { try CoreWire.decode(IncomingCallChoices.self, try await incomingCalls(.settings)) }
    func ringingCall() async throws -> IncomingCall? { try CoreWire.decode(IncomingCall?.self, try await incomingCalls(.ringing)) }
    func answerCall(id: String) async throws -> AnsweredCall { try CoreWire.decode(AnsweredCall.self, try await incomingCalls(.end(id: id, how: .answered))) }
}
