import Foundation

/// A narrowing rule a starter suggests. It can only be `never` or `ask`.
public struct AgentStarterRule: Sendable, Equatable, Hashable {
    public var pattern: String
    public var verdict: String

    public init(pattern: String, verdict: String = "ask") {
        self.pattern = pattern
        self.verdict = verdict
    }

    /// One line for a compact preview, such as `ask mcp__gmail__*`.
    public var line: String {
        verdict.isEmpty ? pattern : "\(verdict) \(pattern)"
    }
}

/// A ready-made identity an agent can start from. The owner changes any of it before saving.
/// New fields from later cores are optional: an older daemon that omits them still decodes.
public struct AgentStarter: Sendable, Equatable, Identifiable {
    public var id: String
    public var title: String
    public var personality: String
    public var expertise: [String]
    public var instructions: String
    public var defaultName: String?
    public var look: AgentLook?
    public var skills: [String]
    public var suggestedApps: [String]
    public var suggestedRules: [AgentStarterRule]
    public var suggestedCeiling: String?
    public var suggestedHarness: String?
    public var roomStyle: String?

    public init(id: String, title: String, personality: String, expertise: [String], instructions: String,
                defaultName: String? = nil, look: AgentLook? = nil, skills: [String] = [], suggestedApps: [String] = [],
                suggestedRules: [AgentStarterRule] = [], suggestedCeiling: String? = nil, suggestedHarness: String? = nil,
                roomStyle: String? = nil) {
        self.id = id
        self.title = title
        self.personality = personality
        self.expertise = expertise
        self.instructions = instructions
        self.defaultName = defaultName
        self.look = look
        self.skills = skills
        self.suggestedApps = suggestedApps
        self.suggestedRules = suggestedRules
        self.suggestedCeiling = suggestedCeiling
        self.suggestedHarness = suggestedHarness
        self.roomStyle = roomStyle
    }

    /// `ask` or `readonly` only. `auto`, `yolo` and anything else become `ask`. Nil when the daemon sent nothing.
    public var safeSuggestedCeiling: PermissionMode? {
        Self.clampedCeiling(suggestedCeiling)
    }

    /// Starter ceilings stay at `ask` or `readonly`. A missing value stays nil so the form can keep its own default.
    public static func clampedCeiling(_ raw: String?) -> PermissionMode? {
        guard let raw else { return nil }
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "": return nil
        case "readonly": return .readonly
        case "ask", "auto", "yolo": return .ask
        default: return .ask
        }
    }

    /// Instructions with recommended skills appended, matching the phone create path. Skills already named are left as they are.
    public var instructionsWithSkills: String {
        let named = skills.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard !named.isEmpty else { return instructions }
        if instructions.contains("Recommended skills:") || named.allSatisfy({ instructions.contains($0) }) {
            return instructions
        }
        let line = "Recommended skills: \(named.joined(separator: ", "))"
        return instructions.isEmpty ? line : "\(instructions)\n\n\(line)"
    }

    /// The name to put in the field. A name the owner already typed is left alone.
    public static func prefilledName(current: String, userEdited: Bool, defaultName: String?, among agents: [NamedAgent] = []) -> String {
        if userEdited { return current }
        let suggested = defaultName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !suggested.isEmpty else { return current }
        for n in 1...99 {
            let name = n == 1 ? suggested : "\(suggested) \(n)"
            let id = NamedAgent.id(from: name)
            if !NamedAgent.isReservedName(name), !agents.contains(where: { $0.id == id || $0.matchesName(name) }) {
                return name
            }
        }
        return ""
    }
}

extension AgentStarter: Decodable {
    private enum Key: String, CodingKey {
        case id, title, personality, expertise, instructions, look, skills
        case defaultName, suggestedApps, suggestedRules, suggestedCeiling, suggestedHarness, roomStyle
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        id = try c.decode(String.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        personality = try c.decode(String.self, forKey: .personality)
        expertise = try c.decodeIfPresent([String].self, forKey: .expertise) ?? []
        instructions = try c.decodeIfPresent(String.self, forKey: .instructions) ?? ""
        defaultName = try c.decodeIfPresent(String.self, forKey: .defaultName)
        look = (try? c.decodeIfPresent(AgentLook.self, forKey: .look)) ?? nil
        skills = try c.decodeIfPresent([String].self, forKey: .skills) ?? []
        suggestedApps = try c.decodeIfPresent([String].self, forKey: .suggestedApps) ?? []
        suggestedRules = try Self.decodeRules(c)
        suggestedCeiling = try c.decodeIfPresent(String.self, forKey: .suggestedCeiling)
        suggestedHarness = try c.decodeIfPresent(String.self, forKey: .suggestedHarness)
        roomStyle = try c.decodeIfPresent(String.self, forKey: .roomStyle)
    }

    /// Rules arrive as `{pattern, verdict}` from the specialized templates, or as plain strings.
    private static func decodeRules(_ c: KeyedDecodingContainer<Key>) throws -> [AgentStarterRule] {
        guard c.contains(.suggestedRules), try !c.decodeNil(forKey: .suggestedRules) else { return [] }
        if let lines = try? c.decode([String].self, forKey: .suggestedRules) {
            return lines.map { AgentStarterRule(pattern: $0, verdict: "") }
        }
        return try c.decode([RuleWire].self, forKey: .suggestedRules).map(\.rule)
    }

    private struct RuleWire: Decodable {
        var pattern: String
        var verdict: String

        var rule: AgentStarterRule { AgentStarterRule(pattern: pattern, verdict: verdict) }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            pattern = try c.decode(String.self, forKey: .pattern)
            verdict = try c.decodeIfPresent(String.self, forKey: .verdict) ?? "ask"
        }

        private enum CodingKeys: String, CodingKey { case pattern, verdict }
    }
}
