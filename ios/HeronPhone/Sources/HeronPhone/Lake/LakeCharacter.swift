#if os(iOS)
import HeronAvatar
import SceneKit

/// What someone on the lake is doing.
enum LakeMood: Equatable, Sendable {
    case idle, listening, thinking, working, waiting, talking, cheering, waving, asleep, upset
}

/// Someone who lives on the lake. This is the one file that knows how a character is drawn.
@MainActor
final class LakeCharacter {
    /// The feet are at its origin and it faces +z.
    let root = SCNNode()
    let look: AgentLook
    private let body: OfficeCharacter
    private let page = LakeProps.page()
    private(set) var mood = LakeMood.idle
    private var since: Float = 0
    /// When the dive for a finished page began.
    private var diveAt: Float?
    private var hasHit = false
    /// The water breaks under the dive.
    var onSplash: (() -> Void)?

    init(_ look: AgentLook, night: Bool) {
        self.look = look
        body = OfficeCharacter(look, night: night)
        root.addChildNode(body.root)
        page.isHidden = true
        page.simdPosition = SIMD3(0, 0.62, 0.36)
        body.root.addChildNode(page)
    }

    var holdsPage: Bool {
        get { !page.isHidden }
        set { page.isHidden = !newValue }
    }

    func show(_ mood: LakeMood, at time: Float) {
        guard mood != self.mood else { return }
        (self.mood, since) = (mood, time)
    }

    /// Plunge into the water, and come up with a page.
    func dive(at time: Float, still: Bool) {
        if still { holdsPage = true } else { (diveAt, hasHit) = (time, false) }
    }

    func step(time: Float, dt: Float, still: Bool, mouth: AvatarMouth?) {
        var pose = pose(for: time - since)
        var lean: Float = 0, up: Float = 0, turn: Float = 0
        if let start = diveAt {
            let m = time - start
            // A look at the water, the plunge, up again, and joy.
            if m < 0.55 {
                (pose, lean, turn) = (.think, -0.12 * ease(m / 0.4), -0.9 * ease(m / 0.5))
            } else if m < 1.05 {
                let f = ease((m - 0.55) / 0.3)
                (pose, lean, up, turn) = (.cheer, -0.12 + 1.35 * f, -0.18 * f, -0.9)
            } else if m < 1.55 {
                let f = ease((m - 1.05) / 0.45)
                (pose, lean, up, turn) = (.cheer, 1.23 * (1 - f), -0.18 * (1 - f), -0.9 * (1 - f))
            } else if m < 4 {
                pose = .cheer
            } else {
                diveAt = nil
            }
            if m > 0.86, !hasHit {
                hasHit = true
                holdsPage = true
                onSplash?()
            }
        }
        body.root.simdOrientation = simd_quatf(angle: turn, axis: SIMD3(0, 1, 0)) * simd_quatf(angle: lean, axis: SIMD3(1, 0, 0))
        body.root.simdPosition = SIMD3(0, up, 0)
        body.step(pose, seated: false, time: time, dt: dt, still: still, mouth: mouth)
    }

    private func ease(_ x: Float) -> Float {
        let c = max(0, min(1, x))
        return c * c * (3 - 2 * c)
    }

    private func pose(for age: Float) -> OfficePose {
        switch mood {
        case .idle: .stand
        case .listening: .listen
        case .thinking: .think
        case .working: .type
        // A wave now and then, not all the time.
        case .waiting: age.truncatingRemainder(dividingBy: 7) < 1.9 ? .wave : .stand
        case .talking: .talk
        case .cheering: .cheer
        case .waving: .wave
        case .asleep, .upset: .slump
        }
    }
}

/// Homes on the water, and small things.
@MainActor
enum LakeProps {
    enum Home: CaseIterable { case raft, dock, pad }

    static func home(_ kind: Home, night: Bool) -> SCNNode {
        let s = OfficeShape()
        switch kind {
        case .raft:
            planks(s, 1.75, 1.35)
            pole(s, 0.8, -0.78, 0.4, -0.58, lean: -0.42)
            pole(s, 0.8, 0.02, 0.4, -0.58, lean: 0.42)
            s.box(0.05, 0.85, 0.95, .lagoon, -0.62, 0.42, -0.15, 0.02, rz: -0.52)
            s.box(0.05, 0.85, 0.95, OfficeColor(0x38ABA3), -0.16, 0.42, -0.15, 0.02, rz: 0.52)
            s.cylinder(0.012, 0.012, 1.05, wood, 0.80, 0.55, -0.55)
            s.box(0.3, 0.19, 0.012, .clay, 0.64, 0.96, -0.55, 0.004)
            s.cylinder(0.05, 0.045, 0.1, .white, 0.72, 0.12, 0.45)
        case .dock:
            planks(s, 1.6, 1.3)
            s.box(0.62, 0.34, 0.36, OfficeColor(0x9C744E), 0, 0.24, 0.44, 0.03)
            s.box(0.38, 0.02, 0.24, .night, 0, 0.42, 0.42, 0.008)
            s.box(0.38, 0.24, 0.02, .night, 0, 0.53, 0.55, 0.008, rx: 0.25)
            s.cylinder(0.014, 0.014, 1.35, .night, 0.68, 0.7, -0.5)
            s.box(0.24, 0.02, 0.24, .night, 0.68, 1.42, -0.5, 0.008)
            s.box(0.17, 0.2, 0.17, OfficeColor(0xFFE9C4), 0.68, 1.3, -0.5, 0.03)
            s.box(0.3, 0.22, 0.3, OfficeColor(0xC49767), -0.6, 0.18, -0.42, 0.03)
            s.box(0.24, 0.2, 0.24, OfficeColor(0xB98A5E), -0.6, 0.38, -0.42, 0.03)
        case .pad:
            s.cylinder(0.92, 0.86, 0.07, OfficeColor(0x5E9A4B), 0, 0.02, 0, sides: 40)
            s.cylinder(0.42, 0.40, 0.06, .reed, -1.15, 0, 0.35, sides: 30)
            s.cylinder(0.30, 0.28, 0.06, OfficeColor(0x6A9F4E), 1.1, 0, 0.55, sides: 30)
            for i in 0..<8 {
                let a: Float = Float(i) * 0.785
                let petal = OfficeColor(i % 2 == 1 ? 0xF3B9C8 : 0xFBE3EA)
                let x: Float = -0.62 + cos(a) * 0.1, z: Float = 0.28 + sin(a) * 0.1
                s.ball(0.09, petal, x, 0.15, z, scale: SIMD3<Float>(0.65, 1.25, 0.65))
            }
            s.ball(0.05, .white, -0.62, 0.2, 0.28)
        }
        return s.node(OfficeLight.clay(night: night))
    }

    private static let wood = OfficeColor(0x8F6A48)

    private static func pole(_ s: OfficeShape, _ long: Float, _ x: Float, _ y: Float, _ z: Float, lean: Float) {
        s.cylinder(0.016, 0.016, long, wood, x, y, z, rz: lean)
    }

    private static func planks(_ s: OfficeShape, _ w: Float, _ d: Float) {
        let count = Int((w / 0.3).rounded()), colors: [UInt32] = [0xB98A5E, 0xC49767, 0xAD7F55]
        let wide: Float = w / Float(count)
        for i in 0..<count {
            let x: Float = (Float(i) + 0.5) * wide - w / 2
            s.box(wide - 0.015, 0.09, d, OfficeColor(colors[i % 3]), x, 0.03, 0, 0.03)
        }
        for z: Float in [-d * 0.32, d * 0.32] { s.cylinder(0.13, 0.13, w + 0.1, wood, 0, -0.07, z, rz: .pi / 2) }
    }

    static func fish() -> SCNNode {
        let s = OfficeShape()
        s.ball(0.07, OfficeColor(0xC9D9E4), 0, 0, 0, scale: SIMD3<Float>(0.55, 0.8, 1.7))
        s.cone(0.06, 0.1, OfficeColor(0x8FB0C6), 0, 0, -0.15, rx: .pi / 2)
        for side: Float in [-1, 1] { s.ball(0.012, .ink, side * 0.03, 0.02, 0.08, sides: 8, rows: 6) }
        return s.node(OfficeLight.clay(night: false))
    }

    /// The finished page.
    static func page() -> SCNNode {
        let s = OfficeShape()
        s.box(0.34, 0.44, 0.012, OfficeColor(0xFFFDF8), 0, 0, 0, 0.005)
        for (i, w) in ([0.14, 0.24, 0.24, 0.18] as [Float]).enumerated() {
            s.box(w, 0.014, 0.004, OfficeColor(i == 0 ? 0x58504A : 0xC9C0B8), w / 2 - 0.13, 0.15 - Float(i) * 0.05, 0.008, 0.001)
        }
        s.cylinder(0.055, 0.055, 0.006, OfficeColor(0x24704F), 0, -0.12, 0.008, rx: .pi / 2)
        s.box(0.022, 0.05, 0.004, .white, 0.012, -0.115, 0.013, 0.001, rz: -0.7)
        s.box(0.022, 0.03, 0.004, .white, -0.018, -0.127, 0.013, 0.001, rz: 0.75)
        let node = s.node(OfficeLight.clay(night: false))
        node.simdOrientation = simd_quatf(angle: -0.12, axis: SIMD3(1, 0, 0))
        return node
    }
}
#endif
