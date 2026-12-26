#if os(iOS) && canImport(RealityKit)
import HeronAvatar
import RealityKit
import simd
import UIKit

/// Mobile Office: planner layout, warm USDZ furniture, honey-oak floors, and a sunlit lakeside window.
@MainActor
enum RealityOffice {
    static func room(style: String, night: Bool) -> Entity {
        let planner = OfficePlanner.shared
        let plan = planner.style(planner.first, VisitCatalog.office(style) == nil ? "lakeside" : style, furniture: true)
        let root = Entity()
        root.name = "office:" + plan.style
        guard let built = planner.build(plan, rows: 2, night: night) else { return fallback(plan, night: night) }
        root.addChild(shell(built.shell.parts.filter { $0.kind != "dome" }))
        for piece in built.pieces {
            root.addChild(furniture(piece))
        }
        for live in built.shell.live where live.kind == "lamp" {
            if let lamp = RealityFigure.load("desk_lamp.usdz") {
                lamp.position = SIMD3(live.x ?? 0, 0.79, live.z ?? 0)
                lamp.name = "lamp"
                root.addChild(lamp)
            }
        }
        root.addChild(window())
        root.addChild(dressing())
        if let dome = skyDome(night: night) { root.addChild(dome) }
        return root
    }

    private static func fallback(_ plan: OfficePlan, night: Bool) -> Entity {
        let root = Entity()
        let floor = texturedBox(SIMD3(12, 0.08, 10), albedo: "floor_walnut_albedo.jpg", normal: "floor_walnut_normal.jpg", roughness: "floor_walnut_roughness.jpg", metallic: 0.08)
        floor.position.y = -0.04
        let wall = texturedBox(SIMD3(12, 2.9, 0.12), albedo: "wall_plaster_albedo.jpg", normal: "wall_plaster_normal.jpg", roughness: "wall_plaster_roughness.jpg", metallic: 0.02)
        wall.position = SIMD3(0, 1.45, -4.6)
        root.addChild(floor)
        root.addChild(wall)
        if let desk = RealityFigure.load("walnut_desk.usdz") { desk.position = SIMD3(0, 0, -1.2); root.addChild(desk) }
        if let lamp = RealityFigure.load("desk_lamp.usdz") { lamp.position = SIMD3(0.6, 0.79, -1.2); root.addChild(lamp) }
        root.addChild(window())
        root.addChild(dressing())
        if let dome = skyDome(night: night) { root.addChild(dome) }
        _ = plan
        return root
    }

    private static func shell(_ parts: [OfficePart]) -> Entity {
        let root = Entity()
        root.name = "shell"
        for part in parts {
            guard let node = RealityParts.solidKeep(part) else { continue }
            let floor = part.numbers.count > 4 && part.numbers[4] < 0.2
            applyTexture(node, floor: floor)
            root.addChild(node)
        }
        return root
    }

    private static func furniture(_ piece: OfficeBuilt.Piece) -> Entity {
        let node = Entity()
        node.name = piece.id
        node.position = SIMD3(piece.x, piece.y, piece.z)
        node.orientation = simd_quatf(angle: piece.yaw, axis: SIMD3(0, 1, 0))
        node.scale = SIMD3(repeating: piece.scale)
        let file: String
        switch piece.kind {
        case "desk", "table", "lowtable", "hightable", "coffee": file = "walnut_desk.usdz"
        case "armchair", "beanbag", "bench": file = "oak_chair.usdz"
        case "sofa": file = "linen_sofa.usdz"
        case "lamp": file = "desk_lamp.usdz"
        case "plant", "tree", "cactus", "flowers": file = "indoor_plant.usdz"
        case "shelf", "wallshelf", "cooler", "arcade", "piano", "records", "easel": file = "oak_shelf.usdz"
        default: file = "oak_shelf.usdz"
        }
        if let model = RealityFigure.load(file) { node.addChild(model) }
        if piece.kind == "desk", let monitor = RealityFigure.load("macbook.usdz") {
            monitor.position = SIMD3(0, 0.79, 0.05)
            monitor.scale = SIMD3(repeating: 0.85)
            node.addChild(monitor)
        }
        if piece.kind == "desk", let mug = RealityFigure.load("coffee_mug.usdz") {
            mug.position = SIMD3(0.42, 0.79, 0.12)
            mug.name = "coffee_mug"
            node.addChild(mug)
        }
        return node
    }

    private static func window() -> Entity {
        let group = Entity()
        group.name = "window:lakeside"
        if let url = VisitAssets.url("lakeside_window.jpg"), let texture = try? TextureResource.load(contentsOf: url) {
            var mat = UnlitMaterial()
            mat.color = .init(tint: .white, texture: .init(texture))
            let sky = ModelEntity(mesh: .generatePlane(width: 8.8, height: 1.78), materials: [mat])
            sky.position = SIMD3(-0.35, 1.76, -4.78)
            group.addChild(sky)
        }
        let pane = RealityParts.box(SIMD3(8.6, 1.72, 0.018), color: OfficeColor(0xD7E8F2), finish: .glass)
        pane.position = SIMD3(-0.35, 1.76, -4.62)
        group.addChild(pane)
        let metal = OfficeColor(0x6A7380)
        for x: Float in [-4.4, -2.2, 0, 2.2, 4.4] {
            let mullion = RealityParts.box(SIMD3(0.035, 1.78, 0.04), color: metal, finish: .anodized)
            mullion.position = SIMD3(-0.35 + x, 1.76, -4.58)
            group.addChild(mullion)
        }
        let rail = RealityParts.box(SIMD3(8.7, 0.035, 0.04), color: metal, finish: .anodized)
        rail.position = SIMD3(-0.35, 1.76, -4.58)
        group.addChild(rail)
        let sill = texturedBox(SIMD3(8.9, 0.06, 0.16), albedo: "floor_walnut_albedo.jpg", normal: "floor_walnut_normal.jpg", roughness: "floor_walnut_roughness.jpg", metallic: 0.04)
        sill.position = SIMD3(-0.35, 0.90, -4.52)
        group.addChild(sill)
        return group
    }

    private static func dressing() -> Entity {
        let group = Entity()
        group.name = "dressing"
        if let rug = RealityFigure.load("woven_rug.usdz") {
            rug.position = SIMD3(0.1, 0, 1.7)
            group.addChild(rug)
        }
        if let plant = RealityFigure.load("indoor_plant.usdz") {
            plant.position = SIMD3(-1.6, 0, 0.4)
            group.addChild(plant)
        }
        if let sofa = RealityFigure.load("linen_sofa.usdz") {
            sofa.position = SIMD3(2.1, 0, 0.2)
            sofa.orientation = simd_quatf(angle: -0.6, axis: SIMD3(0, 1, 0))
            group.addChild(sofa)
        }
        if let pillow = RealityFigure.load("teal_pillow.usdz") {
            pillow.position = SIMD3(2.0, 0.52, 0.15)
            group.addChild(pillow)
        }
        if let plane = RealityFigure.load("paper_airplane.usdz") {
            plane.position = SIMD3(0.15, 1.18, -0.85)
            plane.name = "paper_airplane"
            group.addChild(plane)
        }
        for i in 0..<5 {
            let steam = ModelEntity(
                mesh: .generateSphere(radius: 0.018 + Float(i) * 0.004),
                materials: [UnlitMaterial(color: UIColor(white: 1, alpha: 0.28))]
            )
            steam.position = SIMD3(0.42, 0.96 + Float(i) * 0.05, -1.05)
            steam.name = "steam"
            group.addChild(steam)
        }
        for i in 0..<3 {
            var glass = PhysicallyBasedMaterial()
            glass.baseColor = .init(tint: UIColor(white: 1, alpha: 0.28))
            glass.roughness = 0.12
            glass.blending = .transparent(opacity: 0.35)
            let card = ModelEntity(mesh: .generateBox(size: SIMD3(0.42, 0.26, 0.012), cornerRadius: 0.02), materials: [glass])
            card.position = SIMD3(-0.7 + Float(i) * 0.5, 1.35 + Float(i) * 0.08, 0.6)
            card.name = "task-card"
            group.addChild(card)
        }
        return group
    }

    private static func skyDome(night: Bool) -> Entity? {
        guard let url = VisitAssets.url("kloofendal_48d_partly_cloudy_puresky_1k.png"), let texture = try? TextureResource.load(contentsOf: url) else { return nil }
        var mat = UnlitMaterial()
        mat.color = .init(tint: night ? UIColor(white: 0.72, alpha: 1) : .white, texture: .init(texture))
        let sky = ModelEntity(mesh: .generateSphere(radius: 30), materials: [mat])
        sky.scale = SIMD3(-1, 1, 1)
        sky.name = "hdri-dome"
        return sky
    }

    static func texturedBox(_ size: SIMD3<Float>, albedo: String, normal: String, roughness: String, metallic: Float) -> ModelEntity {
        let node = ModelEntity(mesh: .generateBox(size: size), materials: [textured(albedo: albedo, normal: normal, roughness: roughness, metallic: metallic)])
        return node
    }

    static func textured(albedo: String, normal: String, roughness: String, metallic: Float) -> PhysicallyBasedMaterial {
        var mat = PhysicallyBasedMaterial()
        if let url = VisitAssets.url(albedo), let texture = try? TextureResource.load(contentsOf: url) {
            mat.baseColor = .init(tint: .white, texture: .init(texture))
        }
        if let url = VisitAssets.url(normal), let texture = try? TextureResource.load(contentsOf: url) {
            mat.normal = .init(texture: .init(texture))
        }
        if let url = VisitAssets.url(roughness), let texture = try? TextureResource.load(contentsOf: url) {
            mat.roughness = .init(texture: .init(texture))
        } else {
            mat.roughness = 0.4
        }
        mat.metallic = .init(floatLiteral: metallic)
        return mat
    }

    private static func applyTexture(_ node: ModelEntity, floor: Bool) {
        guard var model = node.model else { return }
        model.materials = [textured(
            albedo: floor ? "floor_walnut_albedo.jpg" : "wall_plaster_albedo.jpg",
            normal: floor ? "floor_walnut_normal.jpg" : "wall_plaster_normal.jpg",
            roughness: floor ? "floor_walnut_roughness.jpg" : "wall_plaster_roughness.jpg",
            metallic: floor ? 0.04 : 0.02
        )]
        node.model = model
    }
}

/// Turns `room.js` parts into RealityKit meshes for the architectural shell.
@MainActor
enum RealityParts {
    static func entity(_ parts: [OfficePart], name: String) -> Entity {
        let root = Entity()
        root.name = name
        for part in parts { if let node = solid(part) { root.addChild(node) } }
        return root
    }

    static func box(_ size: SIMD3<Float>, color: OfficeColor, finish: PBRFinish) -> ModelEntity {
        let mesh = MeshResource.generateBox(size: size, cornerRadius: min(0.04, min(size.x, size.y, size.z) / 4))
        return ModelEntity(mesh: mesh, materials: [VisitShaders.material(color: color, finish: finish)])
    }

    static func solidKeep(_ part: OfficePart) -> ModelEntity? { solid(part) }

    private static func solid(_ part: OfficePart) -> ModelEntity? {
        let n = part.numbers, finish = PBRFinish.inferred(kind: part.kind, color: part.color)
        let material = VisitShaders.material(color: part.color, finish: finish)
        let node: ModelEntity
        switch (part.kind, n.count) {
        case ("box", 10):
            node = ModelEntity(mesh: .generateBox(size: SIMD3(n[0], n[1], n[2]), cornerRadius: min(n[6], min(n[0], n[1], n[2]) / 4)), materials: [material])
            node.position = SIMD3(n[3], n[4], n[5])
            node.orientation = turn(n[7], n[8], n[9])
        case ("cyl", 10):
            let radius = max(n[0], n[1], 0.01)
            node = ModelEntity(mesh: RealityMesh.cylinder(height: n[2], radius: radius), materials: [material])
            node.position = SIMD3(n[3], n[4], n[5])
            node.orientation = turn(n[6], n[7], n[8])
        case ("ball", 7):
            node = ModelEntity(mesh: .generateSphere(radius: n[0]), materials: [material])
            node.position = SIMD3(n[1], n[2], n[3])
            node.scale = SIMD3(n[4], n[5], n[6])
        case ("egg", 10):
            node = ModelEntity(mesh: .generateSphere(radius: n[0]), materials: [material])
            node.position = SIMD3(n[1], n[2], n[3])
            node.orientation = turn(n[4], n[5], n[6])
            node.scale = SIMD3(n[7], n[8], n[9])
        case ("pill", 8):
            node = ModelEntity(mesh: RealityMesh.cylinder(height: n[1], radius: n[0]), materials: [material])
            node.position = SIMD3(n[2], n[3], n[4])
            node.orientation = turn(n[5], 0, n[7])
        case ("cone", 8):
            node = ModelEntity(mesh: RealityMesh.cylinder(height: n[1], radius: max(n[0], 0.01)), materials: [material])
            node.position = SIMD3(n[2], n[3], n[4])
            node.orientation = turn(n[5], n[6], n[7])
        case ("ring", 8):
            node = ModelEntity(mesh: RealityMesh.cylinder(height: max(n[1] * 2, 0.02), radius: n[0]), materials: [material])
            node.position = SIMD3(n[2], n[3], n[4])
            node.orientation = turn(n[5], n[6], n[7])
        case ("dome", 5):
            node = ModelEntity(mesh: .generateSphere(radius: n[0]), materials: [material])
            node.position = SIMD3(n[1], n[2], n[3])
            node.scale = SIMD3(1, n[4], 1)
        case ("flag", 5):
            node = ModelEntity(mesh: .generatePlane(width: n[0], depth: n[1]), materials: [material])
            node.position = SIMD3(n[2], n[3], n[4])
        default:
            return nil
        }
        return node
    }

    private static func turn(_ x: Float, _ y: Float, _ z: Float) -> simd_quatf {
        simd_quatf(angle: x, axis: SIMD3(1, 0, 0)) * simd_quatf(angle: y, axis: SIMD3(0, 1, 0)) * simd_quatf(angle: z, axis: SIMD3(0, 0, 1))
    }
}
#endif
