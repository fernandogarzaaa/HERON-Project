#if (os(iOS) || os(macOS)) && canImport(RealityKit)
import HeronAvatar
import RealityKit
import simd

@MainActor
struct OfficeInterior {
    static let floor: Float = 0.020
    static let rugTop: Float = 0.030
    static let desktop: Float = 0.700

    let timber: PhysicallyBasedMaterial
    let upholstery: OfficeColor
    let accent: OfficeColor
    let plan: OfficePlan

    init(_ plan: OfficePlan) {
        self.plan = plan
        let planner = OfficePlanner.shared
        accent = planner.paint(plan.accent)
        let cloth = planner.paint(plan.cloth)
        upholstery = plan.style == "lakeside" ? OfficeColor(0x649B91) : cloth
        var wood = RealityOffice.textured(
            albedo: "desk_walnut_albedo.jpg", normal: "desk_walnut_normal.jpg",
            roughness: "desk_walnut_roughness.jpg", metallic: 0
        )
        wood.specular = 0.18
        let tint = planner.paint(plan.wood).shaded(0.16)
        wood.baseColor = .init(tint: tint.platformColor, texture: wood.baseColor.texture)
        timber = wood
    }

    func furnish(_ pieces: [OfficeBuilt.Piece], night: Bool = false) -> Entity {
        let group = Entity()
        group.name = "reading-nook"
        group.addChild(bookcase())
        group.addChild(sofa())
        group.addChild(rug())
        if let chair = RealityFigure.load("oak_chair.usdz") {
            chair.name = "reading-chair"
            chair.position = SIMD3(-1.48, Self.floor, -0.14)
            chair.orientation = OfficeShape.rotation(0, 0.48, 0)
            group.addChild(chair)
            chair.position.y += Self.floor - chair.visualBounds(relativeTo: group).min.y
            Self.contact(in: group, at: [-1.48, Self.floor, -0.14], width: 1.52, depth: 1.24)
        }
        let feature: String
        switch plan.style {
        case "cabin", "snowday": feature = "fireplace"
        case "loft": feature = "arcade"
        case "seaside": feature = "surfboard"
        case "space": feature = "globe"
        case "garden": feature = "flowers"
        default: feature = "coffee"
        }
        if let piece = pieces.first(where: { $0.kind == feature }) {
            let prop = Entity()
            prop.name = piece.id
            if RealityOffice.realLook, let body = OfficeModels.node(for: piece, night: night), let model = RealityModel.entity(body) {
                model.name = "model." + piece.kind
                prop.addChild(model)
            } else {
                for part in piece.parts {
                    if let model = RealityParts.solid(part, boxMesh: { RealityMesh.roundedBox(size: $0, cornerRadius: $1) }) {
                        prop.addChild(model)
                    }
                }
            }
            prop.orientation = OfficeShape.rotation(0, -0.28, 0)
            prop.position = SIMD3(3.98, 0, -2.83)
            group.addChild(prop)
            prop.position.y = Self.floor - prop.visualBounds(relativeTo: group).min.y
            Self.contact(in: group, at: [3.98, Self.floor, -2.83], width: 2.1, depth: 1.05)
        }
        return group
    }

    static func contact(in group: Entity, at position: SIMD3<Float>, footprint: SIMD2<Float>) {
        let halfPeakSpan = SIMD2<Float>(0.25, 0.1875)
        let size = footprint / halfPeakSpan
        contact(in: group, at: position, width: size.x, depth: size.y)
    }

    static func contact(in group: Entity, at position: SIMD3<Float>, width: Float, depth: Float) {
        guard let texture = VisitAssets.texture("contact_shadow.png") else { return }
        var shade = UnlitMaterial()
        shade.color = .init(tint: .white, texture: .init(texture))
        shade.blending = .transparent(opacity: 0.88)
        let model = ModelEntity(mesh: .generatePlane(width: width, depth: depth), materials: [shade])
        model.name = "furniture-shadow"
        model.position = position + SIMD3(0, 0.001, 0)
        group.addChild(model)
    }

    @discardableResult
    static func block(_ parent: Entity, _ name: String, _ size: SIMD3<Float>, _ position: SIMD3<Float>,
                      _ material: any Material, radius: Float) -> ModelEntity {
        let model = ModelEntity(mesh: RealityMesh.roundedBox(size: size, cornerRadius: radius), materials: [material])
        model.position = position
        model.name = name
        parent.addChild(model)
        return model
    }

    private func linen(_ color: OfficeColor) -> PhysicallyBasedMaterial {
        var cloth = PhysicallyBasedMaterial()
        cloth.baseColor = .init(tint: color.platformColor)
        if let weave = VisitAssets.texture("rug_weave_normal.jpg") {
            cloth.normal = .init(texture: .init(weave))
        }
        if let weave = VisitAssets.texture("rug_weave_roughness.jpg") {
            cloth.roughness = .init(texture: .init(weave))
        } else {
            cloth.roughness = 0.88
        }
        cloth.specular = 0.14
        return cloth
    }

    private func rug() -> Entity {
        let rug = Entity()
        rug.name = "woven-rug"
        rug.position = SIMD3(0.09, Self.floor, 1.84)
        let edge = linen(OfficeColor(0x925945))
        let braid = linen(OfficeColor(0xE9C9A0))
        let field = linen(plan.style == "lakeside" ? OfficeColor(0xC98464) : accent.shaded(0.06))
        let borders: [(inset: Float, lift: Float, yarn: PhysicallyBasedMaterial)] = [
            (0, 0, edge), (0.033, 0.003, braid), (0.050, 0.006, edge), (0.085, Self.rugTop - Self.floor, field),
        ]
        for border in borders {
            let mesh = MeshResource.generatePlane(width: 2.64 - 2 * border.inset, depth: 2.20 - 2 * border.inset,
                                                  cornerRadius: 0.44 - border.inset)
            let weave = ModelEntity(mesh: mesh, materials: [border.yarn])
            weave.position.y = border.lift
            rug.addChild(weave)
        }
        return rug
    }

    private func bookcase() -> Entity {
        let shelf = Entity()
        shelf.name = "bookcase"
        shelf.position = SIMD3(-2.64, Self.floor, -2.08)
        shelf.orientation = OfficeShape.rotation(0, 0.31, 0)
        Self.contact(in: shelf, at: .zero, width: 2.35, depth: 1.00)
        let recess = VisitShaders.material(color: OfficeColor(0x674B3D), finish: .matte)
        Self.block(shelf, "plinth", [1.39, 0.09, 0.39], [0, 0.045, 0], recess, radius: 0.014)
        Self.block(shelf, "backboard", [1.36, 1.24, 0.033], [0, 0.71, -0.178], recess, radius: 0.008)
        let handle = VisitShaders.material(color: OfficeColor(0xE3B575), finish: .satin)
        for side: Float in [-1, 1] {
            Self.block(shelf, "upright", [0.064, 1.24, 0.40], [0.712 * side, 0.710, 0], timber, radius: 0.011)
            Self.block(shelf, "drawer", [0.671, 0.32, 0.34], [0.34 * side, 0.256, 0.016], timber, radius: 0.014)
            Self.block(shelf, "pull", [0.155, 0.021, 0.032], [0.34 * side, 0.278, 0.20], handle, radius: 0.008)
        }
        Self.block(shelf, "cap", [1.53, 0.057, 0.438], [0, 1.358, 0], timber, radius: 0.015)
        let colors: [OfficeColor] = [accent, .cream, OfficeColor(0x648383), OfficeColor(0xC09559), OfficeColor(0x465567)]
        let book = RealityMesh.roundedBox(size: [0.082, 0.30, 0.225], cornerRadius: 0.009)
        for (row, y) in [Float(0.444), 0.887].enumerated() {
            Self.block(shelf, "shelf", [1.36, 0.05, 0.406], [0, y, 0], timber, radius: 0.009)
            let direction: Float = row == 0 ? 1 : -1
            for index in 0..<(row == 0 ? 7 : 5) {
                let height = 0.244 + Float((index * 3 + row) % 5) * 0.024
                let tint = colors[(index + row * 2) % colors.count]
                let spine = ModelEntity(mesh: book, materials: [VisitShaders.material(color: tint, finish: .matte)])
                spine.scale.y = height / 0.30
                spine.position = [direction * (Float(index) * 0.086 - 0.606), y + 0.025 + height * 0.5, 0.055]
                shelf.addChild(spine)
            }
        }
        for i in 0..<3 {
            let cover = VisitShaders.material(color: colors[4 - i], finish: .matte)
            let volume = Self.block(shelf, "journal", [0.38, 0.061, 0.236],
                                    [0.34, 0.4995 + Float(i) * 0.061, 0.041], cover, radius: 0.009)
            volume.orientation = OfficeShape.rotation(0, Float(i - 1) * 0.12, 0)
        }
        plant(on: shelf, at: [-0.39, 0.912, 0.028], scale: 1.35)
        plant(on: shelf, at: [0.46, 1.3865, -0.015], scale: 1.95)
        return shelf
    }

    private func plant(on parent: Entity, at position: SIMD3<Float>, scale: Float) {
        guard let pot = RealityFigure.load("indoor_plant.usdz") else { return }
        pot.position = position
        pot.scale *= scale
        parent.addChild(pot)
    }

    private func sofa() -> Entity {
        let sofa = Entity()
        sofa.name = "sofa"
        sofa.position = SIMD3(2.21, Self.floor, -0.48)
        sofa.orientation = OfficeShape.rotation(0, -0.49, 0)
        Self.contact(in: sofa, at: .zero, width: 2.72, depth: 1.38)
        let frame = linen(upholstery.shaded(-0.05))
        let seat = linen(upholstery)
        Self.block(sofa, "seat-frame", [1.85, 0.15, 0.80], [0, 0.225, 0], frame, radius: 0.041)
        Self.block(sofa, "back", [1.80, 0.53, 0.155], [0, 0.542, -0.32], frame, radius: 0.056)
        for side: Float in [-1, 1] {
            for depth: Float in [-0.288, 0.288] {
                Self.block(sofa, "foot", [0.073, 0.15, 0.073], [0.754 * side, 0.075, depth], timber, radius: 0.014)
            }
            Self.block(sofa, "arm", [0.18, 0.39, 0.78], [side * 0.837, 0.467, 0.01], frame, radius: 0.066)
            Self.block(sofa, "seat-cushion", [0.745, 0.164, 0.65], [side * 0.374, 0.382, 0.082], seat, radius: 0.058)
            let back = Self.block(sofa, "back-cushion", [0.752, 0.52, 0.22],
                                  [side * 0.377, 0.664, -0.175], seat, radius: 0.10)
            back.orientation = OfficeShape.rotation(-0.15, 0, 0)
            let cover = linen(side < 0 ? OfficeColor(0xECCFAB) : accent)
            let pillow = Self.block(sofa, "throw-pillow", [0.32, 0.32, 0.24],
                                    [0.549 * side, 0.623, 0.078], cover, radius: 0.10)
            pillow.scale.z = 0.71
            pillow.orientation = OfficeShape.rotation(-0.26, -0.26 * side, -0.19 * side)
        }
        return sofa
    }
}
#endif
