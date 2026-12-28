#if (os(iOS) || os(macOS)) && canImport(RealityKit)
import HeronAvatar
import RealityKit
import simd
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// Mobile Office: planner layout, warm USDZ furniture, honey-oak floors, and a sunlit lakeside window.
@MainActor
public enum RealityOffice {
    public static func room(style: String, night: Bool) -> Entity {
        let planner = OfficePlanner.shared
        let plan = planner.style(planner.first, VisitCatalog.office(style) == nil ? "lakeside" : style, furniture: true)
        let root = Entity()
        root.name = "office:" + plan.style
        guard let built = planner.build(plan, rows: 2, night: night) else { return fallback(plan, night: night) }
        root.addChild(shell(built.shell.parts.filter { $0.kind != "dome" && !isBrickTile($0) && !overlapsWindow($0) }))
        for piece in built.pieces where piece.kind != "desk" && piece.kind != "table" && piece.kind != "lamp" {
            root.addChild(furniture(piece))
        }
        root.addChild(styleWalls(plan.style))
        root.addChild(window(style: plan.style))
        root.addChild(heroDesk())
        root.addChild(dressing())
        if let dome = skyDome(night: night, style: plan.style) { root.addChild(dome) }
        return root
    }

    private static func fallback(_ plan: OfficePlan, night: Bool) -> Entity {
        let root = Entity()
        let floor = texturedBox(SIMD3(12, 0.08, 10), albedo: "floor_walnut_albedo.jpg", normal: "floor_walnut_normal.jpg", roughness: "floor_walnut_roughness.jpg", metallic: 0.08)
        floor.position.y = -0.04
        let wall = texturedBox(SIMD3(12, 3.5, 0.12), albedo: "wall_plaster_albedo.jpg", normal: "wall_plaster_normal.jpg", roughness: "wall_plaster_roughness.jpg", metallic: 0.02)
        wall.position = SIMD3(0, 1.75, -4.6)
        root.addChild(floor)
        root.addChild(wall)
        root.addChild(styleWalls(plan.style))
        root.addChild(heroDesk())
        root.addChild(window(style: plan.style))
        root.addChild(dressing())
        if let dome = skyDome(night: night, style: plan.style) { root.addChild(dome) }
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

    /// Loft planner bricks are thin 3 cm tiles. Drop them so timber and plaster can cover the walls.
    private static func isBrickTile(_ part: OfficePart) -> Bool {
        part.kind == "box" && part.numbers.count >= 6 && part.numbers[2] <= 0.04 && part.numbers[1] < 0.20 && part.numbers[4] > 0.2
    }

    /// Cabin logs and other back-wall boxes must stay out of the window cutout, or they z-fight the pane.
    private static func overlapsWindow(_ part: OfficePart) -> Bool {
        guard part.kind == "box", part.numbers.count >= 6 else { return false }
        let w = part.numbers[0], h = part.numbers[1], x = part.numbers[3], y = part.numbers[4], z = part.numbers[5]
        guard z < -4.3 else { return false }
        let x0 = x - w / 2, x1 = x + w / 2, y0 = y - h / 2, y1 = y + h / 2
        let cuts: [(Float, Float)] = [(-5.2, -0.2), (1.25, 2.85)]
        return cuts.contains { x0 < $0.1 && x1 > $0.0 && y0 < 2.52 && y1 > 1.00 }
    }

    /// Lakeside is cream plaster and birch; City loft keeps timber wainscot and walnut.
    private static func styleWalls(_ style: String) -> Entity {
        let group = Entity()
        group.name = "style-walls:" + style
        let timber = textured(albedo: "wall_timber_albedo.jpg", normal: "wall_timber_normal.jpg", roughness: "wall_timber_roughness.jpg", metallic: 0.02)
        var plaster = textured(albedo: "wall_plaster_albedo.jpg", normal: "wall_plaster_normal.jpg", roughness: "wall_plaster_roughness.jpg", metallic: 0.02)
        var birch = textured(albedo: "floor_walnut_albedo.jpg", normal: "floor_walnut_normal.jpg", roughness: "floor_walnut_roughness.jpg", metallic: 0.03)
        let lakeside = style == "lakeside"
        if lakeside {
            plaster.baseColor = .init(tint: VisitPaint.rgb( 0.96,  0.94,  0.88,  1), texture: plaster.baseColor.texture)
            birch.baseColor = .init(tint: VisitPaint.rgb( 0.86,  0.78,  0.62,  1), texture: birch.baseColor.texture)
        }
        let wainscot = lakeside ? plaster : timber
        let upper = plaster
        let sill = lakeside ? birch : timber
        func slab(_ size: SIMD3<Float>, _ position: SIMD3<Float>, _ material: PhysicallyBasedMaterial) {
            let node = ModelEntity(mesh: .generateBox(size: size), materials: [material])
            node.position = position
            group.addChild(node)
        }
        let wallZ: Float = -4.56
        slab(SIMD3(14.2, 1.02, 0.06), SIMD3(0, 0.51, wallZ), wainscot)
        // Header stays above the window top (2.52) and high enough to hide the sky dome.
        slab(SIMD3(14.2, 0.90, 0.06), SIMD3(0, 3.01, wallZ), upper)
        slab(SIMD3(1.7, 1.50, 0.06), SIMD3(-6.15, 1.75, wallZ), lakeside ? plaster : timber)
        slab(SIMD3(2.95, 1.50, 0.06), SIMD3(5.575, 1.75, wallZ), lakeside ? plaster : timber)
        slab(SIMD3(1.15, 1.50, 0.06), SIMD3(-0.05, 1.75, wallZ), plaster)
        slab(SIMD3(0.06, 1.02, 12.4), SIMD3(-6.92, 0.51, 0.4), wainscot)
        slab(SIMD3(0.06, 2.42, 12.4), SIMD3(-6.92, 2.23, 0.4), upper)
        let rail = ModelEntity(mesh: .generateBox(size: SIMD3(8.9, 0.05, 0.14)), materials: [sill])
        rail.position = SIMD3(-0.35, 0.98, -4.50)
        rail.name = "style-sill"
        group.addChild(rail)
        return group
    }

    private static func furniture(_ piece: OfficeBuilt.Piece) -> Entity {
        let node = Entity()
        node.name = piece.id
        let shelf = ["shelf", "wallshelf", "cooler", "arcade", "piano", "records", "easel"].contains(piece.kind)
            || !["desk", "table", "lowtable", "hightable", "coffee", "armchair", "beanbag", "bench", "sofa", "lamp", "plant", "tree", "cactus", "flowers"].contains(piece.kind)
        // Planner shelves can land between the pulled-back camera and the desk. Keep them on the back wall.
        if shelf {
            node.position = SIMD3(piece.x < 0 ? -2.5 : 2.5, 0, -2.8)
        } else {
            node.position = SIMD3(piece.x, piece.y, min(piece.z, 0.2))
        }
        node.orientation = simd_quatf(angle: shelf ? (piece.x < 0 ? 0.4 : -0.4) : piece.yaw, axis: SIMD3(0, 1, 0))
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
        if let model = RealityFigure.load(file) {
            node.addChild(model)
        } else {
            node.addChild(fallbackFurniture(piece.kind))
        }
        return node
    }

    /// One walnut desk in front of Heron, with the thin MacBook, mug, and paper airplane.
    static func heroDesk() -> Entity {
        let node = Entity()
        node.name = "hero-desk"
        node.position = SIMD3(0.18, 0, 2.18)
        node.orientation = simd_quatf(angle: -0.18, axis: SIMD3(0, 1, 0))
        node.addChild(walnutDesk())
        if let monitor = RealityFigure.load("macbook.usdz") {
            monitor.position = SIMD3(-0.34, 0.70, 0.02)
            monitor.scale *= 0.88
            monitor.name = "macbook"
            lowerLid(monitor)
            node.addChild(monitor)
        } else {
            node.addChild(fallbackMacBook())
        }
        if let mug = RealityFigure.load("coffee_mug.usdz") {
            mug.position = SIMD3(0.10, 0.70, 0.14)
            mug.name = "coffee_mug"
            node.addChild(mug)
        } else {
            let cup = ModelEntity(mesh: RealityMesh.cylinder(height: 0.11, radius: 0.045), materials: [VisitShaders.material(color: OfficeColor(0xE8D6C4), finish: .ceramic)])
            cup.position = SIMD3(0.10, 0.76, 0.14)
            cup.name = "coffee_mug"
            node.addChild(cup)
        }
        if let lamp = RealityFigure.load("desk_lamp.usdz") {
            lamp.position = SIMD3(0.30, 0.70, -0.12)
            lamp.scale = SIMD3(repeating: 0.72)
            lamp.name = "lamp"
            node.addChild(lamp)
        }
        node.addChild(paperAirplane())
        node.addChild(mugSteam())
        return node
    }

    /// Golden paper airplane, about 0.28 m across, hovering over the front-right of the walnut desk.
    private static func paperAirplane() -> Entity {
        let group = Entity()
        group.name = "paper_airplane"
        group.position = SIMD3(0.38, 1.12, 0.22)
        var gold = UnlitMaterial(color: VisitPaint.rgb( 1,  0.84,  0.28,  1))
        gold.blending = .opaque
        if let plane = RealityFigure.load("paper_airplane.usdz") {
            plane.scale *= 1.45
            glowUnlit(plane, gold)
            group.addChild(plane)
        } else {
            let body = ModelEntity(mesh: .generateBox(size: SIMD3(0.06, 0.018, 0.22)), materials: [gold])
            let wing = ModelEntity(mesh: .generateBox(size: SIMD3(0.28, 0.008, 0.10)), materials: [gold])
            group.addChild(body)
            group.addChild(wing)
        }
        var haloMat = UnlitMaterial(color: VisitPaint.rgb( 1,  0.82,  0.32,  0.28))
        haloMat.blending = .transparent(opacity: 0.28)
        let halo = ModelEntity(mesh: .generateSphere(radius: 0.16), materials: [haloMat])
        halo.name = "airplane-halo"
        halo.scale = SIMD3(1.35, 0.55, 1.1)
        group.addChild(halo)
        return group
    }

    /// Three small translucent wisps sitting on the mug rim.
    private static func mugSteam() -> Entity {
        let group = Entity()
        group.name = "mug-steam"
        let wisps: [(SIMD3<Float>, Float)] = [
            (SIMD3(0.10, 0.86, 0.14), 0.011),
            (SIMD3(0.108, 0.882, 0.136), 0.013),
            (SIMD3(0.094, 0.904, 0.144), 0.012),
        ]
        for (position, radius) in wisps {
            var steamMat = UnlitMaterial(color: VisitPaint.white( 1,  0.22))
            steamMat.blending = .transparent(opacity: .init(floatLiteral: 0.22))
            let steam = ModelEntity(mesh: .generateSphere(radius: radius), materials: [steamMat])
            steam.position = position
            steam.scale = SIMD3(0.72, 1.35, 0.72)
            steam.name = "steam"
            group.addChild(steam)
        }
        return group
    }

    /// Tip the open lid down so it sits below the beak.
    private static func lowerLid(_ monitor: Entity) {
        guard let lid = monitor.findEntity(named: "lid") else { return }
        lid.orientation = simd_quatf(angle: 0.26, axis: SIMD3(1, 0, 0)) * lid.orientation
    }

    private static func glowUnlit(_ entity: Entity, _ material: UnlitMaterial) {
        if var model = entity.components[ModelComponent.self] {
            model.materials = Array(repeating: material, count: max(model.materials.count, 1))
            entity.components.set(model)
        }
        for child in entity.children { glowUnlit(child, material) }
    }

    /// Solid walnut desk with a grained top and legs. The school-desk USDZ stays unused here.
    private static func walnutDesk() -> Entity {
        let desk = Entity()
        desk.name = "walnut-desk"
        let top = texturedBox(SIMD3(1.22, 0.06, 0.68), albedo: "desk_walnut_albedo.jpg", normal: "desk_walnut_normal.jpg", roughness: "desk_walnut_roughness.jpg", metallic: 0.02)
        top.position.y = 0.66
        desk.addChild(top)
        for x: Float in [-0.52, 0.52] {
            for z: Float in [-0.26, 0.26] {
                let leg = texturedBox(SIMD3(0.06, 0.64, 0.06), albedo: "desk_walnut_albedo.jpg", normal: "desk_walnut_normal.jpg", roughness: "desk_walnut_roughness.jpg", metallic: 0.02)
                leg.position = SIMD3(x, 0.32, z)
                desk.addChild(leg)
            }
        }
        return desk
    }

    private static func fallbackFurniture(_ kind: String) -> ModelEntity {
        let color: OfficeColor = kind == "sofa" ? OfficeColor(0xE7D3B0) : OfficeColor(0x8A6238)
        return RealityParts.box(SIMD3(0.7, 0.45, 0.45), color: color, finish: .wood)
    }

    private static func fallbackMacBook() -> Entity {
        let root = Entity()
        root.name = "macbook"
        var aluminum = PhysicallyBasedMaterial()
        aluminum.baseColor = .init(tint: VisitPaint.white( 0.78,  1))
        aluminum.metallic = 0.85
        aluminum.roughness = 0.28
        let base = ModelEntity(mesh: .generateBox(size: SIMD3(0.30, 0.012, 0.21), cornerRadius: 0.004), materials: [aluminum])
        base.position.y = 0.006
        var screen = PhysicallyBasedMaterial()
        screen.baseColor = .init(tint: VisitPaint.rgb( 1,  0.84,  0.62,  1))
        screen.emissiveColor = .init(color: VisitPaint.rgb( 1,  0.78,  0.48,  1))
        screen.emissiveIntensity = 0.45
        screen.roughness = 0.2
        let lid = ModelEntity(mesh: .generateBox(size: SIMD3(0.30, 0.19, 0.008), cornerRadius: 0.003), materials: [screen])
        lid.name = "lid"
        lid.position = SIMD3(0, 0.09, -0.09)
        lid.orientation = simd_quatf(angle: -0.14, axis: SIMD3(1, 0, 0))
        root.addChild(base)
        root.addChild(lid)
        root.position = SIMD3(-0.34, 0.70, 0.02)
        return root
    }

    private static func window(style: String) -> Entity {
        let group = Entity()
        group.name = "window:" + style
        if let url = VisitAssets.url("lakeside_window.jpg"), let texture = try? TextureResource.load(contentsOf: url) {
            var mat = UnlitMaterial()
            let lakeside = style == "lakeside"
            mat.color = .init(tint: lakeside ? VisitPaint.rgb( 0.92,  0.97,  1,  1) : VisitPaint.rgb( 1,  0.90,  0.72,  1), texture: .init(texture))
            let sky = ModelEntity(mesh: .generatePlane(width: 8.8, height: 1.52), materials: [mat])
            sky.position = SIMD3(-0.35, 1.76, -4.58)
            sky.name = "window-vista"
            group.addChild(sky)
        }
        var glass = PhysicallyBasedMaterial()
        glass.baseColor = .init(tint: VisitPaint.rgb( 0.96,  0.98,  1,  0.05))
        glass.roughness = 0.02
        glass.metallic = 0.0
        glass.blending = .transparent(opacity: 0.05)
        glass.opacityThreshold = nil
        let pane = ModelEntity(mesh: .generateBox(size: SIMD3(8.6, 1.48, 0.008)), materials: [glass])
        pane.position = SIMD3(-0.35, 1.76, -4.50)
        pane.name = "window-glass"
        group.addChild(pane)
        for i in 0..<4 {
            var beam = UnlitMaterial()
            beam.color = .init(tint: VisitPaint.rgb( 1,  0.86,  0.55,  0.16))
            beam.blending = .transparent(opacity: 0.16)
            let ray = ModelEntity(mesh: .generatePlane(width: 0.18, height: 2.4), materials: [beam])
            ray.position = SIMD3(-1.4 + Float(i) * 0.55, 1.35, -3.6 + Float(i) * 0.15)
            ray.orientation = simd_quatf(angle: 0.55, axis: SIMD3(1, 0, 0)) * simd_quatf(angle: -0.35, axis: SIMD3(0, 0, 1))
            ray.name = "sunbeam"
            group.addChild(ray)
        }
        let metal = OfficeColor(0x8A6238)
        for x: Float in [-4.4, -2.2, 0, 2.2, 4.4] {
            let mullion = RealityParts.box(SIMD3(0.045, 1.78, 0.05), color: metal, finish: .wood)
            mullion.position = SIMD3(-0.35 + x, 1.76, -4.47)
            group.addChild(mullion)
        }
        let rail = RealityParts.box(SIMD3(8.7, 0.045, 0.05), color: metal, finish: .wood)
        rail.position = SIMD3(-0.35, 1.76, -4.47)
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
            rug.position = SIMD3(0.1, 0, 1.92)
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
        for i in 0..<3 {
            var glass = PhysicallyBasedMaterial()
            glass.baseColor = .init(tint: VisitPaint.white( 1,  0.28))
            glass.roughness = 0.12
            glass.blending = .transparent(opacity: 0.35)
            let card = ModelEntity(mesh: .generateBox(size: SIMD3(0.42, 0.26, 0.012), cornerRadius: 0.02), materials: [glass])
            card.position = SIMD3(-0.7 + Float(i) * 0.5, 1.35 + Float(i) * 0.08, 0.6)
            card.name = "task-card"
            group.addChild(card)
        }
        return group
    }

    private static func skyDome(night: Bool, style: String) -> Entity? {
        guard let url = VisitAssets.url("kloofendal_48d_partly_cloudy_puresky_1k.png"), let texture = try? TextureResource.load(contentsOf: url) else { return nil }
        var mat = UnlitMaterial()
        let tint: VisitTint
        if night {
            tint = VisitPaint.white( 0.72,  1)
        } else if style == "lakeside" {
            tint = VisitPaint.rgb( 0.90,  0.96,  1,  1)
        } else {
            tint = VisitPaint.rgb( 1,  0.88,  0.70,  1)
        }
        mat.color = .init(tint: tint, texture: .init(texture))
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
            albedo: floor ? "floor_walnut_albedo.jpg" : "wall_timber_albedo.jpg",
            normal: floor ? "floor_walnut_normal.jpg" : "wall_timber_normal.jpg",
            roughness: floor ? "floor_walnut_roughness.jpg" : "wall_timber_roughness.jpg",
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
