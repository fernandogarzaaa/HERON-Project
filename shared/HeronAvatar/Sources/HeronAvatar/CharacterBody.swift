import simd

/// A look, worked out into colours and yes-or-no questions. The measurements in `CharacterBody`, `CharacterHead` and
/// `CharacterHats` are the web office's (`character` in `assets/office/office.js`): change both together.
struct CharacterTraits {
    let look: AgentLook
    let main: OfficeColor
    let fit: OfficeColor
    let skin: OfficeColor
    /// A belly, a muzzle or the inside of an ear.
    let pale: OfficeColor
    /// What is worn. On somebody dressed in the outfit's colour it needs a shade of its own.
    let own: OfficeColor
    let heron: Bool, owl: Bool, bird: Bool, robot: Bool, cat: Bool, person: Bool
    let dog: Bool, fox: Bool, bear: Bool, rabbit: Bool, dragon: Bool, frog: Bool
    /// Nothing on the head that hides its top.
    let bareTop: Bool

    init(_ look: AgentLook) {
        self.look = look
        main = OfficeColor.named(look.color)
        fit = OfficeColor.named(look.outfit)
        skin = OfficeColor.skin(look.skin)
        pale = look.color == "cream" ? OfficeColor.white : main.shaded(0.2)
        heron = look.body == "heron"
        owl = look.body == "owl"
        robot = look.body == "robot"
        cat = look.body == "cat"
        person = look.body == "person"
        dog = look.body == "dog"
        fox = look.body == "fox"
        bear = look.body == "bear"
        rabbit = look.body == "rabbit"
        dragon = look.body == "dragon"
        frog = look.body == "frog"
        bird = heron || owl
        bareTop = ["none", "headphones", "flower"].contains(look.hat)
        if robot || heron || owl {
            own = fit
        } else {
            own = fit.shaded(fit.lightness > 0.6 ? -0.28 : -0.16)
        }
    }

    /// Where the head sits on the body.
    var neck: Float { robot ? 0.475 : heron ? 0.46 : 0.45 }
    /// How wide the neck is.
    var collar: Float { robot ? 0.155 : heron ? 0.112 : 0.135 }
    /// Where the chest is.
    var front: Float { robot ? 0.205 : heron ? 0.155 : owl ? 0.235 : 0.2 }

    /// How a build stretches the whole character.
    var stretch: SIMD3<Float> {
        switch look.build {
        case "small": v3(0.84, 0.8, 0.84)
        case "tall": v3(0.97, 1.13, 0.97)
        case "round": v3(1.17, 0.97, 1.17)
        default: v3(1, 1, 1)
        }
    }
}

/// Everything below the head.
enum CharacterBody {
    private static let half: Float = Float.pi / 2

    static func leg(_ t: CharacterTraits) -> OfficeShape {
        let s = OfficeShape()
        if t.bird {
            s.cylinder(0.028, 0.028, 0.28, .beak, 0, -0.13, 0)
            s.box(0.13, 0.035, 0.19, .beak, 0, -0.283, 0.05, 0.017)
            return s
        }
        var trousers = t.main, shoe = OfficeColor.white
        if t.person { trousers = OfficeColor(0x46566A) }
        if t.robot {
            trousers = t.main.shaded(-0.12)
            shoe = t.fit.shaded(-0.05)
        }
        if t.frog || t.dragon || t.bear { shoe = t.main.shaded(-0.08) }
        if t.fox { shoe = .ink }
        s.pill(0.078, 0.13, trousers, 0, -0.13, 0)
        s.box(0.16, 0.09, 0.22, shoe, 0, -0.255, 0.035, 0.044)
        return s
    }

    /// An arm, or a wing. It hangs from the shoulder.
    static func arm(_ t: CharacterTraits) -> OfficeShape {
        let s = OfficeShape()
        if t.bird {
            let tip = t.owl ? t.main.shaded(-0.14) : OfficeColor.ink
            s.ball(0.17, t.main.shaded(-0.06), 0, -0.13, -0.01, scale: v3(0.4, 1.12, 0.78))
            s.ball(0.12, tip, 0, -0.27, -0.02, scale: v3(0.35, 0.8, 0.7))
            return s
        }
        var hand = OfficeColor.white
        if t.robot { hand = t.fit }
        if t.person { hand = t.skin }
        if t.dragon || t.frog || t.bear { hand = t.main }
        if t.fox { hand = .ink }
        s.pill(0.062, 0.17, t.robot ? t.main.shaded(-0.12) : t.fit, 0, -0.12, 0)
        s.ball(0.073, hand, 0, -0.27, 0)
        return s
    }

    static func torso(_ t: CharacterTraits) -> OfficeShape {
        let b = OfficeShape()
        if t.robot { robotTorso(b, t) }
        else if t.heron { heronTorso(b, t) }
        else if t.owl { owlTorso(b, t) }
        else {
            b.pill(0.215, 0.13, t.fit, 0, 0.24, 0, scale: v3(1, 1, 0.88))
            b.ring(0.12, 0.035, t.fit.shaded(0.08), 0, 0.445, 0, rx: half)
        }
        worn(b, t)
        mark(b, t)
        return b
    }

    private static func robotTorso(_ b: OfficeShape, _ t: CharacterTraits) {
        b.box(0.46, 0.44, 0.36, t.main, 0, 0.23, 0, 0.12)
        b.box(0.26, 0.18, 0.05, t.main.shaded(0.12), 0, 0.27, 0.17, 0.024)
        if t.look.mark == "none" {
            b.ball(0.034, t.fit, -0.06, 0.27, 0.2)
            b.box(0.09, 0.03, 0.02, .ink, 0.05, 0.29, 0.198, 0.009)
            b.box(0.09, 0.03, 0.02, .ink, 0.05, 0.245, 0.198, 0.009)
        }
        b.cylinder(0.09, 0.09, 0.1, t.main.shaded(-0.15), 0, 0.47, 0)
    }

    private static func heronTorso(_ b: OfficeShape, _ t: CharacterTraits) {
        b.ball(0.25, t.main, 0, 0.21, -0.03, scale: v3(1, 0.98, 1.08))
        b.ball(0.2, .white, 0, 0.2, 0.09, scale: v3(0.95, 1.05, 0.85))
        b.cone(0.13, 0.3, t.main.shaded(-0.08), 0, 0.17, -0.33, rx: -1.9)
        b.cylinder(0.085, 0.13, 0.2, .white, 0, 0.44, 0.02)
    }

    private static func owlTorso(_ b: OfficeShape, _ t: CharacterTraits) {
        b.ball(0.265, t.main, 0, 0.24, -0.02, scale: v3(1, 1.12, 0.98))
        b.ball(0.21, t.pale, 0, 0.2, 0.09, scale: v3(0.95, 1.1, 0.85))
        b.cone(0.12, 0.24, t.main.shaded(-0.1), 0, 0.06, -0.27, rx: -2.2)
        let feather = t.main.shaded(-0.06)
        let spots: [SIMD2<Float>] = [v2(-0.09, 0.27), v2(0, 0.27), v2(0.09, 0.27), v2(-0.05, 0.18), v2(0.05, 0.18)]
        for spot in spots {
            let z: Float = 0.262 - abs(spot.x) * 0.25
            b.ball(0.022, feather, spot.x, spot.y, z, scale: v3(1.3, 0.7, 0.5))
        }
    }

    /// Worn over whatever the body is.
    private static func worn(_ b: OfficeShape, _ t: CharacterTraits) {
        let neck: Float = t.neck, collar: Float = t.collar, front: Float = t.front, own = t.own
        switch t.look.wear {
        case "scarf":
            let z: Float = t.heron ? 0.15 : front + 0.01
            b.ring(collar, 0.045, own, 0, neck, 0.02, rx: half)
            b.box(0.09, 0.2, 0.04, own, 0.09, neck - 0.11, z, 0.019, rx: -0.25, rz: 0.2)
        case "tie":
            b.box(0.075, 0.055, 0.04, own, 0, neck - 0.045, front - 0.01, 0.018, rx: -0.2)
            b.box(0.085, 0.2, 0.028, own, 0, neck - 0.17, front + 0.018, 0.013, rx: -0.1)
        case "bowtie":
            for side: Float in [-1, 1] { b.cone(0.062, 0.1, own, side * 0.052, neck - 0.045, front + 0.012, rz: side * half) }
            b.ball(0.028, own.shaded(0.08), 0, neck - 0.045, front + 0.02)
        case "cape":
            b.ring(collar + 0.02, 0.035, own, 0, neck - 0.02, 0, rx: half)
            b.ball(0.03, .white, 0, neck - 0.03, collar + 0.045)
        case "backpack":
            b.box(0.34, 0.34, 0.17, own, 0, 0.24, -front - 0.1, 0.07)
            b.box(0.24, 0.13, 0.06, own.shaded(0.08), 0, 0.17, -front - 0.19, 0.028)
            for side: Float in [-1, 1] { b.box(0.05, 0.27, 0.03, own, side * 0.13, 0.3, front - 0.005, 0.014, rx: -0.12) }
        default: break
        }
    }

    private static func mark(_ b: OfficeShape, _ t: CharacterTraits) {
        if t.robot { return b.emblem(t.look.mark, t.fit, 0, 0.27, 0.198) }
        let out: Float = t.heron ? 0.11 : t.owl ? 0.045 : 0.004
        b.emblem(t.look.mark, t.bird ? t.fit : .white, 0, t.bird ? 0.2 : 0.24, t.front + out)
    }

    /// The cloth of a cape, hanging from the back of the neck.
    static func cape(_ t: CharacterTraits) -> OfficeShape {
        let cloth = OfficeShape(), wide: Float = t.robot ? 0.5 : 0.46
        for i in 0..<7 {
            let x: Float = (Float(i) - 3) / 3
            let out: Float = -0.13 + abs(x) * 0.05
            let color = i % 2 == 1 ? t.own : t.own.shaded(0.03)
            cloth.box(wide / 6.2, 0.5, 0.03, color, x * wide * 0.44, -0.24, out, 0.014, rx: 0.3, ry: x * 0.35, rz: x * 0.12)
        }
        return cloth
    }

    static func tail(_ t: CharacterTraits) -> OfficeShape? {
        let s = OfficeShape()
        switch t.look.body {
        case "cat":
            let curve: [SIMD3<Float>] = [v3(0, 0, 0), v3(0, 0.02, -0.16), v3(0, 0.18, -0.26), v3(0, 0.36, -0.2)]
            s.tube(curve, 0.042, t.main)
            s.ball(0.048, .white, 0, 0.36, -0.2)
        case "dog":
            s.cone(0.05, 0.26, t.main, 0, 0.1, -0.1, rx: -0.7)
            s.ball(0.042, .white, 0, 0.21, -0.19)
        case "fox":
            s.ball(0.12, t.main, 0, 0.08, -0.18, scale: v3(0.85, 0.95, 1.5))
            s.ball(0.1, t.main, 0, 0.19, -0.32, scale: v3(0.9, 1.25, 0.95))
            s.ball(0.075, .white, 0, 0.31, -0.35, scale: v3(0.9, 1.25, 0.9))
        case "bear":
            s.ball(0.06, t.main, 0, 0.02, -0.05)
        case "rabbit":
            s.ball(0.085, .white, 0, 0.02, -0.06)
        case "dragon":
            s.cone(0.12, 0.5, t.main, 0, 0, -0.2, rx: -half - 0.15)
            s.cone(0.07, 0.13, t.fit, 0, 0.06, -0.47, rx: -half + 0.2)
        default: return nil
        }
        return s
    }

    /// One of a dragon's wings.
    static func wing(_ t: CharacterTraits, side: Float) -> OfficeShape {
        func at(_ x: Float, _ y: Float) -> SIMD2<Float> { v2(side * x, y) }
        let w = OfficeShape()
        let skin: [PlatePair] = [
            PlatePair(at(0, 0.05), at(0, -0.1)),
            PlatePair(at(0.14, 0.2), at(0.11, -0.05)),
            PlatePair(at(0.27, 0.3), at(0.2, -0.13)),
            PlatePair(at(0.36, 0.25), at(0.3, -0.02)),
            PlatePair(at(0.46, 0.08), at(0.44, 0.03)),
        ]
        w.plate(skin, t.fit, 0, 0, 0)
        w.pill(0.02, 0.32, t.fit.shaded(-0.12), side * 0.13, 0.17, 0, rz: -side * 0.83)
        return w
    }
}
