#if os(iOS) && canImport(RealityKit)
import RealityKit
import UIKit

/// Warm sunlit lighting that follows the local clock.
@MainActor
enum VisitLighting {
    static func rig(hour: Int = Calendar.current.component(.hour, from: Date())) -> Entity {
        let day = VisitDaylight.at(hour: hour)
        let group = Entity()
        group.name = "lights"
        let key = DirectionalLight()
        key.light.intensity = day == .evening ? 1800 : 4200
        key.light.color = UIColor(red: 1, green: CGFloat(0.86 + 0.12 * day.keyWarmth), blue: CGFloat(0.68 + 0.22 * day.keyWarmth), alpha: 1)
        key.shadow = DirectionalLightComponent.Shadow(maximumDistance: 18, depthBias: 1.1)
        let elev = day.sunElevation * .pi / 180
        key.look(at: SIMD3(0, 0.8, 1.2), from: SIMD3(3.4, 2.2 + sin(elev) * 6, 4.8), relativeTo: nil)
        group.addChild(key)

        let fill = DirectionalLight()
        fill.light.intensity = day == .midday ? 1600 : 1100
        fill.light.color = UIColor(red: 1, green: 0.94, blue: 0.86, alpha: 1)
        fill.look(at: SIMD3(0, 1, 1.4), from: SIMD3(-3.2, 2.4, 2.2), relativeTo: nil)
        group.addChild(fill)

        let lamp = PointLight()
        lamp.light.intensity = 1200 + day.lampGlow * 3800
        lamp.light.color = UIColor(red: 1, green: 0.82, blue: 0.55, alpha: 1)
        lamp.light.attenuationRadius = 5
        lamp.position = SIMD3(0.55, 1.15, -1.1)
        group.addChild(lamp)
        return group
    }

    static func camera(visit: VisitPlace, typing: Bool, sheet: Bool, closeUp: Bool) -> (eye: SIMD3<Float>, aim: SIMD3<Float>, fov: Float) {
        let stand = visit.kind == .office ? SIMD3<Float>(0.02, 0, 1.28) : SIMD3<Float>(0, 0, 0.35)
        let fov: Float = visit.kind == .office ? 38 : 34
        if typing {
            return (visit.kind == .office ? SIMD3(0.42, 1.52, 3.15) : SIMD3(0.28, 1.42, 2.55), SIMD3(stand.x, 1.18, stand.z), fov)
        }
        if sheet {
            // Aim below the chest so the room and Heron sit in the upper half, above the Travel sheet.
            return (visit.kind == .office ? SIMD3(0.38, 1.62, 3.05) : SIMD3(0.22, 1.52, 2.45), SIMD3(stand.x, 0.62, stand.z), fov - 2)
        }
        if closeUp {
            return (visit.kind == .office ? SIMD3(0.36, 1.38, 2.85) : SIMD3(0.22, 1.32, 2.35), SIMD3(stand.x, 1.02, stand.z), fov - 4)
        }
        return (visit.kind == .office ? SIMD3(0.62, 1.46, 3.45) : SIMD3(0.38, 1.38, 2.85), SIMD3(stand.x, 0.98, stand.z), fov)
    }
}
#endif
