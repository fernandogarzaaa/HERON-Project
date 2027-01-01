#if (os(iOS) || os(macOS)) && canImport(RealityKit)
import HeronAvatar
import RealityKit
import simd

private struct OfficeFacets {
    typealias Point = SIMD3<Float>
    var vertices: [Point] = []
    var normals: [Point] = []

    mutating func face(_ a: Point, _ b: Point, _ c: Point) {
        let normal = simd_normalize(simd_cross(b - a, c - a))
        vertices += [a, b, c]
        normals += [normal, normal, normal]
    }

    @MainActor
    func attach(to parent: Entity, name: String, material: any Material) {
        var mesh = MeshDescriptor(name: name)
        mesh.positions = MeshBuffers.Positions(vertices)
        mesh.normals = MeshBuffers.Normals(normals)
        mesh.primitives = .triangles(vertices.indices.map { UInt32($0) })
        guard let resource = try? MeshResource.generate(from: [mesh]) else { return }
        let node = ModelEntity(mesh: resource, materials: [material])
        node.name = name
        parent.addChild(node)
    }
}

extension RealityOffice {
    static func foldedLetter() -> Entity {
        let airplane = Entity()
        airplane.name = "paper_airplane"
        airplane.position = SIMD3(0.466, 0.826, 0.25)
        airplane.scale = [0.70, 0.70, 0.70]
        var paper = PhysicallyBasedMaterial()
        paper.baseColor = .init(tint: OfficeColor(0xFFD284).platformColor)
        paper.roughness = 0.73
        paper.emissiveColor = .init(color: OfficeColor(0xFFAD4F).platformColor)
        paper.emissiveIntensity = 0.24
        paper.faceCulling = .none
        var folds = OfficeFacets()
        let tip = SIMD3<Float>(-0.153, 0.047, 0.054)
        let keel = SIMD3<Float>(0.115, -0.050, -0.052)
        for side: Float in [-1, 1] {
            let seam = SIMD3<Float>(0.112, 0.012, -0.052 + side * 0.021)
            let wing = SIMD3<Float>(0.136 + side * 0.042, 0.052 - side * 0.026, -0.052 + side * 0.130)
            if side > 0 {
                folds.face(tip, wing, seam)
                folds.face(tip, seam, keel)
            } else {
                folds.face(tip, seam, wing)
                folds.face(tip, keel, seam)
            }
        }
        folds.attach(to: airplane, name: "folded-paper", material: paper)
        return airplane
    }
}

@MainActor
struct OfficeWindow {
    let opening: BoundingBox
    let style: String
    let view: String
    let night: Bool

    func install(in window: Entity) {
        let span = opening.extents.x + 1.10
        let origin = SIMD3(opening.center.x, opening.min.y, opening.min.z - 0.60)
        if RealityOffice.realLook, photograph(in: window, width: span, at: origin + SIMD3(0, 0.46, 0)) { return }
        var sky = UnlitMaterial()
        if view == "space" {
            sky.color = .init(tint: OfficeColor(0x192B47).platformColor)
        } else if let clouds = VisitAssets.texture(SceneLighting.hdriFallback) {
            let tint = night ? VisitPaint.rgb(0.36, 0.47, 0.64) : VisitPaint.rgb(1, 0.98, 0.91)
            sky.color = .init(tint: tint, texture: .init(clouds))
        } else {
            sky.color = .init(tint: OfficeColor(night ? 0x354562 : 0xB4D1DF).platformColor)
        }
        let backdrop = ModelEntity(mesh: panorama(width: span), materials: [sky])
        backdrop.position = origin + SIMD3(0, 0.46, 0)
        backdrop.name = "window-vista"
        window.addChild(backdrop)

        let scenery = Entity()
        scenery.name = "window-landscape"
        scenery.position = origin
        window.addChild(scenery)
        if view == "space" {
            orbit(in: scenery)
            return
        }
        let snow = view == "snow"
        let coast = view == "sea"
        let half = span * 0.5
        let height: Float = coast ? 0.06 : 0.36
        var peaks = OfficeFacets(), hills = OfficeFacets(), trees = OfficeFacets()
        let steps = 144
        func crest(_ x: Float) -> Float {
            0.56 + height * (0.78 + 0.41 * sin(2.2 * x) + 0.16 * sin(5.3 * x) + 0.06 * cos(17 * x))
        }
        func edge(_ x: Float) -> Float {
            0.47 + height * (0.42 + 0.23 * sin(1.72 * x + 0.64) + 0.12 * sin(3.8 * x))
        }
        for i in 0..<steps {
            let x = span * Float(i) / Float(steps) - half
            let next = span * Float(i + 1) / Float(steps) - half
            let a = SIMD3<Float>(x, 0.45, 0.15)
            let b = SIMD3<Float>(next, 0.45, 0.15)
            let l = SIMD3<Float>(x, crest(x), 0.04)
            let r = SIMD3<Float>(next, crest(next), 0.04)
            peaks.face(a, b, r)
            peaks.face(a, r, l)
            let c = SIMD3<Float>(x, 0.42, 0.28)
            let d = SIMD3<Float>(next, 0.42, 0.28)
            let u = SIMD3<Float>(x, edge(x), 0.18)
            let v = SIMD3<Float>(next, edge(next), 0.18)
            hills.face(c, d, v)
            hills.face(c, v, u)
            if !coast, i % 2 == 0 {
                let scale = 0.46 + 0.34 * sin(2.08 * x) + 0.17 * cos(13 * x)
                let h = (view == "forest" ? 0.44 : 0.27) * scale
                if view == "city" {
                    let corner = SIMD3<Float>(x, 0.46, 0.30)
                    let width = SIMD3<Float>(0.134, 0, 0)
                    let rise = SIMD3<Float>(0, 0.10 + h + 0.07 * sin(37 * x), 0)
                    trees.face(corner, corner + width, corner + rise)
                    trees.face(corner + rise, corner + width, corner + rise + width)
                } else {
                    for tier in 0..<3 {
                        let y = 0.44 + h * Float(tier) * 0.24
                        let width = h * (0.32 - Float(tier) * 0.06)
                        let top = SIMD3<Float>(x, y + h * 0.56, 0.29)
                        let ridge = SIMD3<Float>(x, y, 0.34)
                        trees.face([x - width, y, 0.29], ridge, top)
                        trees.face(ridge, [x + width, y, 0.29], top)
                    }
                }
            }
        }
        peaks.attach(to: scenery, name: "far-ridge", material: haze(snow ? 0xE7EFF2 : 0xA5B9C8))
        hills.attach(to: scenery, name: "headland", material: haze(snow ? 0x92A6B6 : 0x739393))
        if !coast {
            trees.attach(to: scenery, name: "shoreline", material: haze(view == "city" ? 0x627484 : 0x426D65))
        }
        var ripples = OfficeFacets()
        for i in 0..<42 {
            let x = 4.53 * sin(Float(i) * 7.82)
            let y = 0.04 + 0.39 * Float((i * 11) % 43) / 43
            let length: Float = 0.035 + Float(i % 5) * 0.029
            ripples.face([x - length, y, 0.37], [x + length, y, 0.37], [x, y + 0.012, 0.37])
        }
        ripples.attach(to: scenery, name: "lake-ripples", material: haze(0xB9CECE))
        if view == "hills" || coast {
            var sails = OfficeFacets()
            sails.face([2.14, 0.301, 0.48], [2.276, 0.301, 0.50], [2.276, 0.562, 0.48])
            sails.face([2.29, 0.308, 0.48], [2.37, 0.308, 0.50], [2.29, 0.502, 0.48])
            sails.attach(to: scenery, name: "sails", material: haze(0xFFF4D9))
            var hull = OfficeFacets()
            hull.face([2.12, 0.289, 0.50], [2.26, 0.244, 0.53], [2.40, 0.289, 0.50])
            hull.attach(to: scenery, name: "hull", material: haze(0xA96043))
        }
    }

    /// The real 3D place on the sheet behind the glass. False when it can't be drawn.
    private func photograph(in window: Entity, width: Float, at position: SIMD3<Float>) -> Bool {
        let place = RealityOfficeOutside.place(style: style, view: view)
        guard let picture = RealityOfficeOutside.picture(place, night: night),
              let texture = try? TextureResource.generate(from: picture, options: .init(semantic: .color)) else { return false }
        var seen = UnlitMaterial()
        seen.color = .init(tint: .white, texture: .init(texture))
        let sheet = ModelEntity(mesh: panorama(width: width, crop: 0), materials: [seen])
        sheet.position = position
        sheet.name = "window-vista"
        window.addChild(sheet)
        return true
    }

    private func haze(_ hex: UInt32) -> PhysicallyBasedMaterial {
        var material = PhysicallyBasedMaterial()
        let color = OfficeColor(hex)
        let tint = night ? OfficeColor(rgb: color.rgb * SIMD3(0.14, 0.22, 0.32)) : color
        material.baseColor = .init(tint: tint.platformColor)
        material.emissiveColor = .init(color: tint.platformColor)
        material.emissiveIntensity = 0.38
        material.roughness = .init(floatLiteral: 1)
        material.specular = .init(floatLiteral: 0)
        return material
    }

    /// `crop` leaves out that much of the picture at the top and at the bottom.
    private func panorama(width: Float, crop: Float = 1.0 / 6) -> MeshResource {
        let w = width / 2, h = width / 6
        var mesh = MeshDescriptor(name: "sky-reflection")
        mesh.positions = MeshBuffers.Positions([SIMD3(-w, -h, 0), SIMD3(w, -h, 0), SIMD3(w, h, 0), SIMD3(-w, h, 0)])
        mesh.normals = MeshBuffers.Normals(Array(repeating: SIMD3<Float>(0, 0, 1), count: 4))
        mesh.textureCoordinates = MeshBuffers.TextureCoordinates([
            SIMD2<Float>(0, crop), SIMD2<Float>(1, crop),
            SIMD2<Float>(1, 1 - crop), SIMD2<Float>(0, 1 - crop),
        ])
        mesh.primitives = .triangles([0, 1, 2, 0, 2, 3])
        return (try? MeshResource.generate(from: [mesh])) ?? .generatePlane(width: width, height: width / 3)
    }

    private func orbit(in scenery: Entity) {
        var stars = OfficeFacets()
        for i in 0..<70 {
            let x = 4.48 * sin(Float(i) * 8.312)
            let y = 0.72 + 0.71 * cos(Float(i) * 2.56)
            stars.face([x - 0.012, y, 0.06], [x + 0.012, y, 0.06], [x, y + 0.019, 0.06])
        }
        stars.attach(to: scenery, name: "stars", material: UnlitMaterial(color: OfficeColor.cream.platformColor))
        let planet = ModelEntity(mesh: .generateSphere(radius: 0.22), materials: [haze(0x81B3D3)])
        planet.position = [2.24, 0.88, 0.33]
        planet.name = "planet"
        scenery.addChild(planet)
    }
}
#endif
