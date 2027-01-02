import SceneKit
import simd

/// One agent's body in the office: about 1.3 tall, facing +z. The office keeps the time and says where everybody is.
@MainActor
public final class OfficeCharacter {
    public let root = SCNNode()
    /// Called when the body has appeared.
    public var onReady: (() -> Void)?
    private let body: AvatarCharacter

    /// `now` builds the shapes at once, for a still picture. Otherwise the body appears when they are ready.
    public init(_ look: AgentLook, now: Bool = false) {
        body = AvatarCharacter(look: look, light: true, film: false, now: now, lamps: Self.lampCategory)
        root.addChildNode(body.node)
        body.whenReady = { [weak self] in self?.onReady?() }
    }

    /// Lamps with this category light the characters and nothing else in the room.
    public static let lampCategory = 1 << 4

    /// `mouth` is what a voice that can be heard does now. Without one, a talking mouth just moves.
    public func step(_ pose: OfficePose, seated: Bool, time: Float, dt: Float, still: Bool, mouth: AvatarMouth? = nil) {
        body.move(pose, seated: seated, time: time, dt: dt, still: still, mouth: mouth)
    }

    /// Gives it something to eat. False when that can't be shown.
    @discardableResult
    public func feed(_ treat: AvatarTreat) -> Bool { body.feed(treat) }
    public var isEating: Bool { body.isEating }

    /// The small thing an agent keeps on its desk.
    public static func trinket(_ kind: String, night: Bool) -> SCNNode {
        let s = OfficeShape()
        switch kind {
        case "lamp":
            s.cylinder(0.09, 0.1, 0.03, .ink, 0, 0.015, 0)
            s.cylinder(0.014, 0.014, 0.32, .ink, 0, 0.17, 0, rz: 0.2)
            s.cone(0.12, 0.13, .clay, 0.02, 0.35, 0, rz: -0.5)
        case "mug":
            s.cylinder(0.065, 0.055, 0.12, .white, 0, 0.06, 0)
            s.cylinder(0.055, 0.055, 0.01, OfficeColor(0x5B3A29), 0, 0.118, 0)
            s.ring(0.038, 0.012, .white, 0.075, 0.06, 0)
        case "books":
            s.box(0.26, 0.055, 0.19, .lagoon, 0, 0.028, 0, 0.012)
            s.box(0.23, 0.05, 0.17, .cream, 0.01, 0.08, 0, 0.012, ry: 0.2)
            s.box(0.24, 0.045, 0.17, .rose, 0, 0.128, 0, 0.012, ry: -0.12)
        case "duck":
            let yellow = OfficeColor(0xF3E27A)
            s.ball(0.085, yellow, 0, 0.07, 0, scale: v3(1.1, 0.8, 1))
            s.ball(0.058, yellow, 0.05, 0.155, 0)
            s.cone(0.022, 0.05, .beak, 0.115, 0.15, 0, rz: -.pi / 2)
            for side: Float in [-1, 1] { s.ball(0.009, .ink, 0.09, 0.17, side * 0.032, sides: 8, rows: 6) }
        default:
            s.cylinder(0.075, 0.055, 0.12, .clay, 0, 0.06, 0)
            for i in 0..<7 {
                let a = Float(i), leaf = OfficeColor(i % 2 == 1 ? 0x5E9A56 : 0x79B268)
                s.ball(0.07, leaf, cos(a * 0.9) * 0.055, 0.19 + Float(i % 3) * 0.03, sin(a * 0.9) * 0.055,
                       scale: v3(0.45, 1.25, 0.45), rx: sin(a) * 0.6, rz: cos(a) * 0.6, sides: 10, rows: 8)
            }
        }
        return s.node(OfficeLight.clay(night: night))
    }
}

/// The same number for the same words every time (FNV-1a), which Swift's own hash does not promise.
public enum OfficeHash {
    public static func of(_ text: String) -> Int {
        var h: UInt32 = 2_166_136_261
        for byte in text.utf8 { h = (h ^ UInt32(byte)) &* 16_777_619 }
        return Int(h)
    }
}
