import Foundation
import HeronAvatar

/// What Heron wears on the RealityKit stage: the same look the Mac keeps, plus a PBR finish.
/// Named apart from `Wardrobe` in `Link/Models.swift`, which is the computer's list of looks.
public struct StageWardrobe: Codable, Equatable, Sendable {
    public var look: AgentLook
    public var finish: PBRFinish

    public init(look: AgentLook = AgentLook(), finish: PBRFinish = .satin) {
        (self.look, self.finish) = (look, finish)
    }

    public static func clean(_ wardrobe: StageWardrobe) -> StageWardrobe {
        var next = wardrobe
        if !AgentLook.bodies.contains(next.look.body) { next.look.body = "heron" }
        if AgentLook.hex(next.look.color) == nil, !AgentLook.colors.contains(next.look.color) { next.look.color = "slate" }
        if AgentLook.hex(next.look.outfit) == nil, !AgentLook.colors.contains(next.look.outfit) { next.look.outfit = "clay" }
        if !AgentLook.hats.contains(next.look.hat) { next.look.hat = "none" }
        if !AgentLook.glassesKinds.contains(next.look.glasses) { next.look.glasses = "none" }
        if !AgentLook.wears.contains(next.look.wear) { next.look.wear = next.look.body == "heron" ? "scarf" : "none" }
        return next
    }

    private enum Key: String, CodingKey { case look, finish }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        look = try c.decodeIfPresent(AgentLook.self, forKey: .look) ?? AgentLook()
        finish = try c.decodeIfPresent(PBRFinish.self, forKey: .finish) ?? .satin
        self = Self.clean(self)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Key.self)
        try c.encode(LookBox(look), forKey: .look)
        try c.encode(finish, forKey: .finish)
    }
}

/// `AgentLook` is decoded everywhere; this writes the same keys so Dress-Up can keep it.
private struct LookBox: Encodable {
    var body, color, outfit, skin, hair, hat, glasses, face, wear, mark, build, desk: String

    init(_ look: AgentLook) {
        (body, color, outfit, skin, hair) = (look.body, look.color, look.outfit, look.skin, look.hair)
        (hat, glasses, face, wear, mark) = (look.hat, look.glasses, look.face, look.wear, look.mark)
        (build, desk) = (look.build, look.desk)
    }
}
