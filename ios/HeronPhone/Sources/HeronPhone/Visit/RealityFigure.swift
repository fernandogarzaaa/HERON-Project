#if os(iOS) && canImport(RealityKit)
import HeronAvatar
import RealityKit
import UIKit
import os

/// Loads the sculpted `heron_dreamworks.usdz` and tints it from `AgentLook` and the wardrobe finish.
/// If the USDZ cannot load, a native PBR heron is built so the visit stage is never empty.
@MainActor
enum RealityFigure {
    private static let log = Logger(subsystem: "HeronPhone", category: "VisitAssets")

    static func make(_ wardrobe: StageWardrobe) -> Entity {
        let root = Entity()
        root.name = "heron"
        if let loaded = load("heron_dreamworks.usdz"), hasMesh(loaded) {
            loaded.name = "heron_dreamworks"
            tint(loaded, wardrobe: wardrobe)
            root.addChild(loaded)
        } else {
            log.error("heron_dreamworks.usdz did not produce a visible mesh; using the native DreamWorks heron")
            root.addChild(fallback(wardrobe))
        }
        if wardrobe.look.hat != "none" {
            let hat = load("wear_hat.usdz") ?? accessorySphere(radius: 0.12, color: OfficeColor.named(wardrobe.look.outfit))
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
        root.addChild(contactShadow())
        return root
    }

    static func load(_ file: String) -> Entity? {
        guard let url = VisitAssets.url(file) else {
            log.error("Missing visit asset \(file, privacy: .public)")
            return nil
        }
        do {
            let entity = try Entity.load(contentsOf: url)
            restoreMeterScale(entity)
            return entity
        } catch {
            log.error("Entity.load failed for \(file, privacy: .public): \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    /// USD defaults to centimeters. A meter-authored mesh then arrives 100× too small.
    static func restoreMeterScale(_ entity: Entity) {
        let bounds = entity.visualBounds(relativeTo: entity)
        let longest = max(bounds.extents.x, max(bounds.extents.y, bounds.extents.z))
        if entity.scale.x > 0, entity.scale.x < 0.05 {
            entity.scale *= 100
        } else if longest > 0, longest < 0.04 {
            entity.scale *= 100
        }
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

    private static func hasMesh(_ entity: Entity) -> Bool {
        if entity.components[ModelComponent.self] != nil { return true }
        return entity.children.contains { hasMesh($0) }
    }

    private static func contactShadow() -> ModelEntity {
        var material = PhysicallyBasedMaterial()
        material.roughness = 1.0
        material.metallic = 0.0
        material.opacityThreshold = nil
        if let url = VisitAssets.url("contact_shadow.png"), let texture = try? TextureResource.load(contentsOf: url) {
            material.baseColor = .init(tint: .white, texture: .init(texture))
            material.blending = .transparent(opacity: .init(scale: 1, texture: .init(texture)))
        } else {
            material.baseColor = .init(tint: UIColor(white: 0.12, alpha: 0.28))
            material.blending = .transparent(opacity: 0.28)
        }
        let shadow = ModelEntity(mesh: .generatePlane(width: 0.72, depth: 0.46), materials: [material])
        shadow.position.y = 0.004
        shadow.name = "contact-shadow"
        return shadow
    }

    /// Plump DreamWorks heron built from RealityKit meshes when the USDZ cannot draw.
    static func fallback(_ wardrobe: StageWardrobe) -> Entity {
        let root = Entity()
        root.name = "heron_dreamworks"
        let plumage = OfficeColor.named(wardrobe.look.color)
        let body = feathered(plumage, wardrobe.finish)
        let cream = feathered(OfficeColor(0xF2E2C6), wardrobe.finish)
        root.addChild(part("body", 0.32, SIMD3(1.08, 1.18, 1.02), SIMD3(0, 0.50, 0.02), body))
        root.addChild(part("belly", 0.22, SIMD3(1.02, 1.05, 0.7), SIMD3(0, 0.44, 0.14), cream))
        let neck = Entity()
        neck.name = "neck"
        neck.addChild(part("neckMesh", 0.09, SIMD3(1, 1.3, 1), SIMD3(0, 0.82, 0.04), body))
        root.addChild(neck)
        let head = Entity()
        head.name = "head"
        head.position = SIMD3(0, 1.02, 0.06)
        head.addChild(part("headMesh", 0.20, SIMD3(1.08, 1.0, 1.04), .zero, body))
        head.addChild(part("blushL", 0.045, SIMD3(1.1, 0.7, 0.35), SIMD3(-0.11, -0.04, 0.16), solid(OfficeColor(0xE88E8A), 0.7)))
        head.addChild(part("blushR", 0.045, SIMD3(1.1, 0.7, 0.35), SIMD3(0.11, -0.04, 0.16), solid(OfficeColor(0xE88E8A), 0.7)))
        head.addChild(part("browL", 0.034, SIMD3(1.7, 0.32, 0.5), SIMD3(-0.07, 0.10, 0.16), body))
        head.addChild(part("browR", 0.034, SIMD3(1.7, 0.32, 0.5), SIMD3(0.07, 0.10, 0.16), body))
        head.addChild(part("eyeL", 0.062, SIMD3(1, 1.12, 0.9), SIMD3(-0.075, 0.02, 0.16), solid(OfficeColor(0x1C945C), 0.18)))
        head.addChild(part("eyeR", 0.062, SIMD3(1, 1.12, 0.9), SIMD3(0.075, 0.02, 0.16), solid(OfficeColor(0x1C945C), 0.18)))
        head.addChild(part("glintL", 0.016, SIMD3(1, 1, 1), SIMD3(-0.058, 0.04, 0.21), glow(OfficeColor(0xFFFFFF))))
        head.addChild(part("glintR", 0.016, SIMD3(1, 1, 1), SIMD3(0.092, 0.04, 0.21), glow(OfficeColor(0xFFFFFF))))
        head.addChild(part("beakUpper", 0.05, SIMD3(0.7, 0.45, 1.6), SIMD3(0, -0.02, 0.24), solid(OfficeColor(0xE8A83E), 0.38)))
        head.addChild(part("beakLower", 0.04, SIMD3(0.65, 0.35, 1.4), SIMD3(0, -0.06, 0.23), solid(OfficeColor(0xD4922E), 0.4)))
        head.addChild(part("smile", 0.012, SIMD3(2.4, 0.4, 0.4), SIMD3(0, -0.07, 0.28), solid(OfficeColor(0xC4842A), 0.45)))
        root.addChild(head)
        let crest = Entity()
        crest.name = "crest"
        crest.position = SIMD3(0, 1.16, 0.0)
        for (i, x) in [Float(-0.05), -0.015, 0.02, 0.055].enumerated() {
            crest.addChild(part("plume_\(i)", 0.028, SIMD3(0.7, 2.4, 0.7), SIMD3(x, 0.08, -0.04 - Float(i) * 0.015), body))
        }
        root.addChild(crest)
        root.addChild(part("wingL", 0.16, SIMD3(0.45, 1.1, 0.7), SIMD3(-0.28, 0.52, 0.0), body))
        root.addChild(part("wingR", 0.16, SIMD3(0.45, 1.1, 0.7), SIMD3(0.28, 0.52, 0.0), body))
        for side: Float in [-1, 1] {
            let tag = side < 0 ? "L" : "R"
            root.addChild(part("leg\(tag)", 0.028, SIMD3(1, 2.2, 1), SIMD3(side * 0.10, 0.12, 0.02), solid(OfficeColor(0xE8BA40), 0.45)))
            root.addChild(part("foot\(tag)", 0.05, SIMD3(1.15, 0.32, 1.45), SIMD3(side * 0.10, 0.025, 0.06), solid(OfficeColor(0xE8BA40), 0.45)))
        }
        root.addChild(part("scarf", 0.17, SIMD3(1.05, 0.28, 0.85), SIMD3(0, 0.78, 0.04), knit()))
        let tail = Entity()
        tail.name = "scarfTail"
        tail.position = SIMD3(0.06, 0.70, 0.16)
        tail.addChild(part("scarfTailMesh", 0.04, SIMD3(0.8, 2.2, 0.6), SIMD3(0, -0.08, 0), knit()))
        for (i, x) in [Float(-0.02), 0.02, 0.06].enumerated() {
            tail.addChild(part("fringe_\(i)", 0.012, SIMD3(0.7, 1.8, 0.7), SIMD3(x, -0.18, 0.01), knit()))
        }
        root.addChild(tail)
        root.addChild(part("strap", 0.02, SIMD3(6.5, 0.45, 0.45), SIMD3(0.02, 0.56, 0.16), solid(OfficeColor(0xA87A4A), 0.62)))
        root.addChild(part("buckle", 0.028, SIMD3(1.2, 0.8, 0.35), SIMD3(0.02, 0.56, 0.20), solid(OfficeColor(0xD4A848), 0.28, metallic: 0.7)))
        return root
    }

    private static func part(_ name: String, _ radius: Float, _ scale: SIMD3<Float>, _ position: SIMD3<Float>, _ material: PhysicallyBasedMaterial) -> ModelEntity {
        let node = ModelEntity(mesh: .generateSphere(radius: radius), materials: [material])
        node.name = name
        node.scale = scale
        node.position = position
        return node
    }

    private static func feathered(_ color: OfficeColor, _ finish: PBRFinish) -> PhysicallyBasedMaterial {
        VisitShaders.feather(color: color, finish: finish) ?? solid(color, 0.7)
    }

    private static func knit() -> PhysicallyBasedMaterial {
        var material = solid(OfficeColor(0x2E8480), 0.86)
        if let url = VisitAssets.url("rug_weave_albedo.jpg"), let texture = try? TextureResource.load(contentsOf: url) {
            material.baseColor = .init(tint: OfficeColor(0x2E8480).platformColor, texture: .init(texture))
        }
        return material
    }

    private static func solid(_ color: OfficeColor, _ roughness: Float, metallic: Float = 0) -> PhysicallyBasedMaterial {
        var material = PhysicallyBasedMaterial()
        material.baseColor = .init(tint: color.platformColor)
        material.roughness = .init(floatLiteral: roughness)
        material.metallic = .init(floatLiteral: metallic)
        return material
    }

    private static func glow(_ color: OfficeColor) -> PhysicallyBasedMaterial {
        var material = solid(color, 0.12)
        material.emissiveColor = .init(color: color.platformColor)
        material.emissiveIntensity = 0.8
        return material
    }

    private static func accessorySphere(radius: Float, color: OfficeColor) -> ModelEntity {
        let node = ModelEntity(mesh: .generateSphere(radius: radius), materials: [solid(color, 0.6)])
        node.name = "crown"
        return node
    }
}
#endif
