#if os(iOS) && canImport(RealityKit)
import HeronAvatar
import RealityKit
import UIKit

/// Outdoor floors with walnut/slate PBR maps, neon edge light, and the HDRI sky dome on iOS 17.
@MainActor
enum RealityOutdoors {
    static func floor(_ floor: OutdoorFloor, night: Bool) -> Entity {
        let root = Entity()
        root.name = "outdoor:" + floor.id
        let ground = RealityOffice.texturedBox(
            SIMD3(18, 0.08, 18),
            albedo: "floor_walnut_albedo.jpg",
            normal: "floor_walnut_normal.jpg",
            roughness: "floor_walnut_roughness.jpg",
            metallic: floor.finish == .ceramic ? 0.12 : 0.04
        )
        ground.position.y = -0.04
        root.addChild(ground)

        if let skyURL = VisitAssets.url("shanghai_bund_1k.png"), let texture = try? TextureResource.load(contentsOf: skyURL) {
            var mat = UnlitMaterial()
            mat.color = .init(tint: night ? UIColor(white: 0.7, alpha: 1) : .white, texture: .init(texture))
            let sky = ModelEntity(mesh: .generateSphere(radius: 28), materials: [mat])
            sky.scale = SIMD3(-1, 1, 1)
            sky.name = "hdri-dome"
            root.addChild(sky)
        }

        var neon = UnlitMaterial(color: UIColor(red: 0.2, green: 0.9, blue: 1, alpha: 1))
        neon.blending = .transparent(opacity: 0.85)
        let strip = ModelEntity(mesh: .generateBox(size: SIMD3(8, 0.02, 0.04)), materials: [neon])
        strip.position = SIMD3(0, 0.02, -3.2)
        root.addChild(strip)
        return root
    }
}
#endif
