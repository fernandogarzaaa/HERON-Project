import CoreGraphics
import Foundation
import SceneKit
import simd

/// Furniture as well-made miniature furniture: real construction, small bevels and physically based surfaces, in the colours
/// the plan gives each piece. A kind that has no model here keeps its plain shapes (`OfficeFurniture`).
///
/// Every model has the footprint and the heights of the shapes in `room.js`, so characters, laptops, labels and what moves
/// (a clock's hands, steam, water) still line up.
@MainActor
public enum OfficeModels {
    /// False draws the room with its plain shapes only.
    public static var isOn = true

    /// Soft and grown things, which `soft` draws.
    static let grownKinds: Set<String> = [
        "sofa", "armchair", "beanbag", "plant", "tree", "cactus", "flowers", "pond", "rug", "carpet", "stripes", "mat",
    ]
    /// These lie on the floor and cast no shadow.
    static let flatKinds: Set<String> = ["rug", "carpet", "stripes", "mat"]

    /// Each piece is made once for each kind and colours, and copied. The copies share their shapes and surfaces.
    private static var made: [String: SCNNode] = [:]
    private static var surfaces: [String: SCNMaterial] = [:]

    /// The model of a piece, named "model." and its kind, standing at 0 and facing +z like the shapes it replaces.
    /// nil for a kind without one.
    public static func node(for piece: OfficeBuilt.Piece, night: Bool) -> SCNNode? {
        guard isOn, !piece.parts.isEmpty else { return nil }
        let key = piece.kind + (night ? "|night|" : "|day|")
            + piece.parts.map { "\($0.kind) \($0.numbers) \($0.color.rgb)" }.joined(separator: ";")
        if let known = made[key] { return known.clone() }
        let body = grownKinds.contains(piece.kind) ? grown(piece.kind, parts: piece.parts, night: night) : hard(piece, night: night)
        guard let body else { return nil }
        body.name = "model." + piece.kind
        if flatKinds.contains(piece.kind) { lieFlat(body) }
        made[key] = body
        return body.clone()
    }

    /// What `soft` makes for these shapes: as wide, high and deep as they are, in their colours. Like the shapes, it
    /// stands about the piece's own middle, which is not always the middle of the box around them: the pond's shore must
    /// stay round its water.
    static func grown(_ kind: String, parts: [OfficePart], night: Bool) -> SCNNode? {
        guard let (low, high) = extent(parts) else { return nil }
        let size = v3(high.x - low.x, high.y, high.z - low.z)
        var colors: [SIMD3<Float>] = []
        for part in parts where !colors.contains(part.color.rgb) { colors.append(part.color.rgb) }
        guard let body = soft(kind, size: size, colors: colors, night: night) else { return nil }
        let holder = SCNNode()
        holder.addChildNode(body)
        return holder
    }

    static func lieFlat(_ node: SCNNode) {
        node.enumerateHierarchy { one, _ in one.castsShadow = false }
    }

    /// The box around the plain shapes.
    static func extent(_ parts: [OfficePart]) -> (SIMD3<Float>, SIMD3<Float>)? {
        let shape = OfficeShape()
        for part in parts { shape.add(part) }
        guard let first = shape.points.first else { return nil }
        var low = first, high = first
        for point in shape.points {
            low = simd_min(low, point)
            high = simd_max(high, point)
        }
        return (low, high)
    }

    /// The box around everything drawn under `node`, in its own measure. nil when nothing is.
    public static func bounds(of node: SCNNode) -> (low: SIMD3<Float>, high: SIMD3<Float>)? {
        var low = SIMD3<Float>(repeating: .greatestFiniteMagnitude)
        var high = SIMD3<Float>(repeating: -.greatestFiniteMagnitude)
        for one in [node] + node.childNodes(passingTest: { _, _ in true }) where one.geometry != nil {
            let (a, b) = one.boundingBox
            for x in [a.x, b.x] {
                for y in [a.y, b.y] {
                    for z in [a.z, b.z] {
                        let corner = one.simdConvertPosition(v3(Float(x), Float(y), Float(z)), to: node)
                        low = simd_min(low, corner)
                        high = simd_max(high, corner)
                    }
                }
            }
        }
        return low.x <= high.x ? (low, high) : nil
    }

    // MARK: Surfaces

    /// A surface and the name under which what wears it is gathered into one mesh.
    struct Stuff {
        let key: String
        let material: SCNMaterial
    }

    private static func stuff(_ name: String, _ color: SIMD3<Float>, _ build: () -> SCNMaterial) -> Stuff {
        let key = "\(name) \(color.x) \(color.y) \(color.z)"
        if let known = surfaces[key] { return Stuff(key: key, material: known) }
        let material = build()
        surfaces[key] = material
        return Stuff(key: key, material: material)
    }

    /// Wood with its grain along the first direction of the surface.
    static func wood(_ color: SIMD3<Float>) -> Stuff {
        stuff("wood", color) {
            let screen = PlaceScenery.shown(color)
            return PlaceScenery.textured(
                side: 256, across: 1.25, along: 1.25, relief: 0.5,
                height: { x, y in
                    let wander = Int(PlaceScenery.noise(x, y, side: 256, cells: 3, seed: 31) * 22)
                    let line = PlaceScenery.noise(x, y * 12 + wander, side: 256, cells: 3, seed: 32)
                    return line * 0.8 + PlaceScenery.noise(x, y * 4, side: 256, cells: 32, seed: 33) * 0.2
                },
                color: { _, _, h in screen * (0.89 + h * 0.22) },
                rough: { _, _, h in 0.62 - h * 0.18 })
        }
    }

    /// Woven cloth, its threads as coarse as a toy's knit.
    static func fabric(_ color: SIMD3<Float>) -> Stuff {
        stuff("fabric", color) {
            let screen = PlaceScenery.shown(color)
            return PlaceScenery.textured(
                side: 128, across: 8, along: 8, relief: 1.1,
                height: { x, y in
                    let along: Int = (x / 8 + y / 8) % 2 == 0 ? x % 8 : y % 8
                    let thread: Float = sin((Float(along) + 0.5) / 8 * Float.pi)
                    return thread * 0.8 + PlaceScenery.noise(x, y, side: 128, cells: 48, seed: 41) * 0.2
                },
                color: { x, y, h in screen * (0.84 + h * 0.2 + PlaceScenery.noise(x, y, side: 128, cells: 7, seed: 42) * 0.05) },
                rough: { _, _, _ in 0.95 })
        }
    }

    /// Painted metal.
    static func metal(_ color: SIMD3<Float>) -> Stuff {
        stuff("metal", color) { PlaceScenery.finish(color, rough: 0.38, metal: 0.55) }
    }

    /// Bare aluminium.
    static func alloy(_ color: SIMD3<Float>) -> Stuff {
        stuff("alloy", color) { PlaceScenery.finish(color, rough: 0.34, metal: 0.72) }
    }

    /// White, so each point's own colour shows: paint with a soft sheen.
    static var coat: Stuff { stuff("coat", SIMD3<Float>(1, 1, 1)) { PlaceScenery.finish(SIMD3<Float>(1, 1, 1), rough: 0.55) } }
    /// The same, glazed like china.
    static var glaze: Stuff { stuff("glaze", SIMD3<Float>(1, 1, 1)) { PlaceScenery.finish(SIMD3<Float>(1, 1, 1), rough: 0.18) } }
}

// MARK: - Meshes

/// The shapes of one piece, gathered by surface, so each surface is drawn once.
struct OfficeKit {
    private var order: [String] = []
    private var meshes: [String: OfficeMesh] = [:]
    private var materials: [String: SCNMaterial] = [:]

    mutating func draw(_ stuff: OfficeModels.Stuff, _ add: (inout OfficeMesh) -> Void) {
        if meshes[stuff.key] == nil {
            order.append(stuff.key)
            materials[stuff.key] = stuff.material
        }
        add(&meshes[stuff.key, default: OfficeMesh()])
    }

    func node() -> SCNNode {
        let root = SCNNode()
        for key in order {
            guard let mesh = meshes[key], let material = materials[key], !mesh.indices.isEmpty else { continue }
            let child = SCNNode(geometry: mesh.geometry(material))
            child.castsShadow = true
            root.addChildNode(child)
        }
        return root
    }
}

/// Triangles with rounded edges, places on the surface's picture measured in metres, and a tint for each point.
struct OfficeMesh {
    /// One ring of a turned shape: how far from the axis and how high, and which way it faces there, outwards and up.
    typealias Rim = (r: Float, y: Float, out: Float, up: Float)

    static var white: SIMD3<Float> { SIMD3<Float>(1, 1, 1) }
    static var still: simd_quatf { simd_quatf(angle: 0, axis: SIMD3<Float>(0, 1, 0)) }

    private var points: [SIMD3<Float>] = []
    private var normals: [SIMD3<Float>] = []
    private var spots: [SIMD2<Float>] = []
    private var tints: [SIMD4<Float>] = []
    private(set) var indices: [UInt32] = []

    private mutating func corner(_ at: SIMD3<Float>, _ out: SIMD3<Float>, _ spot: SIMD2<Float>, _ tint: SIMD3<Float>) {
        points.append(at)
        normals.append(out)
        spots.append(spot)
        tints.append(SIMD4<Float>(tint.x, tint.y, tint.z, 1))
    }

    /// A triangle, wound so that its front is on the side its corners face.
    private mutating func face(_ a: Int, _ b: Int, _ c: Int) {
        let cross = simd_cross(points[b] - points[a], points[c] - points[a])
        if simd_length_squared(cross) < 1e-16 { return }
        let out: SIMD3<Float> = normals[a] + normals[b] + normals[c]
        let turned = simd_dot(cross, out) < 0
        indices.append(UInt32(a))
        indices.append(UInt32(turned ? c : b))
        indices.append(UInt32(turned ? b : c))
    }

    private mutating func stitch(from start: Int, rows: Int, columns: Int) {
        for r in 0..<(rows - 1) {
            for c in 0..<(columns - 1) {
                let a = start + r * columns + c, d = a + columns
                face(a, d, a + 1)
                face(a + 1, d, d + 1)
            }
        }
    }

    /// A box with rounded edges. `soft` is how many steps round each edge; 0 keeps it sharp, for what is tiny.
    /// The surface's picture runs along the box's longest side.
    mutating func box(_ size: SIMD3<Float>, _ at: SIMD3<Float>, tint: SIMD3<Float> = OfficeMesh.white, bevel: Float = 0.008,
                      soft: Int = 1, turn: simd_quatf = OfficeMesh.still) {
        let half = size / 2, r: Float = max(0.0005, min(bevel, size.min() * 0.45))
        var long = 0
        if size.y > size[long] { long = 1 }
        if size.z > size[long] { long = 2 }
        func marks(_ h: Float) -> [Float] {
            switch soft {
            case 0: [-h, h]
            case 1: [-h, -h + r, h - r, h]
            default: [-h, -h + r * 0.5, -h + r, h - r, h - r * 0.5, h]
            }
        }
        for axis in 0..<3 {
            for side: Float in [-1, 1] {
                let first = (axis + 1) % 3, second = (axis + 2) % 3
                let i = second == long ? second : first, j = second == long ? first : second
                let across = marks(half[i]), down = marks(half[j]), start = points.count
                for v in down {
                    for u in across {
                        var p = SIMD3<Float>(0, 0, 0)
                        p[axis] = side * half[axis]
                        p[i] = u
                        p[j] = v
                        var n = SIMD3<Float>(0, 0, 0)
                        n[axis] = side
                        if soft > 0 {
                            let reach = half - SIMD3<Float>(repeating: r)
                            let inner = simd_clamp(p, SIMD3<Float>(repeating: 0) - reach, reach)
                            n = simd_normalize(p - inner)
                            p = inner + n * r
                        }
                        corner(at + turn.act(p), turn.act(n), SIMD2<Float>(p[i], p[j]), tint)
                    }
                }
                stitch(from: start, rows: down.count, columns: across.count)
            }
        }
    }

    /// A shape turned round the upright axis, through the rings `rims`.
    mutating func lathe(_ rims: [Rim], sides: Int, at: SIMD3<Float>, tint: SIMD3<Float> = OfficeMesh.white,
                        turn: simd_quatf = OfficeMesh.still, scale: SIMD3<Float> = OfficeMesh.white) {
        let start = points.count
        var wide: Float = 0
        for rim in rims { wide = max(wide, rim.r) }
        for rim in rims {
            for i in 0...sides {
                let a: Float = Float(i) / Float(sides) * 2 * Float.pi
                let s: Float = sin(a), c: Float = cos(a)
                let p = SIMD3<Float>(rim.r * s, rim.y, rim.r * c)
                let n = SIMD3<Float>(rim.out * s, rim.up, rim.out * c)
                let spot: SIMD2<Float> = abs(rim.up) > 0.7 ? SIMD2<Float>(p.x, p.z) : SIMD2<Float>(a * wide, rim.y)
                corner(at + turn.act(p * scale), simd_normalize(turn.act(n / scale)), spot, tint)
            }
        }
        stitch(from: start, rows: rims.count, columns: sides + 1)
    }

    /// Enough sides for a round thing of this radius to look round.
    static func sides(_ radius: Float) -> Int { radius < 0.025 ? 8 : radius < 0.07 ? 12 : radius < 0.35 ? 20 : 40 }

    /// A cylinder, or part of a cone, with rounded rims.
    mutating func rod(_ top: Float, _ bottom: Float, _ h: Float, _ at: SIMD3<Float>, tint: SIMD3<Float> = OfficeMesh.white,
                      bevel: Float = 0.006, turn: simd_quatf = OfficeMesh.still, sides: Int? = nil) {
        let b: Float = min(bevel, h * 0.3, max(top, bottom) * 0.4), half = h / 2
        let lean: Float = (bottom - top) / max(h, 0.001), long: Float = (1 + lean * lean).squareRoot()
        let out: Float = 1 / long, up: Float = lean / long
        let rims: [Rim] = [
            (0, -half, 0, -1), (max(0, bottom - b), -half, 0, -1), (bottom, -half + b, out, up),
            (top, half - b, out, up), (max(0, top - b), half, 0, 1), (0, half, 0, 1),
        ]
        lathe(rims, sides: sides ?? Self.sides(max(top, bottom)), at: at, tint: tint, turn: turn)
    }

    /// A ball, stretched by `scale`, or its top down to the angle `cap`.
    mutating func ball(_ radius: Float, _ at: SIMD3<Float>, tint: SIMD3<Float> = OfficeMesh.white, scale: SIMD3<Float> = OfficeMesh.white,
                       turn: simd_quatf = OfficeMesh.still, cap: Float = Float.pi) {
        let rows = radius < 0.05 ? 6 : 10
        var rims: [Rim] = []
        for i in 0...rows {
            let down: Float = Float(i) / Float(rows) * cap
            let s: Float = sin(down), c: Float = cos(down)
            rims.append((radius * s, radius * c, s, c))
        }
        lathe(rims, sides: Self.sides(radius), at: at, tint: tint, turn: turn, scale: scale)
    }

    /// A rounded stick, `length` long between its two half balls.
    mutating func pill(_ radius: Float, _ length: Float, _ at: SIMD3<Float>, tint: SIMD3<Float> = OfficeMesh.white,
                       turn: simd_quatf = OfficeMesh.still) {
        var rims: [Rim] = []
        for end in 0..<2 {
            for i in 0...4 {
                let down: Float = (Float(i) / 4 + Float(end)) * Float.pi / 2
                let s: Float = sin(down), c: Float = cos(down)
                let lift: Float = end == 0 ? length / 2 : -length / 2
                rims.append((radius * s, radius * c + lift, s, c))
            }
        }
        lathe(rims, sides: Self.sides(radius), at: at, tint: tint, turn: turn)
    }

    /// A ring standing up in the plane z = 0 before it is turned.
    mutating func ring(_ radius: Float, _ thick: Float, _ at: SIMD3<Float>, tint: SIMD3<Float> = OfficeMesh.white,
                       turn: simd_quatf = OfficeMesh.still) {
        let along = radius < 0.05 ? 12 : radius < 0.25 ? 24 : 40, across = thick < 0.015 ? 6 : 8
        let start = points.count
        for i in 0...across {
            let v: Float = Float(i) / Float(across) * 2 * Float.pi
            for j in 0...along {
                let u: Float = Float(j) / Float(along) * 2 * Float.pi
                let cu: Float = cos(u), su: Float = sin(u), cv: Float = cos(v), sv: Float = sin(v)
                let n = SIMD3<Float>(cv * cu, cv * su, sv)
                let centre = SIMD3<Float>(radius * cu, radius * su, 0)
                corner(at + turn.act(centre + n * thick), turn.act(n), SIMD2<Float>(u * radius, v * thick), tint)
            }
        }
        stitch(from: start, rows: across + 1, columns: along + 1)
    }

    /// A three-cornered flag that hangs from `at`, seen from both sides.
    mutating func flag(_ w: Float, _ h: Float, _ at: SIMD3<Float>, tint: SIMD3<Float>) {
        let corners: [SIMD3<Float>] = [SIMD3(-w / 2, 0, 0), SIMD3(0, -h, 0), SIMD3(w / 2, 0, 0)]
        for side: Float in [1, -1] {
            let start = points.count
            for p in corners { corner(at + p, SIMD3<Float>(0, 0, side), SIMD2<Float>(p.x, p.y), tint) }
            face(start, start + 1, start + 2)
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
