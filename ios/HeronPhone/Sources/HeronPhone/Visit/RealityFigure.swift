#if os(iOS) && canImport(RealityKit)
import HeronAvatar
import RealityKit
import UIKit

/// Loads the sculpted `heron_dreamworks.usdz` and tints it from `AgentLook` and the wardrobe finish.
@MainActor
enum RealityFigure {
    static func make(_ wardrobe: StageWardrobe) -> Entity {
        let root = Entity()
        root.name = "heron"
        if let loaded = load("heron_dreamworks.usdz") {
            loaded.name = "heron_dreamworks"
            tint(loaded, wardrobe: wardrobe)
            root.addChild(loaded)
        }
        if wardrobe.look.hat != "none", let hat = load("wear_hat.usdz") {
            hat.position = SIMD3(0, 1.18, 0.04)
            hat.name = "hat:" + wardrobe.look.hat
            tint(hat, wardrobe: wardrobe, force: OfficeColor.named(wardrobe.look.outfit))
            root.addChild(hat)
        }
        if wardrobe.look.glasses != "none", let glasses = load("wear_glasses.usdz") {
            glasses.position = SIMD3(0, 1.04, 0.24)
            glasses.name = "glasses:" + wardrobe.look.glasses
            root.addChild(glasses)
        }
        if wardrobe.look.wear != "none", wardrobe.look.wear != "scarf", let wear = load("wear_cape.usdz") {
            wear.position = SIMD3(0, 0.52, wardrobe.look.wear == "backpack" ? -0.22 : -0.16)
            wear.name = "wear:" + wardrobe.look.wear
            tint(wear, wardrobe: wardrobe, force: OfficeColor.named(wardrobe.look.outfit))
            root.addChild(wear)
        }
        let shadow = ModelEntity(
            mesh: .generatePlane(width: 0.62, depth: 0.38),
            materials: [UnlitMaterial(color: UIColor(white: 0.15, alpha: 0.22))]
        )
        shadow.position.y = 0.003
        shadow.name = "contact-shadow"
        root.addChild(shadow)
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
            let keep = entity.name.localizedCaseInsensitiveContains("eye")
                || entity.name.localizedCaseInsensitiveContains("beak")
                || entity.name.localizedCaseInsensitiveContains("glint")
                || entity.name.localizedCaseInsensitiveContains("blush")
                || entity.name.localizedCaseInsensitiveContains("smile")
                || entity.name.localizedCaseInsensitiveContains("strap")
                || entity.name.localizedCaseInsensitiveContains("buckle")
                || entity.name.localizedCaseInsensitiveContains("scarf")
            model.materials = model.materials.map { material in
                if let feather = VisitShaders.feather(color: cloth ? outfit : body, finish: finish), !keep {
                    return feather
                }
                guard var pbr = material as? PhysicallyBasedMaterial else { return material }
                if !keep { pbr.baseColor.tint = (cloth ? outfit : body).platformColor }
                pbr.roughness = .init(floatLiteral: max(finish.roughness, 0.55))
                pbr.metallic = .init(floatLiteral: finish == .anodized ? 0.15 : 0)
                pbr.clearcoat = .init(floatLiteral: min(finish.clearcoat, 0.2))
                return pbr
            }
            entity.components.set(model)
        }
        for child in entity.children { paint(child, body: body, outfit: outfit, finish: finish) }
    }
}
#endif
