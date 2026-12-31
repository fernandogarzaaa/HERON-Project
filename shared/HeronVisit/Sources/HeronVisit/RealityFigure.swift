#if (os(iOS) || os(macOS)) && canImport(RealityKit)
import HeronAvatar
import RealityKit
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif
import os

/// Loads the sculpted `heron_dreamworks.usdz` and tints it from `AgentLook` and the wardrobe finish.
/// If the USDZ cannot load, a native PBR heron is built so the visit stage is never empty.
@MainActor
public enum RealityFigure {
    private static let log = Logger(subsystem: "HeronPhone", category: "VisitAssets")

    public static func make(_ wardrobe: StageWardrobe) -> Entity {
        let root = Entity()
        root.name = "heron"
        let heronBody = wardrobe.look.body == "heron" || wardrobe.look.body.isEmpty
        if heronBody {
            if let loaded = load("heron_dreamworks.usdz") {
                loaded.name = "heron_dreamworks"
                paint(loaded, wardrobe: wardrobe)
                root.addChild(loaded)
            } else {
                log.error("heron_dreamworks.usdz did not produce a visible mesh; using the native DreamWorks heron")
                root.addChild(fallback(wardrobe))
            }
        } else {
            root.addChild(RealityBodies.make(wardrobe))
        }
        let headTop = heronBody ? VisitDressing.headTopY : RealityBodies.headTop(wardrobe.look.body)
        if wardrobe.look.hat != "none" {
            let hat = RealityAccessories.hat(wardrobe.look.hat, outfit: OfficeColor.named(wardrobe.look.outfit))
            hat.name = "hat:" + wardrobe.look.hat
            // 534ee848 drew the hat by parenting it to the figure root in world space.
            // Parenting into the USD head, or keeping unbound preview materials, hid it.
            hat.position = SIMD3(0, headTop, VisitDressing.headCenterZ)
            paintVisibleHat(hat, wardrobe: wardrobe)
            root.addChild(hat)
        }
        if wardrobe.look.glasses != "none" {
            let glasses = RealityAccessories.glasses(wardrobe.look.glasses)
            glasses.name = "glasses:" + wardrobe.look.glasses
            let glassesY = heronBody ? 1.06 : headTop - 0.16
            mount(glasses, on: root, headOffset: SIMD3(0, 0.02, 0.22), rootOffset: SIMD3(0, glassesY, 0.26))
        }
        if wardrobe.look.wear != "none", !(heronBody && wardrobe.look.wear == "scarf") {
            let wear = RealityAccessories.wear(wardrobe.look.wear, outfit: OfficeColor.named(wardrobe.look.outfit))
            wear.name = "wear:" + wardrobe.look.wear
            paint(wear, wardrobe: wardrobe, force: OfficeColor.named(wardrobe.look.outfit))
            root.addChild(wear)
        }
        pinCrest(on: root)
        root.addChild(contactShadow())
        return root
    }

    /// Hats and glasses sit on the head so acting never leaves them behind.
    private static func mount(_ accessory: Entity, on root: Entity, headOffset: SIMD3<Float>, rootOffset: SIMD3<Float>) {
        if let head = root.findEntity(named: "head") {
            accessory.position = headOffset
            head.addChild(accessory)
        } else {
            accessory.position = rootOffset
            root.addChild(accessory)
        }
    }

    /// Solid, lit materials so a hat cannot vanish into the USDZ preview surface or the slate plumage.
    private static func paintVisibleHat(_ hat: Entity, wardrobe: StageWardrobe) {
        let gold = wardrobe.look.hat == "crown"
        let color = gold ? OfficeColor(0xF0C43A) : OfficeColor.named(wardrobe.look.outfit)
        paintHat(hat, color: color, metallic: gold ? 0.88 : 0.08)
    }

    private static func paintHat(_ entity: Entity, color: OfficeColor, metallic: Float) {
        if var model = entity.components[ModelComponent.self] {
            var material = solid(color, metallic > 0.5 ? 0.22 : 0.62, metallic: metallic)
            if metallic > 0.5 {
                material.emissiveColor = .init(color: color.platformColor)
                material.emissiveIntensity = 0.35
            }
            model.materials = [material]
            entity.components.set(model)
        }
        for child in entity.children { paintHat(child, color: color, metallic: metallic) }
    }

    /// Crest plumes stay parented to the skull, with their pivot on the crown of the head.
    private static func pinCrest(on root: Entity) {
        guard let crest = root.findEntity(named: "crest") else { return }
        if let head = root.findEntity(named: "head"), crest.parent !== head {
            crest.setParent(head, preservingWorldTransform: true)
        }
    }

    private static let prototypes: NSCache<NSString, Entity> = {
        let cache = NSCache<NSString, Entity>()
        cache.countLimit = 12
        return cache
    }()

    static func load(_ file: String) -> Entity? {
        prototype(file)?.clone(recursive: true)
    }

    private static func prototype(_ file: String) -> Entity? {
        let key = file as NSString
        if let model = prototypes.object(forKey: key) { return model }
        guard VisitAssets.required.contains(file), let url = VisitAssets.url(file) else {
            log.error("Missing visit asset \(file, privacy: .public)")
            return nil
        }
        do {
            let entity = try Entity.load(contentsOf: url)
            guard hasMesh(entity) else { return nil }
            restoreMeterScale(entity)
            prototypes.setObject(entity, forKey: key)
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
        paint(entity, wardrobe: wardrobe, force: force)
    }

    /// Applies Dress-Up color and `PBRFinish` to the USDZ figure and any later wardrobe pass.
    public static func paint(_ entity: Entity, wardrobe: StageWardrobe, force: OfficeColor? = nil) {
        paint(entity, wardrobe: wardrobe, force: force, inherited: entity.name, worn: false)
    }

    /// Keeps the USDZ preview-surface textures. A custom Dress-Up color only tints plumage.
    /// Finish always rewrites roughness, metallic, clearcoat, and specular so Satin, Ceramic, and Anodized read apart.
    private static func paint(_ entity: Entity, wardrobe: StageWardrobe, force: OfficeColor?, inherited: String, worn: Bool) {
        let generic = entity.name.isEmpty || entity.name == "mesh" || entity.name.hasPrefix("plume_") || entity.name.hasPrefix("fringe_")
        let part = generic ? inherited : entity.name
        // Every piece of what is worn has its own colour already, whatever the piece is called.
        let worn = worn || entity.name.hasPrefix("wear:")
        if entity.name != "contact-shadow", var model = entity.components[ModelComponent.self] {
            let tint: OfficeColor?
            if let force, isAccessory(part) {
                tint = force
            } else if !worn, wardrobe.look.color != "slate", isPlumage(part) {
                tint = plumage(wardrobe)
            } else {
                tint = nil
            }
            if takesFinish(part) || tint != nil {
                model.materials = model.materials.map { finished($0, wardrobe: wardrobe, tint: tint, part: part) }
                entity.components.set(model)
            }
        }
        for child in entity.children { paint(child, wardrobe: wardrobe, force: force, inherited: part, worn: worn) }
    }

    private static func isPlumage(_ part: String) -> Bool {
        let name = part.lowercased()
        let kept = ["eye", "beak", "smile", "blush", "scarf", "strap", "buckle", "foot", "leg", "catchlight", "glint", "pupil", "iris", "hat", "wear", "crown"]
        return !kept.contains { name.contains($0) }
    }

    private static func isAccessory(_ part: String) -> Bool {
        let name = part.lowercased()
        return name.contains("hat") || name.contains("wear") || name.contains("crown")
    }

    /// Eyes stay wet and glossy so a metal or matte finish cannot flatten the face.
    private static func takesFinish(_ part: String) -> Bool {
        let name = part.lowercased()
        let kept = ["eye", "catchlight", "glint", "pupil", "iris", "contact-shadow"]
        return !kept.contains { name.contains($0) }
    }

    private static func finished(_ material: any Material, wardrobe: StageWardrobe, tint: OfficeColor?, part: String) -> any Material {
        var pbr: PhysicallyBasedMaterial
        if let existing = material as? PhysicallyBasedMaterial {
            pbr = existing
        } else if let simple = material as? SimpleMaterial {
            pbr = PhysicallyBasedMaterial()
            pbr.baseColor = .init(tint: simple.color.tint, texture: simple.color.texture)
        } else {
            return material
        }
        if let tint {
            pbr.baseColor = .init(tint: tint.platformColor, texture: pbr.baseColor.texture)
        }
        apply(wardrobe.finish, to: &pbr, plumage: isPlumage(part))
        return pbr
    }

    private static func apply(_ finish: PBRFinish, to material: inout PhysicallyBasedMaterial, plumage: Bool) {
        material.roughness = .init(floatLiteral: plumage ? finish.plumageRoughness : finish.roughness)
        material.metallic = .init(floatLiteral: finish.metallic)
        material.clearcoat = .init(floatLiteral: plumage ? min(finish.clearcoat, 0.18) : finish.clearcoat)
        material.clearcoatRoughness = .init(floatLiteral: finish.clearcoatRoughness)
        material.specular = .init(floatLiteral: finish.specular)
        if plumage {
            material.emissiveColor = .init(color: OfficeColor(0xF0C43A).platformColor)
            material.emissiveIntensity = finish.rim * 0.12 + finish.subsurface * 0.08
            if #available(iOS 18.0, macOS 15.0, *) {
                material.sheen = .init(tint: OfficeColor(0xF0D7A0).platformColor)
            }
        }
        if finish == .glass, plumage {
            material.blending = .transparent(opacity: .init(floatLiteral: finish.figureOpacity))
        } else {
            material.blending = .opaque
        }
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

    static func contactShadow(width: Float = 0.78, depth: Float = 0.50) -> ModelEntity {
        var material = UnlitMaterial()
        if let texture = VisitAssets.texture("contact_shadow.png") {
            // Use the gradient in the alpha channel once. The ground must never reflect a light.
            material.color = .init(tint: .white, texture: .init(texture))
            material.blending = .transparent(opacity: 0.96)
        } else {
            material.color = .init(tint: Self.hatTint(white: 0.12, alpha: 0.28))
            material.blending = .transparent(opacity: 0.28)
        }
        let shadow = ModelEntity(mesh: .generatePlane(width: width, depth: depth), materials: [material])
        shadow.position.y = 0.004
        shadow.name = "contact-shadow"
        return shadow
    }

    /// Plump DreamWorks heron built from RealityKit meshes when the USDZ cannot draw.
    static func fallback(_ wardrobe: StageWardrobe) -> Entity {
        let root = Entity()
        root.name = "heron_dreamworks"
        let body = finishedSolid(plumage(wardrobe), wardrobe.finish)
        let cream = finishedSolid(OfficeColor(0xF5F1E8), wardrobe.finish)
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
        head.addChild(part("blushL", 0.045, SIMD3(1.1, 0.7, 0.35), SIMD3(-0.11, -0.04, 0.16), finishedSolid(OfficeColor(0xE88E8A), wardrobe.finish)))
        head.addChild(part("blushR", 0.045, SIMD3(1.1, 0.7, 0.35), SIMD3(0.11, -0.04, 0.16), finishedSolid(OfficeColor(0xE88E8A), wardrobe.finish)))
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
        head.addChild(part("beakUpper", 0.046, SIMD3(0.85, 0.55, 1.7), SIMD3(0, -0.02, 0.30), finishedSolid(OfficeColor(0xE5A435), wardrobe.finish)))
        head.addChild(part("beakLower", 0.036, SIMD3(0.8, 0.42, 1.5), SIMD3(0, -0.055, 0.29), finishedSolid(OfficeColor(0xE5A435), wardrobe.finish)))
        head.addChild(part("smile", 0.012, SIMD3(2.4, 0.4, 0.4), SIMD3(0, -0.07, 0.28), finishedSolid(OfficeColor(0xC4842A), wardrobe.finish)))
        let crest = Entity()
        crest.name = "crest"
        crest.position = SIMD3(0, 0.16, -0.02)
        for (i, x) in [Float(-0.05), -0.015, 0.02, 0.055].enumerated() {
            crest.addChild(part("plume_\(i)", 0.028, SIMD3(0.7, 2.4, 0.7), SIMD3(x, 0.08, -0.04 - Float(i) * 0.015), body))
        }
        head.addChild(crest)
        root.addChild(head)
        root.addChild(part("wingL", 0.16, SIMD3(0.45, 1.1, 0.7), SIMD3(-0.28, 0.52, 0.0), body))
        root.addChild(part("wingR", 0.16, SIMD3(0.45, 1.1, 0.7), SIMD3(0.28, 0.52, 0.0), body))
        for side: Float in [-1, 1] {
            let tag = side < 0 ? "L" : "R"
            root.addChild(part("leg\(tag)", 0.028, SIMD3(1, 2.2, 1), SIMD3(side * 0.10, 0.12, 0.02), finishedSolid(OfficeColor(0xE8BA40), wardrobe.finish)))
            root.addChild(part("foot\(tag)", 0.05, SIMD3(1.15, 0.32, 1.45), SIMD3(side * 0.10, 0.025, 0.06), finishedSolid(OfficeColor(0xE8BA40), wardrobe.finish)))
        }
        root.addChild(part("scarf", 0.145, SIMD3(1.05, 0.72, 0.95), SIMD3(0, 0.80, 0.04), knit(wardrobe.finish)))
        let tail = Entity()
        tail.name = "scarfTail"
        tail.position = SIMD3(-0.06, 0.74, VisitDressing.scarfTailZ)
        tail.addChild(part("scarfTailMesh", 0.04, SIMD3(0.8, 2.2, 0.6), SIMD3(0, -0.08, 0), knit(wardrobe.finish)))
        for (i, x) in [Float(-0.02), 0.02, 0.06].enumerated() {
            tail.addChild(part("fringe_\(i)", 0.012, SIMD3(0.7, 1.8, 0.7), SIMD3(x, -0.18, 0.01), knit(wardrobe.finish)))
        }
        root.addChild(tail)
        root.addChild(part("strap", 0.02, SIMD3(6.5, 0.45, 0.45), SIMD3(0.02, 0.56, 0.16), finishedSolid(OfficeColor(0xA87A4A), wardrobe.finish)))
        root.addChild(part("buckle", 0.028, SIMD3(1.2, 0.8, 0.35), SIMD3(0.02, 0.56, 0.20), finishedSolid(OfficeColor(0xD4A848), wardrobe.finish)))
        return root
    }

    private static func part(_ name: String, _ radius: Float, _ scale: SIMD3<Float>, _ position: SIMD3<Float>, _ material: PhysicallyBasedMaterial) -> ModelEntity {
        let node = ModelEntity(mesh: .generateSphere(radius: radius), materials: [material])
        node.name = name
        node.scale = scale
        node.position = position
        return node
    }

    private static func knit(_ finish: PBRFinish) -> PhysicallyBasedMaterial {
        var material = finishedSolid(OfficeColor(0x2E8480), finish)
        if let texture = VisitAssets.texture("rug_weave_albedo.jpg") {
            material.baseColor = .init(tint: OfficeColor(0x2E8480).platformColor, texture: .init(texture))
        }
        return material
    }

    private static func finishedSolid(_ color: OfficeColor, _ finish: PBRFinish) -> PhysicallyBasedMaterial {
        var material = solid(color, finish.roughness, metallic: finish.metallic)
        apply(finish, to: &material, plumage: true)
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
        node.name = "hat"
        return node
    }

    /// Gold crown that reads at visit-camera distance and stays on the skull.
    private static func crown() -> Entity {
        let root = Entity()
        root.name = "crown"
        var gold = solid(OfficeColor(0xF0C43A), 0.18, metallic: 0.9)
        gold.emissiveColor = .init(color: OfficeColor(0xF0C43A).platformColor)
        gold.emissiveIntensity = 0.85
        let band = ModelEntity(mesh: RealityMesh.cylinder(height: 0.08, radius: VisitDressing.crownRadius), materials: [gold])
        band.name = "crownBand"
        band.position.y = 0.04
        root.addChild(band)
        for i in 0..<5 {
            let angle = Float(i) / 5 * 2 * .pi
            let point = ModelEntity(mesh: .generateSphere(radius: 0.048), materials: [gold])
            point.name = "crownPoint"
            point.scale = SIMD3(0.78, 2.3, 0.78)
            point.position = SIMD3(sin(angle) * 0.13, 0.14, cos(angle) * 0.13)
            root.addChild(point)
        }
        return root
    }

    #if canImport(UIKit)
    private static func hatTint(white: CGFloat, alpha: CGFloat) -> UIColor {
        UIColor(white: white, alpha: alpha)
    }
    #else
    private static func hatTint(white: CGFloat, alpha: CGFloat) -> NSColor {
        NSColor(white: white, alpha: alpha)
    }
    #endif
}
#endif
