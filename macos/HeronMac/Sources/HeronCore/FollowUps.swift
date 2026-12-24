import Foundation

/// Who owes what: the routes under `/api/follow-ups`.
public enum FollowUpRequest: Sendable, Equatable {
    case list
    case settings(mail: Bool?, waitDays: Int?)
    /// Says that a speaker in one call was the owner, or was not.
    case me(call: String, name: String, Bool)
    /// Removes what came from mail, once the switch is off.
    case forgetMail
    /// `done`, or `dropped` when it never was one.
    case close(String, state: String)
    case later(String, days: Int)
    case draft(String), start(String)

    var wire: (method: String, path: String, body: IntelligenceJSON?) {
        func item(_ id: String, _ rest: String) -> String {
            "/follow-ups/" + (id.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "") + rest
        }
        let nothing = IntelligenceJSON.object([:])
        switch self {
        case .list: return ("GET", "/follow-ups", nil)
        case let .settings(mail, waitDays):
            var body: [String: IntelligenceJSON] = [:]
            if let mail { body["mail"] = .bool(mail) }
            if let waitDays { body["wait_days"] = .number(Double(waitDays)) }
            return ("POST", "/follow-ups", .object(body))
        case .forgetMail: return ("POST", "/follow-ups", .object(["forget_mail": .bool(true)]))
        case let .me(call, name, isMe): return ("POST", "/follow-ups/me", .object(["call": .string(call), "name": .string(name), "me": .bool(isMe)]))
        case let .close(id, state): return ("POST", item(id, "/close"), .object(["state": .string(state)]))
        case let .later(id, days): return ("POST", item(id, "/later"), .object(["days": .number(Double(days))]))
        case .draft(let id): return ("POST", item(id, "/draft"), nothing)
        case .start(let id): return ("POST", item(id, "/start"), nothing)
        }
    }
}

/// Something one person owes another. The quote is outside content: the exact words it came from.
public struct FollowUp: Sendable, Equatable, Decodable, Identifiable {
    public var id: String
    /// `mine` or `theirs`.
    public var side: String
    /// The speaker has a name the owner goes by. Anyone can join under it, so only the owner can say.
    public var maybeMe: Bool
    /// `reply` or `promise`.
    public var kind: String
    public var who: String
    public var address: String
    public var what: String
    public var quote: String
    /// YYYY-MM-DD.
    public var due: String?
    public var place: String
    /// The call it came from. Nil for mail.
    public var call: String?
    public var at: Int
    /// `open`, `answered`, `done` or `dropped`.
    public var state: String
    public var isDue: Bool
    public var quietUntil: Int?
    public var draft: String
    public var sessionId: String?

    public var isMine: Bool { side == "mine" }

    public var dueText: String? {
        guard let due else { return nil }
        let parts = due.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3, let day = Calendar.current.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2], hour: 12)) else { return nil }
        return day.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())
    }

    /// A new mail in the owner's own mail app, with `text` in it. Nil without an address.
    public func mailLink(text: String) -> URL? {
        // Everything but letters and digits is encoded, so neither an address nor a subject can add a field.
        func encoded(_ s: String) -> String { s.addingPercentEncoding(withAllowedCharacters: CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")) ?? "" }
        guard !address.isEmpty else { return nil }
        let subject = place.lowercased().hasPrefix("re:") ? place : "Re: " + place
        return URL(string: "mailto:\(address.split(separator: "@").map { encoded(String($0)) }.joined(separator: "@"))?subject=\(encoded(subject))&body=\(encoded(text))")
    }
}

public struct FollowUpList: Sendable, Equatable, Decodable {
    public var open: [FollowUp] = []
    public var closed: [FollowUp] = []
    public var me: [String] = []
    public var mail = false
    public var waitDays = 3
    public var canReadMail = false
    /// Something that came from mail is kept.
    public var hasMail = false
    public var lookedAt = 0
    public var note = ""

    public init() {}
}

private struct FollowUpStarted: Decodable { var sessionId: String }

public extension CoreClientProtocol {
    /// Any request that answers with the whole list: `list`, `settings`, `forgetMail` and `me`.
    func followUpList(_ request: FollowUpRequest = .list) async throws -> FollowUpList {
        try CoreWire.decoder().decode(FollowUpList.self, from: try await followUps(request))
    }
    /// The conversation that works on it.
    func startFollowUp(id: String) async throws -> String {
        try CoreWire.decoder().decode(FollowUpStarted.self, from: try await followUps(.start(id))).sessionId
    }
}
