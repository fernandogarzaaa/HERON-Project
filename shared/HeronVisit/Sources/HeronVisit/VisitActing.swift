#if (os(iOS) || os(macOS)) && canImport(RealityKit)
import RealityKit
import simd

/// 60 fps character acting: breath, blinks, eye darts, brows, lean-in, look-at, hop, springs, lip-sync.
@MainActor
public final class VisitActing {
    private var companion: VisitCompanion?
    private weak var figure: Entity?
    private var trail = VisitTrail()
    private var time: Float = 0
    private var blink: Float = 0
    private var hop: Float = 0
    private var hopVel: Float = 0
    private var look = SIMD2<Float>(0, 0)
    private var standY: Float = 0
    private var build = SIMD3<Float>(repeating: 1)
    private var headY: Float = 0
    private var mouth: RealityBodies.PracticeMouth?
    private var meal: VisitMeal?
    private var curious: Float = 0
    private static let eyes = ["eyeL", "eyeR", "eyeWhiteL", "eyeWhiteR", "irisL", "irisR", "pupilL", "pupilR", "catchlightL", "catchlightR"]
    /// The shape of each part of the eyes when they are open.
    private var openEyes: [String: SIMD3<Float>] = [:]
    /// Set before binding a rehearsal figure. Return zero for silence. A nil source uses call audio.
    public var practiceVoice: (() -> Float)?
    public private(set) var practiceCamera: (eye: SIMD3<Float>, aim: SIMD3<Float>, fov: Float)?
    public var typing = false
    public var still = false {
        didSet {
            guard still, !oldValue else { return }
            mouth?.speak(0)
            if let figure {
                blink = 0
                setEyeHeight(1, on: figure)
            }
            figure?.findEntity(named: "head")?.position.y = headY
        }
    }

    public init() {}

    private weak var shadow: Entity?

    public func place(_ figure: Entity, in visit: VisitPlace) {
        figure.position = visit.kind == .office ? SIMD3(0.02, OfficeInterior.rugTop, 1.28) : SIMD3(0, 0, 0.35)
        figure.orientation = simd_quatf(angle: visit.kind == .office ? 0.03 : -0.055, axis: SIMD3(0, 1, 0))
        bind(figure)
    }

    /// Loads the sculpture ahead, off the main thread where the system can, so that the next `makeFigure` only copies it.
    public static func prepare(_ wardrobe: StageWardrobe) async {
        await VisitCompanion.prepare(StageWardrobe.clean(wardrobe))
    }

    /// Stands another agent in its spot. `from` sets its breath and blinks apart from the others'.
    public func place(_ figure: Entity, at spot: VisitCrowd.Spot, from start: Float) {
        figure.position = spot.at
        figure.orientation = simd_quatf(angle: spot.turn, axis: SIMD3(0, 1, 0))
        bind(figure)
        time = start
    }

    public func bind(_ figure: Entity) {
        if self.figure === figure, practiceVoice != nil, mouth != nil { return }
        if self.figure !== figure { build = figure.scale } else { setEyeHeight(1, on: figure) }
        self.figure = figure
        figure.scale = build
        let head = figure.findEntity(named: "head")
        if practiceVoice != nil, let head {
            figure.position = SIMD3(0, 0.90 - head.position(relativeTo: figure).y, 3.3)
            figure.findEntity(named: "contact-shadow")?.isEnabled = false
            figure.orientation = simd_quatf(angle: 0, axis: SIMD3(0, 1, 0))
        }
        standY = figure.position.y
        shadow = figure.findEntity(named: "contact-shadow")
        shadow?.position.y = 0.004 / build.y
        time = 0
        blink = 0
        headY = head?.position.y ?? 0
        mouth = nil
        practiceCamera = nil
        openEyes = Self.eyes.reduce(into: [:]) { $0[$1] = figure.findEntity(named: $1)?.scale }
        guard practiceVoice != nil, let head else { return }
        mouth = RealityBodies.prepareSpeaker(figure, head: head)
        // A speaker's eyes are round when they are open.
        if mouth != nil { openEyes = Self.eyes.reduce(into: [:]) { $0[$1] = figure.findEntity(named: $1).map { SIMD3($0.scale.x, 1, $0.scale.z) } } }
        let focus = figure.position + head.position(relativeTo: figure)
        let distance: Float = 1.75
        let halfHeight = head.visualBounds(relativeTo: head).max.y + 0.155
        let field = atan(halfHeight / distance) * 360 / Float.pi
        practiceCamera = (focus + SIMD3(0.08, 0.03, distance), focus - SIMD3(0, 0.05, 0), field)
    }

    public func celebrate() {
        hopVel = 1.8
    }

    /// Gives the figure a treat, which it eats in three bites. With Reduce Motion the figure stays as it is, and the treat
    /// beside its mouth gets smaller.
    public func eat(_ treat: VisitTreat, in root: Entity) {
        meal = VisitMeal(treat, after: meal, in: root)
        showMeal()
    }

    private func showMeal() {
        guard let meal, let figure else { return }
        let room = figure.parent
        var mouth: simd_float4x4
        if let companion, companion.root === figure {
            mouth = companion.bite(relativeTo: room)
        } else if let head = figure.findEntity(named: "head") {
            // The classic figure has no measured lips: a little below the middle of its face, at the front.
            let face = head.visualBounds(relativeTo: figure)
            mouth = figure.transformMatrix(relativeTo: room)
            mouth *= Transform(scale: SIMD3(repeating: 1.25), translation: [face.center.x, face.center.y - face.extents.y * 0.14, face.max.z]).matrix
        } else { return }
        meal.show(at: mouth, still: still)
    }

    public func lookCurious() {
        curious = 1
    }

    public func makeFigure(_ wardrobe: StageWardrobe) -> Entity {
        let clean = StageWardrobe.clean(wardrobe)
        companion = VisitCompanion(clean)
        let root = companion?.root ?? RealityFigure.make(clean)
        if companion == nil {
            RealityAccessories.details(clean.look, head: root.findEntity(named: "head"), torso: root)
        }
        switch clean.look.build {
        case "small": root.scale = [0.86, 0.84, 0.86]
        case "tall": root.scale = [0.96, 1.13, 0.96]
        case "round": root.scale = [1.15, 0.97, 1.13]
        default: break
        }
        if let contact = root.findEntity(named: "contact-shadow") {
            contact.position.y /= root.scale.y
            contact.scale.y /= root.scale.y
        }
        let targets = root.children.compactMap { child -> ShapeResource? in
            guard child.name != "contact-shadow" else { return nil }
            let box = child.visualBounds(relativeTo: root)
            guard box.extents.min() > 0, box.extents.max().isFinite else { return nil }
            return ShapeResource.generateBox(size: box.extents).offsetBy(translation: box.center)
        }
        if !targets.isEmpty {
            let actors = CollisionGroup(rawValue: 1 << 2)
            root.components.set(CollisionComponent(
                shapes: targets, mode: .default, filter: CollisionFilter(group: actors, mask: actors)
            ))
        }
        return root
    }

    public func isFigure(_ hit: Entity?) -> Bool {
        guard let figure, figure.isEnabled else { return false }
        var item = hit
        while let current = item {
            if current === figure { return true }
            item = current.parent
        }
        return false
    }

    public func reduceMotion(_ enabled: Bool) {
        still = enabled
        guard enabled else { return }
        companion?.reset()
        hop = 0
        hopVel = 0
        curious = 0
        look = .zero
        shadow?.position.y = 0.004 / build.y
        figure?.position.y = standY
        figure?.scale = build
    }

    public func lookToward(_ point: SIMD2<Float>) {
        look = SIMD2(min(1, max(-1, point.x)), min(1, max(-1, point.y)))
    }

    /// True at the moment the last of a treat goes down.
    @discardableResult
    public func tick(dt: Float, voice: Float? = nil) -> Bool {
        let dt = min(max(dt, 0), 0.05)
        var enjoyed = false
        if let meal {
            enjoyed = meal.step(dt) && !still
            if !meal.isServed {
                meal.clear()
                self.meal = nil
            }
        }
        if enjoyed { hopVel = 2.1 }
        move(dt, voice: voice)
        showMeal()
        return enjoyed
    }

    private func move(_ dt: Float, voice: Float?) {
        guard let figure, !still else { return }
        time += dt
        curious = max(0, curious - dt * 0.35)
        blink = blink > 0 ? max(0, blink - dt * 8) : (sin(time * 0.7) > 0.985 ? 1 : 0)
        hopVel += (-hop * 28 - hopVel * 8) * dt
        hop += hopVel * dt
        let breath: Float = 1 + sin(time * 2.1) * 0.018
        figure.scale = build * SIMD3(1 / breath, breath, 1 / breath)
        figure.position.y = standY + max(0, hop) * 0.12
        shadow?.position.y = (standY + 0.004 - figure.position.y) / figure.scale.y

        if let companion, companion.root === figure {
            companion.animate(time: time, dt: dt, gazeTarget: look, typing: typing,
                              speech: voice ?? VisitVoice.amplitude, meal: meal?.act, curious: curious, hop: hop)
            return
        }
        if let voice { VisitVoice.setVoiceAmplitude(voice) }
        let headYaw: Float = look.x * 0.35 + (typing ? 0.08 : 0)
        let lean: Float = typing ? 0.12 : 0
        let tilt: Float = curious * 0.22
        let peck: Float = (meal?.act.lean ?? 0) * 0.28
        trail.step(headYaw: headYaw, hop: hop, dt: dt)

        let level: Float
        if let practiceVoice {
            level = min(1, max(0, practiceVoice()))
            mouth?.speak(level)
        } else {
            level = VisitVoice.amplitude
            figure.findEntity(named: "beakLower")?.orientation = simd_quatf(angle: VisitVoice.beakOpen, axis: SIMD3(1, 0, 0))
        }
        if let head = figure.findEntity(named: "head") {
            head.position.y = headY + (level > 0.05 ? sin(time * 10) * 0.01 * level : 0)
            head.orientation = simd_quatf(angle: look.y * 0.18 + lean + peck, axis: SIMD3(1, 0, 0))
                * simd_quatf(angle: headYaw, axis: SIMD3(0, 1, 0))
                * simd_quatf(angle: tilt, axis: SIMD3(0, 0, 1))
        }
        if let neck = figure.findEntity(named: "neck") {
            neck.orientation = simd_quatf(angle: lean * 0.6, axis: SIMD3(1, 0, 0))
        }
        let brow: Float = typing ? 0.12 : 0.04 * sin(time * 1.3)
        figure.findEntity(named: "browL")?.orientation = simd_quatf(angle: -brow, axis: SIMD3(0, 0, 1))
        figure.findEntity(named: "browR")?.orientation = simd_quatf(angle: brow, axis: SIMD3(0, 0, 1))
        setEyeHeight(max(0.08, 1 - blink), on: figure)
        // Crest is parented to the head, so this sway stays on the skull instead of orbiting the floor.
        figure.findEntity(named: "crest")?.orientation = simd_quatf(angle: trail.crest.value, axis: SIMD3(0, 0, 1))
        figure.findEntity(named: "scarfTail")?.orientation = simd_quatf(angle: trail.scarf.value, axis: SIMD3(1, 0, 0))
        figure.findEntity(named: "wingL")?.orientation = simd_quatf(angle: trail.wing.value, axis: SIMD3(0, 0, 1))
        figure.findEntity(named: "wingR")?.orientation = simd_quatf(angle: -trail.wing.value, axis: SIMD3(0, 0, 1))
        if let bite = meal?.act.open, bite > 0 {
            figure.findEntity(named: "beakLower")?.orientation = simd_quatf(angle: 0.28 * bite, axis: SIMD3(1, 0, 0))
        }
    }

    private func setEyeHeight(_ eyeHeight: Float, on figure: Entity) {
        for (name, open) in openEyes {
            figure.findEntity(named: name)?.scale = SIMD3(open.x, open.y * eyeHeight, open.z)
        }
    }
}
#endif
