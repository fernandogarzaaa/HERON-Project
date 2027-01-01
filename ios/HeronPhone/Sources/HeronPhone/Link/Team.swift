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

/// A narrowing rule a starter suggests. It can only be `never` or `ask`.
public struct StarterRule: Equatable, Hashable, Sendable {
    public var pattern: String
    public var verdict: String

    public init(pattern: String, verdict: String = "ask") {
        (self.pattern, self.verdict) = (pattern, verdict)
    }

    public var line: String { verdict.isEmpty ? pattern : "\(verdict) \(pattern)" }
}

/// A ready-made helper. Later cores add optional template fields; an older one that omits them still decodes.
public struct Starter: Equatable, Identifiable, Sendable {
    public var id: String
    public var title: String
    public var personality: String
    public var expertise: [String]
    public var defaultName: String?
    public var look: AgentLook?
    public var skills: [String]
    public var suggestedApps: [String]
    public var suggestedRules: [StarterRule]
    public var suggestedCeiling: String?
    public var suggestedHarness: String?
    public var roomStyle: String?

    public init(id: String, title: String, personality: String, expertise: [String], defaultName: String? = nil, look: AgentLook? = nil,
                skills: [String] = [], suggestedApps: [String] = [], suggestedRules: [StarterRule] = [], suggestedCeiling: String? = nil,
                suggestedHarness: String? = nil, roomStyle: String? = nil) {
        (self.id, self.title, self.personality, self.expertise) = (id, title, personality, expertise)
        (self.defaultName, self.look, self.skills) = (defaultName, look, skills)
        (self.suggestedApps, self.suggestedRules, self.suggestedCeiling) = (suggestedApps, suggestedRules, suggestedCeiling)
        (self.suggestedHarness, self.roomStyle) = (suggestedHarness, roomStyle)
    }

    /// `ask` or `readonly` only. `auto`, `yolo` and anything else become `ask`. Nil when the computer sent nothing.
    public var safeSuggestedCeiling: String? { Self.clampedCeiling(suggestedCeiling) }

    public static func clampedCeiling(_ raw: String?) -> String? {
        guard let raw else { return nil }
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "": return nil
        case "readonly": return "readonly"
        case "ask", "auto", "yolo": return "ask"
        default: return "ask"
        }
    }

    /// The name to put in the field. A name the owner already typed is left alone.
    public static func prefilledName(current: String, userEdited: Bool, defaultName: String?, fallback: String) -> String {
        if userEdited { return current }
        let suggested = defaultName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !suggested.isEmpty { return suggested }
        let legacy = fallback.trimmingCharacters(in: .whitespacesAndNewlines)
        return legacy.isEmpty ? current : legacy
    }
}

extension Starter: Decodable {
    private enum Key: String, CodingKey {
        case id, title, personality, expertise, look, skills
        case defaultName, suggestedApps, suggestedRules, suggestedCeiling, suggestedHarness, roomStyle
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        id = try c.decode(String.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        personality = try c.decode(String.self, forKey: .personality)
        expertise = try c.decodeIfPresent([String].self, forKey: .expertise) ?? []
        defaultName = try c.decodeIfPresent(String.self, forKey: .defaultName)
        look = (try? c.decodeIfPresent(AgentLook.self, forKey: .look)) ?? nil
        skills = try c.decodeIfPresent([String].self, forKey: .skills) ?? []
        suggestedApps = try c.decodeIfPresent([String].self, forKey: .suggestedApps) ?? []
        suggestedRules = try Self.decodeRules(c)
        suggestedCeiling = try c.decodeIfPresent(String.self, forKey: .suggestedCeiling)
        suggestedHarness = try c.decodeIfPresent(String.self, forKey: .suggestedHarness)
        roomStyle = try c.decodeIfPresent(String.self, forKey: .roomStyle)
    }

    private static func decodeRules(_ c: KeyedDecodingContainer<Key>) throws -> [StarterRule] {
        guard c.contains(.suggestedRules), try !c.decodeNil(forKey: .suggestedRules) else { return [] }
        if let lines = try? c.decode([String].self, forKey: .suggestedRules) {
            return lines.map { StarterRule(pattern: $0, verdict: "") }
        }
        return try c.decode([RuleWire].self, forKey: .suggestedRules).map(\.rule)
    }

    private struct RuleWire: Decodable {
        var pattern: String
        var verdict: String
        var rule: StarterRule { StarterRule(pattern: pattern, verdict: verdict) }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            pattern = try c.decode(String.self, forKey: .pattern)
            verdict = try c.decodeIfPresent(String.self, forKey: .verdict) ?? "ask"
        }

        private enum CodingKeys: String, CodingKey { case pattern, verdict }
    }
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

/// The account and the model a bot answers with. The empty account is the one in Settings on the computer,
/// and the empty model is the account's usual one.
public struct ModelPick: Codable, Equatable, Sendable {
    public var account: String
    public var model: String

    public init(account: String = "", model: String = "") { (self.account, self.model) = (account, model) }
}

/// The models set up on the computer, and what each bot answers with. Only names: how the computer signs in to them stays there.
public struct ModelMenu: Decodable, Equatable, Sendable {
    public struct Choice: Decodable, Equatable, Identifiable, Sendable {
        public var id: String
        public var name: String
        /// Who reads what a bot writes and is told there. Nil when it stays on the computer.
        public var company: String?
        /// The usual model. Empty when the account decides that itself.
        public var model: String
        public var models: [String]
        /// The computer can ask for the whole list.
        public var more: Bool
        /// False until the owner finishes setting it up on the computer.
        public var ready: Bool
    }

    public var choices: [Choice]
    public var bots: [String: ModelPick]

    public init(choices: [Choice] = [], bots: [String: ModelPick] = [:]) { (self.choices, self.bots) = (choices, bots) }

    public func pick(of bot: String) -> ModelPick { bots[bot] ?? ModelPick() }

    /// Such as "Claude, claude-opus-5-6".
    public func words(_ pick: ModelPick) -> String? {
        guard let choice = choices.first(where: { $0.id == pick.account }) else { return nil }
        let model = pick.model.isEmpty ? choice.model : pick.model
        return model.isEmpty ? choice.name : "\(choice.name), \(model)"
    }
}
