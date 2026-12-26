#if os(iOS) && canImport(RealityKit)
import HeronAvatar
import RealityKit
import UIKit

/// Clean outdoor floors: a wide PBR plane, a low horizon, and no circular pool.
@MainActor
enum RealityOutdoors {
    static func floor(_ floor: OutdoorFloor, night: Bool) -> Entity {
        let root = Entity()
        root.name = "outdoor:" + floor.id
        let color = OfficeColor(css: floor.floor)
        let ground = RealityParts.box(SIMD3(18, 0.08, 18), color: color, finish: floor.finish)
        ground.position.y = -0.04
        root.addChild(ground)

        let rim = RealityParts.box(SIMD3(18.4, 0.04, 18.4), color: color.shaded(-0.08), finish: .ceramic)
        rim.position.y = -0.08
        root.addChild(rim)

        let sky = ModelEntity(
            mesh: .generateSphere(radius: 28),
            materials: [UnlitMaterial(color: UIColor(OfficeColor(css: night ? "#1A2740" : floor.sky).platformColor))]
        )
        sky.scale = SIMD3(-1, 1, 1)
        root.addChild(sky)

        if floor.id == "deck" { boards(on: root, color: color) }
        if floor.id == "plaza" || floor.id == "terrace" { tiles(on: root, color: color) }
        return root
    }

    private static func boards(on root: Entity, color: OfficeColor) {
        for i in 0..<16 {
            let board = RealityParts.box(SIMD3(18, 0.012, 0.42), color: i % 2 == 0 ? color : color.shaded(-0.05), finish: .wood)
            board.position = SIMD3(0, 0.01, -7.2 + Float(i) * 0.96)
            root.addChild(board)
        }
    }

    private static func tiles(on root: Entity, color: OfficeColor) {
        for x in -4...4 {
            for z in -4...4 {
                let tile = RealityParts.box(SIMD3(0.92, 0.01, 0.92), color: (x + z) % 2 == 0 ? color : color.shaded(-0.04), finish: .ceramic)
                tile.position = SIMD3(Float(x), 0.012, Float(z))
                root.addChild(tile)
            }
        }
    }
}
#endif
