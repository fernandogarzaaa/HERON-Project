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
        water.baseColor = .init(tint: UIColor(red: 0.22, green: 0.52, blue: 0.78, alpha: 1))
        water.roughness = 0.08
        water.metallic = 0.02
        water.clearcoat = 0.7
        let lake = ModelEntity(mesh: .generateBox(size: SIMD3(22, 0.04, 10)), materials: [water])
        lake.position = SIMD3(0, -0.06, -12)
        lake.name = "lake"
        root.addChild(lake)

        if let table = RealityFigure.load("walnut_desk.usdz") {
            table.position = SIMD3(-1.4, 0, -1.2)
            root.addChild(table)
        }
        if let plant = RealityFigure.load("indoor_plant.usdz") {
            plant.position = SIMD3(1.5, 0, -0.6)
            root.addChild(plant)
        }

        if let skyURL = VisitAssets.url("kloofendal_48d_partly_cloudy_puresky_1k.png"), let texture = try? TextureResource.load(contentsOf: skyURL) {
            var mat = UnlitMaterial()
            mat.color = .init(tint: night ? UIColor(white: 0.55, alpha: 1) : .white, texture: .init(texture))
            let sky = ModelEntity(mesh: .generateSphere(radius: 28), materials: [mat])
            sky.scale = SIMD3(-1, 1, 1)
            sky.name = "hdri-dome"
            root.addChild(sky)
        }
        return root
    }
}
#endif
