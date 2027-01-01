import Foundation

/// How an agent looks: one choice from each list, and two colours. The lists are the core's (`src/looks.rs`), which
/// checks every look before it saves it.
public struct AgentLook: Sendable, Equatable, Hashable, Decodable {
    public var body = "heron"
    /// One of `colors`, or `#rrggbb`.
    public var color = "slate"
    /// One of `colors`, or `#rrggbb`.
    public var outfit = "clay"
    /// Used by `person` only.
    public var skin = "s2"
    /// Used by `person` only.
    public var hair = "short"
    public var hat = "none"
    public var glasses = "none"
    public var face = "none"
    public var wear = "scarf"
    public var mark = "none"
    public var build = "regular"
    public var desk = "plant"

    /// Heron's own first look.
    public init() {}

    private enum Key: String, CodingKey { case body, color, outfit, skin, hair, hat, glasses, face, wear, mark, build, desk }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        body = try c.decodeIfPresent(String.self, forKey: .body) ?? body
        color = try c.decodeIfPresent(String.self, forKey: .color) ?? color
        outfit = try c.decodeIfPresent(String.self, forKey: .outfit) ?? outfit
        skin = try c.decodeIfPresent(String.self, forKey: .skin) ?? skin
        hair = try c.decodeIfPresent(String.self, forKey: .hair) ?? hair
        hat = try c.decodeIfPresent(String.self, forKey: .hat) ?? hat
        glasses = try c.decodeIfPresent(String.self, forKey: .glasses) ?? glasses
        face = try c.decodeIfPresent(String.self, forKey: .face) ?? face
        // The heron comes with its scarf. Nobody else does.
        wear = try c.decodeIfPresent(String.self, forKey: .wear) ?? (body == "heron" ? "scarf" : "none")
        mark = try c.decodeIfPresent(String.self, forKey: .mark) ?? mark
        build = try c.decodeIfPresent(String.self, forKey: .build) ?? build
        desk = try c.decodeIfPresent(String.self, forKey: .desk) ?? desk
    }

    public static let bodies = ["heron", "robot", "cat", "person", "dog", "fox", "bear", "rabbit", "owl", "dragon", "frog"]
    public static let colors = ["slate", "sky", "lagoon", "reed", "rose", "clay", "cream", "night"]
    public static let skins = ["s1", "s2", "s3", "s4", "s5"]
    public static let hairs = ["short", "long", "curly", "bun", "spiky", "bald"]
    public static let hats = ["none", "cap", "beanie", "headphones", "party", "flower", "tophat", "crown", "wizard", "cowboy", "hardhat", "chef", "graduate", "santa"]
    public static let glassesKinds = ["none", "round", "shades", "goggles", "monocle", "eyepatch"]
    public static let faces = ["none", "moustache", "beard", "blush", "freckles"]
    public static let wears = ["none", "scarf", "tie", "bowtie", "cape", "backpack"]
    public static let marks = ["none", "star", "heart", "bolt", "moon", "leaf"]
    public static let builds = ["regular", "small", "tall", "round"]
    public static let desks = ["plant", "lamp", "mug", "books", "duck"]

    /// The number in `#rrggbb`, or nil when `text` is anything else.
    public static func hex(_ text: String) -> UInt32? {
        guard text.count == 7, text.hasPrefix("#") else { return nil }
        let digits = text.dropFirst()
        guard digits.allSatisfy({ $0.isASCII && $0.isHexDigit }) else { return nil }
        return UInt32(digits, radix: 16)
    }

    /// "Surprise me". Half of the extras stay off, so a character is not wearing everything at once.
    public static func random() -> AgentLook {
        func extra(_ values: [String]) -> String { Bool.random() ? "none" : values.randomElement() ?? "none" }
        var look = AgentLook()
        look.body = bodies.randomElement() ?? look.body
        look.color = colors.randomElement() ?? look.color
        look.outfit = colors.filter { $0 != look.color }.randomElement() ?? look.outfit
        look.skin = skins.randomElement() ?? look.skin
        look.hair = hairs.randomElement() ?? look.hair
        look.hat = extra(hats)
        look.glasses = extra(glassesKinds)
        look.face = extra(faces)
        look.wear = extra(wears)
        look.mark = extra(marks)
        look.build = builds.randomElement() ?? look.build
        look.desk = desks.randomElement() ?? look.desk
        return look
    }
}
