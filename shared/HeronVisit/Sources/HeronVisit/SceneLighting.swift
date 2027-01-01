import Foundation
import HeronPlaces
import simd

/// One cinematic camera: eye, aim, and a portrait-friendly field of view.
public struct CameraPreset: Equatable, Sendable {
    public var eye: SIMD3<Float>
    public var aim: SIMD3<Float>
    public var fov: Float

    public init(eye: SIMD3<Float>, aim: SIMD3<Float>, fov: Float) {
        (self.eye, self.aim, self.fov) = (eye, aim, fov)
    }
}

/// Whom the camera keeps in view when other agents came along.
public enum VisitShot: Equatable, Sendable {
    /// Only the main agent.
    case alone
    case everyone
    /// The one a panel is about.
    case guest(VisitCrowd.Spot)
}

/// Shared visit-stage lighting and camera numbers. RealityKit rigs read these; tests check them without a GPU.
public enum SceneLighting {
    public static let hdri = "kloofendal_48d_partly_cloudy_puresky_1k.hdr"
    public static let hdriFallback = "kloofendal_48d_partly_cloudy_puresky_1k.png"

    /// Soft bounce from a desk lamp or low sun, warmer as the hour cools.
    public static func lampIntensity(_ air: PlaceAtmosphere) -> Float {
        900 + Float(air.ambientWarmth) * 700 + (air.isNight ? 1600 : 0)
    }

    public static func camera(visit: VisitPlace, typing: Bool, sheet: Bool, closeUp: Bool, call: Bool = false,
                              crowd: VisitShot = .alone) -> CameraPreset {
        let stand = visit.kind == .office ? SIMD3<Float>(0.02, 0, 1.28) : SIMD3<Float>(0, 0, 0.35)
        let fov: Float = visit.kind == .office ? 38 : 34
        if call {
            // A call fills the lower two thirds with the card, the words and the keys: a close shot, with the
            // head between the name at the top and the card.
            return CameraPreset(
                eye: visit.kind == .office ? SIMD3(0.50, 1.62, 5.45) : SIMD3(0.28, 1.56, 4.95),
                aim: SIMD3(stand.x, visit.kind == .office ? 0.32 : 0.26, stand.z),
                fov: fov - 2
            )
        }
        switch crowd {
        case .guest(let spot) where sheet && !typing:
            // The same shot as the main agent's above a sheet. Those behind are seen from higher up, over the heads in front.
            let behind = spot.at.z < stand.z - 1.5
            return CameraPreset(
                eye: spot.at + SIMD3(behind ? 0.10 : 0.34, behind ? 2.80 : 1.90, 4.87),
                aim: SIMD3(spot.at.x + 0.06, 0.46, spot.at.z),
                fov: fov
            )
        case .everyone where !typing && (sheet || !closeUp):
            // Farther back and higher, so that five heads stand clear of each other and of the top bar.
            let back: Float = visit.kind == .office ? 0 : -0.70
            return CameraPreset(
                eye: SIMD3(0.22, 3.10, 7.60 + back),
                aim: SIMD3(0.02, sheet ? -0.52 : 0.42, 0.50 + back),
                fov: 46
            )
        default: break
        }
        if typing {
            // The keyboard and the field take the lower half. Aim at the floor in front of the feet, so the
            // whole figure stands above them.
            return CameraPreset(
                eye: visit.kind == .office ? SIMD3(0.55, 1.78, 6.05) : SIMD3(0.32, 1.68, 5.35),
                aim: SIMD3(stand.x, visit.kind == .office ? 0.11 : 0.12, stand.z),
                fov: fov
            )
        }
        if sheet {
            // Aim below the chest so the full figure sits in the upper half, clear of the sheet and the toolbar.
            return CameraPreset(
                eye: visit.kind == .office ? SIMD3(0.48, 1.92, 6.15) : SIMD3(0.28, 1.82, 5.55),
                aim: SIMD3(stand.x + 0.06, 0.46, stand.z),
                fov: fov
            )
        }
        if closeUp {
            return CameraPreset(
                eye: visit.kind == .office ? SIMD3(0.62, 1.70, 5.55) : SIMD3(0.30, 1.58, 4.95),
                aim: SIMD3(stand.x, 0.92, stand.z),
                fov: fov - 2
            )
        }
        // About 2.2× farther than the previous close crop, so the feet, desk, and props stay in frame above the cards.
        return CameraPreset(
            eye: visit.kind == .office ? SIMD3(0.72, 1.78, 6.45) : SIMD3(0.36, 1.64, 5.75),
            aim: SIMD3(stand.x + (visit.kind == .office ? 0.10 : 0), 0.74, stand.z + (visit.kind == .office ? 0.12 : 0)),
            fov: fov
        )
    }

    /// Practice Room and other portrait stages: eye-level, modest FoV, headroom above the crest.
    public static let portrait = CameraPreset(eye: SIMD3(0.18, 1.42, 3.15), aim: SIMD3(0.02, 1.08, 1.28), fov: 32)
}
