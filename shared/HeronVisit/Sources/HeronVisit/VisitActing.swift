#if (os(iOS) || os(macOS)) && canImport(RealityKit)
import RealityKit
import simd

/// 60 fps character acting: breath, blinks, eye darts, brows, lean-in, look-at, hop, springs, lip-sync.
@MainActor
public final class VisitActing {
    private weak var figure: Entity?
    private var trail = VisitTrail()
    private var time: Float = 0
    private var blink: Float = 0
    private var hop: Float = 0
    private var hopVel: Float = 0
    private var look = SIMD2<Float>(0, 0)
    private var standY: Float = 0
    private var eat: Float = 0
    private var curious: Float = 0
    public var typing = false
    public var still = false

    public init() {}

    public func bind(_ figure: Entity) {
        self.figure = figure
        standY = figure.position.y
        time = 0
    }

    public func celebrate() {
        hopVel = 1.8
    }

    /// Joyful peck and hop after a treat. Reduce Motion leaves the figure still.
    public func eatTreat() {
        guard !still else { return }
        eat = 1
        hopVel = 2.1
        curious = 0
    }

    public func lookCurious() {
        curious = 1
    }

    public func lookToward(_ point: SIMD2<Float>) {
        look = SIMD2(min(1, max(-1, point.x)), min(1, max(-1, point.y)))
    }

    public func tick(dt: Float) {
        guard let figure, !still else { return }
        let dt = min(max(dt, 0), 0.05)
        time += dt
        eat = max(0, eat - dt * 0.85)
        curious = max(0, curious - dt * 0.35)
        blink = blink > 0 ? max(0, blink - dt * 8) : (sin(time * 0.7) > 0.985 ? 1 : 0)
        hopVel += (-hop * 28 - hopVel * 8) * dt
        hop += hopVel * dt
        let bounce: Float = eat > 0 ? sin((1 - eat) * 18) * 0.04 * eat : 0
        let breath: Float = 1 + sin(time * 2.1) * 0.018 + bounce
        figure.scale = SIMD3(1 / breath, breath, 1 / breath)
        figure.position.y = standY + max(0, hop) * 0.12 + max(0, bounce) * 0.4

        let headYaw: Float = look.x * 0.35 + (typing ? 0.08 : 0)
        let lean: Float = typing ? 0.12 : 0
        let tilt: Float = curious * 0.22
        let peck: Float = eat > 0.35 ? 0.28 : eat * 0.4
        trail.step(headYaw: headYaw, hop: hop + eat, dt: dt)

        if let head = figure.findEntity(named: "head") {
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
        let eyeScale = SIMD3<Float>(1, max(0.08, 1 - blink), 1)
        for name in ["eyeL", "eyeR", "eyeWhiteL", "eyeWhiteR", "irisL", "irisR", "pupilL", "pupilR", "catchlightL", "catchlightR"] {
            figure.findEntity(named: name)?.scale = eyeScale
        }
        let open: Float = VisitVoice.beakOpen
        figure.findEntity(named: "beakLower")?.orientation = simd_quatf(angle: open, axis: SIMD3(1, 0, 0))
        // Crest is parented to the head, so this sway stays on the skull instead of orbiting the floor.
        figure.findEntity(named: "crest")?.orientation = simd_quatf(angle: trail.crest.value, axis: SIMD3(0, 0, 1))
        figure.findEntity(named: "scarfTail")?.orientation = simd_quatf(angle: trail.scarf.value, axis: SIMD3(1, 0, 0))
        figure.findEntity(named: "wingL")?.orientation = simd_quatf(angle: trail.wing.value, axis: SIMD3(0, 0, 1))
        figure.findEntity(named: "wingR")?.orientation = simd_quatf(angle: -trail.wing.value, axis: SIMD3(0, 0, 1))
        if VisitVoice.amplitude > 0.05 {
            figure.findEntity(named: "head")?.position.y = 1.02 + sin(time * 10) * 0.01 * VisitVoice.amplitude
        }
        if eat > 0.2 {
            figure.findEntity(named: "beakLower")?.orientation = simd_quatf(angle: 0.12 + eat * 0.16, axis: SIMD3(1, 0, 0))
        }
    }
}
#endif
