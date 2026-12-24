import Foundation
import simd

/// The head, and where its moving parts go.
struct CharacterHead {
    let shape = OfficeShape()
    private(set) var eye: SIMD3<Float> = v3(0.105, 0.27, 0.262)
    /// Hats sit here.
    private(set) var top: Float = 0.55
    private(set) var wide: Float = 0.3
    private let t: CharacterTraits
    private let half: Float = Float.pi / 2

    init(_ traits: CharacterTraits) {
        t = traits
        switch traits.look.body {
        case "robot": robot()
        case "heron": heron()
        default:
            shape.ball(0.3, traits.person ? traits.skin : traits.main, 0, 0.26, 0, scale: v3(1, 0.94, 0.94))
            switch traits.look.body {
            case "owl": owl()
            case "dog": dog()
            case "fox": fox()
            case "bear": bear()
            case "rabbit": rabbit()
            case "dragon": dragon()
            case "frog": frog()
            case "cat": cat()
            default: person()
            }
        }
        CharacterHats.put(on: shape, traits, top: top, wide: wide)
        glasses()
        face()
    }

    // MARK: Bodies

    private mutating func robot() {
        let h = shape
        h.box(0.62, 0.48, 0.46, t.main, 0, 0.26, 0, 0.15)
        h.box(0.5, 0.33, 0.06, OfficeColor(0x25303B), 0, 0.26, 0.215, 0.028)
        for side: Float in [-1, 1] { h.cylinder(0.06, 0.06, 0.06, t.fit, side * 0.325, 0.26, 0, rz: half) }
        top = 0.49
        wide = 0.34
        eye = v3(0.105, 0.29, 0.247)
        if t.look.hat == "none" {
            h.cylinder(0.014, 0.014, 0.16, .ink, 0, 0.57, 0)
            h.ball(0.045, t.fit, 0, 0.67, 0)
        }
    }

    private mutating func heron() {
        let h = shape
        top = 0.45
        wide = 0.235
        eye = v3(0.115, 0.255, 0.178)
        h.ball(0.235, .white, 0, 0.22, 0, scale: v3(1, 0.97, 1))
        h.ball(0.242, t.main, 0, 0.222, -0.012, rx: -0.35, cap: 1.15)
        h.cone(0.062, 0.46, .beak, 0, 0.185, 0.41, rx: half + 0.06)
        if t.bareTop {
            h.cone(0.03, 0.34, t.main, -0.03, 0.38, -0.29, rx: -2.0, rz: -0.15)
            h.cone(0.03, 0.34, t.main, 0.03, 0.38, -0.29, rx: -2.0, rz: 0.15)
            h.cone(0.03, 0.34, .ink, 0, 0.38, -0.29, rx: -2.0)
        }
    }

    private mutating func owl() {
        eye = v3(0.118, 0.28, 0.29)
        top = 0.53
        let ear = t.main.shaded(-0.08)
        for side: Float in [-1, 1] {
            shape.ball(0.125, .white, side * 0.112, 0.275, 0.2, scale: v3(1, 1, 0.55))
            shape.cone(0.07, 0.2, ear, side * 0.19, 0.52, 0.02, rz: -side * 0.5)
        }
        // The upper half of the beak. The lower one moves.
        shape.cone(0.05, 0.13, .beak, 0, 0.205, 0.31, rx: half + 0.75)
    }

    private mutating func dog() {
        top = 0.54
        let h = shape, patch = t.main.shaded(-0.16)
        for side: Float in [-1, 1] { h.ball(0.115, patch, side * 0.29, 0.29, 0, scale: v3(0.42, 1.45, 0.85)) }
        h.ball(0.13, .white, 0, 0.175, 0.21, scale: v3(1.05, 0.74, 0.85))
        h.ball(0.042, .ink, 0, 0.225, 0.315, scale: v3(1.25, 0.85, 0.8))
        h.ball(0.1, patch, 0.1, 0.3, 0.2, scale: v3(0.95, 1.1, 0.6))
    }

    private mutating func fox() {
        top = 0.53
        let h = shape
        for side: Float in [-1, 1] {
            h.cone(0.115, 0.26, t.main, side * 0.185, 0.54, 0, rz: -side * 0.24)
            h.cone(0.07, 0.17, .ink, side * 0.183, 0.525, 0.045, rx: 0.1, rz: -side * 0.24)
            h.ball(0.125, .white, side * 0.13, 0.175, 0.17, scale: v3(1.1, 0.72, 0.75))
        }
        h.cone(0.115, 0.24, t.main, 0, 0.2, 0.32, rx: half + 0.1)
        h.ball(0.034, .ink, 0, 0.19, 0.44)
    }

    private mutating func bear() {
        top = 0.54
        let h = shape
        for side: Float in [-1, 1] {
            h.ball(0.105, t.main, side * 0.215, 0.48, -0.01, scale: v3(1, 1, 0.6))
            h.ball(0.062, t.pale, side * 0.215, 0.48, 0.045, scale: v3(1, 1, 0.5))
        }
        h.ball(0.125, t.pale, 0, 0.18, 0.21, scale: v3(1.1, 0.8, 0.8))
        h.ball(0.038, .ink, 0, 0.225, 0.305, scale: v3(1.35, 0.9, 0.8))
    }

    private mutating func rabbit() {
        top = 0.53
        let h = shape, ear: Float = t.bareTop ? 0.68 : 0.6
        for side: Float in [-1, 1] {
            h.ball(0.09, t.main, side * 0.13, ear, -0.05, scale: v3(0.75, 2.5, 0.5))
            h.ball(0.055, OfficeColor(0xEBA9B0), side * 0.13, ear - 0.01, -0.012, scale: v3(0.72, 3, 0.4))
        }
        h.ball(0.1, .white, 0, 0.175, 0.22, scale: v3(1.25, 0.75, 0.75))
        h.ball(0.026, OfficeColor(0xD97F8B), 0, 0.225, 0.29, scale: v3(1.3, 0.8, 0.8))
        h.box(0.05, 0.05, 0.02, .white, 0, 0.105, 0.285, 0.008)
    }

    private mutating func dragon() {
        top = 0.53
        let h = shape, nostril = t.main.shaded(-0.25)
        for side: Float in [-1, 1] {
            h.cone(0.05, 0.2, .white, side * 0.16, 0.55, -0.05, rx: -0.35, rz: -side * 0.2)
            h.cone(0.07, 0.2, t.fit, side * 0.32, 0.3, -0.06, rx: -0.3, rz: -side * 1.25)
            h.ball(0.018, nostril, side * 0.05, 0.215, 0.36)
        }
        h.ball(0.15, t.main, 0, 0.17, 0.22, scale: v3(1.1, 0.68, 1))
        h.ball(0.13, t.pale, 0, 0.135, 0.22, scale: v3(1.1, 0.55, 1))
        guard t.bareTop else { return }
        let spikes: [SIMD2<Float>] = [v2(0.55, -0.06), v2(0.48, -0.2), v2(0.35, -0.29)]
        for spike in spikes {
            let back: Float = -0.3 - (0.55 - spike.x) * 4
            h.cone(0.045, 0.12, t.fit, 0, spike.x, spike.y, rx: back)
        }
    }

    private mutating func frog() {
        top = 0.5
        eye = v3(0.15, 0.5, 0.175)
        for side: Float in [-1, 1] {
            shape.ball(0.105, t.main, side * 0.15, 0.48, 0.08)
            shape.ball(0.078, .white, side * 0.15, 0.495, 0.118)
        }
        shape.ball(0.2, t.pale, 0, 0.13, 0.13, scale: v3(1.15, 0.6, 0.85))
    }

    private mutating func cat() {
        top = 0.53
        let h = shape
        for side: Float in [-1, 1] {
            h.cone(0.12, 0.2, t.main, side * 0.175, 0.53, 0, rz: -side * 0.28)
            h.cone(0.075, 0.14, OfficeColor(0xEBA9B0), side * 0.172, 0.515, 0.045, rx: 0.1, rz: -side * 0.28)
        }
        h.ball(0.12, .white, 0, 0.18, 0.2, scale: v3(1.15, 0.72, 0.7))
        h.ball(0.028, OfficeColor(0xD97F8B), 0, 0.225, 0.285, scale: v3(1.2, 0.8, 0.8))
    }

    private mutating func person() {
        top = 0.56
        for side: Float in [-1, 1] { shape.ball(0.05, t.skin, side * 0.295, 0.25, 0) }
        shape.ball(0.028, t.skin.shaded(-0.05), 0, 0.215, 0.285)
        hair()
    }

    // MARK: Hair

    private func hair() {
        let h = shape, kind = t.look.hair, bare = t.bareTop
        if kind == "bald" { return }
        h.ball(0.318, t.main, 0, 0.275, -0.03, rx: -0.5, cap: 1.5)
        if bare && ["short", "long", "bun"].contains(kind) { h.ball(0.12, t.main, -0.09, 0.49, 0.17, scale: v3(1.5, 0.62, 0.8)) }
        switch kind {
        case "long":
            h.ball(0.27, t.main, 0, 0.1, -0.16, scale: v3(1.1, 1.2, 0.62))
            for side: Float in [-1, 1] { h.pill(0.075, 0.26, t.main, side * 0.28, 0.12, -0.02, rz: side * 0.06) }
        case "bun": h.ball(0.13, t.main, 0, bare ? 0.62 : 0.42, bare ? -0.1 : -0.33)
        case "curly": curls()
        case "spiky": if bare { spikes() }
        default: break
        }
    }

    private func curls() {
        let light = t.main.shaded(0.03)
        for i in 0..<26 {
            let a: Float = Float(i) * 2.4
            let up: Float = 1 - Float(i) / 26 * 1.25
            let r: Float = max(0, 1 - up * up).squareRoot()
            let z: Float = cos(a) * r, x: Float = sin(a) * r
            // The face stays free, and so does the place of a hat.
            if z > 0.45 && up < 0.62 { continue }
            if !t.bareTop && up > 0.45 { continue }
            let py: Float = 0.27 + up * 0.29, pz: Float = z * 0.29 - 0.02
            shape.ball(0.105, i % 3 == 0 ? light : t.main, x * 0.31, py, pz, sides: 16, rows: 12)
        }
    }

    private func spikes() {
        for i in 0..<11 {
            let column: Float = Float(i % 4) - 1.5, row: Float = Float(i / 4)
            let x: Float = column * 0.12 + (i > 7 ? 0.06 : 0)
            let z: Float = 0.14 - row * 0.16
            let down: Float = abs(x) * 0.42 + max(0, -z) * 0.25
            shape.cone(0.075, 0.24, t.main, x * 1.1, 0.56 - down, z, rx: z * 1.6 + 0.12, rz: -x * 2.6)
        }
    }

    // MARK: Glasses

    private func glasses() {
        let h = shape, robot = t.robot
        let r: Float = t.heron ? 0.075 : 0.088
        let z: Float = eye.z + (t.owl || t.frog ? 0.03 : 0.045)
        let rim = robot ? OfficeColor.white : OfficeColor.ink
        switch t.look.glasses {
        case "round":
            for side: Float in [-1, 1] { h.ring(r * 0.9, 0.013, rim, side * eye.x, eye.y, z) }
            h.box(0.06, 0.02, 0.02, rim, 0, eye.y + 0.01, z, 0.009)
        case "shades":
            let dark = robot ? t.fit : OfficeColor.ink
            for side: Float in [-1, 1] { h.box(0.17, 0.12, 0.03, dark, side * eye.x, eye.y, z, 0.014) }
            h.box(0.06, 0.02, 0.02, dark, 0, eye.y + 0.01, z, 0.009)
        case "goggles":
            for side: Float in [-1, 1] { h.ring(r, 0.028, t.fit, side * eye.x, eye.y, z - 0.005) }
            h.box(0.06, 0.035, 0.03, t.fit, 0, eye.y, z, 0.014)
            if t.frog { return }
            let strap: Float = robot ? 0.34 : wide + 0.005
            h.ring(strap, 0.02, .ink, 0, eye.y, 0, rx: half, rz: -Float.pi * 1.18, arc: Float.pi * 1.36, scale: v3(1, robot ? 0.8 : 0.95, 1.2))
        case "monocle":
            h.ring(r, 0.015, rim, eye.x, eye.y, z)
            for i in 0..<6 {
                let n = Float(i)
                let x: Float = eye.x + r + 0.01 * n
                let y: Float = eye.y - 0.05 - n * 0.035
                let back: Float = z - 0.015 - n * 0.012
                h.ball(0.009, rim, x, y, back, sides: 10, rows: 8)
            }
        case "eyepatch":
            h.ball(0.078, .ink, eye.x, eye.y, z - 0.03, scale: v3(1, 1, 0.35))
            if t.frog { return }
            let strap: Float = robot ? 0.345 : wide * 0.99
            h.ring(strap, 0.011, .ink, 0, eye.y + 0.03, 0, rx: half + 0.02, ry: robot ? 0 : 0.28, scale: v3(1, robot ? 0.76 : 0.94, 1))
        default: break
        }
    }

    // MARK: Face

    private func face() {
        switch t.look.face {
        case "moustache":
            for side: Float in [-1, 1] { shape.pill(0.026, 0.075, whisker, side * 0.052, lip.x + 0.004, lip.y + 0.012, rz: side * 1.15) }
        case "beard": beard()
        case "blush":
            let x: Float = t.heron ? 0.155 : t.robot ? 0.18 : 0.185
            let y: Float = t.robot ? 0.2 : t.heron ? 0.19 : 0.185
            let z: Float = t.heron ? 0.145 : t.robot ? 0.243 : 0.215
            for side: Float in [-1, 1] { shape.ball(0.045, OfficeColor(0xE88C93), side * x, y, z, scale: v3(1, 0.62, 0.35)) }
        case "freckles": freckles()
        default: break
        }
    }

    /// Under the nose, or the root of a beak: how high, and how far forward.
    private var lip: SIMD2<Float> {
        if t.robot { return v2(0.2, 0.25) }
        if t.heron { return v2(0.16, 0.2) }
        if t.person { return v2(0.17, 0.275) }
        if t.owl { return v2(0.17, 0.285) }
        return v2(0.17, t.frog ? 0.27 : 0.31)
    }

    private var whisker: OfficeColor {
        if t.person { return t.look.hair == "bald" ? OfficeColor(0x6B5344) : t.main.shaded(-0.05) }
        if t.robot { return t.fit }
        return t.bear ? .ink : t.main.shaded(-0.22)
    }

    private func beard() {
        if t.robot {
            shape.box(0.34, 0.1, 0.05, t.fit, 0, 0.09, 0.235, 0.024)
            return
        }
        let chin: Float = t.heron ? 0.15 : 0.22
        for i in -3...3 {
            let n = Float(i), far: Float = n * n
            shape.ball(0.075, whisker, n * 0.062, 0.075 + far * 0.0125, chin - far * 0.011, scale: v3(1, 1.15, 0.8))
        }
        guard t.person else { return }
        for side: Float in [-1, 1] { shape.pill(0.024, 0.06, whisker, side * 0.045, lip.x + 0.006, lip.y + 0.005, rz: side * 1.2) }
    }

    private func freckles() {
        let color = t.person ? t.skin.shaded(-0.2) : t.robot ? OfficeColor(0x8FE3F2) : OfficeColor.ink
        let dots: [SIMD2<Float>] = [v2(0.13, 0.2), v2(0.17, 0.185), v2(0.15, 0.165)]
        for side: Float in [-1, 1] {
            for dot in dots {
                let x: Float = dot.x + (t.heron ? -0.02 : 0)
                let round: Float = 0.292 - (dot.x - 0.1) * 0.6
                let z: Float = t.heron ? 0.175 : t.robot ? 0.247 : round
                shape.ball(0.0105, color, side * x, dot.y, z, sides: 10, rows: 8)
            }
        }
    }

    // MARK: Moving parts

    var eyeSize: Float { t.owl ? 0.055 : t.robot || t.frog ? 0.045 : 0.034 }

    /// How wide the mouth is.
    var grin: Float { t.frog ? 2.6 : 1.1 }

    /// Nobody with a beak has a mouth as well.
    var mouth: SIMD3<Float>? {
        switch t.look.body {
        case "heron", "owl": nil
        case "robot": v3(0, 0.185, 0.247)
        case "cat": v3(0, 0.165, 0.268)
        case "dog": v3(0, 0.13, 0.312)
        case "bear": v3(0, 0.14, 0.302)
        case "fox": v3(0, 0.12, 0.29)
        case "dragon": v3(0, 0.115, 0.355)
        case "rabbit": v3(0, 0.145, 0.289)
        case "frog": v3(0, 0.145, 0.292)
        default: v3(0, 0.145, 0.268)
        }
    }

    /// The lower half of a beak, which opens, and where it hangs.
    var jaw: (at: SIMD3<Float>, shape: OfficeShape)? {
        guard t.bird else { return nil }
        let s = OfficeShape(), color = OfficeColor.beak.shaded(-0.1)
        if t.heron {
            s.cone(0.045, 0.34, color, 0, 0, 0.17, rx: half)
            return (v3(0, 0.155, 0.17), s)
        }
        s.cone(0.036, 0.09, color, 0, -0.012, 0.035, rx: half + 0.6)
        return (v3(0, 0.2, 0.27), s)
    }
}
