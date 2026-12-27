#if (os(iOS) || os(macOS)) && canImport(RealityKit)
import HeronAvatar
import RealityKit
import simd

/// Distinct Dress-Up geometry for every hat, glasses, and wear. Each piece sits on the head or torso.
@MainActor
enum RealityAccessories {
    static func hat(_ kind: String, outfit: OfficeColor) -> Entity {
        let root = Entity()
        root.name = "hat:" + kind
        let cloth = solid(outfit, 0.62)
        let gold = metal(OfficeColor(0xF0C43A))
        switch kind {
        case "cap":
            root.addChild(ball("capCrown", 0.13, SIMD3(1.15, 0.55, 1.15), SIMD3(0, 0.04, 0), cloth))
            root.addChild(ball("capBrim", 0.09, SIMD3(1.6, 0.18, 1.1), SIMD3(0, -0.01, 0.12), cloth))
        case "beanie":
            root.addChild(ball("beanie", 0.145, SIMD3(1.12, 0.85, 1.12), SIMD3(0, 0.05, 0), cloth))
            root.addChild(ball("beaniePom", 0.035, SIMD3(1, 1, 1), SIMD3(0, 0.16, 0), cloth))
        case "headphones":
            root.addChild(ball("band", 0.16, SIMD3(1.15, 0.18, 0.35), SIMD3(0, 0.10, -0.02), cloth))
            root.addChild(ball("cupL", 0.055, SIMD3(0.7, 1.1, 1.1), SIMD3(-0.18, 0.0, 0.02), cloth))
            root.addChild(ball("cupR", 0.055, SIMD3(0.7, 1.1, 1.1), SIMD3(0.18, 0.0, 0.02), cloth))
        case "party":
            let cone = ModelEntity(mesh: RealityMesh.cone(height: 0.22, radius: 0.09), materials: [cloth])
            cone.name = "partyCone"
            cone.position.y = 0.11
            root.addChild(cone)
            root.addChild(ball("partyPom", 0.028, SIMD3(1, 1, 1), SIMD3(0, 0.23, 0), gold))
        case "flower":
            for i in 0..<6 {
                let a = Float(i) / 6 * 2 * .pi
                root.addChild(ball("petal_\(i)", 0.04, SIMD3(1.1, 0.35, 0.7), SIMD3(sin(a) * 0.06, 0.04, cos(a) * 0.06), solid(OfficeColor(0xE88E8A), 0.5)))
            }
            root.addChild(ball("flowerHeart", 0.028, SIMD3(1, 0.6, 1), SIMD3(0, 0.05, 0), gold))
        case "tophat":
            root.addChild(cyl("tophatBrim", 0.025, 0.16, SIMD3(0, 0.01, 0), cloth))
            root.addChild(cyl("tophatCrown", 0.16, 0.10, SIMD3(0, 0.10, 0), cloth))
        case "crown":
            return crown()
        case "wizard":
            let cone = ModelEntity(mesh: RealityMesh.cone(height: 0.28, radius: 0.12), materials: [cloth])
            cone.name = "wizardCone"
            cone.position.y = 0.14
            root.addChild(cone)
            root.addChild(cyl("wizardBrim", 0.02, 0.15, SIMD3(0, 0.01, 0), cloth))
        case "cowboy":
            root.addChild(cyl("cowboyBrim", 0.02, 0.20, SIMD3(0, 0.01, 0), cloth))
            root.addChild(ball("cowboyCrown", 0.11, SIMD3(1.05, 0.7, 1.0), SIMD3(0, 0.07, 0), cloth))
        case "hardhat":
            root.addChild(ball("hardhat", 0.14, SIMD3(1.15, 0.7, 1.2), SIMD3(0, 0.05, 0.01), solid(OfficeColor(0xE5A435), 0.4)))
            root.addChild(ball("hardhatBrim", 0.08, SIMD3(1.7, 0.16, 1.2), SIMD3(0, 0.0, 0.08), solid(OfficeColor(0xE5A435), 0.4)))
        case "chef":
            root.addChild(cyl("chefBand", 0.06, 0.12, SIMD3(0, 0.03, 0), solid(OfficeColor(0xF5F1E8), 0.7)))
            root.addChild(ball("chefPuff", 0.13, SIMD3(1.15, 0.9, 1.15), SIMD3(0, 0.14, 0), solid(OfficeColor(0xF5F1E8), 0.75)))
        case "graduate":
            root.addChild(cyl("gradCap", 0.03, 0.15, SIMD3(0, 0.04, 0), cloth))
            root.addChild(ball("gradBoard", 0.04, SIMD3(3.4, 0.18, 3.4), SIMD3(0, 0.07, 0), cloth))
            root.addChild(ball("gradTassel", 0.018, SIMD3(0.6, 2.2, 0.6), SIMD3(0.10, 0.0, 0.08), gold))
        case "santa":
            let cone = ModelEntity(mesh: RealityMesh.cone(height: 0.22, radius: 0.12), materials: [solid(OfficeColor(0xC4453A), 0.55)])
            cone.name = "santaCone"
            cone.orientation = simd_quatf(angle: 0.35, axis: SIMD3(0, 0, 1))
            cone.position = SIMD3(0.03, 0.12, 0)
            root.addChild(cone)
            root.addChild(ball("santaTrim", 0.13, SIMD3(1.15, 0.28, 1.15), SIMD3(0, 0.02, 0), solid(OfficeColor(0xF5F1E8), 0.8)))
            root.addChild(ball("santaPom", 0.03, SIMD3(1, 1, 1), SIMD3(0.10, 0.22, 0), solid(OfficeColor(0xF5F1E8), 0.8)))
        default:
            root.addChild(ball("hat", 0.12, SIMD3(1, 0.6, 1), SIMD3(0, 0.04, 0), cloth))
        }
        return root
    }

    static func glasses(_ kind: String) -> Entity {
        let root = Entity()
        root.name = "glasses:" + kind
        let frame = metal(OfficeColor(0x2A2E33))
        let lens = glass()
        switch kind {
        case "round":
            root.addChild(ball("lensL", 0.045, SIMD3(1, 1, 0.25), SIMD3(-0.07, 0, 0), lens))
            root.addChild(ball("lensR", 0.045, SIMD3(1, 1, 0.25), SIMD3(0.07, 0, 0), lens))
            root.addChild(ball("bridge", 0.012, SIMD3(2.2, 0.4, 0.4), SIMD3(0, 0.01, 0), frame))
        case "shades":
            root.addChild(ball("shadeL", 0.05, SIMD3(1.15, 0.7, 0.22), SIMD3(-0.072, 0, 0), solid(OfficeColor(0x1A1C20), 0.18)))
            root.addChild(ball("shadeR", 0.05, SIMD3(1.15, 0.7, 0.22), SIMD3(0.072, 0, 0), solid(OfficeColor(0x1A1C20), 0.18)))
            root.addChild(ball("shadeBridge", 0.012, SIMD3(2.0, 0.35, 0.35), .zero, frame))
        case "goggles":
            let goggleL = cyl("goggleL", 0.04, 0.055, SIMD3(-0.07, 0, 0), frame)
            goggleL.orientation = simd_quatf(angle: .pi / 2, axis: SIMD3(1, 0, 0))
            root.addChild(goggleL)
            let goggleR = cyl("goggleR", 0.04, 0.055, SIMD3(0.07, 0, 0), frame)
            goggleR.orientation = simd_quatf(angle: .pi / 2, axis: SIMD3(1, 0, 0))
            root.addChild(goggleR)
            root.addChild(ball("goggleLensL", 0.04, SIMD3(1, 1, 0.2), SIMD3(-0.07, 0, 0.02), lens))
            root.addChild(ball("goggleLensR", 0.04, SIMD3(1, 1, 0.2), SIMD3(0.07, 0, 0.02), lens))
        case "monocle":
            root.addChild(ball("monocle", 0.048, SIMD3(1, 1, 0.22), SIMD3(0.07, 0, 0), lens))
            root.addChild(ball("monocleRim", 0.052, SIMD3(1, 1, 0.12), SIMD3(0.07, 0, -0.005), goldRim()))
            root.addChild(ball("monocleChain", 0.01, SIMD3(0.4, 2.4, 0.4), SIMD3(0.12, -0.08, 0), goldRim()))
        case "eyepatch":
            root.addChild(ball("patch", 0.055, SIMD3(1.15, 0.9, 0.28), SIMD3(-0.07, 0, 0.01), solid(OfficeColor(0x2A2118), 0.7)))
            root.addChild(ball("patchStrap", 0.012, SIMD3(8.5, 0.35, 0.35), SIMD3(0.02, 0.02, -0.04), solid(OfficeColor(0x2A2118), 0.7)))
        default:
            root.addChild(ball("lensL", 0.04, SIMD3(1, 1, 0.25), SIMD3(-0.07, 0, 0), lens))
            root.addChild(ball("lensR", 0.04, SIMD3(1, 1, 0.25), SIMD3(0.07, 0, 0), lens))
        }
        return root
    }

    static func wear(_ kind: String, outfit: OfficeColor) -> Entity {
        let root = Entity()
        root.name = "wear:" + kind
        let cloth = solid(outfit, 0.58)
        switch kind {
        case "scarf":
            root.addChild(ball("scarfCollar", 0.14, SIMD3(1.05, 0.55, 0.95), SIMD3(0, 0.80, 0.04), knit()))
            root.addChild(ball("scarfTail", 0.04, SIMD3(0.8, 2.2, 0.6), SIMD3(-0.06, 0.62, VisitDressing.scarfTailZ), knit()))
        case "tie":
            root.addChild(ball("tieKnot", 0.03, SIMD3(1.1, 0.8, 0.7), SIMD3(0, 0.74, 0.18), cloth))
            root.addChild(ball("tieBlade", 0.028, SIMD3(0.7, 3.4, 0.35), SIMD3(0, 0.58, 0.20), cloth))
        case "bowtie":
            root.addChild(ball("bowL", 0.04, SIMD3(1.4, 0.7, 0.4), SIMD3(-0.05, 0.74, 0.18), cloth))
            root.addChild(ball("bowR", 0.04, SIMD3(1.4, 0.7, 0.4), SIMD3(0.05, 0.74, 0.18), cloth))
            root.addChild(ball("bowKnot", 0.02, SIMD3(1, 1, 0.7), SIMD3(0, 0.74, 0.20), cloth))
        case "cape":
            root.addChild(ball("cape", 0.18, SIMD3(1.35, 1.5, 0.22), SIMD3(0, 0.52, -0.20), cloth))
        case "backpack":
            root.addChild(ball("pack", 0.12, SIMD3(1.15, 1.25, 0.7), SIMD3(0, 0.52, -0.24), cloth))
            root.addChild(ball("packStrapL", 0.018, SIMD3(0.5, 3.2, 0.4), SIMD3(-0.10, 0.62, -0.08), cloth))
            root.addChild(ball("packStrapR", 0.018, SIMD3(0.5, 3.2, 0.4), SIMD3(0.10, 0.62, -0.08), cloth))
        default:
            break
        }
        return root
    }

    static func crown() -> Entity {
        let root = Entity()
        root.name = "crown"
        var gold = metal(OfficeColor(0xF0C43A))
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

    private static func ball(_ name: String, _ radius: Float, _ scale: SIMD3<Float>, _ position: SIMD3<Float>, _ material: PhysicallyBasedMaterial) -> ModelEntity {
        let node = ModelEntity(mesh: .generateSphere(radius: radius), materials: [material])
        node.name = name
        node.scale = scale
        node.position = position
        return node
    }

    private static func cyl(_ name: String, _ height: Float, _ radius: Float, _ position: SIMD3<Float>, _ material: PhysicallyBasedMaterial) -> ModelEntity {
        let node = ModelEntity(mesh: RealityMesh.cylinder(height: height, radius: radius), materials: [material])
        node.name = name
        node.position = position
        return node
    }

    private static func solid(_ color: OfficeColor, _ roughness: Float) -> PhysicallyBasedMaterial {
        var material = PhysicallyBasedMaterial()
        material.baseColor = .init(tint: color.platformColor)
        material.roughness = .init(floatLiteral: roughness)
        material.metallic = 0.0
        return material
    }

    private static func metal(_ color: OfficeColor) -> PhysicallyBasedMaterial {
        var material = solid(color, 0.22)
        material.metallic = 0.88
        return material
    }

    private static func goldRim() -> PhysicallyBasedMaterial { metal(OfficeColor(0xD4A848)) }

    private static func glass() -> PhysicallyBasedMaterial {
        var material = solid(OfficeColor(0xD7E4EE), 0.08)
        material.blending = .transparent(opacity: .init(floatLiteral: 0.45))
        return material
    }

    private static func knit() -> PhysicallyBasedMaterial { solid(OfficeColor(0x2E8480), 0.7) }
}
#endif
