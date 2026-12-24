import Foundation
import HeronAvatar
import HeronPlaces

/// A place made from the owner's words, to try.
public struct ImaginedPlace: Decodable, Equatable, Sendable {
    public var place: HeronPlace
    /// What the model could not do, in its words.
    public var note: String?

    public init(place: HeronPlace, note: String? = nil) { (self.place, self.note) = (place, note) }
}

/// A ready-made helper.
public struct Starter: Decodable, Equatable, Identifiable, Sendable {
    public var id: String
    public var title: String
    public var personality: String
    public var expertise: [String]
}

/// A new bot before it is added: who it is and how it looks. It has no say in what it may do.
public struct BotDraft: Codable, Equatable, Sendable {
    public var name: String
    public var title: String
    public var personality: String
    public var expertise: [String]
    public var look: AgentLook
    /// The ready-made helper it began as. The computer knows how that one works.
    public var starter: String?

    public init(name: String, title: String = "", personality: String = "", expertise: [String] = [], look: AgentLook = .random(), starter: String? = nil) {
        (self.name, self.title, self.personality, self.expertise, self.look, self.starter) = (name, title, personality, expertise, look, starter)
    }

    private struct Identity: Codable { var title: String; var personality: String; var expertise: [String] }
    private enum Key: String, CodingKey { case name, identity, look, starter }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self), who = try c.decode(Identity.self, forKey: .identity)
        self.init(name: try c.decode(String.self, forKey: .name), title: who.title, personality: who.personality, expertise: who.expertise,
                  look: try c.decode(AgentLook.self, forKey: .look), starter: try c.decodeIfPresent(String.self, forKey: .starter))
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Key.self)
        try c.encode(name, forKey: .name)
        try c.encode(Identity(title: title, personality: personality, expertise: expertise), forKey: .identity)
        try c.encode(look.fields, forKey: .look)
        try c.encodeIfPresent(starter, forKey: .starter)
    }
}

/// A bot drawn up from the owner's words.
public struct DrawnBot: Decodable, Equatable, Sendable {
    public var draft: BotDraft
    public var note: String?

    public init(draft: BotDraft, note: String? = nil) { (self.draft, self.note) = (draft, note) }
}
