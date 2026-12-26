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
        let stand = visit.kind == .office ? SIMD3<Float>(0.05, 0, 2.15) : SIMD3<Float>(0, 0, 0.55)
        let fov: Float = visit.kind == .office ? 40 : 36
        if typing {
            return (visit.kind == .office ? SIMD3(1.05, 1.58, 4.9) : SIMD3(0.75, 1.4, 3.7), SIMD3(stand.x, 1.22, stand.z), fov)
        }
        if closeUp || sheet {
            return (visit.kind == .office ? SIMD3(0.85, 1.48, 4.15) : SIMD3(0.55, 1.38, 3.35), SIMD3(stand.x, sheet ? 0.55 : 1.05, stand.z), fov - 4)
        }
        return (visit.kind == .office ? SIMD3(1.85, 1.68, 6.15) : SIMD3(1.15, 1.58, 4.85), SIMD3(stand.x, 0.92, stand.z), fov)
    }
}
#endif
