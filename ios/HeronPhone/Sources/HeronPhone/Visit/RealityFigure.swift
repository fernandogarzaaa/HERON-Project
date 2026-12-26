#if os(iOS) && canImport(RealityKit)
import HeronAvatar
import RealityKit
import simd
import UIKit

/// A sculpted PBR figure driven by `AgentLook` and the wardrobe finish. The lake keeps the SceneKit character.
@MainActor
enum RealityFigure {
    static func make(_ wardrobe: StageWardrobe) -> Entity {
        let look = wardrobe.look
        let root = Entity()
        root.name = "heron"
        let body = OfficeColor.named(look.color)
        let cloth = OfficeColor.named(look.outfit)
        let finish = wardrobe.finish == .glass ? .ceramic : wardrobe.finish
        let skin = finish == .anodized ? PBRFinish.satin : finish

        switch look.body {
        case "robot": robot(on: root, body: body, cloth: cloth, finish: finish)
        case "person": person(on: root, body: body, cloth: cloth, finish: skin)
        case "owl": owl(on: root, body: body, cloth: cloth, finish: skin)
        case "heron": heron(on: root, body: body, cloth: cloth, finish: skin)
        default: mammal(on: root, body: body, cloth: cloth, finish: skin, kind: look.body)
        }

        if look.hat != "none" { root.addChild(hat(look.hat, color: cloth)) }
        if look.glasses != "none" { root.addChild(glasses(look.glasses)) }
        if look.wear != "none" { root.addChild(wear(look.wear, color: cloth)) }

        let shadow = ModelEntity(
            mesh: .generatePlane(width: 0.62, depth: 0.38),
            materials: [UnlitMaterial(color: UIColor(white: 0, alpha: 0.22))]
        )
        shadow.position.y = 0.003
        shadow.name = "contact-shadow"
        root.addChild(shadow)
        return root
    }

    private static func heron(on root: Entity, body: OfficeColor, cloth: OfficeColor, finish: PBRFinish) {
        add(root, ball(0.20, body, finish, SIMD3(1.05, 1.18, 0.92)), at: SIMD3(0, 0.78, 0.02))
        add(root, ball(0.13, cloth, finish == .anodized ? .satin : finish, SIMD3(0.92, 1.05, 0.55)), at: SIMD3(0, 0.74, 0.12))
        add(root, cyl(0.34, 0.055, body, finish), at: SIMD3(0, 1.12, 0.05))
        add(root, ball(0.145, body, finish, SIMD3(1.02, 0.96, 1.08)), at: SIMD3(0, 1.38, 0.08))
        add(root, ball(0.07, body.shaded(-0.06), finish, SIMD3(1.4, 0.42, 0.7)), at: SIMD3(0, 1.50, 0.02))
        for i in 0..<3 {
            let plume = cone(0.16 - Float(i) * 0.02, 0.018, body.shaded(-0.08), finish)
            plume.position = SIMD3(Float(i - 1) * 0.035, 1.56, -0.02)
            plume.orientation = simd_quatf(angle: -0.55, axis: SIMD3(1, 0, 0))
            root.addChild(plume)
        }
        let beak = cone(0.26, 0.038, .beak, .ceramic)
        beak.position = SIMD3(0, 1.34, 0.26)
        beak.orientation = simd_quatf(angle: .pi / 2, axis: SIMD3(1, 0, 0))
        root.addChild(beak)
        eyes(on: root, at: SIMD3(0, 1.40, 0.18), spread: 0.055)
        wings(on: root, color: body, finish: finish, y: 0.82)
        legs(on: root, y: 0.28, spread: 0.09)
    }

    private static func owl(on root: Entity, body: OfficeColor, cloth: OfficeColor, finish: PBRFinish) {
        add(root, ball(0.22, body, finish, SIMD3(1.05, 1.1, 0.95)), at: SIMD3(0, 0.72, 0))
        add(root, ball(0.14, cloth, .satin, SIMD3(0.9, 1, 0.5)), at: SIMD3(0, 0.68, 0.12))
        add(root, ball(0.18, body, finish, SIMD3(1.15, 1.0, 1.0)), at: SIMD3(0, 1.12, 0.04))
        add(root, cone(0.12, 0.04, .beak, .ceramic), at: SIMD3(0, 1.08, 0.18), turn: simd_quatf(angle: .pi / 2, axis: SIMD3(1, 0, 0)))
        eyes(on: root, at: SIMD3(0, 1.14, 0.16), spread: 0.07, size: 0.045)
        wings(on: root, color: body, finish: finish, y: 0.74)
        legs(on: root, y: 0.22, spread: 0.08, tall: 0.22)
    }

    private static func mammal(on root: Entity, body: OfficeColor, cloth: OfficeColor, finish: PBRFinish, kind: String) {
        let long = kind == "rabbit" || kind == "fox"
        add(root, ball(0.20, body, finish, SIMD3(1.0, 1.15, 0.95)), at: SIMD3(0, 0.70, 0))
        add(root, ball(0.13, cloth, .satin, SIMD3(0.9, 1, 0.5)), at: SIMD3(0, 0.66, 0.12))
        add(root, ball(0.16, body, finish, SIMD3(1.05, 0.98, 1.0)), at: SIMD3(0, 1.10, 0.04))
        add(root, ball(0.07, body.shaded(0.08), finish, SIMD3(1.1, 0.7, 1.3)), at: SIMD3(0, 1.04, 0.16))
        add(root, ball(0.028, OfficeColor(0x2A211C), .satin, SIMD3(1, 0.8, 1)), at: SIMD3(0, 1.05, 0.24))
        if long {
            for side: Float in [-0.07, 0.07] {
                add(root, ball(0.05, body, finish, SIMD3(0.55, kind == "rabbit" ? 2.4 : 1.6, 0.4)), at: SIMD3(side, 1.28, 0.0))
            }
        } else {
            for side: Float in [-0.10, 0.10] {
                add(root, ball(0.055, body, finish, SIMD3(0.7, 0.9, 0.45)), at: SIMD3(side, 1.24, 0.0))
            }
        }
        eyes(on: root, at: SIMD3(0, 1.12, 0.16), spread: 0.055)
        wings(on: root, color: body, finish: finish, y: 0.72, thick: 0.07)
        legs(on: root, y: 0.22, spread: 0.08, tall: 0.24)
        if kind == "dragon" { wings(on: root, color: cloth, finish: .satin, y: 0.88, thick: 0.04, span: 0.34) }
    }

    private static func robot(on root: Entity, body: OfficeColor, cloth: OfficeColor, finish: PBRFinish) {
        add(root, box(SIMD3(0.36, 0.42, 0.26), body, finish == .matte ? .anodized : finish), at: SIMD3(0, 0.74, 0))
        add(root, box(SIMD3(0.22, 0.16, 0.04), cloth, .satin), at: SIMD3(0, 0.74, 0.14))
        add(root, box(SIMD3(0.30, 0.26, 0.26), body, .anodized), at: SIMD3(0, 1.16, 0.02))
        eyes(on: root, at: SIMD3(0, 1.18, 0.14), spread: 0.07, size: 0.038)
        add(root, box(SIMD3(0.12, 0.03, 0.03), OfficeColor(0x2A333C), .anodized), at: SIMD3(0, 1.08, 0.14))
        for side: Float in [-0.24, 0.24] {
            add(root, cyl(0.28, 0.045, body, .anodized), at: SIMD3(side, 0.74, 0))
        }
        legs(on: root, y: 0.24, spread: 0.10, tall: 0.28)
    }

    private static func person(on root: Entity, body: OfficeColor, cloth: OfficeColor, finish: PBRFinish) {
        let skin = OfficeColor.named("cream")
        add(root, box(SIMD3(0.32, 0.40, 0.20), cloth, finish), at: SIMD3(0, 0.78, 0))
        add(root, ball(0.14, skin, .satin, SIMD3(1, 1.05, 0.95)), at: SIMD3(0, 1.18, 0.02))
        eyes(on: root, at: SIMD3(0, 1.20, 0.12), spread: 0.045, size: 0.028)
        add(root, ball(0.025, OfficeColor(0xC47A62), .satin, SIMD3(1, 0.6, 1.2)), at: SIMD3(0, 1.12, 0.14))
        for side: Float in [-0.22, 0.22] {
            add(root, cyl(0.30, 0.04, cloth, finish), at: SIMD3(side, 0.78, 0))
        }
        legs(on: root, y: 0.26, spread: 0.08, tall: 0.32)
        _ = body
    }

    private static func eyes(on root: Entity, at: SIMD3<Float>, spread: Float, size: Float = 0.032) {
        for side: Float in [-1, 1] {
            let eye = ball(size, OfficeColor(0x1A1F26), .satin, SIMD3(1, 1.05, 0.85))
            eye.position = SIMD3(at.x + side * spread, at.y, at.z)
            root.addChild(eye)
            let glint = ModelEntity(mesh: .generateSphere(radius: size * 0.28), materials: [UnlitMaterial(color: .white)])
            glint.position = SIMD3(at.x + side * spread + size * 0.28, at.y + size * 0.28, at.z + size * 0.72)
            root.addChild(glint)
        }
    }

    private static func wings(on root: Entity, color: OfficeColor, finish: PBRFinish, y: Float, thick: Float = 0.06, span: Float = 0.22) {
        for side: Float in [-1, 1] {
            let wing = ball(span, color.shaded(-0.04), finish, SIMD3(0.42, 1.15, thick / span * 2.2))
            wing.position = SIMD3(side * 0.22, y, -0.02)
            wing.orientation = simd_quatf(angle: side * 0.35, axis: SIMD3(0, 0, 1))
            root.addChild(wing)
        }
    }

    private static func legs(on root: Entity, y: Float, spread: Float, tall: Float = 0.36) {
        for side: Float in [-1, 1] {
            add(root, cyl(tall, 0.022, .beak, .satin), at: SIMD3(side * spread, y, 0.01))
            add(root, box(SIMD3(0.08, 0.025, 0.12), .beak, .ceramic), at: SIMD3(side * spread, 0.02, 0.04))
        }
    }

    private static func hat(_ kind: String, color: OfficeColor) -> Entity {
        let tall = kind == "tophat" || kind == "wizard" || kind == "chef"
        let node = cyl(tall ? 0.20 : 0.07, kind == "crown" ? 0.13 : 0.145, color, .satin)
        node.position = SIMD3(0, tall ? 1.62 : 1.54, 0.04)
        node.name = "hat:" + kind
        if kind == "crown" {
            let brim = cyl(0.03, 0.16, OfficeColor(0xD4B15A), .anodized)
            brim.position = SIMD3(0, 1.50, 0.04)
            let group = Entity()
            group.addChild(node)
            group.addChild(brim)
            group.name = node.name
            return group
        }
        return node
    }

    private static func glasses(_ kind: String) -> Entity {
        let node = box(SIMD3(kind == "monocle" || kind == "eyepatch" ? 0.10 : 0.24, 0.045, 0.03), OfficeColor(0x2A333C), kind == "shades" ? .glass : .anodized)
        node.position = SIMD3(kind == "monocle" || kind == "eyepatch" ? 0.05 : 0, 1.40, 0.20)
        node.name = "glasses:" + kind
        return node
    }

    private static func wear(_ kind: String, color: OfficeColor) -> Entity {
        let node: ModelEntity
        switch kind {
        case "cape":
            node = box(SIMD3(0.38, 0.46, 0.04), color, .satin)
            node.position = SIMD3(0, 0.78, -0.16)
        case "backpack":
            node = box(SIMD3(0.22, 0.26, 0.10), color, .satin)
            node.position = SIMD3(0, 0.78, -0.18)
        case "tie", "bowtie":
            node = box(SIMD3(kind == "bowtie" ? 0.16 : 0.06, kind == "bowtie" ? 0.06 : 0.18, 0.03), color, .satin)
            node.position = SIMD3(0, 1.02, 0.16)
        default:
            node = box(SIMD3(0.30, 0.08, 0.08), color, .satin)
            node.position = SIMD3(0, 1.04, 0.12)
        }
        node.name = "wear:" + kind
        return node
    }

    private static func add(_ root: Entity, _ node: ModelEntity, at: SIMD3<Float>, turn: simd_quatf? = nil) {
        node.position = at
        if let turn { node.orientation = turn }
        root.addChild(node)
    }

    private static func ball(_ radius: Float, _ color: OfficeColor, _ finish: PBRFinish, _ scale: SIMD3<Float>) -> ModelEntity {
        let node = ModelEntity(mesh: .generateSphere(radius: radius), materials: [VisitShaders.material(color: color, finish: finish)])
        node.scale = scale
        return node
    }

    private static func box(_ size: SIMD3<Float>, _ color: OfficeColor, _ finish: PBRFinish) -> ModelEntity {
        RealityParts.box(size, color: color, finish: finish)
    }

    private static func cyl(_ height: Float, _ radius: Float, _ color: OfficeColor, _ finish: PBRFinish) -> ModelEntity {
        ModelEntity(mesh: RealityMesh.cylinder(height: height, radius: radius), materials: [VisitShaders.material(color: color, finish: finish)])
    }

    private static func cone(_ height: Float, _ radius: Float, _ color: OfficeColor, _ finish: PBRFinish) -> ModelEntity {
        ModelEntity(mesh: RealityMesh.cone(height: height, radius: radius), materials: [VisitShaders.material(color: color, finish: finish)])
    }
}
#endif
