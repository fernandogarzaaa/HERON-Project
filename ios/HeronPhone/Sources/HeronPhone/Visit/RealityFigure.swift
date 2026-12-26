#if os(iOS) && canImport(RealityKit)
import HeronAvatar
import RealityKit
import UIKit

/// Loads the sculpted `heron_cyber.usdz` and tints it from `AgentLook` and the wardrobe finish.
@MainActor
enum RealityFigure {
    static func make(_ wardrobe: StageWardrobe) -> Entity {
        let root = Entity()
        root.name = "heron"
        if let url = VisitAssets.url("heron_cyber.usdz"), let loaded = try? Entity.load(contentsOf: url) {
            loaded.name = "heron_cyber"
            tint(loaded, wardrobe: wardrobe)
            root.addChild(loaded)
        }
        if wardrobe.look.hat != "none", let hat = load("wear_hat.usdz") {
            hat.position = SIMD3(0, 1.52, 0.04)
            hat.name = "hat:" + wardrobe.look.hat
            tint(hat, wardrobe: wardrobe, force: OfficeColor.named(wardrobe.look.outfit))
            root.addChild(hat)
        }
        if wardrobe.look.glasses != "none", let glasses = load("wear_glasses.usdz") {
            glasses.position = SIMD3(0, 1.41, 0.20)
            glasses.name = "glasses:" + wardrobe.look.glasses
            root.addChild(glasses)
        }
        if wardrobe.look.wear != "none", wardrobe.look.wear != "scarf", let wear = load("wear_cape.usdz") {
            wear.position = SIMD3(0, 0.78, wardrobe.look.wear == "backpack" ? -0.18 : -0.12)
            wear.name = "wear:" + wardrobe.look.wear
            tint(wear, wardrobe: wardrobe, force: OfficeColor.named(wardrobe.look.outfit))
            root.addChild(wear)
        }
        if let shadow = contactShadow() { root.addChild(shadow) }
        return root
    }

    static func load(_ file: String) -> Entity? {
        guard let url = VisitAssets.url(file) else { return nil }
        return try? Entity.load(contentsOf: url)
    }

    static func tint(_ entity: Entity, wardrobe: StageWardrobe, force: OfficeColor? = nil) {
        let body = force ?? OfficeColor.named(wardrobe.look.color)
        let outfit = force ?? OfficeColor.named(wardrobe.look.outfit)
        paint(entity, body: body, outfit: outfit, finish: wardrobe.finish)
    }

    private static func paint(_ entity: Entity, body: OfficeColor, outfit: OfficeColor, finish: PBRFinish) {
        if var model = entity.components[ModelComponent.self] {
            let cloth = entity.name.localizedCaseInsensitiveContains("scarf")
                || entity.name.localizedCaseInsensitiveContains("belly")
                || entity.name.localizedCaseInsensitiveContains("wear")
                || entity.name.localizedCaseInsensitiveContains("hat")
            let keep = entity.name.localizedCaseInsensitiveContains("visor")
                || entity.name.localizedCaseInsensitiveContains("eye")
                || entity.name.localizedCaseInsensitiveContains("beak")
                || entity.name.localizedCaseInsensitiveContains("glint")
            model.materials = model.materials.map { material in
                guard var pbr = material as? PhysicallyBasedMaterial else { return material }
                if !keep { pbr.baseColor.tint = (cloth ? outfit : body).platformColor }
                pbr.roughness = .init(floatLiteral: finish.roughness)
                if finish == .anodized { pbr.metallic = .init(floatLiteral: finish.metallic) }
                pbr.clearcoat = .init(floatLiteral: finish.clearcoat)
                return pbr
            }
            entity.components.set(model)
        }
        for child in entity.children { paint(child, body: body, outfit: outfit, finish: finish) }
    }

    private static func contactShadow() -> Entity? {
        let node = ModelEntity(
            mesh: .generatePlane(width: 0.62, depth: 0.38),
            materials: [UnlitMaterial(color: UIColor(white: 0, alpha: 0.28))]
        )
        node.position.y = 0.003
        node.name = "contact-shadow"
        return node
    }
}
#endif
