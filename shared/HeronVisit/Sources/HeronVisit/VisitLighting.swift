#if (os(iOS) || os(macOS)) && canImport(RealityKit)
import RealityKit
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// Warm sunlit lighting that follows the local clock.
@MainActor
public enum VisitLighting {
    public static func rig(hour: Int = Calendar.current.component(.hour, from: Date())) -> Entity {
        let day = VisitDaylight.at(hour: hour)
        let group = Entity()
        group.name = "lights"
        let key = DirectionalLight()
        key.light.intensity = day == .evening ? 1800 : 4200
        key.light.color = VisitPaint.rgb( 1,  CGFloat(0.86 + 0.12 * day.keyWarmth),  CGFloat(0.68 + 0.22 * day.keyWarmth),  1)
        key.shadow = DirectionalLightComponent.Shadow(maximumDistance: 18, depthBias: 1.1)
        let elev = day.sunElevation * .pi / 180
        key.look(at: SIMD3(0, 0.8, 1.2), from: SIMD3(3.4, 2.2 + sin(elev) * 6, 4.8), relativeTo: nil)
        group.addChild(key)

        let fill = DirectionalLight()
        fill.light.intensity = day == .midday ? 1600 : 1100
        fill.light.color = VisitPaint.rgb( 1,  0.94,  0.86,  1)
        fill.look(at: SIMD3(0, 1, 1.4), from: SIMD3(-3.2, 2.4, 2.2), relativeTo: nil)
        group.addChild(fill)

        let lamp = PointLight()
        lamp.light.intensity = 1200 + day.lampGlow * 3800
        lamp.light.color = VisitPaint.rgb( 1,  0.82,  0.55,  1)
        lamp.light.attenuationRadius = 5
        lamp.position = SIMD3(0.55, 1.15, -1.1)
        group.addChild(lamp)

        // Warm golden rim from behind the shoulder, so feathers pick up a film-light edge.
        let rim = DirectionalLight()
        rim.light.intensity = day == .evening ? 900 : 1600
        rim.light.color = VisitPaint.rgb( 1,  0.84,  0.52,  1)
        rim.look(at: SIMD3(0, 0.9, 1.2), from: SIMD3(-2.4, 2.8, -1.6), relativeTo: nil)
        group.addChild(rim)
        return group
    }

    public static func camera(visit: VisitPlace, typing: Bool, sheet: Bool, closeUp: Bool) -> (eye: SIMD3<Float>, aim: SIMD3<Float>, fov: Float) {
        let stand = visit.kind == .office ? SIMD3<Float>(0.02, 0, 1.28) : SIMD3<Float>(0, 0, 0.35)
        let fov: Float = visit.kind == .office ? 40 : 36
        if typing {
            return (visit.kind == .office ? SIMD3(0.55, 1.78, 6.05) : SIMD3(0.32, 1.68, 5.35), SIMD3(stand.x, 1.02, stand.z), fov)
        }
        if sheet {
            // Aim below the chest so the full figure sits in the upper half, clear of the sheet and the toolbar.
            return (visit.kind == .office ? SIMD3(0.48, 1.92, 6.15) : SIMD3(0.28, 1.82, 5.55), SIMD3(stand.x + 0.06, 0.46, stand.z), fov)
        }
        if closeUp {
            return (visit.kind == .office ? SIMD3(0.62, 1.70, 5.55) : SIMD3(0.30, 1.58, 4.95), SIMD3(stand.x, 0.92, stand.z), fov - 2)
        }
        // About 2.2× farther than the previous close crop, so the feet, desk, and props stay in frame above the cards.
        return (visit.kind == .office ? SIMD3(0.72, 1.78, 6.45) : SIMD3(0.36, 1.64, 5.75), SIMD3(stand.x + (visit.kind == .office ? 0.10 : 0), 0.74, stand.z + (visit.kind == .office ? 0.12 : 0)), fov)
    }
}
#endif
