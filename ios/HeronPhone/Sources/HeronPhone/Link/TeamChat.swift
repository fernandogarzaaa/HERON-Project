import Foundation
import HeronAvatar

/// A few bots that work on one job in one chat.
public struct TeamChat: Decodable, Equatable, Identifiable, Sendable {
    public struct Member: Decodable, Equatable, Sendable {
        public var name: String
        /// Who it is on the lake: a saved bot, "heron", or a guest.
        public var character: String
        public var look: AgentLook
        public var roles: [String]

        public init(name: String, character: String, look: AgentLook, roles: [String]) {
            (self.name, self.character, self.look, self.roles) = (name, character, look, roles)
        }
    }

    public struct Task: Decodable, Equatable, Identifiable, Sendable {
        public var id: Int
        public var title: String
        /// The member who does it, by name.
        public var owner: String
        /// "open", "review", "done" or "dropped".
        public var state: String

        public init(id: Int, title: String, owner: String, state: String) { (self.id, self.title, self.owner, self.state) = (id, title, owner, state) }
    }

    public enum Status: String, Decodable, Sendable {
        case working, waiting, done, stopped
        public init(from decoder: Decoder) throws { self = Status(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .stopped }
    }

    public var sessionId: String
    public var title: String?
    public var status: Status
    public var busy: Bool
    /// Whose turn it is, as a position in `members`, while the team works.
    public var turn: Int?
    public var members: [Member]
    public var tasks: [Task]

    public var id: String { sessionId }

    public init(sessionId: String, title: String?, status: Status, busy: Bool, turn: Int? = nil, members: [Member], tasks: [Task] = []) {
        (self.sessionId, self.title, self.status, self.busy, self.turn, self.members, self.tasks) = (sessionId, title, status, busy, turn, members, tasks)
    }

    /// Who has the word now.
    public var speaker: Member? { busy ? turn.flatMap { members.indices.contains($0) ? members[$0] : nil } : nil }

    /// "Willow, Reed and Mango".
    public var names: String { members.map(\.name).formatted(.list(type: .and)) }

    /// One post of the chat, without the line that says whose it is.
    public struct Post: Equatable, Sendable {
        public var name: String
        public var about: String
        public var text: String

        /// A notice has no role, even when an account on the team is also named Heron.
        func speaker(in members: [Member], mainName: String) -> (name: String, look: AgentLook?) {
            if name == "Heron", about.isEmpty { return (mainName, nil) }
            return (name, members.first { $0.name == name }?.look)
        }
    }

    /// Reads the first line of a post, "**Willow** · builder · model". Nil when no member's name is in it.
    static func notice(_ whole: String) -> Post? {
        let heading = "**Heron**\n\n"
        guard whole.hasPrefix(heading) else { return nil }
        return Post(name: "Heron", about: "", text: whole.dropFirst(heading.count).trimmingCharacters(in: .whitespacesAndNewlines))
    }

    public func post(_ whole: String) -> Post? {
        if let notice = Self.notice(whole) { return notice }
        guard whole.hasPrefix("**") else { return nil }
        let inner = whole.dropFirst(2)
        guard let end = inner.range(of: "**") else { return nil }
        let name = String(inner[..<end.lowerBound]), rest = inner[end.upperBound...], head = rest.prefix { $0 != "\n" }
        guard members.contains(where: { $0.name == name }), head.isEmpty || head.hasPrefix(" · ") else { return nil }
        if name == "Heron", head.dropFirst(3).isEmpty { return nil }
        return Post(name: name, about: String(head.dropFirst(3)), text: rest.dropFirst(head.count).trimmingCharacters(in: .whitespacesAndNewlines))
    }
}

extension Transcript {
    func teamNotice(_ text: String, openID: String?) -> TeamChat.Post? {
        guard team, id == openID else { return nil }
        return TeamChat.notice(text)
    }
}

struct TeamList: Decodable { var teams: [TeamChat] }
