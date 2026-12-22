import SceneKit
import simd
import HeronCore

/// What a character's body is doing.
enum OfficePose { case stand, walk, sit, type, think, talk, wave, cheer, slump, sip, listen }

/// One agent's body: about 1.3 tall, facing +z. The hips carry the torso and the legs, the torso carries the head and arms.
/// `step` says where each joint is going and eases it there, so every change of mind is a smooth movement.
@MainActor
final class OfficeCharacter {
    let root = SCNNode()
    private let hips = SCNNode(), torso = SCNNode(), head = SCNNode()
    private var armL = SCNNode(), armR = SCNNode(), legL = SCNNode(), legR = SCNNode()
    private var tail: SCNNode?, beak: SCNNode?, mouth: SCNNode?
    private var eyes: [SCNNode] = []
    private let seed: Float
    private var blink: Float

    private struct Joints {
        var y: Float = 0, lean: Float = 0, hx: Float = 0, hy: Float = 0, hz: Float = 0
        var lx: Float = 0.05, rx: Float = 0.05, lz: Float = 0.12, rz: Float = 0.12
        var ll: Float = 0, lr: Float = 0, hop: Float = 0, open: Float = 0
    }
    private var now = Joints()

    init(_ look: AgentLook, night: Bool) {
        seed = Float(OfficeHash.of("\(look)") % 1000) / 100
        blink = 1 + seed.truncatingRemainder(dividingBy: 3)
        let clay = OfficeLight.clay(night: night)
        root.addChildNode(hips)
        hips.addChildNode(torso)
        torso.addChildNode(head)
        build(look, clay)
        step(.stand, seated: false, time: 0, dt: 10, still: true)
    }

    private func joint(_ parent: SCNNode, _ x: Float, _ y: Float, _ z: Float, _ shape: OfficeShape, _ clay: SCNMaterial) -> SCNNode {
        let node = SCNNode()
        node.simdPosition = SIMD3(x, y, z)
        node.addChildNode(shape.node(clay))
        parent.addChildNode(node)
        return node
    }

    private func build(_ look: AgentLook, _ clay: SCNMaterial) {
        let main = OfficeColor.named(look.color), fit = OfficeColor.named(look.outfit), skin = OfficeColor.skin(look.skin)
        let bird = look.body == "heron", robot = look.body == "robot", cat = look.body == "cat", person = look.body == "person"
        let half = Float.pi / 2

        // legs
        func leg(_ side: Float) -> SCNNode {
            let s = OfficeShape()
            if bird {
                s.cylinder(0.028, 0.028, 0.28, .beak, 0, -0.13, 0)
                s.box(0.13, 0.035, 0.19, .beak, 0, -0.283, 0.05, 0.017)
            } else {
                let trousers = person ? OfficeColor(0x46566A) : robot ? main.shaded(-0.12) : main
                let shoe = robot ? fit.shaded(-0.05) : OfficeColor.white
                s.pill(0.078, 0.13, trousers, 0, -0.13, 0)
                s.box(0.16, 0.09, 0.22, shoe, 0, -0.255, 0.035, 0.044)
            }
            return joint(hips, side * (bird ? 0.085 : 0.105), 0.30, 0, s, clay)
        }
        legL = leg(-1)
        legR = leg(1)

        // torso
        let b = OfficeShape()
        torso.simdPosition = SIMD3(0, 0.30, 0)
        if robot {
            b.box(0.46, 0.44, 0.36, main, 0, 0.23, 0, 0.12)
            b.box(0.26, 0.18, 0.05, main.shaded(0.12), 0, 0.27, 0.17, 0.024)
            b.ball(0.034, fit, -0.06, 0.27, 0.2)
            b.box(0.09, 0.03, 0.02, .ink, 0.05, 0.29, 0.198, 0.009)
            b.box(0.09, 0.03, 0.02, .ink, 0.05, 0.245, 0.198, 0.009)
            b.cylinder(0.09, 0.09, 0.1, main.shaded(-0.15), 0, 0.47, 0)
        } else if bird {
            b.ball(0.25, main, 0, 0.21, -0.03, scale: SIMD3(1, 0.98, 1.08))
            b.ball(0.2, .white, 0, 0.2, 0.09, scale: SIMD3(0.95, 1.05, 0.85))
            b.cone(0.13, 0.3, main.shaded(-0.08), 0, 0.17, -0.33, rx: -1.9)
            b.cylinder(0.085, 0.13, 0.2, .white, 0, 0.44, 0.02)
            b.ring(0.112, 0.045, fit, 0, 0.46, 0.02, rx: half)
            b.box(0.09, 0.2, 0.04, fit, 0.09, 0.35, 0.15, 0.019, rx: -0.25, rz: 0.2)
        } else {
            b.pill(0.215, 0.13, fit, 0, 0.24, 0, scale: SIMD3(1, 1, 0.88))
            b.ring(0.12, 0.035, fit.shaded(0.08), 0, 0.445, 0, rx: half)
        }
        torso.addChildNode(b.node(clay))
        if cat {
            let s = OfficeShape()
            let curve: [SIMD3<Float>] = [SIMD3(0, 0, 0), SIMD3(0, 0.02, -0.16), SIMD3(0, 0.18, -0.26), SIMD3(0, 0.36, -0.2)]
            s.tube(curve, 0.042, main)
            s.ball(0.048, .white, 0, 0.36, -0.2)
            tail = joint(torso, 0, 0.06, -0.17, s, clay)
        }

        // arms, or wings
        func arm(_ side: Float) -> SCNNode {
            let s = OfficeShape()
            if bird {
                s.ball(0.17, main.shaded(-0.06), 0, -0.13, -0.01, scale: SIMD3(0.4, 1.12, 0.78))
                s.ball(0.12, .ink, 0, -0.27, -0.02, scale: SIMD3(0.35, 0.8, 0.7))
            } else {
                s.pill(0.062, 0.17, robot ? main.shaded(-0.12) : fit, 0, -0.12, 0)
                s.ball(0.073, robot ? fit : person ? skin : .white, 0, -0.27, 0)
            }
            return joint(torso, side * (robot ? 0.29 : bird ? 0.235 : 0.245), 0.38, 0, s, clay)
        }
        armL = arm(-1)
        armR = arm(1)

        // head
        head.simdPosition = SIMD3(0, robot ? 0.5 : bird ? 0.55 : 0.46, 0)
        let h = OfficeShape()
        let bare = ["none", "headphones", "flower"].contains(look.hat)
        var eyeZ: Float = 0.262, eyeY: Float = 0.27, eyeX: Float = 0.105, top: Float = 0.55, wide: Float = 0.3
        if robot {
            h.box(0.62, 0.48, 0.46, main, 0, 0.26, 0, 0.15)
            h.box(0.5, 0.33, 0.06, OfficeColor(0x25303B), 0, 0.26, 0.215, 0.028)
            for side: Float in [-1, 1] { h.cylinder(0.06, 0.06, 0.06, fit, side * 0.325, 0.26, 0, rz: half) }
            top = 0.49; wide = 0.34; eyeZ = 0.247; eyeY = 0.29
            if look.hat == "none" {
                h.cylinder(0.014, 0.014, 0.16, .ink, 0, 0.57, 0)
                h.ball(0.045, fit, 0, 0.67, 0)
            }
        } else if bird {
            top = 0.45; wide = 0.235; eyeZ = 0.178; eyeY = 0.255; eyeX = 0.115
            h.ball(0.235, .white, 0, 0.22, 0, scale: SIMD3(1, 0.97, 1))
            h.ball(0.242, main, 0, 0.222, -0.012, rx: -0.35, cap: 1.15)
            h.cone(0.062, 0.46, .beak, 0, 0.185, 0.41, rx: half + 0.06)
            if bare {
                h.cone(0.03, 0.34, main, -0.03, 0.38, -0.29, rx: -2.0, rz: -0.15)
                h.cone(0.03, 0.34, main, 0.03, 0.38, -0.29, rx: -2.0, rz: 0.15)
                h.cone(0.03, 0.34, .ink, 0, 0.38, -0.29, rx: -2.0)
            }
        } else {
            h.ball(0.3, person ? skin : main, 0, 0.26, 0, scale: SIMD3(1, 0.94, 0.94))
            if cat {
                for side: Float in [-1, 1] {
                    h.cone(0.12, 0.2, main, side * 0.175, 0.53, 0, rz: -side * 0.28)
                    h.cone(0.075, 0.14, OfficeColor(0xEBA9B0), side * 0.172, 0.515, 0.045, rx: 0.1, rz: -side * 0.28)
                }
                h.ball(0.12, .white, 0, 0.18, 0.2, scale: SIMD3(1.15, 0.72, 0.7))
                h.ball(0.028, OfficeColor(0xD97F8B), 0, 0.225, 0.285, scale: SIMD3(1.2, 0.8, 0.8))
                top = 0.53
            } else {
                for side: Float in [-1, 1] { h.ball(0.05, skin, side * 0.295, 0.25, 0) }
                h.ball(0.318, main, 0, 0.275, -0.03, rx: -0.5, cap: 1.5)
                h.ball(0.028, skin.shaded(-0.05), 0, 0.215, 0.285)
                if bare { h.ball(0.12, main, -0.09, 0.49, 0.17, scale: SIMD3(1.5, 0.62, 0.8)) }
                top = 0.56
            }
        }
        dress(h, look, fit, top: top, wide: wide, robot: robot, bird: bird)
        glasses(h, look, fit, eye: SIMD3(eyeX, eyeY, eyeZ), robot: robot, bird: bird)
        head.addChildNode(h.node(clay))

        // the face moves, so it is apart
        let dark = OfficeLight.flat(robot ? OfficeColor(0x8FE3F2) : .ink)
        func dot(_ radius: CGFloat) -> SCNNode {
            let sphere = SCNSphere(radius: radius)
            sphere.segmentCount = 16
            sphere.materials = [dark]
            let node = SCNNode(geometry: sphere)
            node.castsShadow = false
            head.addChildNode(node)
            return node
        }
        for side: Float in [-1, 1] {
            let eye = dot(robot ? 0.045 : 0.034)
            eye.simdPosition = SIMD3(side * eyeX, eyeY, eyeZ)
            eyes.append(eye)
        }
        if bird {
            let jaw = OfficeShape()
            jaw.cone(0.045, 0.34, OfficeColor.beak.shaded(-0.1), 0, 0, 0.17, rx: half)
            beak = joint(head, 0, 0.155, 0.17, jaw, clay)
        } else {
            let m = dot(0.036)
            m.simdPosition = SIMD3(0, robot ? 0.185 : cat ? 0.165 : 0.145, robot ? 0.247 : 0.268)
            mouth = m
        }
    }

    /// Hats sit on the top of the head, whatever its height.
    private func dress(_ h: OfficeShape, _ look: AgentLook, _ fit: OfficeColor, top y: Float, wide: Float, robot: Bool, bird: Bool) {
        let w = wide / 0.3, half = Float.pi / 2
        switch look.hat {
        case "cap":
            h.ball(0.27 * w, fit, 0, y - 0.15, -0.01, scale: SIMD3(1.05, 0.8, 1.05), cap: half)
            h.box(0.34 * w, 0.03, 0.24, fit.shaded(-0.08), 0, y - 0.13, 0.33 * w, 0.014, rx: 0.12)
            h.ball(0.028, .white, 0, y + 0.065, -0.01)
        case "beanie":
            h.ball(0.28 * w, fit, 0, y - 0.16, -0.02, scale: SIMD3(1.06, 0.98, 1.06), rx: -0.08, cap: half)
            h.ring(0.28 * w, 0.042, fit.shaded(0.1), 0, y - 0.15, -0.02, rx: half - 0.08)
            h.ball(0.07, .white, 0, y + 0.13, -0.04)
        case "party":
            h.cone(0.15 * w, 0.34, fit, 0.03, y + 0.1, 0, rz: -0.1)
            h.ball(0.05, .white, 0.047, y + 0.275, 0)
            h.ring(0.115 * w, 0.017, .white, 0.022, y + 0.02, 0, rx: half, ry: 0.1)
        case "tophat":
            h.cylinder(0.3 * w, 0.3 * w, 0.03, .ink, 0, y - 0.045, 0)
            h.cylinder(0.2 * w, 0.185 * w, 0.27, .ink, 0, y + 0.09, 0)
            h.cylinder(0.193 * w, 0.193 * w, 0.06, fit, 0, y, 0)
        case "flower":
            let fx = 0.19 * w, fy = y - 0.08, fz = 0.13 * w
            for i in 0..<6 {
                let a = Float(i) * 1.047
                h.ball(0.045, .white, fx + cos(a) * 0.062, fy + sin(a) * 0.062, fz + 0.02, scale: SIMD3(1, 1, 0.6))
            }
            h.ball(0.04, .beak, fx, fy, fz + 0.045)
        case "headphones":
            let r = robot ? 0.37 : wide + 0.035, cy: Float = robot ? 0.26 : bird ? 0.22 : 0.25
            h.ring(r, 0.027, .ink, 0, cy, 0, arc: .pi)
            for side: Float in [-1, 1] {
                h.cylinder(0.1, 0.1, 0.08, fit, side * r, cy, 0, rz: half)
                h.cylinder(0.07, 0.07, 0.1, .ink, side * r, cy, 0, rz: half)
            }
        default: break
        }
    }

    private func glasses(_ h: OfficeShape, _ look: AgentLook, _ fit: OfficeColor, eye: SIMD3<Float>, robot: Bool, bird: Bool) {
        guard look.glasses != "none" else { return }
        let shades = look.glasses == "shades", z = eye.z + 0.045
        let r: Float = bird ? 0.075 : 0.088
        for side: Float in [-1, 1] {
            if shades { h.box(0.17, 0.12, 0.03, robot ? fit : .ink, side * eye.x, eye.y, z, 0.014) }
            else { h.ring(r * 0.9, 0.013, robot ? .white : .ink, side * eye.x, eye.y, z) }
        }
        h.box(0.06, 0.02, 0.02, !robot ? .ink : shades ? fit : .white, 0, eye.y + 0.01, z, 0.009)
    }

    func step(_ pose: OfficePose, seated: Bool, time: Float, dt: Float, still: Bool) {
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
        now.open += (p.open - now.open) * k

        let ax = SIMD3<Float>(1, 0, 0), az = SIMD3<Float>(0, 0, 1)
        hips.simdPosition = SIMD3(0, now.y + now.hop, 0)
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
        for eye in eyes { eye.simdScale = SIMD3(1, lid, 0.5) }
        mouth?.simdScale = SIMD3(1.1, 0.22 + now.open * 0.85, 0.4)
        beak?.simdOrientation = simd_quatf(angle: now.open * 0.3, axis: ax)
        tail?.simdOrientation = OfficeShape.rotation(0, s(1.7) * 0.4, s(1.1) * 0.25)
    }

    /// The small thing an agent keeps on its desk.
    static func trinket(_ kind: String, night: Bool) -> SCNNode {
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
            s.ball(0.085, yellow, 0, 0.07, 0, scale: SIMD3(1.1, 0.8, 1))
            s.ball(0.058, yellow, 0.05, 0.155, 0)
            s.cone(0.022, 0.05, .beak, 0.115, 0.15, 0, rz: -.pi / 2)
            for side: Float in [-1, 1] { s.ball(0.009, .ink, 0.09, 0.17, side * 0.032, sides: 8, rows: 6) }
        default:
            s.cylinder(0.075, 0.055, 0.12, .clay, 0, 0.06, 0)
            for i in 0..<7 {
                let a = Float(i), leaf = OfficeColor(i % 2 == 1 ? 0x5E9A56 : 0x79B268)
                s.ball(0.07, leaf, cos(a * 0.9) * 0.055, 0.19 + Float(i % 3) * 0.03, sin(a * 0.9) * 0.055,
                       scale: SIMD3(0.45, 1.25, 0.45), rx: sin(a) * 0.6, rz: cos(a) * 0.6, sides: 10, rows: 8)
            }
        }
        return s.node(OfficeLight.clay(night: night))
    }
}

/// The same number for the same words every time (FNV-1a), which Swift's own hash does not promise.
enum OfficeHash {
    static func of(_ text: String) -> Int {
        var h: UInt32 = 2_166_136_261
        for byte in text.utf8 { h = (h ^ UInt32(byte)) &* 16_777_619 }
        return Int(h)
    }
}
