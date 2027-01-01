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

    private typealias Front = (Float, Float) -> Float

    private static func surface(_ entity: Entity, parts: [String], box: Bool, body: CompanionBody?) -> Front {
        if let fit = body?.fit {
            return { fit.front(at: [$0, $1]) }
        }
        let bounds = parts.compactMap { entity.findEntity(named: $0)?.visualBounds(relativeTo: entity) }
        return { x, y in
            var z: Float = 0
            for shape in bounds {
                let r = shape.extents * 0.5
                guard r.min() > 0 else { continue }
                let u = (x - shape.center.x) / r.x
                let v = (y - shape.center.y) / r.y
                guard abs(u) <= 1, abs(v) <= 1 else { continue }
                let factor: Float = box ? 1 : max(0, 1 - u * u - v * v).squareRoot()
                z = max(z, shape.center.z + r.z * factor)
            }
            return z
        }
    }

    static func details(_ look: AgentLook, head: Entity?, torso: Entity, body: CompanionBody? = nil) {
        let box = look.body == "robot"
        if let head, look.face != "none" {
            let depth = surface(head, parts: ["headMesh", "snout", "beakUpper"], box: box, body: body)
            face(look, on: head, body: body, depth: depth)
        }
        guard look.mark != "none", AgentLook.marks.contains(look.mark) else { return }
        let chest = body?.binding.chest ?? torso.findEntity(named: "body")?.position(relativeTo: torso)
        guard let chest else { return }
        let depth = surface(torso, parts: ["body", "belly"], box: box, body: body)
        let offset = look.wear == "tie" || look.wear == "scarf"
        let x = chest.x + (offset ? 0.094 : 0)
        let y = chest.y - (body == .bear || body == .dog || body == .rabbit ? 0.061 : 0.014)
        let normal = SIMD3(depth(x - 0.002, y) - depth(x + 0.002, y),
                           depth(x, y - 0.002) - depth(x, y + 0.002), 0.004)
        let pin = Entity()
        pin.name = "badge"
        pin.position = [x, y, depth(x, y) + 0.003]
        pin.orientation = simd_quatf(from: [0, 0, 1], to: simd_normalize(normal))
        pin.scale = SIMD3(repeating: offset ? 0.082 : 0.102)
        pin.addChild(ball("backing", 0.58, [1, 1, 0.21], .zero, solid(.ink, 0.78)))
        badge(look.mark, on: pin)
        torso.addChild(pin)
    }

    private static func face(_ look: AgentLook, on head: Entity, body: CompanionBody?, depth: Front) {
        let origin = body?.binding.head ?? .zero
        let nose: SIMD3<Float> = body?.fit.nose ?? [0, -0.055, depth(0, -0.055)]
        var mesh = OutdoorMesh()
        var dye = look.body == "person" ? OfficeColor.named(look.color) : OfficeColor(0x59392C)
        switch look.face {
        case "blush", "freckles":
            let blush = look.face == "blush"
            let darkSkin = look.body == "person" && ["s4", "s5"].contains(look.skin)
            dye = blush ? OfficeColor(0xE88380) : OfficeColor(darkSkin ? 0x321D15 : 0x603627)
            let spots: [SIMD2<Float>] = blush ? [.zero] : [[-0.017, 0], [0, -0.008], [0.013, 0.006], [-0.005, 0.009]]
            for side: Float in [-1, 1] {
                let eye = side < 0 ? body?.fit.lensL : body?.fit.lensR
                let eyeX: Float = eye?.x ?? side * (look.body == "owl" ? 0.092 : 0.07)
                let cheekX = eyeX + side * 0.038
                let cheekY = (eye?.y ?? 0.02) - (look.body == "owl" ? 0.093 : 0.068)
                for spot in spots {
                    mesh.grid(10, 8) { u, v in
                        let a = 2 * u - 1, b = 2 * v - 1
                        let width: Float = (blush ? 0.029 : 0.005) * (1.01 - b * b).squareRoot()
                        let x = cheekX + side * spot.x + a * width
                        let y: Float = cheekY + spot.y + b * (blush ? 0.014 : 0.005)
                        let lift: Float = (1 - a * a) * (1 - b * b) * (blush ? 0.008 : 0.005)
                        return ([x, y, depth(x, y) + (body == nil ? 0.0003 : 0.003) + lift], [u, v])
                    }
                }
            }
        case "moustache":
            for side: Float in [-1, 1] {
                mesh.grid(24, 14) { u, v in
                    let t = side < 0 ? 1 - u : u
                    let x = nose.x + side * (0.003 + t * 0.091)
                    let taper = 0.08 + sin(.pi * t)
                    let arc = nose.y - 0.008 - 0.014 * sin(.pi * t)
                    let y = arc + 0.026 * (v - 0.5) * taper
                    let level = depth(x, y)
                    let root: Float = body == nil ? level : max(level, nose.z - 0.045 * t)
                    let nap = 0.011 * sin(v * .pi) + 0.0018 * sin(v * 10 * .pi)
                    return ([x, y, root + 0.004 + taper * nap], [u, v])
                }
            }
        case "beard":
            let chinY: Float = body?.visit.chinY ?? -0.117
            mesh.grid(62, 10) { u, v in
                let t = 2 * u - 1
                let edge = abs(t)
                let top = chinY + 0.06 * t * t
                let x = nose.x + t * (0.116 + 0.006 * v)
                let wave = 0.004 * cos(48 * t)
                let y = top - (1 - v) * (0.072 - 0.035 * edge + wave)
                let z: Float = depth(x, top) + (0.022 + wave) * sin(.pi * v) + 0.004
                return ([x, y, z], [u, v])
            }
        default: return
        }
        mesh.place("face:" + look.face, in: head, material: solid(dye, 0.82), at: -origin)
    }

    private static func badge(_ kind: String, on pin: Entity) {
        func enamel(_ x: Float, _ y: Float, rise: Float) -> SIMD3<Float> {
            let base = 0.21 * max(0, 0.58 * 0.58 - x * x - y * y).squareRoot()
            return [x, y, base - 0.002 + rise]
        }
        var mesh = OutdoorMesh()
        if kind == "moon" {
            mesh.grid(32, 6) { u, v in
                let arc = sin(u * .pi)
                let x: Float = 0.24 - 0.62 * arc + v * (0.008 + 0.36 * arc)
                let y = 0.45 * cos(u * .pi)
                return (enamel(x, y, rise: 0.03 * sin(v * .pi)), [u, v])
            }
        } else {
            let outline: [SIMD2<Float>]
            switch kind {
            case "star":
                outline = (0..<10).map { i in
                    let angle = Float(i) * .pi / 5
                    let radius: Float = i.isMultiple(of: 2) ? 0.51 : 0.235
                    return [-sin(angle) * radius, cos(angle) * radius]
                }
            case "bolt":
                outline = [[0.09, 0.49], [-0.28, -0.04], [-0.02, -0.04], [-0.12, -0.50],
                           [0.28, 0.10], [0.07, 0.10], [0.24, 0.49]]
            case "heart":
                outline = (0..<48).map { i in
                    let a = Float(i) * .pi / 24
                    let s = sin(a)
                    let x: Float = -0.48 * s * s * s
                    var y: Float = 13 * cos(a) - 5 * cos(2 * a)
                    y -= 2 * cos(3 * a) + cos(4 * a)
                    return [x, 0.03 * y + 0.06]
                }
            case "leaf":
                outline = (0..<40).map { i in
                    let a = Float(i) * .pi / 20
                    let x: Float = 0.30 * cos(a) * abs(cos(a)).squareRoot()
                    let y: Float = 0.51 * sin(a)
                    return [0.88 * x - 0.48 * y, 0.48 * x + 0.88 * y]
                }
            default: return
            }
            mesh.grid(outline.count, 5) { u, v in
                let i = Int((u * Float(outline.count)).rounded()) % outline.count
                let p = outline[i] * (1 - 0.99 * v)
                let rise: Float = v == 0 ? 0 : 0.024 + 0.008 * v
                return (enamel(p.x, p.y, rise: rise), [u, v])
            }
        }
        mesh.place("mark:" + kind, in: pin, material: solid(OfficeColor(0xFFE4A3), 0.54))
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
