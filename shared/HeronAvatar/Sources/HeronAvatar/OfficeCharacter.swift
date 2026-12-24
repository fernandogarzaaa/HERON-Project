import SceneKit
import simd

/// What a character's body is doing.
public enum OfficePose: Sendable { case stand, walk, sit, type, think, talk, wave, cheer, slump, sip, listen }

/// One agent's body: about 1.3 tall, facing +z. The hips carry the torso and the legs, the torso carries the head and arms.
/// `step` says where each joint is going and eases it there, so every change of mind is a smooth movement.
@MainActor
public final class OfficeCharacter {
    public let root = SCNNode()
    private let hips = SCNNode(), torso = SCNNode(), head = SCNNode()
    private var armL = SCNNode(), armR = SCNNode(), legL = SCNNode(), legR = SCNNode()
    private var tail: SCNNode?, cape: SCNNode?, wingL: SCNNode?, wingR: SCNNode?, beak: SCNNode?, mouth: SCNNode?
    private var eyes: [SCNNode] = []
    private let seed: Float
    private var blink: Float
    /// How wide the mouth is.
    private var grin: Float = 1.1
    private let wags: Bool

    private struct Joints {
        var y: Float = 0, lean: Float = 0, hx: Float = 0, hy: Float = 0, hz: Float = 0
        var lx: Float = 0.05, rx: Float = 0.05, lz: Float = 0.12, rz: Float = 0.12
        var ll: Float = 0, lr: Float = 0, hop: Float = 0, open: Float = 0, wide: Float = 0
    }
    private var now = Joints()

    public init(_ look: AgentLook, night: Bool) {
        seed = Float(OfficeHash.of("\(look)") % 1000) / 100
        blink = 1 + seed.truncatingRemainder(dividingBy: 3)
        wags = look.body == "dog"
        let clay = OfficeLight.clay(night: night)
        root.addChildNode(hips)
        hips.addChildNode(torso)
        torso.addChildNode(head)
        build(CharacterTraits(look), clay)
        step(.stand, seated: false, time: 0, dt: 10, still: true)
    }

    private func joint(_ parent: SCNNode, _ x: Float, _ y: Float, _ z: Float, _ shape: OfficeShape, _ clay: SCNMaterial) -> SCNNode {
        let node = SCNNode()
        node.simdPosition = v3(x, y, z)
        node.addChildNode(shape.node(clay))
        parent.addChildNode(node)
        return node
    }

    private func build(_ traits: CharacterTraits, _ clay: SCNMaterial) {
        hips.simdScale = traits.stretch
        let bird = traits.bird, robot = traits.robot
        let apart: Float = bird ? 0.085 : 0.105
        legL = joint(hips, -apart, 0.30, 0, CharacterBody.leg(traits), clay)
        legR = joint(hips, apart, 0.30, 0, CharacterBody.leg(traits), clay)

        torso.simdPosition = v3(0, 0.30, 0)
        torso.addChildNode(CharacterBody.torso(traits).node(clay))
        if traits.look.wear == "cape" { cape = joint(torso, 0, traits.neck - 0.02, -traits.collar - 0.02, CharacterBody.cape(traits), clay) }
        if let shape = CharacterBody.tail(traits) { tail = joint(torso, 0, 0.06, -0.17, shape, clay) }
        if traits.dragon {
            wingL = joint(torso, -0.1, 0.36, -0.22, CharacterBody.wing(traits, side: -1), clay)
            wingR = joint(torso, 0.1, 0.36, -0.22, CharacterBody.wing(traits, side: 1), clay)
        }
        let shoulder: Float = robot ? 0.29 : bird ? 0.235 : 0.245
        armL = joint(torso, -shoulder, 0.38, 0, CharacterBody.arm(traits), clay)
        armR = joint(torso, shoulder, 0.38, 0, CharacterBody.arm(traits), clay)

        let top = CharacterHead(traits)
        head.simdPosition = v3(0, robot ? 0.5 : traits.heron ? 0.55 : 0.46, 0)
        head.addChildNode(top.shape.node(clay))
        face(top, dark: OfficeLight.flat(robot ? OfficeColor(0x8FE3F2) : .ink), clay)
    }

    /// The face moves, so it is apart.
    private func face(_ top: CharacterHead, dark: SCNMaterial, _ clay: SCNMaterial) {
        func dot(_ radius: Float, _ at: SIMD3<Float>) -> SCNNode {
            let sphere = SCNSphere(radius: CGFloat(radius))
            sphere.segmentCount = 16
            sphere.materials = [dark]
            let node = SCNNode(geometry: sphere)
            node.castsShadow = false
            node.simdPosition = at
            head.addChildNode(node)
            return node
        }
        for side: Float in [-1, 1] { eyes.append(dot(top.eyeSize, v3(side * top.eye.x, top.eye.y, top.eye.z))) }
        if let at = top.mouth { mouth = dot(0.036, at) }
        grin = top.grin
        if let jaw = top.jaw { beak = joint(head, jaw.at.x, jaw.at.y, jaw.at.z, jaw.shape, clay) }
    }

    /// `mouth` is what a voice that can be heard does now. Without one, a talking mouth just moves.
    public func step(_ pose: OfficePose, seated: Bool, time: Float, dt: Float, still: Bool, mouth heard: AvatarMouth? = nil) {
        let t = time + seed
        func s(_ f: Float) -> Float { still ? 0 : sin(t * f) }
        var p = Joints()
        if seated { p.y = 0.02; p.ll = -1.5; p.lr = -1.5; p.lx = -0.55; p.rx = -0.55 }
        p.hop = s(2) * 0.006
        p.hy = s(0.43) * 0.22
        switch pose {
        case .stand, .sit: break
        case .walk:
            let swing = sin(t * 9.5)
            p.ll = swing * 0.75; p.lr = -p.ll; p.lx = p.lr * 0.8; p.rx = p.ll * 0.8
            p.hop = abs(cos(t * 9.5)) * 0.045; p.lean = 0.07; p.hy = 0; p.hz = swing * 0.03
        case .type:
            p.lx = -1.12 + s(17) * 0.13
            p.rx = -1.12 + (still ? 0 : sin(t * 17 + 2.2) * 0.13)
            p.lz = -0.12; p.rz = -0.12; p.lean = 0.1
            p.hx = 0.14 + s(1.3) * 0.05; p.hy = s(0.7) * 0.12
        case .think:
            p.rx = -2.0; p.rz = -0.42; p.lx = seated ? -0.95 : -0.4
            p.hz = 0.16 + s(0.9) * 0.05; p.hx = -0.12; p.hy = 0.22 + s(0.6) * 0.15
        case .talk:
            p.lx = -0.9 + s(3.1) * 0.35; p.rx = -1.0 + s(2.3) * 0.45
            p.lz = 0.3 + s(1.9) * 0.15; p.rz = 0.3 + s(2.7) * 0.15
            p.hx = s(4.3) * 0.06; p.hy = s(1.1) * 0.25
            p.open = still ? 0.6 : 0.35 + 0.65 * abs(sin(t * 9) * sin(t * 3.7))
        case .listen: p.hx = 0.03 + max(0, s(1.6)) * 0.09; p.hy = 0; p.hz = s(0.5) * 0.08
        case .wave:
            p.rz = 2.65 + s(7) * 0.32; p.rx = 0; p.hz = -0.1 + s(3.5) * 0.05
            p.hop = max(0, s(3.5)) * 0.035; p.hy = 0; p.hx = -0.12
        case .cheer:
            p.lz = 2.6 + s(11) * 0.2; p.rz = p.lz; p.lx = 0; p.rx = 0
            p.hop = abs(s(6.5)) * 0.2; p.hx = -0.15; p.open = 0.8; p.hy = 0
        case .slump: p.lean = 0.3; p.hx = 0.42; p.hy = s(0.8) * 0.18; p.lx = -0.75; p.rx = -0.75
        case .sip:
            let lift = max(0, s(0.8))
            p.rx = -1.45 - lift * 0.65; p.rz = -0.32; p.hx = -lift * 0.12
        }
        if let heard, !still {
            if pose == .talk { p.hx += heard.stress * 0.13 }
            if pose != .cheer { p.open = heard.open }
        }
        let speed: Float = pose == .walk || pose == .type ? 22 : 10
        let k = still ? 1 : 1 - exp(-speed * dt), ky = still ? 1 : 1 - exp(-9 * dt)
        now.y += (p.y - now.y) * ky
        now.lean += (p.lean - now.lean) * k
        now.hx += (p.hx - now.hx) * k
        now.hy += (p.hy - now.hy) * k
        now.hz += (p.hz - now.hz) * k
        now.lx += (p.lx - now.lx) * k
        now.rx += (p.rx - now.rx) * k
        now.lz += (p.lz - now.lz) * k
        now.rz += (p.rz - now.rz) * k
        now.ll += (p.ll - now.ll) * k
        now.lr += (p.lr - now.lr) * k
        now.hop += (p.hop - now.hop) * k
        // Lips are quicker than limbs.
        now.open += (p.open - now.open) * (heard == nil || still ? k : 1 - exp(-45 * dt))
        now.wide += ((still ? 0 : heard?.wide ?? 0) - now.wide) * k

        let ax = v3(1, 0, 0), az = v3(0, 0, 1)
        hips.simdPosition = v3(0, now.y + now.hop, 0)
        torso.simdOrientation = simd_quatf(angle: now.lean, axis: ax)
        head.simdOrientation = OfficeShape.rotation(now.hx, now.hy, now.hz)
        armL.simdOrientation = simd_quatf(angle: -now.lz, axis: az) * simd_quatf(angle: now.lx, axis: ax)
        armR.simdOrientation = simd_quatf(angle: now.rz, axis: az) * simd_quatf(angle: now.rx, axis: ax)
        legL.simdOrientation = simd_quatf(angle: now.ll, axis: ax)
        legR.simdOrientation = simd_quatf(angle: now.lr, axis: ax)
        if !still {
            blink -= dt
            if blink < -0.13 { blink = Float.random(in: 1.6...5.1) }
        }
        let lid: Float = blink < 0 && !still ? 0.12 : pose == .slump ? 0.5 : 1.25
        for eye in eyes { eye.simdScale = v3(1, lid, 0.5) }
        mouth?.simdScale = v3(grin * (1 + now.wide * 0.3), 0.22 + now.open * 0.85, 0.4)
        beak?.simdOrientation = simd_quatf(angle: now.open * 0.3, axis: ax)
        let glad = wags && (pose == .wave || pose == .cheer || pose == .talk)
        tail?.simdOrientation = OfficeShape.rotation(0, s(glad ? 13 : 1.7) * 0.4, s(1.1) * 0.25)
        if let cape {
            var swing: Float = 0.02 + max(0, s(0.9)) * 0.07
            if seated { swing = 0.12 }
            if pose == .walk { swing = 0.55 + s(7) * 0.08 }
            cape.simdOrientation = simd_quatf(angle: swing + now.hop * 2, axis: ax)
        }
        if let wingL, let wingR {
            let flap: Float = pose == .cheer || pose == .walk ? s(12) * 0.45 : s(1.3) * 0.1
            let spread: Float = 0.35 + flap, up = v3(0, 1, 0)
            wingL.simdOrientation = simd_quatf(angle: -spread, axis: up)
            wingR.simdOrientation = simd_quatf(angle: spread, axis: up)
        }
    }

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
