#if (os(iOS) || os(macOS)) && canImport(RealityKit)
import HeronAvatar
import RealityKit
import simd

/// DreamWorks-styled bodies for every non-Heron `AgentLook`. Each silhouette is its own mesh, not a recolour.
@MainActor
enum RealityBodies {
    static func make(_ wardrobe: StageWardrobe) -> Entity {
        let look = wardrobe.look
        let root = Entity()
        root.name = "body:" + look.body
        let skin = paint(OfficeColor.named(look.color), wardrobe.finish)
        let cream = paint(OfficeColor(0xF5F1E8), wardrobe.finish)
        switch look.body {
        case "robot": robot(root, skin, cream, wardrobe)
        case "cat": cat(root, skin, cream, wardrobe)
        case "person": person(root, skin, cream, wardrobe)
        case "dog": dog(root, skin, cream, wardrobe)
        case "fox": fox(root, skin, cream, wardrobe)
        case "bear": bear(root, skin, cream, wardrobe)
        case "rabbit": rabbit(root, skin, cream, wardrobe)
        case "owl": owl(root, skin, cream, wardrobe)
        case "dragon": dragon(root, skin, cream, wardrobe)
        case "frog": frog(root, skin, cream, wardrobe)
        default: cat(root, skin, cream, wardrobe)
        }
        return root
    }

    /// Head height used to sit hats on this body, in figure space.
    static func headTop(_ body: String) -> Float {
        switch body {
        case "robot": 1.18
        case "cat": 1.08
        case "person": 1.28
        case "dog": 1.04
        case "fox": 1.10
        case "bear": 1.12
        case "rabbit": 1.34
        case "owl": 1.16
        case "dragon": 1.22
        case "frog": 0.92
        default: VisitDressing.headTopY
        }
    }

    private static func robot(_ root: Entity, _ skin: PhysicallyBasedMaterial, _ cream: PhysicallyBasedMaterial, _ wardrobe: StageWardrobe) {
        root.addChild(box("body", SIMD3(0.42, 0.48, 0.32), SIMD3(0, 0.46, 0.02), skin))
        root.addChild(box("belly", SIMD3(0.28, 0.22, 0.08), SIMD3(0, 0.44, 0.16), cream))
        let head = Entity(); head.name = "head"; head.position = SIMD3(0, 0.92, 0.04)
        head.addChild(box("headMesh", SIMD3(0.36, 0.30, 0.30), .zero, skin))
        head.addChild(ball("eyeL", 0.045, SIMD3(1, 1, 0.4), SIMD3(-0.08, 0.02, 0.16), glow(OfficeColor(0x7ED0C8))))
        head.addChild(ball("eyeR", 0.045, SIMD3(1, 1, 0.4), SIMD3(0.08, 0.02, 0.16), glow(OfficeColor(0x7ED0C8))))
        head.addChild(cyl("antenna", 0.16, 0.015, SIMD3(0, 0.22, 0), skin))
        head.addChild(ball("antennaTip", 0.03, SIMD3(1, 1, 1), SIMD3(0, 0.32, 0), glow(OfficeColor(0xE5A435))))
        root.addChild(head)
        root.addChild(box("armL", SIMD3(0.10, 0.32, 0.10), SIMD3(-0.28, 0.48, 0.02), skin))
        root.addChild(box("armR", SIMD3(0.10, 0.32, 0.10), SIMD3(0.28, 0.48, 0.02), skin))
        feet(root, wardrobe, gold: false)
    }

    private static func cat(_ root: Entity, _ skin: PhysicallyBasedMaterial, _ cream: PhysicallyBasedMaterial, _ wardrobe: StageWardrobe) {
        root.addChild(ball("body", 0.28, SIMD3(1.05, 1.0, 0.95), SIMD3(0, 0.42, 0.02), skin))
        root.addChild(ball("belly", 0.18, SIMD3(1.0, 0.9, 0.6), SIMD3(0, 0.38, 0.16), cream))
        let head = Entity(); head.name = "head"; head.position = SIMD3(0, 0.86, 0.08)
        head.addChild(ball("headMesh", 0.20, SIMD3(1.1, 0.95, 1.0), .zero, skin))
        head.addChild(cone("earL", 0.16, 0.07, SIMD3(-0.12, 0.20, -0.02), skin))
        head.addChild(cone("earR", 0.16, 0.07, SIMD3(0.12, 0.20, -0.02), skin))
        face(head, skin)
        root.addChild(head)
        root.addChild(ball("tail", 0.05, SIMD3(0.7, 0.7, 2.6), SIMD3(0.18, 0.28, -0.22), skin))
        feet(root, wardrobe, gold: false)
    }

    private static func person(_ root: Entity, _ skin: PhysicallyBasedMaterial, _ cream: PhysicallyBasedMaterial, _ wardrobe: StageWardrobe) {
        let flesh = paint(skinColor(wardrobe.look.skin), wardrobe.finish)
        root.addChild(ball("body", 0.24, SIMD3(1.05, 1.35, 0.85), SIMD3(0, 0.52, 0.02), skin))
        root.addChild(ball("belly", 0.16, SIMD3(0.9, 1.0, 0.55), SIMD3(0, 0.48, 0.14), cream))
        let head = Entity(); head.name = "head"; head.position = SIMD3(0, 1.05, 0.04)
        head.addChild(ball("headMesh", 0.18, SIMD3(1.0, 1.08, 0.98), .zero, flesh))
        hair(head, wardrobe.look.hair, skin)
        face(head, flesh)
        root.addChild(head)
        root.addChild(ball("armL", 0.07, SIMD3(0.7, 1.8, 0.7), SIMD3(-0.26, 0.55, 0.02), flesh))
        root.addChild(ball("armR", 0.07, SIMD3(0.7, 1.8, 0.7), SIMD3(0.26, 0.55, 0.02), flesh))
        feet(root, wardrobe, gold: false)
    }

    private static func dog(_ root: Entity, _ skin: PhysicallyBasedMaterial, _ cream: PhysicallyBasedMaterial, _ wardrobe: StageWardrobe) {
        root.addChild(ball("body", 0.30, SIMD3(1.15, 0.95, 1.05), SIMD3(0, 0.40, 0.02), skin))
        root.addChild(ball("belly", 0.18, SIMD3(1.0, 0.85, 0.6), SIMD3(0, 0.36, 0.16), cream))
        let head = Entity(); head.name = "head"; head.position = SIMD3(0, 0.82, 0.10)
        head.addChild(ball("headMesh", 0.20, SIMD3(1.05, 0.95, 1.05), .zero, skin))
        head.addChild(ball("earL", 0.08, SIMD3(0.7, 1.5, 0.45), SIMD3(-0.16, 0.02, -0.02), skin))
        head.addChild(ball("earR", 0.08, SIMD3(0.7, 1.5, 0.45), SIMD3(0.16, 0.02, -0.02), skin))
        head.addChild(ball("snout", 0.08, SIMD3(0.9, 0.7, 1.3), SIMD3(0, -0.06, 0.18), cream))
        face(head, skin)
        root.addChild(head)
        feet(root, wardrobe, gold: false)
    }

    private static func fox(_ root: Entity, _ skin: PhysicallyBasedMaterial, _ cream: PhysicallyBasedMaterial, _ wardrobe: StageWardrobe) {
        root.addChild(ball("body", 0.27, SIMD3(1.0, 1.05, 0.95), SIMD3(0, 0.42, 0.02), skin))
        root.addChild(ball("belly", 0.17, SIMD3(0.95, 0.9, 0.6), SIMD3(0, 0.38, 0.16), cream))
        let head = Entity(); head.name = "head"; head.position = SIMD3(0, 0.86, 0.08)
        head.addChild(ball("headMesh", 0.18, SIMD3(1.0, 0.95, 1.05), .zero, skin))
        head.addChild(cone("earL", 0.20, 0.065, SIMD3(-0.11, 0.22, -0.02), skin))
        head.addChild(cone("earR", 0.20, 0.065, SIMD3(0.11, 0.22, -0.02), skin))
        head.addChild(ball("snout", 0.07, SIMD3(0.7, 0.55, 1.6), SIMD3(0, -0.05, 0.18), cream))
        face(head, skin)
        root.addChild(head)
        root.addChild(ball("tail", 0.08, SIMD3(0.8, 0.8, 2.8), SIMD3(0.16, 0.30, -0.26), skin))
        feet(root, wardrobe, gold: false)
    }

    private static func bear(_ root: Entity, _ skin: PhysicallyBasedMaterial, _ cream: PhysicallyBasedMaterial, _ wardrobe: StageWardrobe) {
        root.addChild(ball("body", 0.34, SIMD3(1.15, 1.05, 1.05), SIMD3(0, 0.44, 0.02), skin))
        root.addChild(ball("belly", 0.20, SIMD3(1.0, 0.9, 0.6), SIMD3(0, 0.40, 0.18), cream))
        let head = Entity(); head.name = "head"; head.position = SIMD3(0, 0.90, 0.08)
        head.addChild(ball("headMesh", 0.22, SIMD3(1.12, 1.0, 1.05), .zero, skin))
        head.addChild(ball("earL", 0.07, SIMD3(1, 1, 0.5), SIMD3(-0.16, 0.16, -0.02), skin))
        head.addChild(ball("earR", 0.07, SIMD3(1, 1, 0.5), SIMD3(0.16, 0.16, -0.02), skin))
        head.addChild(ball("snout", 0.08, SIMD3(1.0, 0.7, 1.1), SIMD3(0, -0.06, 0.18), cream))
        face(head, skin)
        root.addChild(head)
        feet(root, wardrobe, gold: false)
    }

    private static func rabbit(_ root: Entity, _ skin: PhysicallyBasedMaterial, _ cream: PhysicallyBasedMaterial, _ wardrobe: StageWardrobe) {
        root.addChild(ball("body", 0.26, SIMD3(1.0, 1.1, 0.95), SIMD3(0, 0.40, 0.02), skin))
        root.addChild(ball("belly", 0.16, SIMD3(0.95, 0.95, 0.6), SIMD3(0, 0.36, 0.16), cream))
        let head = Entity(); head.name = "head"; head.position = SIMD3(0, 0.84, 0.08)
        head.addChild(ball("headMesh", 0.18, SIMD3(1.05, 1.0, 1.0), .zero, skin))
        head.addChild(ball("earL", 0.05, SIMD3(0.7, 3.4, 0.45), SIMD3(-0.08, 0.32, -0.02), skin))
        head.addChild(ball("earR", 0.05, SIMD3(0.7, 3.4, 0.45), SIMD3(0.08, 0.32, -0.02), skin))
        face(head, skin)
        root.addChild(head)
        root.addChild(ball("tail", 0.07, SIMD3(1, 1, 1), SIMD3(0, 0.28, -0.22), cream))
        feet(root, wardrobe, gold: false)
    }

    private static func owl(_ root: Entity, _ skin: PhysicallyBasedMaterial, _ cream: PhysicallyBasedMaterial, _ wardrobe: StageWardrobe) {
        root.addChild(ball("body", 0.30, SIMD3(1.15, 1.2, 1.0), SIMD3(0, 0.46, 0.02), skin))
        root.addChild(ball("belly", 0.20, SIMD3(1.0, 1.05, 0.55), SIMD3(0, 0.42, 0.16), cream))
        let head = Entity(); head.name = "head"; head.position = SIMD3(0, 0.92, 0.06)
        head.addChild(ball("headMesh", 0.24, SIMD3(1.2, 0.95, 1.0), .zero, skin))
        head.addChild(ball("eyeWhiteL", 0.07, SIMD3(1, 1.05, 0.5), SIMD3(-0.09, 0.02, 0.18), cream))
        head.addChild(ball("eyeWhiteR", 0.07, SIMD3(1, 1.05, 0.5), SIMD3(0.09, 0.02, 0.18), cream))
        head.addChild(ball("pupilL", 0.03, SIMD3(1, 1, 0.4), SIMD3(-0.09, 0.02, 0.22), paint(OfficeColor(0x1E7A4C), wardrobe.finish)))
        head.addChild(ball("pupilR", 0.03, SIMD3(1, 1, 0.4), SIMD3(0.09, 0.02, 0.22), paint(OfficeColor(0x1E7A4C), wardrobe.finish)))
        head.addChild(ball("beakUpper", 0.035, SIMD3(0.7, 0.5, 1.2), SIMD3(0, -0.06, 0.20), paint(OfficeColor(0xE5A435), wardrobe.finish)))
        root.addChild(head)
        root.addChild(ball("wingL", 0.14, SIMD3(0.4, 1.2, 0.7), SIMD3(-0.28, 0.48, 0.0), skin))
        root.addChild(ball("wingR", 0.14, SIMD3(0.4, 1.2, 0.7), SIMD3(0.28, 0.48, 0.0), skin))
        feet(root, wardrobe, gold: true)
    }

    private static func dragon(_ root: Entity, _ skin: PhysicallyBasedMaterial, _ cream: PhysicallyBasedMaterial, _ wardrobe: StageWardrobe) {
        root.addChild(ball("body", 0.30, SIMD3(1.1, 1.05, 1.15), SIMD3(0, 0.44, 0.02), skin))
        root.addChild(ball("belly", 0.18, SIMD3(0.95, 0.9, 0.6), SIMD3(0, 0.40, 0.18), cream))
        let head = Entity(); head.name = "head"; head.position = SIMD3(0, 0.92, 0.10)
        head.addChild(ball("headMesh", 0.18, SIMD3(1.05, 0.95, 1.2), .zero, skin))
        head.addChild(cone("hornL", 0.14, 0.04, SIMD3(-0.08, 0.18, -0.04), cream))
        head.addChild(cone("hornR", 0.14, 0.04, SIMD3(0.08, 0.18, -0.04), cream))
        head.addChild(ball("snout", 0.08, SIMD3(0.8, 0.6, 1.5), SIMD3(0, -0.04, 0.18), skin))
        face(head, skin)
        root.addChild(head)
        root.addChild(ball("wingL", 0.16, SIMD3(0.25, 1.1, 1.3), SIMD3(-0.30, 0.58, -0.06), skin))
        root.addChild(ball("wingR", 0.16, SIMD3(0.25, 1.1, 1.3), SIMD3(0.30, 0.58, -0.06), skin))
        root.addChild(ball("tail", 0.06, SIMD3(0.7, 0.7, 3.0), SIMD3(0.0, 0.28, -0.30), skin))
        feet(root, wardrobe, gold: false)
    }

    private static func frog(_ root: Entity, _ skin: PhysicallyBasedMaterial, _ cream: PhysicallyBasedMaterial, _ wardrobe: StageWardrobe) {
        root.addChild(ball("body", 0.30, SIMD3(1.25, 0.75, 1.15), SIMD3(0, 0.28, 0.02), skin))
        root.addChild(ball("belly", 0.20, SIMD3(1.05, 0.6, 0.7), SIMD3(0, 0.24, 0.16), cream))
        let head = Entity(); head.name = "head"; head.position = SIMD3(0, 0.52, 0.10)
        head.addChild(ball("headMesh", 0.20, SIMD3(1.25, 0.7, 1.05), .zero, skin))
        head.addChild(ball("eyeBumpL", 0.07, SIMD3(1, 1, 1), SIMD3(-0.12, 0.12, 0.04), skin))
        head.addChild(ball("eyeBumpR", 0.07, SIMD3(1, 1, 1), SIMD3(0.12, 0.12, 0.04), skin))
        face(head, skin)
        root.addChild(head)
        feet(root, wardrobe, gold: false)
    }

    @MainActor
    struct PracticeMouth {
        let opening: ModelEntity
        let lowerBeak: Entity?
        let top: Float

        func speak(_ level: Float) {
            let radius: Float = 0.005 + 0.025 * level
            opening.scale.y = radius
            opening.position.y = top - radius
            lowerBeak?.position.y = top - 2 * radius - 0.009
        }
    }

    static func prepareSpeaker(_ figure: Entity, head: Entity) -> PracticeMouth? {
        guard let skull = head.findEntity(named: "headMesh") else { return nil }
        PracticePortrait.fit(figure, head: head, skull: skull)
        let front = skull.visualBounds(relativeTo: head).max.z
        let snout = head.findEntity(named: "snout")
        let surface = snout?.visualBounds(relativeTo: head).max.z ?? front
        if let snout {
            let scaled = snout.visualBounds(relativeTo: head)
            let nose = ball("nose", 0.024, SIMD3(1, 0.64, 0.52), SIMD3(0, scaled.center.y + 0.022, surface - 0.004), dark())
            head.addChild(nose)
        }
        for side in ["L", "R"] {
            guard let eye = head.findEntity(named: "eyeWhite" + side) else { continue }
            let width: Float = snout == nil ? 0.033 : 0.028
            let height = eye.visualBounds(relativeTo: head).max.y + 0.014
            let brow = ball("brow" + side, 0.01, SIMD3(width / 0.01, 0.72, 0.9), SIMD3(eye.position.x, height, front - 0.034), paint(OfficeColor(0x452F35), .matte))
            head.addChild(brow)
        }
        let upper = head.findEntity(named: "beakUpper")
        let lower = upper?.clone(recursive: false)
        if let upper, let lower {
            upper.position.z = front + 0.01
            upper.scale.x = 1.1
            lower.name = "beakLower"
            lower.scale = SIMD3(0.9, 0.3, 1.05)
            lower.position.z = front
            head.addChild(lower)
        }
        let width: Float = upper != nil ? 0.026 : (snout == nil ? 0.043 : 0.033)
        let top: Float = upper != nil ? -0.075 : (snout?.position.y ?? -0.05)
        let opening = ball("mouth", 1, SIMD3(width, 1, 0.015), SIMD3(0, top, surface - 0.003), paint(OfficeColor(0x441E29), .matte))
        opening.addChild(ball("tongue", 1, SIMD3(0.65, 0.27, 0.31), SIMD3(0, -0.52, 0.72), paint(OfficeColor(0xDA7570), .matte)))
        head.addChild(opening)
        let mouth = PracticeMouth(opening: opening, lowerBeak: lower, top: top)
        mouth.speak(0)
        return mouth
    }

    private static func face(_ head: Entity, _ skin: PhysicallyBasedMaterial) {
        head.addChild(ball("eyeWhiteL", 0.05, SIMD3(1, 1.08, 0.7), SIMD3(-0.07, 0.02, 0.16), creamEye()))
        head.addChild(ball("eyeWhiteR", 0.05, SIMD3(1, 1.08, 0.7), SIMD3(0.07, 0.02, 0.16), creamEye()))
        head.addChild(ball("pupilL", 0.022, SIMD3(1, 1, 0.4), SIMD3(-0.07, 0.02, 0.20), dark()))
        head.addChild(ball("pupilR", 0.022, SIMD3(1, 1, 0.4), SIMD3(0.07, 0.02, 0.20), dark()))
        _ = skin
    }

    private static func hair(_ head: Entity, _ kind: String, _ material: PhysicallyBasedMaterial) {
        switch kind {
        case "long": head.addChild(ball("hair", 0.19, SIMD3(1.1, 1.3, 1.05), SIMD3(0, 0.04, -0.04), material))
        case "curly": head.addChild(ball("hair", 0.20, SIMD3(1.2, 1.05, 1.15), SIMD3(0, 0.08, -0.02), material))
        case "bun":
            head.addChild(ball("hair", 0.18, SIMD3(1.05, 0.7, 1.0), SIMD3(0, 0.10, -0.02), material))
            head.addChild(ball("bun", 0.08, SIMD3(1, 1, 1), SIMD3(0, 0.22, -0.06), material))
        case "spiky":
            for (i, x) in [Float(-0.08), 0, 0.08].enumerated() {
                head.addChild(cone("spike_\(i)", 0.12, 0.04, SIMD3(x, 0.20, -0.02), material))
            }
        case "bald": break
        default: head.addChild(ball("hair", 0.185, SIMD3(1.08, 0.7, 1.05), SIMD3(0, 0.10, -0.02), material))
        }
    }

    private static func feet(_ root: Entity, _ wardrobe: StageWardrobe, gold: Bool) {
        let color = gold ? OfficeColor(0xE8BA40) : OfficeColor.named(wardrobe.look.outfit)
        let material = paint(color, wardrobe.finish)
        for side: Float in [-1, 1] {
            let tag = side < 0 ? "L" : "R"
            root.addChild(ball("foot\(tag)", 0.06, SIMD3(1.1, 0.4, 1.4), SIMD3(side * 0.12, 0.04, 0.08), material))
        }
    }

    private static func skinColor(_ skin: String) -> OfficeColor {
        switch skin {
        case "s1": OfficeColor(0xF3D2B5)
        case "s3": OfficeColor(0xC68642)
        case "s4": OfficeColor(0x8D5524)
        case "s5": OfficeColor(0x5C3317)
        default: OfficeColor(0xE0AC69)
        }
    }

    private static func ball(_ name: String, _ radius: Float, _ scale: SIMD3<Float>, _ position: SIMD3<Float>, _ material: PhysicallyBasedMaterial) -> ModelEntity {
        let node = ModelEntity(mesh: .generateSphere(radius: radius), materials: [material])
        node.name = name
        node.scale = scale
        node.position = position
        return node
    }

    private static func box(_ name: String, _ size: SIMD3<Float>, _ position: SIMD3<Float>, _ material: PhysicallyBasedMaterial) -> ModelEntity {
        let node = ModelEntity(mesh: .generateBox(size: size), materials: [material])
        node.name = name
        node.position = position
        return node
    }

    private static func cyl(_ name: String, _ height: Float, _ radius: Float, _ position: SIMD3<Float>, _ material: PhysicallyBasedMaterial) -> ModelEntity {
        let node = ModelEntity(mesh: RealityMesh.cylinder(height: height, radius: radius), materials: [material])
        node.name = name
        node.position = position
        return node
    }

    private static func cone(_ name: String, _ height: Float, _ radius: Float, _ position: SIMD3<Float>, _ material: PhysicallyBasedMaterial) -> ModelEntity {
        let node = ModelEntity(mesh: RealityMesh.cone(height: height, radius: radius), materials: [material])
        node.name = name
        node.position = position
        return node
    }

    private static func paint(_ color: OfficeColor, _ finish: PBRFinish) -> PhysicallyBasedMaterial {
        var material = PhysicallyBasedMaterial()
        material.baseColor = .init(tint: color.platformColor)
        material.roughness = .init(floatLiteral: finish.roughness)
        material.metallic = .init(floatLiteral: finish.metallic)
        material.clearcoat = .init(floatLiteral: finish.clearcoat)
        material.specular = .init(floatLiteral: finish.specular)
        return material
    }

    private static func glow(_ color: OfficeColor) -> PhysicallyBasedMaterial {
        var material = paint(color, .satin)
        material.emissiveColor = .init(color: color.platformColor)
        material.emissiveIntensity = 0.7
        return material
    }

    private static func creamEye() -> PhysicallyBasedMaterial { paint(OfficeColor(0xFFFFFF), .satin) }
    private static func dark() -> PhysicallyBasedMaterial { paint(OfficeColor(0x101014), .satin) }
}
#endif
