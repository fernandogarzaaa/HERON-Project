#if os(iOS) && canImport(RealityKit)
import RealityKit
import simd

/// Live voice amplitude for beak openness. Call sites set this from the active call.
public enum VisitVoice {
    public private(set) static var amplitude: Float = 0
    public static func setVoiceAmplitude(_ level: Float) {
        amplitude = min(1, max(0, level))
    }
}

/// 60 fps character acting: breath, blinks, eye darts, brows, lean-in, look-at, hop, springs, lip-sync.
@MainActor
final class VisitActing {
    private weak var figure: Entity?
    private var trail = VisitTrail()
    private var time: Float = 0
    private var blink: Float = 0
    private var hop: Float = 0
    private var hopVel: Float = 0
    private var look = SIMD2<Float>(0, 0)
    var typing = false
    var still = false

    func bind(_ figure: Entity) {
        self.figure = figure
        time = 0
    }

    func celebrate() {
        hopVel = 1.8
    }

    func lookToward(_ point: SIMD2<Float>) {
        look = SIMD2(min(1, max(-1, point.x)), min(1, max(-1, point.y)))
    }

    func tick(dt: Float) {
        guard let figure, !still else { return }
        time += dt
        blink = blink > 0 ? max(0, blink - dt * 8) : (sin(time * 0.7) > 0.985 ? 1 : 0)
        hopVel += (-hop * 28 - hopVel * 8) * dt
        hop += hopVel * dt
        let breath: Float = 1 + sin(time * 2.1) * 0.018
        figure.scale = SIMD3(1 / breath, breath, 1 / breath)
        figure.position.y = max(0, hop) * 0.12

        let headYaw: Float = look.x * 0.35 + (typing ? 0.08 : 0)
        let lean: Float = typing ? 0.12 : 0
        trail.step(headYaw: headYaw, hop: hop, dt: dt)

        if let head = figure.findEntity(named: "head") {
            head.orientation = simd_quatf(angle: look.y * 0.18 + lean, axis: SIMD3(1, 0, 0))
                * simd_quatf(angle: headYaw, axis: SIMD3(0, 1, 0))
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
        let open: Float = VisitVoice.amplitude * 0.18
        figure.findEntity(named: "beakLower")?.orientation = simd_quatf(angle: open, axis: SIMD3(1, 0, 0))
        figure.findEntity(named: "crest")?.orientation = simd_quatf(angle: trail.crest.value, axis: SIMD3(0, 0, 1))
        figure.findEntity(named: "scarfTail")?.orientation = simd_quatf(angle: trail.scarf.value, axis: SIMD3(1, 0, 0))
        if VisitVoice.amplitude > 0.05 {
            figure.findEntity(named: "head")?.position.y = 1.02 + sin(time * 10) * 0.01 * VisitVoice.amplitude
        }
    }
}
#endif
