#if (os(iOS) || os(macOS)) && canImport(RealityKit)
import RealityKit
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// Sunlit terrace: warm flagstone, a turquoise lake, a limestone balustrade, and a golden-hour sky.
@MainActor
public enum RealityOutdoors {
    public static func floor(_ floor: OutdoorFloor, night: Bool) -> Entity {
        let root = Entity()
        root.name = "outdoor:" + floor.id
        let ground: ModelEntity
        if floor.id == "deck" {
            ground = ModelEntity(mesh: .generateBox(size: SIMD3(18, 0.08, 18)), materials: [deckTimber()])
        } else {
            ground = RealityOffice.texturedBox(
                SIMD3(18, 0.08, 18),
                albedo: "floor_flagstone_albedo.jpg",
                normal: "floor_flagstone_normal.jpg",
                roughness: "floor_flagstone_roughness.jpg",
                metallic: 0.04
            )
        }
        ground.position.y = -0.04
        root.addChild(ground)

        var water = PhysicallyBasedMaterial()
        water.baseColor = .init(tint: VisitPaint.rgb( 36 / 255,  155 / 255,  176 / 255,  1))
        water.roughness = 0.04
        water.metallic = 0.08
        water.clearcoat = 0.9
        let lake = ModelEntity(mesh: .generateBox(size: SIMD3(22, 0.04, 10)), materials: [water])
        lake.position = SIMD3(0, -0.06, -12)
        lake.name = "lake"
        root.addChild(lake)

        if floor.id == "terrace" {
            let limestone = RealityOffice.textured(
                albedo: "limestone_albedo.jpg",
                normal: "limestone_normal.jpg",
                roughness: "limestone_roughness.jpg",
                metallic: 0.02
            )
            let rail = ModelEntity(mesh: .generateBox(size: SIMD3(8.4, 0.42, 0.22), cornerRadius: 0.04), materials: [limestone])
            rail.position = SIMD3(0, 0.22, -3.4)
            rail.name = "balustrade"
            root.addChild(rail)
            for x: Float in [-3.6, -1.8, 0, 1.8, 3.6] {
                let post = ModelEntity(mesh: .generateBox(size: SIMD3(0.18, 0.68, 0.18), cornerRadius: 0.03), materials: [limestone])
                post.position = SIMD3(x, 0.34, -3.4)
                root.addChild(post)
            }
            for (i, x) in [Float(-5.4), -3.2, 3.4, 5.6].enumerated() {
                root.addChild(pineSilhouette(index: i, x: x))
            }
        }

        if let skyURL = VisitAssets.url("golden_hour_sky.jpg"), let texture = try? TextureResource.load(contentsOf: skyURL) {
            var mat = UnlitMaterial()
            mat.color = .init(tint: night ? VisitPaint.white( 0.55,  1) : .white, texture: .init(texture))
            let sky = ModelEntity(mesh: .generateSphere(radius: 28), materials: [mat])
            sky.scale = SIMD3(-1, 1, 1)
            sky.name = "golden-sky"
            root.addChild(sky)
        } else if let skyURL = VisitAssets.url("kloofendal_48d_partly_cloudy_puresky_1k.png"), let texture = try? TextureResource.load(contentsOf: skyURL) {
            var mat = UnlitMaterial()
            mat.color = .init(tint: night ? VisitPaint.white( 0.55,  1) : VisitPaint.rgb( 1,  0.86,  0.62,  1), texture: .init(texture))
            let sky = ModelEntity(mesh: .generateSphere(radius: 28), materials: [mat])
            sky.scale = SIMD3(-1, 1, 1)
            sky.name = "hdri-dome"
            root.addChild(sky)
        }
        return root
    }

    /// Warm matte-satin oak. The walnut albedo stays, but roughness sits high and the normal is left off so the deck does not read as wet.
    private static func deckTimber() -> PhysicallyBasedMaterial {
        var wood = PhysicallyBasedMaterial()
        if let url = VisitAssets.url("floor_walnut_albedo.jpg"), let texture = try? TextureResource.load(contentsOf: url) {
            wood.baseColor = .init(tint: VisitPaint.rgb(0.78, 0.62, 0.40, 1), texture: .init(texture))
        } else {
            wood.baseColor = .init(tint: VisitPaint.rgb(0.72, 0.54, 0.34, 1))
        }
        wood.roughness = .init(floatLiteral: VisitCatalog.deckRoughness)
        wood.metallic = 0.0
        wood.specular = 0.22
        wood.clearcoat = 0.0
        return wood
    }

    /// Small distant pines on the far shore, never the giant egg bushes beside Heron.
    private static func pineSilhouette(index: Int, x: Float) -> Entity {
        let tree = Entity()
        tree.name = "shore-pine"
        var bark = PhysicallyBasedMaterial()
        bark.baseColor = .init(tint: VisitPaint.rgb( 0.28,  0.20,  0.14,  1))
        bark.roughness = 0.9
        var needles = PhysicallyBasedMaterial()
        needles.baseColor = .init(tint: VisitPaint.rgb( 0.14,  0.32,  0.20,  1))
        needles.roughness = 0.88
        let trunk = ModelEntity(mesh: RealityMesh.cylinder(height: 0.55, radius: 0.035), materials: [bark])
        trunk.position.y = 0.28
        tree.addChild(trunk)
        for (level, y) in [Float(0.62), 0.92, 1.18].enumerated() {
            let cone = ModelEntity(mesh: .generateSphere(radius: 0.28 - Float(level) * 0.06), materials: [needles])
            cone.scale = SIMD3(1, 1.35, 1)
            cone.position.y = y
            tree.addChild(cone)
        }
        tree.position = SIMD3(x, 0, -11.2 - Float(index) * 0.15)
        tree.scale = SIMD3(repeating: 0.85)
        return tree
    }
}
#endif
