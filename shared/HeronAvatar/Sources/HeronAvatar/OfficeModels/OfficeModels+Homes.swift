import Foundation
import SceneKit
import simd

// The homes on the lake and the things beside them, as real objects for a place drawn in 3D.
//
// They are read from the same list of simple solids the flat homes are drawn from (`places.json`), and each solid is built
// as what it stands for: a plank, a log, a tent side, a rug, a leaf. So every scene's homes keep their footprints, heights,
// standing spots and colours, and a solid nobody recognises still comes out as itself with rounded edges.

extension OfficeModels {
    /// One solid of a home. The sizes are those of `places.json`: a box's width, height, depth and corner; a cylinder's
    /// top, bottom and height; a ball's three radii; a cone's radius and height.
    public struct HomeSolid: Sendable, Equatable {
        public enum Kind: String, Sendable { case box, cylinder, ball, cone }

        public var kind: Kind
        public var color: UInt32
        public var at: SIMD3<Float>
        public var size: [Float]
        public var turn: SIMD3<Float>

        public init(kind: Kind, color: UInt32, at: SIMD3<Float>, size: [Float], turn: SIMD3<Float>) {
            (self.kind, self.color, self.at, self.size, self.turn) = (kind, color, at, size, turn)
        }
    }

    private static var homes: [String: SCNNode] = [:]
    private static var homeSurfaces: [String: SCNMaterial] = [:]

    /// A home or a thing built from its solids. Copies share their shapes and surfaces.
    public static func home(_ solids: [HomeSolid], night: Bool) -> SCNNode {
        let key = (night ? "night" : "day") + solids.map { "\($0.kind.rawValue) \($0.color) \($0.at) \($0.size) \($0.turn)" }.joined(separator: ";")
        if let known = homes[key] { return known.clone() }
        var build = HomeBuild(solids: solids, night: night)
        build.run()
        let node = build.node()
        node.name = "home.built"
        homes[key] = node
        return node.clone()
    }

    /// Matte paper with a little tooth. A new one each time, since a boat colours its own.
    public static func paper() -> SCNMaterial {
        let grain = PlaceScenery.textured(
            side: 128, across: 5, along: 5, relief: 0.7,
            height: { x, y in
                PlaceScenery.noise(x, y, side: 128, cells: 40, seed: 91) * 0.7 + PlaceScenery.noise(x, y, side: 128, cells: 9, seed: 92) * 0.3
            },
            color: { _, _, _ in SIMD3<Float>(1, 1, 1) }, rough: { _, _, h in 0.93 - h * 0.05 })
        grain.isDoubleSided = true
        return grain
    }

    /// A folded paper boat: a hull and a peak, each a leaf of paper with a little thickness and soft creases.
    public static func paperBoat(paper: SCNMaterial, sail: SCNMaterial) -> SCNNode {
        let bow = SIMD3<Float>(-0.34, 0.17, 0), stern = SIMD3<Float>(0.34, 0.17, 0)
        var hull = HomeMesh(), peak = HomeMesh()
        /// A face of the fold: two skins a sheet's thickness apart, dished a little so the creases catch the light.
        func face(_ mesh: inout HomeMesh, _ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>, out: SIMD3<Float>) {
            let way = simd_normalize(out)
            let middle: SIMD3<Float> = (a + b + c) / 3 - way * 0.007
            for skin: Float in [-1, 1] {
                let lift = way * (skin * 0.0025)
                for (from, to) in [(a, b), (b, c), (c, a)] { mesh.leaf(from + lift, to + lift, middle + lift, out: way * skin) }
            }
        }
        for z: Float in [-1, 1] {
            let rim = SIMD3<Float>(0, 0.11, 0.13 * z), left = SIMD3<Float>(-0.19, 0, 0.02 * z), right = SIMD3<Float>(0.19, 0, 0.02 * z)
            let out = SIMD3<Float>(0, 0.2, z)
            face(&hull, left, right, rim, out: out)
            face(&hull, left, rim, bow, out: out)
            face(&hull, right, stern, rim, out: out)
            // The rim is turned over once, which reads as the edge of the sheet.
            let drop = SIMD3<Float>(0, -0.016, 0.005 * z)
            hull.leaf(bow, rim, rim + drop, out: out)
            hull.leaf(rim, stern, rim + drop, out: out)
            face(&peak, SIMD3(-0.17, 0.09, 0.035 * z), SIMD3(0.17, 0.09, 0.035 * z), SIMD3(0, 0.36, 0), out: out)
        }
        // The keel closes the bottom.
        hull.leaf(SIMD3(-0.19, 0, -0.02), SIMD3(0.19, 0, -0.02), SIMD3(0.19, 0, 0.02), out: SIMD3(0, -1, 0))
        hull.leaf(SIMD3(-0.19, 0, -0.02), SIMD3(0.19, 0, 0.02), SIMD3(-0.19, 0, 0.02), out: SIMD3(0, -1, 0))
        let node = SCNNode()
        for (mesh, paint) in [(hull, paper), (peak, sail)] {
            let child = SCNNode(geometry: mesh.geometry(paint))
            child.castsShadow = true
            node.addChildNode(child)
        }
        return node
    }

    // MARK: Surfaces of the homes

    /// Sand, snow, stone and soil: one grainy surface, coloured by each point.
    fileprivate static var grainStuff: Stuff {
        homeStuff("grain") {
            PlaceScenery.textured(
                side: 128, across: 2.5, along: 2.5, relief: 1.6,
                height: { x, y in
                    PlaceScenery.noise(x, y, side: 128, cells: 11, seed: 71) * 0.5 + PlaceScenery.noise(x, y, side: 128, cells: 43, seed: 72) * 0.5
                },
                color: { _, _, h in SIMD3<Float>(repeating: 0.86 + h * 0.14) },
                rough: { _, _, h in 0.95 - h * 0.08 })
        }
    }

    /// Leaves and petals, seen from both sides.
    fileprivate static var leafStuff: Stuff {
        homeStuff("leaf") {
            let material = PlaceScenery.finish(SIMD3<Float>(1, 1, 1), rough: 0.5)
            material.isDoubleSided = true
            return material
        }
    }

    /// A lamp's glass, which shines by night.
    fileprivate static func glowStuff(_ color: UInt32, night: Bool) -> Stuff {
        homeStuff("glow \(color) \(night)") {
            let material = PlaceScenery.finish(OfficeColor(color).rgb, rough: 0.25)
            if night { material.emission.contents = OfficeColor(color).platformColor }
            return material
        }
    }

    private static func homeStuff(_ name: String, _ build: () -> SCNMaterial) -> Stuff {
        let key = "home " + name
        if let known = homeSurfaces[key] { return Stuff(key: key, material: known) }
        let material = build()
        homeSurfaces[key] = material
        return Stuff(key: key, material: material)
    }
}

/// Triangles for what a box or a turned shape can't make: cloth, leaves, lumps and rope.
private struct HomeMesh {
    private var points: [SIMD3<Float>] = []
    private var normals: [SIMD3<Float>] = []
    private var spots: [SIMD2<Float>] = []
    private var tints: [SIMD4<Float>] = []
    private var indices: [UInt32] = []

    var isEmpty: Bool { indices.isEmpty }

    private mutating func corner(_ at: SIMD3<Float>, _ out: SIMD3<Float>, _ tint: SIMD3<Float>) {
        points.append(at)
        normals.append(out)
        // Measured in metres along the two flattest directions, so a surface's picture is never squeezed to a line.
        let flat = simd_abs(out)
        let spot: SIMD2<Float> = flat.y >= flat.x && flat.y >= flat.z ? SIMD2(at.x, at.z)
            : flat.x >= flat.z ? SIMD2(at.z, at.y) : SIMD2(at.x, at.y)
        spots.append(spot)
        tints.append(SIMD4(tint.x, tint.y, tint.z, 1))
    }

    /// One flat three-cornered piece, its front toward `out`.
    mutating func leaf(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>, out: SIMD3<Float>, tint: SIMD3<Float> = SIMD3<Float>(1, 1, 1)) {
        var normal = simd_cross(b - a, c - a)
        guard simd_length_squared(normal) > 1e-14 else { return }
        normal = simd_normalize(normal)
        let turned = simd_dot(normal, out) < 0
        if turned { normal = -normal }
        let start = UInt32(points.count)
        for p in [a, b, c] { corner(p, normal, tint) }
        indices.append(start)
        indices.append(turned ? start + 2 : start + 1)
        indices.append(turned ? start + 1 : start + 2)
    }

    /// A smooth sheet of `rows` by `columns` points. `at` gives a point and roughly which way it faces.
    mutating func sheet(_ rows: Int, _ columns: Int, tint: SIMD3<Float> = SIMD3<Float>(1, 1, 1),
                        _ at: (Int, Int) -> (SIMD3<Float>, SIMD3<Float>)) {
        var places: [SIMD3<Float>] = [], outs: [SIMD3<Float>] = []
        for r in 0..<rows {
            for c in 0..<columns {
                let (p, out) = at(r, c)
                places.append(p)
                outs.append(out)
            }
        }
        var sums = [SIMD3<Float>](repeating: SIMD3<Float>(0, 0, 0), count: places.count)
        var order: [Int] = []
        for r in 0..<(rows - 1) {
            for c in 0..<(columns - 1) {
                let a = r * columns + c, b = a + 1, d = a + columns, e = d + 1
                for triple in [(a, d, b), (b, d, e)] {
                    let i = triple.0
                    var j = triple.1, k = triple.2
                    var face = simd_cross(places[j] - places[i], places[k] - places[i])
                    if simd_length_squared(face) < 1e-16 { continue }
                    let want: SIMD3<Float> = outs[i] + outs[j] + outs[k]
                    if simd_dot(face, want) < 0 {
                        swap(&j, &k)
                        face = -face
                    }
                    sums[i] += face
                    sums[j] += face
                    sums[k] += face
                    order += [i, j, k]
                }
            }
        }
        let first = points.count
        for i in places.indices {
            let long = simd_length(sums[i])
            let normal: SIMD3<Float> = long > 1e-10 ? sums[i] / long : simd_normalize(outs[i] + SIMD3<Float>(0, 1e-5, 0))
            corner(places[i], normal, tint)
        }
        indices += order.map { UInt32(first + $0) }
    }

    /// A rope or a rib along `path`.
    mutating func tube(_ path: [SIMD3<Float>], _ radius: Float, sides: Int = 4, tint: SIMD3<Float> = SIMD3<Float>(1, 1, 1)) {
        guard path.count > 1 else { return }
        sheet(path.count, sides + 1, tint: tint) { r, c in
            let along = simd_normalize(path[min(r + 1, path.count - 1)] - path[max(r - 1, 0)])
            let help: SIMD3<Float> = abs(along.y) < 0.9 ? SIMD3(0, 1, 0) : SIMD3(1, 0, 0)
            let a = simd_normalize(simd_cross(along, help)), b = simd_cross(along, a)
            let angle = Float(c) / Float(sides) * 2 * Float.pi
            let out: SIMD3<Float> = a * cos(angle) + b * sin(angle)
            return (path[r] + out * radius, out)
        }
    }

    /// An egg-shaped lump. `rough` makes its outline uneven; its top stays where it is, since someone may stand there.
    mutating func lump(_ at: SIMD3<Float>, _ radii: SIMD3<Float>, sides: Int, rows: Int, rough: Float = 0,
                       turn: simd_quatf, tint: SIMD3<Float>) {
        let seed = at.x * 7.3 + at.z * 3.1
        sheet(rows + 1, sides + 1, tint: tint) { r, c in
            let down = Float(r) / Float(rows) * Float.pi, around = Float(c % sides) / Float(sides) * 2 * Float.pi
            let wobble: Float = 1 + rough * (sin(3 * around + seed) * 0.65 + sin(7 * around + seed * 2) * 0.35) * sin(down)
            let n = SIMD3<Float>(sin(down) * cos(around), cos(down), sin(down) * sin(around))
            let p = n * radii * SIMD3<Float>(wobble, 1, wobble)
            return (at + turn.act(p), turn.act(simd_normalize(n / radii)))
        }
    }

    func geometry(_ material: SCNMaterial) -> SCNGeometry {
        let places = SCNGeometrySource(vertices: points.map { SCNVector3($0.x, $0.y, $0.z) })
        let facing = SCNGeometrySource(normals: normals.map { SCNVector3($0.x, $0.y, $0.z) })
        let mapped = SCNGeometrySource(textureCoordinates: spots.map { CGPoint(x: Double($0.x), y: Double($0.y)) })
        let paint = tints.withUnsafeBufferPointer { Data(buffer: $0) }
        let painted = SCNGeometrySource(data: paint, semantic: .color, vectorCount: tints.count, usesFloatComponents: true,
                                        componentsPerVector: 4, bytesPerComponent: MemoryLayout<Float>.size, dataOffset: 0,
                                        dataStride: MemoryLayout<SIMD4<Float>>.stride)
        let geometry = SCNGeometry(sources: [places, facing, mapped, painted],
                                   elements: [SCNGeometryElement(indices: indices, primitiveType: .triangles)])
        geometry.materials = [material]
        return geometry
    }
}

/// Builds one home, solid by solid.
@MainActor
private struct HomeBuild {
    typealias Solid = OfficeModels.HomeSolid

    let solids: [Solid]
    let night: Bool
    private var kit = OfficeKit()
    private var order: [String] = []
    private var meshes: [String: HomeMesh] = [:]
    private var materials: [String: SCNMaterial] = [:]
    /// Parasol gores, float rings and string lamps are drawn together once all of them are known.
    private var gores: [Solid] = []
    private var float: [Solid] = []
    private var bulbs: [Solid] = []

    private static let rope: UInt32 = 0xC9B183

    init(solids: [Solid], night: Bool) {
        (self.solids, self.night) = (solids, night)
    }

    mutating func run() {
        for one in solids {
            switch one.kind {
            case .box: box(one)
            case .cylinder: cylinder(one)
            case .ball: ball(one)
            case .cone: cone(one)
            }
        }
        lashings()
        canopy()
        ringFloat()
        string()
    }

    func node() -> SCNNode {
        let root = kit.node()
        for key in order {
            guard let mesh = meshes[key], let material = materials[key], !mesh.isEmpty else { continue }
            let child = SCNNode(geometry: mesh.geometry(material))
            child.castsShadow = true
            root.addChildNode(child)
        }
        return root
    }

    private mutating func custom(_ stuff: OfficeModels.Stuff, _ add: (inout HomeMesh) -> Void) {
        if meshes[stuff.key] == nil {
            order.append(stuff.key)
            materials[stuff.key] = stuff.material
        }
        add(&meshes[stuff.key, default: HomeMesh()])
    }

    // MARK: What a colour means

    private static func rgb(_ hex: UInt32) -> SIMD3<Float> { OfficeColor(hex).rgb }

    private static func isWood(_ hex: UInt32) -> Bool {
        let c = rgb(hex), red: Float = max(c.x, 0.001), warm: Float = c.y / red, cool: Float = c.z / red
        return warm >= 0.38 && warm <= 0.82 && cool >= 0.1 && cool <= 0.57 && c.x >= 0.05 && c.x <= 0.82
    }

    private static func isGreen(_ hex: UInt32) -> Bool {
        let c = rgb(hex)
        return c.y > c.x * 1.15 && c.y > c.z * 1.15
    }

    private static func near(_ size: [Float], _ other: [Float]) -> Bool {
        size.count >= other.count && zip(size, other).allSatisfy { abs($0 - $1) < 0.002 }
    }

    private static func turn(_ one: Solid) -> simd_quatf { OfficeShape.rotation(one.turn.x, one.turn.y, one.turn.z) }

    // MARK: Boxes

    private static func isPlank(_ one: Solid) -> Bool {
        one.kind == .box && one.size.count == 4 && abs(one.size[1] - 0.09) < 0.002 && one.size[2] > 1 && one.size[0] < 0.4
    }

    private mutating func box(_ one: Solid) {
        guard one.size.count == 4 else { return }
        let w = one.size[0], h = one.size[1], d = one.size[2], corner = one.size[3]
        let q = Self.turn(one), color = Self.rgb(one.color), wood = Self.isWood(one.color)
        if Self.isPlank(one) { return plank(one) }
        if one.color == 0x3A4656 && Self.near(one.size, [0.38, 0.02, 0.24]) { return keyboard(one) }
        if one.color == 0x3A4656 && Self.near(one.size, [0.38, 0.24, 0.02]) { return lid(one) }
        if w <= 0.06 && h >= 0.6 && d >= 0.5 { return tentSide(one) }
        if Self.near(one.size, [0.09, 0.02, 0.025]) { return tassel(one) }
        if d <= 0.015 && w >= 0.25 && h >= 0.12 { return flag(one) }
        if one.color == 0xFFE9C4 { return lantern(one) }
        if wood && w >= 0.55 && w <= 0.75 && h >= 0.28 && d >= 0.3 { return campDesk(one) }
        if wood && min(w, h, d) >= 0.13 && max(w, h, d) <= 0.36 { return crate(one) }
        if h <= 0.06 && w >= 0.18 && d >= 0.18 { return rug(one) }
        if wood {
            kit.draw(OfficeModels.wood(color)) { m in
                m.box(v3(w, h, d), one.at, bevel: max(0.006, corner), soft: h < 0.05 ? 1 : 2, turn: q)
            }
        } else if w >= 0.4 && d >= 0.4 && h <= 0.12 {
            kit.draw(OfficeModels.fabric(color)) { m in m.box(v3(w, h, d), one.at, bevel: h * 0.45, soft: 2, turn: q) }
        } else if min(w, h, d) < 0.015 {
            kit.draw(OfficeModels.coat) { m in m.box(v3(w, h, d), one.at, tint: color, bevel: 0.002, soft: 0, turn: q) }
        } else {
            kit.draw(OfficeModels.coat) { m in m.box(v3(w, h, d), one.at, tint: color, bevel: max(0.006, corner), turn: q) }
        }
    }

    /// A weathered board with nail heads. Its top stays exactly where the flat one's was.
    private mutating func plank(_ one: Solid) {
        let w = one.size[0], h = one.size[1], d = one.size[2], at = one.at
        let seed = sin(at.x * 91.7 + Float(one.color % 97))
        let grey: Float = 0.9 + seed * 0.09
        let long = d - 0.03 + sin(at.x * 53) * 0.028
        kit.draw(OfficeModels.wood(Self.rgb(one.color))) { m in
            m.box(v3(w - 0.012, h, long), v3(at.x, at.y, at.z + sin(at.x * 29) * 0.012),
                  tint: v3(grey, grey * 1.005, grey * 1.02), bevel: 0.016, soft: 1)
        }
        kit.draw(OfficeModels.metal(Self.rgb(0x4A5563))) { m in
            for x: Float in [-w * 0.28, w * 0.28] {
                for z: Float in [-d * 0.32, d * 0.32] {
                    m.box(v3(0.018, 0.006, 0.018), v3(at.x + x, at.y + h / 2, at.z + z), soft: 0)
                }
            }
        }
    }

    /// Rope that ties the outer planks to the logs: a cross on top, at each end of each log.
    private mutating func lashings() {
        let planks = solids.filter { Self.isPlank($0) }
        guard let first = planks.first else { return }
        var low = first.at.x, high = first.at.x
        for p in planks { (low, high) = (min(low, p.at.x), max(high, p.at.x)) }
        let top: Float = first.at.y + first.size[1] / 2 + 0.004, deep = first.size[2]
        custom(OfficeModels.coat) { m in
            let tint = Self.rgb(Self.rope)
            for x: Float in [low, high] {
                for z: Float in [-deep * 0.32, deep * 0.32] {
                    for lean: Float in [-1, 1] {
                        m.tube([SIMD3(x - 0.07, top - 0.012, z - 0.06 * lean), SIMD3(x, top + 0.006, z),
                                SIMD3(x + 0.07, top - 0.012, z + 0.06 * lean)], 0.011, tint: tint)
                    }
                }
            }
        }
    }

    /// A camp desk: boards on four legs with a rail, as high as the block it replaces.
    private mutating func campDesk(_ one: Solid) {
        let w = one.size[0], h = one.size[1], d = one.size[2], at = one.at
        let top = at.y + h / 2, foot = at.y - h / 2
        kit.draw(OfficeModels.wood(Self.rgb(one.color))) { m in
            for i in 0..<3 {
                let z = at.z - d / 3 + Float(i) * d / 3
                m.box(v3(w, 0.032, d / 3 - 0.006), v3(at.x, top - 0.016, z), bevel: 0.007)
            }
            for x: Float in [-w / 2 + 0.045, w / 2 - 0.045] {
                for z: Float in [-d / 2 + 0.045, d / 2 - 0.045] {
                    m.box(v3(0.045, h - 0.03, 0.045), v3(at.x + x, (top - 0.03 + foot) / 2, at.z + z), bevel: 0.008)
                }
                m.box(v3(0.026, 0.035, d - 0.12), v3(at.x + x, foot + 0.09, at.z), soft: 0)
            }
            m.box(v3(w - 0.12, 0.07, 0.022), v3(at.x, top - 0.065, at.z + d / 2 - 0.045), soft: 0)
        }
    }

    /// A crate of slats round a dark inside, nailed at the corners.
    private mutating func crate(_ one: Solid) {
        let size = v3(one.size[0], one.size[1], one.size[2]), q = Self.turn(one), at = one.at, half = size / 2
        let color = Self.rgb(one.color)
        kit.draw(OfficeModels.coat) { m in m.box(size * 0.86, at, tint: color * 0.35, soft: 0, turn: q) }
        kit.draw(OfficeModels.wood(color)) { m in
            let slat = size.y / 3
            for i in 0..<3 {
                let y = -half.y + slat * (Float(i) + 0.5)
                for side: Float in [-1, 1] {
                    m.box(v3(size.x - 0.03, slat - 0.016, 0.016), at + q.act(v3(0, y, side * (half.z - 0.008))), soft: 0, turn: q)
                    m.box(v3(0.016, slat - 0.016, size.z - 0.03), at + q.act(v3(side * (half.x - 0.008), y, 0)), soft: 0, turn: q)
                }
                m.box(v3(size.x - 0.01, 0.018, size.z / 3 - 0.012), at + q.act(v3(0, half.y - 0.009, (Float(i) - 1) * size.z / 3)),
                      soft: 0, turn: q)
            }
            for x: Float in [-1, 1] {
                for z: Float in [-1, 1] {
                    m.box(v3(0.032, size.y, 0.032), at + q.act(v3(x * (half.x - 0.016), 0, z * (half.z - 0.016))), bevel: 0.006, turn: q)
                }
            }
        }
        kit.draw(OfficeModels.metal(Self.rgb(0x4A5563))) { m in
            for x: Float in [-1, 1] {
                for y: Float in [-1, 1] {
                    m.box(v3(0.012, 0.012, 0.006), at + q.act(v3(x * (half.x - 0.016), y * (half.y - 0.04), half.z)), soft: 0, turn: q)
                }
            }
        }
    }

    // The laptop of the furniture models, at the size and place of the flat one. Its screen faces whoever sits there.

    private mutating func keyboard(_ one: Solid) {
        let at = one.at
        kit.draw(OfficeModels.alloy(Self.rgb(one.color))) { m in
            m.box(v3(0.38, 0.018, 0.24), at, bevel: 0.006)
            m.rod(0.008, 0.008, 0.32, at + v3(0, 0.006, 0.122), turn: OfficeShape.rotation(0, 0, Float.pi / 2))
            m.box(v3(0.11, 0.002, 0.058), at + v3(0, 0.0095, -0.074), tint: v3(0.7, 0.7, 0.7), soft: 0)
            for row in 0..<4 {
                for column in 0..<9 {
                    let x: Float = (Float(column) - 4) * 0.037, z: Float = -0.02 + Float(row) * 0.034
                    m.box(v3(0.03, 0.003, 0.026), at + v3(x, 0.0105, z), tint: v3(0.25, 0.27, 0.3), soft: 0)
                }
            }
        }
    }

    private mutating func lid(_ one: Solid) {
        let at = one.at, q = Self.turn(one)
        kit.draw(OfficeModels.alloy(Self.rgb(one.color))) { m in
            m.box(v3(0.38, 0.24, 0.018), at, bevel: 0.007, turn: q)
            m.box(v3(0.352, 0.214, 0.002), at + q.act(v3(0, 0, -0.0095)), tint: v3(0.08, 0.1, 0.14), soft: 0, turn: q)
        }
        kit.draw(OfficeModels.glaze) { m in
            m.ball(0.018, at + q.act(v3(0, 0, 0.009)), tint: v3(0.8, 0.84, 0.88), scale: v3(1, 1, 0.15), turn: q)
        }
    }

    /// One side of a tent: canvas that sags between its edges, a hem, its ridge pole, and a guy line to a peg.
    private mutating func tentSide(_ one: Solid) {
        let h = one.size[1], d = one.size[2], q = Self.turn(one), at = one.at
        let out: Float = one.turn.z < 0 ? -1 : 1
        func point(_ u: Float, _ v: Float) -> SIMD3<Float> {
            // u runs from the ground to the ridge, v along the tent.
            let belly: Float = sin(u * Float.pi) * sin(v * Float.pi)
            let folds: Float = sin(v * Float.pi * 5 + u * 2) * 0.012 * (1 - u) * sin(u * Float.pi)
            return at + q.act(v3(-out * belly * 0.045 + folds, (u - 0.5) * h, (v - 0.5) * d))
        }
        custom(OfficeModels.fabric(Self.rgb(one.color))) { m in
            for side: Float in [-1, 1] {
                let face = q.act(v3(side, 0, 0))
                m.sheet(8, 11) { r, c in (point(Float(r) / 7, Float(c) / 10) + face * 0.006, face) }
            }
        }
        custom(OfficeModels.coat) { m in
            let hem = Self.rgb(one.color) * 0.6
            for v: Float in [0, 1] { m.tube((0...6).map { point(Float($0) / 6, v) }, 0.011, tint: hem) }
            m.tube((0...6).map { point(0, Float($0) / 6) }, 0.009, tint: hem)
        }
        let ends: [Float] = [0, 1]
        kit.draw(OfficeModels.wood(Self.rgb(0x8F6A48))) { m in
            m.rod(0.018, 0.018, d + 0.09, at + q.act(v3(0, h / 2, 0)), turn: q * OfficeShape.rotation(Float.pi / 2, 0, 0), sides: 8)
        }
        custom(OfficeModels.coat) { m in
            for v in ends {
                let ridge = point(1, v)
                let peg = SIMD3<Float>(point(0, v).x + out * 0.06, 0.08, point(0, v).z + (v - 0.5) * 0.16)
                m.tube([ridge, peg], 0.004, sides: 3, tint: Self.rgb(Self.rope))
                m.tube([peg + v3(out * 0.02, 0.04, 0), peg - v3(out * 0.012, 0.025, 0)], 0.01, tint: Self.rgb(0x8F6A48))
            }
        }
    }

    /// A woven rug, thin as it was. The wide ones and the towel end in a fringe.
    private mutating func rug(_ one: Solid) {
        let w = one.size[0], h = one.size[1], d = one.size[2], q = Self.turn(one), at = one.at
        kit.draw(OfficeModels.fabric(Self.rgb(one.color))) { m in m.box(v3(w, h, d), at, bevel: h * 0.48, turn: q) }
        let towel = h <= 0.021 && d >= 0.5
        guard towel || w >= 1.4, !solids.contains(where: { Self.near($0.size, [0.09, 0.02, 0.025]) }) else { return }
        let alongX = !towel
        let count = Int((alongX ? d : w) / 0.045)
        kit.draw(OfficeModels.fabric(Self.rgb(0xEFE4D2))) { m in
            for i in 0..<count {
                let across: Float = (Float(i) + 0.5) / Float(count) - 0.5
                let bend: Float = sin(Float(i) * 12.9) * 0.16
                for end: Float in [-1, 1] {
                    let p = alongX ? v3(end * (w / 2 + 0.03), 0, across * d) : v3(across * w, 0, end * (d / 2 + 0.03))
                    let size = alongX ? v3(0.07, 0.008, 0.01) : v3(0.01, 0.008, 0.07)
                    m.box(size, at + q.act(p), soft: 0, turn: q * OfficeShape.rotation(0, bend, 0))
                }
            }
        }
    }

    /// The knotted threads the carpet lists one by one.
    private mutating func tassel(_ one: Solid) {
        let at = one.at, way: Float = at.x < 0 ? -1 : 1
        kit.draw(OfficeModels.fabric(Self.rgb(one.color))) { m in
            for i in 0..<4 {
                let z: Float = (Float(i) - 1.5) * 0.04
                m.box(v3(0.09, 0.009, 0.011), at + v3(0, -0.004, z), soft: 0,
                      turn: OfficeShape.rotation(0, z * 4 + sin(at.z * 40) * 0.1, -way * 0.08))
            }
        }
    }

    private mutating func flag(_ one: Solid) {
        let w = one.size[0], h = one.size[1], at = one.at, q = Self.turn(one)
        custom(OfficeModels.fabric(Self.rgb(one.color))) { m in
            for side: Float in [-1, 1] {
                m.sheet(3, 9) { r, c in
                    let u: Float = Float(c) / 8, wave: Float = sin(u * 7) * 0.022 * u
                    let tall: Float = (Float(r) / 2 - 0.5) * h * (1 - u * 0.15)
                    let p = v3((u - 0.5) * w, tall - u * u * 0.02, wave + side * 0.003)
                    return (at + q.act(p), q.act(v3(0, 0, side)))
                }
            }
        }
    }

    /// A lamp: glass in a frame under a cap.
    private mutating func lantern(_ one: Solid) {
        let w = one.size[0], h = one.size[1], d = one.size[2], at = one.at
        kit.draw(OfficeModels.glowStuff(one.color, night: night)) { m in m.box(v3(w * 0.78, h * 0.78, d * 0.78), at, bevel: 0.03) }
        kit.draw(OfficeModels.metal(Self.rgb(0x3A4656))) { m in
            for x: Float in [-1, 1] {
                for z: Float in [-1, 1] { m.box(v3(0.012, h * 0.82, 0.012), at + v3(x * w * 0.41, 0, z * d * 0.41), soft: 0) }
            }
            m.box(v3(w * 0.96, 0.022, d * 0.96), at + v3(0, -h * 0.43, 0), bevel: 0.005)
            m.rod(w * 0.16, w * 0.66, h * 0.22, at + v3(0, h * 0.5, 0), sides: 12)
        }
    }

    // MARK: Cylinders

    private mutating func cylinder(_ one: Solid) {
        guard one.size.count == 3 else { return }
        let top = one.size[0], bottom = one.size[1], h = one.size[2], at = one.at, q = Self.turn(one)
        let color = Self.rgb(one.color), wide = max(top, bottom)
        if abs(one.turn.z - 1.571) < 0.01 && top >= 0.1 && h >= 1.5 { return log(one) }
        if h <= 0.08 && wide >= 0.25 && Self.isGreen(one.color) { return lilyPad(one) }
        if wide >= 0.8 && h >= 0.15 && Self.isWood(one.color) { return stump(one) }
        if h <= 0.15 && wide <= 0.06 && wide >= 0.035 { return mug(one) }
        if Self.isWood(one.color) {
            kit.draw(OfficeModels.wood(color)) { m in m.rod(top, bottom, h, at, turn: q, sides: wide < 0.1 ? (wide < 0.03 ? 8 : 10) : nil) }
        } else if wide < 0.03 {
            kit.draw(OfficeModels.metal(color)) { m in m.rod(top, bottom, h, at, turn: q, sides: 8) }
        } else {
            kit.draw(OfficeModels.coat) { m in m.rod(top, bottom, h, at, tint: color, bevel: 0.012, turn: q) }
        }
    }

    /// A log under a raft: uneven bark, pale rings at its ends and rope wound round it.
    private mutating func log(_ one: Solid) {
        let r = one.size[0], long = one.size[2], at = one.at, q = Self.turn(one)
        let bark = Self.rgb(one.color)
        custom(OfficeModels.wood(bark)) { m in
            m.sheet(5, 15) { row, column in
                let a = Float(column % 14) / 14 * 2 * Float.pi, y: Float = (Float(row) / 4 - 0.5) * long
                let knot: Float = 1 + 0.06 * sin(Float(column % 14) * 2.3 + Float(row) * 1.7) - 0.03
                let out = v3(sin(a), 0, cos(a))
                return (at + q.act(out * (r * knot) + v3(0, y, 0)), q.act(out))
            }
        }
        kit.draw(OfficeModels.coat) { m in
            for end: Float in [-1, 1] {
                for (k, part) in [(Float(0.86), Self.rgb(0xD8B98C)), (0.4, Self.rgb(0xB98A5E))].enumerated() {
                    let thick = 0.008 + Float(k) * 0.004
                    m.rod(r * part.0, r * part.0, thick, at + q.act(v3(0, end * long / 2, 0)), tint: part.1, bevel: 0.002, turn: q, sides: 12)
                }
            }
        }
        custom(OfficeModels.coat) { m in
            for end: Float in [-1, 1] {
                let y = end * long * 0.39, reach = r + 0.01
                let turns: [SIMD3<Float>] = (0...12).map { i in
                    let a = Float(i) / 12 * 2 * Float.pi
                    return at + q.act(v3(sin(a) * reach, y, cos(a) * reach))
                }
                m.tube(turns, 0.018, tint: Self.rgb(Self.rope))
            }
        }
    }

    /// A lily pad: a leaf with a notch, veins from its middle and a rim that curls up.
    private mutating func lilyPad(_ one: Solid) {
        let r = one.size[0], h = one.size[2], at = one.at
        let top = at.y + h / 2, foot = at.y - h / 2
        let notch: Float = 3.9 + at.x
        let green = Self.rgb(one.color)
        func edge(_ a: Float) -> Float {
            let gap = max(0, 1 - abs(atan2(sin(a - notch), cos(a - notch))) / 0.2)
            return r * (1 - 0.5 * gap) * (1 + 0.018 * sin(a * 9))
        }
        let rings: [(out: Float, y: Float, tone: Float)] = [
            (0, top, 1.15), (0.35, top, 1), (0.65, top, 0.94), (0.86, top, 1), (0.95, top + 0.012, 1.08), (1, top + 0.034, 1.2),
        ]
        let sides = 36
        custom(OfficeModels.leafStuff) { m in
            for i in 0..<(rings.count - 1) {
                let tone = rings[i].tone
                m.sheet(2, sides + 1, tint: green * tone) { row, column in
                    let a = Float(column % sides) / Float(sides) * 2 * Float.pi, ring = rings[i + row]
                    let reach = edge(a) * ring.out
                    return (v3(at.x + cos(a) * reach, ring.y, at.z + sin(a) * reach), v3(0, 1, 0))
                }
            }
            // The side under the rim.
            m.sheet(2, sides + 1, tint: green * 0.6) { row, column in
                let a = Float(column % sides) / Float(sides) * 2 * Float.pi
                let reach = edge(a) * (row == 0 ? 1 : 0.9)
                return (v3(at.x + cos(a) * reach, row == 0 ? top + 0.034 : foot, at.z + sin(a) * reach), v3(cos(a), -0.2, sin(a)))
            }
            for i in 0..<11 {
                let a: Float = notch + (Float(i) + 0.5) / 11 * 2 * Float.pi
                let way = v3(cos(a), 0, sin(a)), reach = edge(a) * 0.86
                let bend = v3(-sin(a), 0, cos(a)) * (r * 0.035)
                let start = v3(at.x, top + 0.002, at.z)
                m.tube([start, start + way * (reach * 0.5) + bend, start + way * reach], min(0.008, r * 0.012), sides: 3,
                       tint: green * 1.5)
            }
        }
    }

    /// A tree stump: ridged bark with roots spreading at its foot, and a flat top where the flat one's was.
    private mutating func stump(_ one: Solid) {
        let upper = one.size[0], lower = one.size[1], h = one.size[2], at = one.at
        let bark = Self.rgb(one.color)
        custom(OfficeModels.wood(bark)) { m in
            m.sheet(3, 37) { row, column in
                let a = Float(column % 36) / 36 * 2 * Float.pi
                let ridge: Float = 1 + 0.035 * sin(Float(column % 36) * 2.6)
                let root: Float = row == 2 ? 0.07 * max(0, sin(a * 5 + at.x)) : 0
                let reach: Float = (row == 0 ? upper : row == 1 ? (upper + lower) / 2 : lower) * (ridge + root)
                let y: Float = at.y + h / 2 - Float(row) * h / 2
                let out = v3(sin(a), 0, cos(a))
                return (v3(at.x, y, at.z) + out * reach, out)
            }
        }
        kit.draw(OfficeModels.wood(Self.rgb(0xD8B98C))) { m in
            m.rod(upper * 0.97, upper * 0.97, 0.012, v3(at.x, at.y + h / 2 - 0.007, at.z), bevel: 0.002)
        }
    }

    private mutating func mug(_ one: Solid) {
        let top = one.size[0], bottom = one.size[1], h = one.size[2], at = one.at, color = Self.rgb(one.color)
        kit.draw(OfficeModels.glaze) { m in
            m.rod(top, bottom, h, at, tint: color, bevel: 0.01, sides: 14)
            m.ring(h * 0.25, h * 0.08, at + v3(top + h * 0.14, 0, 0), tint: color)
            m.rod(top * 0.78, top * 0.78, 0.004, at + v3(0, h / 2, 0), tint: Self.rgb(0x5F3B28), bevel: 0.001, sides: 14)
        }
    }

    // MARK: Balls and cones

    private mutating func ball(_ one: Solid) {
        guard one.size.count == 3 else { return }
        let r = v3(one.size[0], one.size[1], one.size[2]), at = one.at, q = Self.turn(one)
        let color = Self.rgb(one.color), green = Self.isGreen(one.color)
        if Self.near(one.size, [0.36, 0.086, 0.223]) {
            gores.append(one)
            return
        }
        if Self.near(one.size, [0.2, 0.14, 0.23]) {
            float.append(one)
            return
        }
        if Self.near(one.size, [0.045, 0.045, 0.045]) && at.y > 1.3 {
            bulbs.append(one)
            return
        }
        if green && r.y <= 0.04 && r.x >= 0.1 { return frond(one) }
        if green && r.x >= 0.095 && r.x <= 0.2 && r.y >= r.x * 0.45 { return foliage(one) }
        // A cap sits on a pale stalk; anything else of its shape is a cushion or a stone.
        let stalked = solids.contains { (under: Solid) -> Bool in
            under.color == 0xF1E8DA && under.at.y < at.y && abs(under.at.x - at.x) < 0.03 && abs(under.at.z - at.z) < 0.03
        }
        if stalked && r.x >= 0.1 { return cap(one) }
        let dull = color.max() - color.min() < 0.25 || Self.isWood(one.color) || Self.isGreen(one.color)
        if r.x >= 0.5 && r.y <= 0.25 {
            custom(OfficeModels.grainStuff) { m in m.lump(at, r, sides: 28, rows: 7, rough: 0.055, turn: q, tint: color) }
        } else if r.x >= 0.1 && dull {
            custom(OfficeModels.grainStuff) { m in m.lump(at, r, sides: 14, rows: 8, rough: 0.07, turn: q, tint: color) }
        } else if r.x >= 0.1 && r.y < r.x * 0.75 {
            custom(OfficeModels.fabric(color)) { m in
                m.lump(at, r, sides: 14, rows: 8, turn: q, tint: v3(1, 1, 1))
                // A seam round the middle, as a pouf is sewn.
                m.tube((0...16).map { i in
                    let a = Float(i) / 16 * 2 * Float.pi
                    return at + q.act(v3(cos(a) * r.x, 0, sin(a) * r.z))
                }, 0.006, sides: 3, tint: v3(0.7, 0.7, 0.7))
            }
        } else {
            let fine = r.max() < 0.04
            custom(OfficeModels.coat) { m in m.lump(at, r, sides: fine ? 8 : 10, rows: fine ? 5 : 6, turn: q, tint: color) }
        }
    }

    /// A palm leaf: long, pointed, cut into leaflets and folded along its rib.
    private mutating func frond(_ one: Solid) {
        let r = v3(one.size[0], one.size[1], one.size[2]), at = one.at, q = Self.turn(one)
        let green = Self.rgb(one.color)
        custom(OfficeModels.leafStuff) { m in
            func point(_ u: Float, _ side: Float) -> SIMD3<Float> {
                let tooth: Float = Int((u * 8).rounded()) % 2 == 0 ? 1 : 0.6
                let reach: Float = sin((u * 0.9 + 0.05) * Float.pi) * tooth
                return at + q.act(v3((u * 2 - 1) * r.x * 1.12, abs(side) * 0.022 - u * u * 0.016, side * r.z * reach * 1.25))
            }
            for side: Float in [-1, 1] {
                m.sheet(2, 9, tint: green * (side < 0 ? 0.9 : 1.08)) { row, column in
                    (point(Float(column) / 8, Float(row) * side), q.act(v3(0, 1, 0)))
                }
            }
            m.tube((0...2).map { point(Float($0) / 2, 0) }, 0.006, sides: 3, tint: green * 1.5)
        }
    }

    /// A bush: a dark heart under many small leaves.
    private mutating func foliage(_ one: Solid) {
        let r = v3(one.size[0], one.size[1], one.size[2]), at = one.at, green = Self.rgb(one.color)
        custom(OfficeModels.coat) { m in m.lump(at, r * 0.72, sides: 10, rows: 6, turn: Self.turn(one), tint: green * 0.55) }
        custom(OfficeModels.leafStuff) { m in
            let count = 44
            for i in 0..<count {
                // Spread evenly over the ball, turning by the golden angle.
                let y: Float = 1 - (Float(i) + 0.5) / Float(count) * 2
                let a: Float = Float(i) * 2.39996 + at.x * 10
                let flat = (1 - y * y).squareRoot()
                let n = v3(flat * cos(a), y, flat * sin(a))
                let centre = at + n * r * (0.86 + 0.14 * sin(Float(i) * 7.1))
                let side = simd_normalize(simd_cross(n, v3(0.3, 1, 0.2))) * (r.x * 0.22)
                let along = simd_normalize(simd_cross(n, side)) * (r.x * 0.42) + n * (r.x * 0.08)
                let tone: Float = 0.9 + 0.28 * sin(Float(i) * 3.7)
                m.leaf(centre - along, centre + side, centre + along, out: n, tint: green * tone)
                m.leaf(centre - along, centre + along, centre - side, out: n, tint: green * tone)
            }
        }
    }

    /// A mushroom's cap: a dome with pale gills under it.
    private mutating func cap(_ one: Solid) {
        let r = v3(one.size[0], one.size[1], one.size[2]), at = one.at
        let color = Self.rgb(one.color)
        custom(OfficeModels.coat) { m in
            m.sheet(6, 19, tint: color) { row, column in
                let down = Float(row) / 5 * Float.pi * 0.52, a = Float(column % 18) / 18 * 2 * Float.pi
                let n = v3(sin(down) * cos(a), cos(down), sin(down) * sin(a))
                return (at + n * r, simd_normalize(n / r))
            }
            m.sheet(2, 19, tint: Self.rgb(0xE8D6C4)) { row, column in
                let a = Float(column % 18) / 18 * 2 * Float.pi, reach: Float = row == 0 ? 0.99 : 0.25
                return (at + v3(cos(a) * r.x * reach, row == 0 ? -r.y * 0.06 : r.y * 0.1, sin(a) * r.z * reach), v3(0, -1, 0))
            }
        }
    }

    /// A tier of a fir: a skirt of needles with a ragged hem.
    private mutating func cone(_ one: Solid) {
        guard one.size.count == 2 else { return }
        let r = one.size[0], h = one.size[1], at = one.at, color = Self.rgb(one.color)
        guard r >= 0.1 else {
            kit.draw(OfficeModels.coat) { m in m.rod(0, r, h, at, tint: color, bevel: 0.002, turn: Self.turn(one), sides: 10) }
            return
        }
        let q = Self.turn(one)
        custom(OfficeModels.leafStuff) { m in
            m.sheet(4, 29, tint: color) { row, column in
                let u = Float(row) / 3, a = Float(column % 28) / 28 * 2 * Float.pi
                let ragged: Float = column % 2 == 0 ? 1.06 : 0.84
                let reach: Float = r * u * (1 + (ragged - 1) * u * u)
                let y: Float = h / 2 - u * h - (column % 2 == 0 ? u * u * u * h * 0.08 : 0)
                let out = v3(cos(a), r / h, sin(a))
                return (at + q.act(v3(cos(a) * reach, y, sin(a) * reach)), q.act(simd_normalize(out)))
            }
        }
    }

    // MARK: Things made of several solids

    /// A parasol: one cloth over eight ribs with a scalloped edge, in the gores' own colours.
    private mutating func canopy() {
        guard let first = gores.first else { return }
        var centre = v3(0, 0, 0)
        for gore in gores { centre += gore.at }
        centre /= Float(gores.count)
        let count = gores.count, y = first.at.y
        let sorted = gores.sorted { atan2($0.at.z - centre.z, $0.at.x - centre.x) < atan2($1.at.z - centre.z, $1.at.x - centre.x) }
        for gore in sorted {
            let from = atan2(gore.at.z - centre.z, gore.at.x - centre.x) - Float.pi / Float(count)
            let wide = 2 * Float.pi / Float(count)
            custom(OfficeModels.fabric(Self.rgb(gore.color))) { m in
                for side: Float in [-1, 1] {
                    m.sheet(5, 5) { row, column in
                        let u = Float(row) / 4, v = Float(column) / 4, a = from + v * wide
                        let reach: Float = 0.66 * u * (1 - 0.05 * sin(v * Float.pi) * u)
                        let height: Float = y + 0.16 - 0.24 * u * u - 0.02 * sin(v * Float.pi) * u
                        return (v3(centre.x + cos(a) * reach, height + side * 0.003, centre.z + sin(a) * reach),
                                v3(cos(a) * u * 0.5, side, sin(a) * u * 0.5))
                    }
                }
            }
            kit.draw(OfficeModels.alloy(Self.rgb(0xC9D1D8))) { m in
                let a = from, lean: Float = atan2(0.24, 0.66)
                let middle = v3(centre.x + cos(a) * 0.33, y + 0.045, centre.z + sin(a) * 0.33)
                m.box(v3(0.7, 0.01, 0.012), middle, soft: 0,
                      turn: simd_quatf(angle: -a, axis: v3(0, 1, 0)) * simd_quatf(angle: -lean, axis: v3(0, 0, 1)))
            }
        }
    }

    /// A swim ring: one tube, striped as its balls were.
    private mutating func ringFloat() {
        guard float.count > 2 else { return }
        var radius: Float = 0
        for one in float { radius += simd_length(SIMD2(one.at.x, one.at.z)) }
        radius /= Float(float.count)
        let y = float[0].at.y
        let colored: [(a: Float, color: UInt32)] = float.map { (atan2($0.at.z, $0.at.x), $0.color) }
        let pieces = colored.count, sorted = colored.sorted { $0.a < $1.a }
        custom(OfficeModels.glaze) { m in
            for one in sorted {
                let wide = 2 * Float.pi / Float(pieces)
                m.sheet(5, 11, tint: Self.rgb(one.color)) { row, column in
                    let a: Float = one.a - wide / 2 + Float(row) / 4 * wide, around = Float(column) / 10 * 2 * Float.pi
                    let out = v3(cos(a), 0, sin(a))
                    let p = out * (radius + cos(around) * 0.2) + v3(0, y + sin(around) * 0.14, 0)
                    return (p, simd_normalize(out * cos(around) + v3(0, sin(around), 0)))
                }
            }
        }
    }

    /// Small lamps on their wire.
    private mutating func string() {
        guard bulbs.count > 1 else { return }
        let sorted = bulbs.sorted { $0.at.x < $1.at.x }
        custom(OfficeModels.coat) { m in
            m.tube(sorted.map { $0.at + v3(0, 0.05, 0) }, 0.005, sides: 3, tint: Self.rgb(0x3A4656))
        }
        for one in sorted {
            kit.draw(OfficeModels.glowStuff(one.color, night: night)) { m in m.ball(0.04, one.at, scale: v3(1, 1.2, 1)) }
            kit.draw(OfficeModels.metal(Self.rgb(0x3A4656))) { m in m.rod(0.016, 0.018, 0.022, one.at + v3(0, 0.045, 0), sides: 8) }
        }
    }
}
