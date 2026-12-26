#if os(iOS) && canImport(RealityKit)
import RealityKit
import UIKit

/// Sunlit terrace: warm flagstone, a distant lake, greenery, a wood table, and the daylight HDRI dome.
@MainActor
enum RealityOutdoors {
    static func floor(_ floor: OutdoorFloor, night: Bool) -> Entity {
        let root = Entity()
        root.name = "outdoor:" + floor.id
        let stone = floor.id == "deck" ? "floor_walnut" : "floor_flagstone"
        let ground = RealityOffice.texturedBox(
            SIMD3(18, 0.08, 18),
            albedo: "\(stone)_albedo.jpg",
            normal: "\(stone)_normal.jpg",
            roughness: "\(stone)_roughness.jpg",
            metallic: 0.04
        )
        ground.position.y = -0.04
        root.addChild(ground)

        var water = PhysicallyBasedMaterial()
        water.baseColor = .init(tint: UIColor(red: 0.18, green: 0.62, blue: 0.72, alpha: 1))
        water.roughness = 0.04
        water.metallic = 0.08
        water.clearcoat = 0.9
        let lake = ModelEntity(mesh: .generateBox(size: SIMD3(22, 0.04, 10)), materials: [water])
        lake.position = SIMD3(0, -0.06, -12)
        lake.name = "lake"
        root.addChild(lake)

        if floor.id == "terrace" {
            let rail = RealityOffice.texturedBox(
                SIMD3(8.4, 0.42, 0.18),
                albedo: "floor_flagstone_albedo.jpg",
                normal: "floor_flagstone_normal.jpg",
                roughness: "floor_flagstone_roughness.jpg",
                metallic: 0.02
            )
            rail.position = SIMD3(0, 0.22, -3.4)
            rail.name = "balustrade"
            root.addChild(rail)
            for x: Float in [-3.6, -1.8, 0, 1.8, 3.6] {
                let post = RealityOffice.texturedBox(
                    SIMD3(0.16, 0.62, 0.16),
                    albedo: "floor_flagstone_albedo.jpg",
                    normal: "floor_flagstone_normal.jpg",
                    roughness: "floor_flagstone_roughness.jpg",
                    metallic: 0.02
                )
                post.position = SIMD3(x, 0.31, -3.4)
                root.addChild(post)
            }
            for (i, x) in [Float(-4.2), -1.6, 1.4, 3.8].enumerated() {
                var pine = PhysicallyBasedMaterial()
                pine.baseColor = .init(tint: UIColor(red: 0.16, green: 0.34, blue: 0.22, alpha: 1))
                pine.roughness = 0.9
                let tree = ModelEntity(mesh: .generateSphere(radius: 0.7 + Float(i) * 0.08), materials: [pine])
                tree.scale = SIMD3(0.7, 1.6, 0.7)
                tree.position = SIMD3(x, 1.1, -8.5)
                root.addChild(tree)
            }
        }

        if let plant = RealityFigure.load("indoor_plant.usdz") {
            plant.position = SIMD3(1.5, 0, -0.6)
            root.addChild(plant)
        }

        if let skyURL = VisitAssets.url("kloofendal_48d_partly_cloudy_puresky_1k.png"), let texture = try? TextureResource.load(contentsOf: skyURL) {
            var mat = UnlitMaterial()
            mat.color = .init(tint: night ? UIColor(white: 0.55, alpha: 1) : UIColor(red: 1, green: 0.90, blue: 0.74, alpha: 1), texture: .init(texture))
            let sky = ModelEntity(mesh: .generateSphere(radius: 28), materials: [mat])
            sky.scale = SIMD3(-1, 1, 1)
            sky.name = "hdri-dome"
            root.addChild(sky)
        }
        return root
    }
}
#endif
