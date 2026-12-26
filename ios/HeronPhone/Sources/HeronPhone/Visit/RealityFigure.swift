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
        paint(entity, wardrobe: wardrobe, force: force, inherited: entity.name)
    }

    /// Keeps each named part's own matte material. Dress-Up may only tint plumage, and only a little.
    private static func paint(_ entity: Entity, wardrobe: StageWardrobe, force: OfficeColor?, inherited: String) {
        let generic = entity.name.isEmpty || entity.name == "mesh" || entity.name.hasPrefix("plume_") || entity.name.hasPrefix("fringe_")
        let part = generic ? inherited : entity.name
        if var model = entity.components[ModelComponent.self] {
            model.materials = [lockedMaterial(part: part, wardrobe: wardrobe, force: force)]
            entity.components.set(model)
        }
        for child in entity.children { paint(child, wardrobe: wardrobe, force: force, inherited: part) }
    }

    private static func lockedMaterial(part: String, wardrobe: StageWardrobe, force: OfficeColor?) -> PhysicallyBasedMaterial {
        let name = part.lowercased()
        if name.contains("catchlight") || name.contains("glint") { return glow(OfficeColor(0xFFFFFF)) }
        if name.contains("pupil") { return solid(OfficeColor(0x101014), 0.12) }
        if name.contains("iris") { return solid(OfficeColor(0x1E7A4C), 0.22) }
        if name.contains("eyewhite") || name.contains("sclera") { return solid(OfficeColor(0xFFFFFF), 0.28) }
        if name.contains("lid") || name.contains("brow") { return solid(plumage(wardrobe), 0.86) }
        if name.contains("eye") { return solid(OfficeColor(0x1E7A4C), 0.22) }
        if name.contains("beak") || name.contains("smile") || name.contains("foot") || name.contains("leg") {
            return solid(OfficeColor(0xE5A435), 0.48)
        }
        if name.contains("blush") { return solid(OfficeColor(0xE8928C), 0.92) }
        if name.contains("scarf") { return solid(OfficeColor(0x2E748A), 0.94) }
        if name.contains("strap") { return solid(OfficeColor(0x8B623B), 0.78) }
        if name.contains("buckle") { return solid(OfficeColor(0xC89D4A), 0.32, metallic: 0.85) }
        if name.contains("belly") { return solid(OfficeColor(0xF5F1E8), 0.90) }
        if name.contains("hat") || name.contains("wear") || name.contains("crown") {
            return solid(force ?? OfficeColor.named(wardrobe.look.outfit), 0.72)
        }
        return solid(plumage(wardrobe), 0.86)
    }

    /// Default slate stays the locked downy blue. Any other Dress-Up color only tints the feathers.
    private static func plumage(_ wardrobe: StageWardrobe) -> OfficeColor {
        let locked = OfficeColor(0x5B7188)
        guard wardrobe.look.color != "slate" else { return locked }
        let custom = OfficeColor.named(wardrobe.look.color)
        return OfficeColor(rgb: locked.rgb * 0.72 + custom.rgb * 0.28)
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
        let body = solid(plumage(wardrobe), 0.86)
        let cream = solid(OfficeColor(0xF5F1E8), 0.90)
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
        head.addChild(part("eyeWhiteL", 0.058, SIMD3(1, 1.08, 0.72), SIMD3(-0.072, 0.02, 0.26), solid(OfficeColor(0xFFFFFF), 0.28)))
        head.addChild(part("eyeWhiteR", 0.058, SIMD3(1, 1.08, 0.72), SIMD3(0.072, 0.02, 0.26), solid(OfficeColor(0xFFFFFF), 0.28)))
        head.addChild(part("irisL", 0.034, SIMD3(1, 1.05, 0.45), SIMD3(-0.072, 0.02, 0.29), solid(OfficeColor(0x1E7A4C), 0.22)))
        head.addChild(part("irisR", 0.034, SIMD3(1, 1.05, 0.45), SIMD3(0.072, 0.02, 0.29), solid(OfficeColor(0x1E7A4C), 0.22)))
        head.addChild(part("pupilL", 0.018, SIMD3(1, 1.05, 0.4), SIMD3(-0.072, 0.02, 0.31), solid(OfficeColor(0x101014), 0.12)))
        head.addChild(part("pupilR", 0.018, SIMD3(1, 1.05, 0.4), SIMD3(0.072, 0.02, 0.31), solid(OfficeColor(0x101014), 0.12)))
        head.addChild(part("catchlightL", 0.012, SIMD3(1, 1, 1), SIMD3(-0.058, 0.04, 0.33), glow(OfficeColor(0xFFFFFF))))
        head.addChild(part("catchlightR", 0.012, SIMD3(1, 1, 1), SIMD3(0.086, 0.04, 0.33), glow(OfficeColor(0xFFFFFF))))
        head.addChild(part("beakUpper", 0.046, SIMD3(0.85, 0.55, 1.7), SIMD3(0, -0.02, 0.30), solid(OfficeColor(0xE5A435), 0.48)))
        head.addChild(part("beakLower", 0.036, SIMD3(0.8, 0.42, 1.5), SIMD3(0, -0.055, 0.29), solid(OfficeColor(0xE5A435), 0.48)))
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
