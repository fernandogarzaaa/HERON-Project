#if os(iOS) && canImport(RealityKit)
import HeronAvatar
import RealityKit
import simd
import UIKit

/// A sleek PBR figure driven by `AgentLook` and the wardrobe finish. The lake keeps the SceneKit character.
@MainActor
enum RealityFigure {
    static func make(_ wardrobe: StageWardrobe) -> Entity {
        let look = wardrobe.look
        let root = Entity()
        root.name = "heron"
        let bodyColor = OfficeColor.named(look.color)
        let cloth = OfficeColor.named(look.outfit)
        let finish = wardrobe.finish

        let body = RealityParts.box(SIMD3(0.42, 0.55, 0.32), color: bodyColor, finish: finish)
        body.position.y = 0.72
        root.addChild(body)

        let belly = RealityParts.box(SIMD3(0.28, 0.32, 0.08), color: cloth, finish: finish == .anodized ? .satin : finish)
        belly.position = SIMD3(0, 0.68, 0.16)
        root.addChild(belly)

        let neck = ModelEntity(mesh: RealityMesh.cylinder(height: 0.38, radius: 0.07), materials: [VisitShaders.material(color: bodyColor, finish: finish)])
        neck.position = SIMD3(0, 1.12, 0.04)
        root.addChild(neck)

        let head = ModelEntity(mesh: .generateSphere(radius: 0.16), materials: [VisitShaders.material(color: bodyColor, finish: finish)])
        head.position = SIMD3(0, 1.38, 0.08)
        root.addChild(head)

        let beak = ModelEntity(mesh: RealityMesh.cylinder(height: 0.28, radius: 0.045), materials: [VisitShaders.material(color: .beak, finish: .ceramic)])
        beak.position = SIMD3(0, 1.36, 0.28)
        beak.orientation = simd_quatf(angle: .pi / 2, axis: SIMD3(1, 0, 0))
        root.addChild(beak)

        for side: Float in [-0.12, 0.12] {
            let leg = ModelEntity(mesh: RealityMesh.cylinder(height: 0.42, radius: 0.025), materials: [VisitShaders.material(color: .beak, finish: .satin)])
            leg.position = SIMD3(side, 0.22, 0)
            root.addChild(leg)
        }

        if look.hat != "none" { root.addChild(hat(look.hat, color: cloth)) }
        if look.glasses != "none" { root.addChild(glasses(look.glasses)) }
        if look.wear != "none" { root.addChild(wear(look.wear, color: cloth)) }

        let shadow = ModelEntity(
            mesh: .generatePlane(width: 0.7, depth: 0.45),
            materials: [UnlitMaterial(color: UIColor(white: 0, alpha: 0.28))]
        )
        shadow.position.y = 0.002
        shadow.name = "contact-shadow"
        root.addChild(shadow)
        return root
    }

    private static func hat(_ kind: String, color: OfficeColor) -> Entity {
        let node = ModelEntity(mesh: RealityMesh.cylinder(height: kind == "tophat" || kind == "wizard" ? 0.22 : 0.08, radius: 0.14), materials: [VisitShaders.material(color: color, finish: .satin)])
        node.position = SIMD3(0, 1.54, 0.06)
        node.name = "hat:" + kind
        return node
    }

    private static func glasses(_ kind: String) -> Entity {
        let node = ModelEntity(mesh: .generateBox(size: SIMD3(0.22, 0.05, 0.04), cornerRadius: 0.01), materials: [VisitShaders.material(color: OfficeColor(0x2A333C), finish: kind == "shades" ? .glass : .anodized)])
        node.position = SIMD3(0, 1.38, 0.2)
        node.name = "glasses:" + kind
        return node
    }

    private static func wear(_ kind: String, color: OfficeColor) -> Entity {
        let node = RealityParts.box(SIMD3(kind == "cape" ? 0.4 : 0.28, kind == "cape" ? 0.42 : 0.1, 0.06), color: color, finish: .satin)
        node.position = SIMD3(0, kind == "cape" ? 0.78 : 1.02, kind == "backpack" ? -0.18 : 0.16)
        node.name = "wear:" + kind
        return node
    }
}
#endif
