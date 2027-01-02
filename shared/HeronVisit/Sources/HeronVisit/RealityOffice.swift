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
    /// False draws the room with its cut-out landscape and plain feature prop, for the pictures that compare the two.
    public static var realLook = true

    public static func room(style: String, night: Bool) -> Entity {
        let planner = OfficePlanner.shared
        let plan = planner.style(planner.first, VisitCatalog.office(style) == nil ? "lakeside" : style, furniture: true)
        let root = Entity()
        root.name = "office:" + plan.style
        guard let built = planner.build(plan, rows: 2, night: night) else { return fallback(plan, night: night) }
        let opening = windowOpening(in: built.shell.parts, inFrontOf: built.bounds.z0)
        root.addChild(shell(built.shell))
        root.addChild(OfficeInterior(plan).furnish(built.pieces, night: night))
        root.addChild(styleWalls(plan, opening: opening))
        root.addChild(window(plan, opening: opening, night: night))
        root.addChild(heroDesk())
        root.addChild(dressing(around: opening))
        if realLook, !night, plan.view != "space", let sun = RealityOfficeSun.patches(below: opening) { root.addChild(sun) }
        if let dome = skyDome(night: night, style: plan.style) { root.addChild(dome) }
        return root
    }

    private static func fallback(_ plan: OfficePlan, night: Bool) -> Entity {
        let root = Entity()
        let floor = texturedBox(SIMD3(12, 0.08, 10), albedo: "floor_walnut_albedo.jpg", normal: "floor_walnut_normal.jpg", roughness: "floor_walnut_roughness.jpg", metallic: 0.08)
        floor.position.y = OfficeInterior.floor - 0.04
        let wall = texturedBox(SIMD3(12, 3.5, 0.12), albedo: "wall_plaster_albedo.jpg", normal: "wall_plaster_normal.jpg", roughness: "wall_plaster_roughness.jpg", metallic: 0.02)
        wall.position = SIMD3(0, 1.75, -4.6)
        root.addChild(floor)
        root.addChild(wall)
        let opening = windowOpening(in: [], inFrontOf: wall.visualBounds(relativeTo: root).max.z)
        root.addChild(OfficeInterior(plan).furnish([]))
        root.addChild(styleWalls(plan, opening: opening))
        root.addChild(heroDesk())
        root.addChild(window(plan, opening: opening, night: night))
        root.addChild(dressing(around: opening))
        if let dome = skyDome(night: night, style: plan.style) { root.addChild(dome) }
        return root
    }

    private static func isPendant(_ part: OfficePart, lights: [OfficeLive]) -> Bool {
        let n = part.numbers
        let center: SIMD3<Float>
        switch (part.kind, n.count) {
        case ("cyl", 10): center = SIMD3(n[3], n[4], n[5])
        case ("dome", 5): center = SIMD3(n[1], n[2], n[3])
        default: return false
        }
        return lights.contains { light in
            guard light.kind == "lamp", let y = light.y else { return false }
            return light.x == center.x && light.z == center.z && center.y >= y
        }
    }

    private static func shell(_ model: OfficeModel) -> Entity {
        let root = Entity()
        root.name = "shell"
        var boxes: [SIMD4<Float>: MeshResource] = [:]
        func box(_ size: SIMD3<Float>, _ radius: Float) -> MeshResource {
            let key = SIMD4(size, radius)
            if let mesh = boxes[key] { return mesh }
            let mesh = RealityMesh.roundedBox(size: size, cornerRadius: radius)
            boxes[key] = mesh
            return mesh
        }
        for part in model.parts where !isBrickTile(part) && !isPendant(part, lights: model.live) {
            guard let node = RealityParts.solid(part, boxMesh: box) else { continue }
            let floor = part.numbers.count > 4 && part.numbers[4] < 0.2
            if part.kind == "box", part.numbers.count == 10, part.numbers[4] == 0,
               part.numbers[0] > 10, part.numbers[2] < 0.6 {
                node.scale.z *= 1 + 0.013 / part.numbers[2]
            }
            applyTexture(node, floor: floor)
            root.addChild(node)
        }
        return root
    }

    /// Loft planner bricks are thin 3 cm tiles. Drop them so timber and plaster can cover the walls.
    private static func isBrickTile(_ part: OfficePart) -> Bool {
        part.kind == "box" && part.numbers.count >= 6 && part.numbers[2] <= 0.04 && part.numbers[1] < 0.20 && part.numbers[4] > 0.2
    }

    private static func windowOpening(in parts: [OfficePart], inFrontOf wall: Float) -> BoundingBox {
        let x: ClosedRange<Float> = -4.75...4.05
        let y: ClosedRange<Float> = 1.02...2.48
        var trim = wall
        for part in parts where part.kind == "box" {
            let n = part.numbers
            guard n.count == 10, n[5] < 0,
                  x.overlaps((n[3] - n[0] / 2)...(n[3] + n[0] / 2)),
                  y.overlaps((n[4] - n[1] / 2)...(n[4] + n[1] / 2)) else { continue }
            trim = max(trim, n[5] + n[2] / 2)
        }
        let back = trim + 0.62
        return BoundingBox(min: SIMD3(x.lowerBound, y.lowerBound, back),
                           max: SIMD3(x.upperBound, y.upperBound, back + 0.06))
    }

    /// Lakeside is cream plaster and birch; City loft keeps timber wainscot and walnut.
    private static func styleWalls(_ plan: OfficePlan, opening: BoundingBox) -> Entity {
        let style = plan.style
        let group = Entity()
        group.name = "style-walls:" + style
        let timber = textured(albedo: "wall_timber_albedo.jpg", normal: "wall_timber_normal.jpg", roughness: "wall_timber_roughness.jpg", metallic: 0.02)
        var plaster = textured(albedo: "wall_plaster_albedo.jpg", normal: "wall_plaster_normal.jpg", roughness: "wall_plaster_roughness.jpg", metallic: 0.02)
        var birch = textured(albedo: "floor_walnut_albedo.jpg", normal: "floor_walnut_normal.jpg", roughness: "floor_walnut_roughness.jpg", metallic: 0.03)
        let wall = OfficePlanner.shared.paint(plan.wallColor)
        plaster.baseColor = .init(tint: wall.platformColor, texture: plaster.baseColor.texture)
        plaster.specular = 0.12
        plaster.emissiveColor = .init(color: wall.platformColor)
        plaster.emissiveIntensity = 0.045
        birch.specular = 0.15
        let wainscot = plan.wall == "logs" || plan.wall == "slats" ? timber : plaster
        let upper = plan.wall == "logs" ? timber : plaster
        let sill = style == "lakeside" ? birch : timber
        func slab(_ size: SIMD3<Float>, _ position: SIMD3<Float>, _ material: PhysicallyBasedMaterial) {
            let node = ModelEntity(mesh: .generateBox(size: size), materials: [material])
            node.position = position
            group.addChild(node)
        }
        func back(_ left: Float, _ right: Float, _ bottom: Float, _ top: Float, _ material: PhysicallyBasedMaterial) {
            slab(SIMD3(right - left, top - bottom, opening.extents.z),
                 SIMD3((left + right) / 2, (bottom + top) / 2, opening.center.z), material)
        }
        let height: Float = 3.46
        back(-7.2, 7.2, 0, opening.min.y, wainscot)
        back(-7.2, 7.2, opening.max.y, height, upper)
        back(-7.2, opening.min.x, opening.min.y, opening.max.y, wainscot)
        back(opening.max.x, 7.2, opening.min.y, opening.max.y, wainscot)
        for x: Float in [-6.92, 6.92] {
            slab(SIMD3(0.06, 1.02, 14), SIMD3(x, 0.51, 1.2), wainscot)
            slab(SIMD3(0.06, height - opening.min.y, 14), SIMD3(x, (height + opening.min.y) / 2, 1.2), upper)
        }
        slab(SIMD3(14.4, 0.08, 14), SIMD3(0, height + 0.04, 1.2), plaster)
        let rail = ModelEntity(mesh: .generateBox(size: SIMD3(opening.extents.x + 0.1, 0.08, 0.14)), materials: [sill])
        rail.position = SIMD3(opening.center.x, opening.min.y - 0.04, opening.max.z + 0.01)
        rail.name = "style-sill"
        group.addChild(rail)
        slab([14.4, 0.108, 0.056], [0, OfficeInterior.floor + 0.054, opening.max.z + 0.027], sill)
        let lintel = SIMD3(opening.extents.x + 0.10, 0.036, 0.086)
        slab(lintel, [opening.center.x, opening.max.y + 0.018, opening.max.z], sill)
        return group
    }

        // Planner shelves can land between the pulled-back camera and the desk. Keep them on the back wall.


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
            if let display = monitor.findEntity(named: "screen"), var panel = display.components[ModelComponent.self],
               let image = VisitAssets.texture("lakeside_window.jpg") {
                let bounds = panel.mesh.bounds
                var contents = panel.mesh.contents
                if bounds.extents.x > 0, bounds.extents.y > 0 {
                    for var model in contents.models {
                        for var part in model.parts {
                            part.textureCoordinates = MeshBuffers.TextureCoordinates(part.positions.map { point in
                                let p = point - bounds.min
                                return SIMD2(p.x / bounds.extents.x, p.y / bounds.extents.y)
                            })
                            model.parts.update(part)
                        }
                        contents.models.update(model)
                    }
                    panel.mesh = (try? MeshResource.generate(from: contents)) ?? panel.mesh
                }
                var wallpaper = PhysicallyBasedMaterial()
                wallpaper.baseColor = .init(tint: VisitPaint.rgb(0.51, 0.52, 0.54), texture: .init(image))
                wallpaper.emissiveColor = .init(color: .white, texture: .init(image))
                wallpaper.emissiveIntensity = 0.11
                wallpaper.roughness = 0.38
                wallpaper.specular = 0.12
                panel.materials = [wallpaper]
                display.components.set(panel)
            }
            node.addChild(monitor)
        } else {
            node.addChild(fallbackMacBook())
        }
        if let mug = RealityFigure.load("coffee_mug.usdz") {
            mug.position = SIMD3(0.10, OfficeInterior.desktop - 0.02, 0.14)
            mug.name = "coffee_mug"
            fillMug(mug)
            node.addChild(mug)
        } else {
            let cup = ModelEntity(mesh: RealityMesh.cylinder(height: 0.11, radius: 0.045), materials: [VisitShaders.material(color: OfficeColor(0xE8D6C4), finish: .ceramic)])
            cup.position = SIMD3(0.10, OfficeInterior.desktop + 0.055, 0.14)
            cup.name = "coffee_mug"
            node.addChild(cup)
        }
        if let lamp = RealityFigure.load("desk_lamp.usdz") {
            lamp.position = SIMD3(0.30, 0.70, -0.12)
            lamp.scale = SIMD3(repeating: 0.72)
            lamp.name = "desk_lamp"
            node.addChild(lamp)
            node.addChild(lampGlow())
            let foot = VisitShaders.material(color: OfficeColor(0xA66947), finish: .satin)
            let base = ModelEntity(mesh: RealityMesh.cylinder(height: 0.018, radius: 0.074), materials: [foot])
            base.position = [0.30, OfficeInterior.desktop + 0.009, -0.12]
            node.addChild(base)
            OfficeInterior.contact(in: node, at: [0.30, OfficeInterior.desktop, -0.12], width: 0.26, depth: 0.25)
        }
        OfficeInterior.contact(in: node, at: [-0.34, OfficeInterior.desktop, 0.02], width: 0.46, depth: 0.34)
        OfficeInterior.contact(in: node, at: [0.10, OfficeInterior.desktop, 0.14], width: 0.19, depth: 0.16)
        node.addChild(foldedLetter())
        node.addChild(newspaper())
        node.addChild(mugSteam())
        return node
    }

    /// The light of the desk lamp, off until it is tapped.
    private static func lampGlow() -> Entity {
        let glow = Entity()
        glow.name = "lamp-glow"
        glow.position = SIMD3(0.24, 0.98, -0.06)
        var light = PointLightComponent(color: VisitPaint.rgb(1, 0.80, 0.55), intensity: 11_000)
        light.attenuationRadius = 1.6
        glow.components.set(light)
        // The bulb itself, just over the lamp's own, so the shade is seen to be lit.
        let bulb = ModelEntity(mesh: .generateSphere(radius: 0.026), materials: [UnlitMaterial(color: OfficeColor(0xFFE6B0).platformColor)])
        bulb.name = "lamp-bulb"
        bulb.position = SIMD3(0.296, 1.197, -0.247) - glow.position
        glow.addChild(bulb)
        glow.isEnabled = false
        return glow
    }

    /// Today's paper, folded once, for the morning briefing. Blocks of grey stand for columns and a picture, so nothing on it can be read as news.
    private static func newspaper() -> Entity {
        let paper = Entity()
        paper.name = "newspaper"
        // In front of the lamp, where neither the mug nor the folded letter covers it from Heron's usual camera.
        paper.position = SIMD3(0.29, OfficeInterior.desktop, 0.20)
        paper.orientation = simd_quatf(angle: 0.22, axis: SIMD3(0, 1, 0))
        let sheet = OfficeColor(0xEFE8D8), ink = OfficeColor(0x8B857A), dark = OfficeColor(0x4A463F)
        for (index, shift) in [Float(0), 0.004].enumerated() {
            let layer = RealityParts.box(SIMD3(0.20 - shift, 0.005, 0.15 - shift), color: sheet, finish: .matte)
            layer.position = SIMD3(0, 0.003 + Float(index) * 0.0055, 0)
            paper.addChild(layer)
        }
        func print(_ x: Float, _ z: Float, _ width: Float, _ depth: Float, _ color: OfficeColor) {
            let mark = RealityParts.box(SIMD3(width, 0.0008, depth), color: color, finish: .matte)
            mark.position = SIMD3(x, 0.0114, z)
            paper.addChild(mark)
        }
        print(0, -0.056, 0.15, 0.014, dark)
        print(-0.045, -0.006, 0.08, 0.052, ink)
        for row in 0..<7 { print(0.048, -0.030 + Float(row) * 0.014, 0.078, 0.005, ink) }
        for row in 0..<3 { print(-0.045, 0.034 + Float(row) * 0.012, 0.08, 0.005, ink) }
        OfficeInterior.contact(in: paper, at: .zero, width: 0.25, depth: 0.20)
        return paper
    }

    private static func fillMug(_ mug: Entity) {
        var glaze = PhysicallyBasedMaterial()
        glaze.baseColor = .init(tint: OfficeColor(0xD9C6A9).platformColor)
        glaze.roughness = 0.31
        glaze.clearcoat = 0.22
        glaze.faceCulling = .none
        func coat(_ node: Entity) {
            if var model = node.components[ModelComponent.self] {
                model.materials = Array(repeating: glaze, count: max(1, model.materials.count))
                node.components.set(model)
            }
            for child in node.children { coat(child) }
        }
        coat(mug)
        let bounds = mug.visualBounds(relativeTo: mug)
        let radius = -bounds.min.x, top = bounds.max.y
        guard radius > 0 else { return }
        let depth = max(0.005, 0.11 * radius)
        var points: [SIMD3<Float>] = []
        var triangles: [UInt32] = []
        let sides = 22
        for i in 0...sides {
            let angle = Float(i) * 2 * .pi / Float(sides)
            let edge = SIMD3(cos(angle), 0, sin(angle)) * radius
            let center = SIMD3<Float>(0, top, 0)
            let inner = center + edge * 0.89
            points += [center + edge, inner, inner - SIMD3(0, depth, 0)]
            if i == 0 { continue }
            for offset: UInt32 in 0...1 {
                let a = UInt32(i - 1) * 3 + offset
                triangles += [a, a + 1, a + 3, a + 1, a + 4, a + 3]
            }
        }
        var lip = MeshDescriptor(name: "mug-rim")
        lip.positions = MeshBuffers.Positions(points)
        lip.primitives = .triangles(triangles)
        if let mesh = try? MeshResource.generate(from: [lip]) {
            mug.addChild(ModelEntity(mesh: mesh, materials: [glaze]))
        }
        var coffee = PhysicallyBasedMaterial()
        coffee.baseColor = .init(tint: OfficeColor(0x462416).platformColor)
        coffee.roughness = 0.34
        coffee.specular = 0.22
        let liquid = ModelEntity(mesh: RealityMesh.cylinder(height: depth, radius: radius * 0.91, sides: sides),
                                 materials: [coffee])
        liquid.name = "coffee-surface"
        liquid.position.y = top - 1.18 * depth
        mug.addChild(liquid)
    }

    /// Golden paper airplane, about 0.28 m across, hovering over the front-right of the walnut desk.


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


    /// Solid walnut desk with a grained top and legs. The school-desk USDZ stays unused here.
    private static func walnutDesk() -> Entity {
        let desk = Entity()
        desk.name = "walnut-desk"
        var walnut = textured(albedo: "desk_walnut_albedo.jpg", normal: "desk_walnut_normal.jpg",
                              roughness: "desk_walnut_roughness.jpg", metallic: 0)
        walnut.specular = 0.19
        let top = OfficeInterior.block(desk, "tabletop", [1.22, 0.06, 0.68],
                                       [0, OfficeInterior.desktop - 0.03, 0], walnut, radius: 0.016)
        let edge = VisitShaders.material(color: OfficeColor(0x694735), finish: .wood)
        OfficeInterior.block(top, "apron", [1.09, 0.068, 0.535], [0, -0.063, 0], edge, radius: 0.009)
        let height = OfficeInterior.desktop - 0.06 - OfficeInterior.rugTop
        let side: Float = 0.065
        let leg = RealityMesh.roundedBox(size: [side, height, side], cornerRadius: 0.009)
        let footprint = SIMD2<Float>(repeating: side * Float(2).squareRoot())
        for x: Float in [-0.52, 0.52] {
            for z: Float in [-0.26, 0.26] {
                let support = ModelEntity(mesh: leg, materials: [walnut])
                support.position = SIMD3(x, OfficeInterior.rugTop + height * 0.5, z)
                desk.addChild(support)
                OfficeInterior.contact(in: desk, at: [x, OfficeInterior.rugTop, z], footprint: footprint)
            }
        }
        return desk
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

    private static func window(_ plan: OfficePlan, opening: BoundingBox, night: Bool) -> Entity {
        let group = Entity()
        group.name = "window:" + plan.style
        let center = opening.center, size = opening.extents
            // Fit the panorama behind the wall. The opening crops the sky and water.
        OfficeWindow(opening: opening, style: plan.style, view: plan.view, night: night).install(in: group)
        var glass = PhysicallyBasedMaterial()
        glass.baseColor = .init(tint: VisitPaint.rgb( 0.96,  0.98,  1,  0.05))
        glass.roughness = 0.02
        glass.metallic = 0.0
        glass.blending = .transparent(opacity: 0.05)
        glass.opacityThreshold = nil
        let pane = ModelEntity(mesh: .generateBox(size: SIMD3(size.x, size.y, 0.008)), materials: [glass])
        pane.position = SIMD3(center.x, center.y, opening.min.z + 0.012)
        pane.name = "window-glass"
        group.addChild(pane)
        let trim = VisitShaders.material(color: OfficeColor(0x8A6238), finish: .wood)
        let width: Float = 0.051
        let span = size.x - width
        let mullionMesh = RealityMesh.roundedBox(size: SIMD3(width, size.y, 0.05), cornerRadius: width / 4)
        for offset: Float in [-0.50, -0.31, -0.12, 0.19, 0.50] {
            let mullion = ModelEntity(mesh: mullionMesh, materials: [trim])
            mullion.position = SIMD3(center.x + offset * span, center.y, opening.max.z - 0.01)
            group.addChild(mullion)
        }
        let railMesh = RealityMesh.roundedBox(size: SIMD3(span, width, 0.05), cornerRadius: width / 4)
        let rail = ModelEntity(mesh: railMesh, materials: [trim])
        rail.position = SIMD3(center.x, opening.max.y - 0.30, opening.max.z)
        group.addChild(rail)
        return group
    }

    private static func dressing(around opening: BoundingBox) -> Entity {
        let group = Entity()
        group.name = "dressing"
        let center = SIMD3(opening.center.x, opening.max.y + 0.26, opening.max.z + 0.048)
        let oak = VisitShaders.material(color: OfficeColor(0x624834), finish: .wood)
        let rail = ModelEntity(mesh: RealityMesh.roundedBox(size: [2.18, 0.42, 0.096], cornerRadius: 0.024), materials: [oak])
        rail.name = "schedule-rail"
        rail.position = center
        group.addChild(rail)
        let cardMesh = RealityMesh.roundedBox(size: SIMD3(0.62, 0.34, 0.018), cornerRadius: 0.008)
        let pin = MeshResource.generateSphere(radius: 0.027)
        let line = MeshResource.generateBox(size: SIMD3(0.35, 0.019, 0.004))
        let ink = UnlitMaterial(color: OfficeColor(0x596360).platformColor)
        var paper = PhysicallyBasedMaterial()
        paper.baseColor = .init(tint: OfficeColor(0xF2E6CD).platformColor)
        paper.emissiveColor = .init(color: OfficeColor(0xF6DAB1).platformColor)
        paper.emissiveIntensity = 0.14
        paper.roughness = 0.88
        for (index, color) in [0xB74B31, 0x28635B, 0xBC792F].enumerated() {
            let card = ModelEntity(mesh: cardMesh, materials: [paper])
            card.position = center + SIMD3(Float(index - 1) * 0.71, 0, 0.057)
            card.name = "task-card"
            let tack = ModelEntity(mesh: pin, materials: [UnlitMaterial(color: OfficeColor(UInt32(color)).platformColor)])
            tack.position = SIMD3(0, 0.113, 0.024)
            card.addChild(tack)
            for row in 0..<2 {
                let stroke = ModelEntity(mesh: line, materials: [ink])
                stroke.scale.x = row == 0 ? 1 : 0.68
                stroke.position = SIMD3((stroke.scale.x - 1) * 0.175, 0.016 - Float(row) * 0.08, 0.011)
                card.addChild(stroke)
            }
            group.addChild(card)
        }
        return group
    }

    private static func skyDome(night: Bool, style: String) -> Entity? {
        guard let texture = VisitAssets.texture("kloofendal_48d_partly_cloudy_puresky_1k.png") else { return nil }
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
        if let texture = VisitAssets.texture(albedo) {
            mat.baseColor = .init(tint: .white, texture: .init(texture))
        }
        if let texture = VisitAssets.texture(normal) {
            mat.normal = .init(texture: .init(texture))
        }
        if let texture = VisitAssets.texture(roughness) {
            mat.roughness = .init(texture: .init(texture))
        } else {
            mat.roughness = 0.4
        }
        mat.metallic = .init(floatLiteral: metallic)
        return mat
    }

    private static func applyTexture(_ node: ModelEntity, floor: Bool) {
        guard var model = node.model else { return }
        var finish = textured(
            albedo: floor ? "floor_walnut_albedo.jpg" : "wall_timber_albedo.jpg",
            normal: floor ? "floor_walnut_normal.jpg" : "wall_timber_normal.jpg",
            roughness: floor ? "floor_walnut_roughness.jpg" : "wall_timber_roughness.jpg",
            metallic: floor ? 0.04 : 0.02
        )
        if floor {
            finish.specular = 0.075
            finish.metallic = .init(floatLiteral: 0)
            finish.emissiveColor = .init(color: OfficeColor(0xC49975).platformColor)
            finish.emissiveIntensity = 0.042
            finish.baseColor = .init(tint: VisitPaint.rgb(0.91, 0.88, 0.86, 1), texture: finish.baseColor.texture)
        }
        model.materials = [finish]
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

    static func solid(_ part: OfficePart, boxMesh: ((SIMD3<Float>, Float) -> MeshResource)? = nil) -> ModelEntity? {
        let n = part.numbers, finish = PBRFinish.inferred(kind: part.kind, color: part.color)
        let material = VisitShaders.material(color: part.color, finish: finish)
        let node: ModelEntity
        switch (part.kind, n.count) {
        case ("box", 10):
            let size = SIMD3(n[0], n[1], n[2]), radius = min(n[6], min(n[0], n[1], n[2]) / 4)
            let mesh = boxMesh?(size, radius) ?? .generateBox(size: size, cornerRadius: radius)
            node = ModelEntity(mesh: mesh, materials: [material])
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
