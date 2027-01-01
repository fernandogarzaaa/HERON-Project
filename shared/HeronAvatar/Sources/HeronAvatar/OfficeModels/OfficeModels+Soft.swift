import Foundation
import SceneKit
import simd

// The soft and growing things of the Office: seats, rugs, plants and the pond's shore.
// Colour is painted on the points, so one surface of each sort serves every colour a room can have.

/// What a part is made of. Each piece is one mesh to a surface, which keeps the draws few.
private enum SoftSurface: Int, CaseIterable {
    case fabric, pile, wood, glaze, leaf, stone, soil
}

/// The parts of one piece, by surface.
private typealias SoftKit = [SoftSurface: SoftMesh]

/// Triangles gathered by hand.
private struct SoftMesh {
    var points: [SIMD3<Float>] = []
    var normals: [SIMD3<Float>] = []
    var spots: [SIMD2<Float>] = []
    var paints: [SIMD4<Float>] = []
    var indices: [UInt32] = []

    /// A sheet of `rows` by `columns` points, row by row. `out` says roughly which way each point faces: triangles are
    /// wound to agree with it, and the normals then follow the shape itself. `lay` is the axis the texture is laid along.
    mutating func sheet(_ rows: Int, _ columns: Int, _ at: [SIMD3<Float>], _ out: [SIMD3<Float>], _ paint: [SIMD3<Float>], lay: Int? = nil) {
        var sums = [SIMD3<Float>](repeating: SIMD3<Float>(0, 0, 0), count: at.count)
        var order: [Int] = []
        for r in 0..<(rows - 1) {
            for c in 0..<(columns - 1) {
                let a: Int = r * columns + c
                let b: Int = a + 1
                let d: Int = a + columns
                let e: Int = d + 1
                for triple in [(a, d, b), (b, d, e)] {
                    let i = triple.0
                    var j = triple.1, k = triple.2
                    var face = simd_cross(at[j] - at[i], at[k] - at[i])
                    if simd_length_squared(face) < 1e-16 { continue }
                    let want: SIMD3<Float> = out[i] + out[j] + out[k]
                    if simd_dot(face, want) < 0 {
                        swap(&j, &k)
                        face *= -1
                    }
                    sums[i] += face
                    sums[j] += face
                    sums[k] += face
                    order.append(i)
                    order.append(j)
                    order.append(k)
                }
            }
        }
        let first = points.count
        for i in at.indices {
            let long = simd_length(sums[i])
            let normal: SIMD3<Float> = long > 1e-12 ? sums[i] / long : simd_normalize(out[i] + SIMD3<Float>(0, 1e-5, 0))
            points.append(at[i])
            normals.append(normal)
            var axis = 1
            if let lay {
                axis = lay
            } else {
                let size = simd_abs(out[i])
                if size.x > size.y && size.x > size.z { axis = 0 } else if size.z > size.y { axis = 2 }
            }
            let p = at[i]
            spots.append(axis == 0 ? SIMD2<Float>(p.z, -p.y) : axis == 1 ? SIMD2<Float>(p.x, p.z) : SIMD2<Float>(p.x, -p.y))
            paints.append(SIMD4<Float>(paint[i].x, paint[i].y, paint[i].z, 1))
        }
        for i in order { indices.append(UInt32(first + i)) }
    }

    /// Smooths the edges between the sheets added since `start`.
    mutating func weld(from start: Int) {
        var sums: [SIMD3<Int32>: SIMD3<Float>] = [:]
        func key(_ p: SIMD3<Float>) -> SIMD3<Int32> {
            let q: SIMD3<Float> = p * 4000
            return SIMD3<Int32>(Int32(q.x.rounded()), Int32(q.y.rounded()), Int32(q.z.rounded()))
        }
        for i in start..<points.count { sums[key(points[i]), default: SIMD3<Float>(0, 0, 0)] += normals[i] }
        for i in start..<points.count {
            let sum = sums[key(points[i])] ?? normals[i]
            if simd_length_squared(sum) > 1e-8 { normals[i] = simd_normalize(sum) }
        }
    }

    /// A box with rounded edges. `sag` hollows its top, `puff` swells its sides, and `pillow` pinches it thin towards
    /// its rim. It is shaped first and then turned by `turn` about its middle, which stands at `at`.
    mutating func cushion(_ size: SIMD3<Float>, radius: Float, at: SIMD3<Float>, color: SIMD3<Float>,
                          turn: simd_quatf = simd_quatf(angle: 0, axis: SIMD3<Float>(0, 1, 0)),
                          sag: Float = 0, puff: Float = 0, pillow: Bool = false, fine: Int = 3) {
        let half: SIMD3<Float> = size / 2
        let r: Float = min(radius, min(half.x, min(half.y, half.z)) * 0.98)
        let inner: SIMD3<Float> = half - SIMD3<Float>(repeating: r)
        let start = points.count
        func samples(_ axis: Int) -> [Float] {
            let h = half[axis], n = inner[axis]
            var list: [Float] = [-h, -h + r * 0.35]
            for i in 0...fine { list.append(-n + 2 * n * Float(i) / Float(fine)) }
            list.append(h - r * 0.35)
            list.append(h)
            return list
        }
        for axis in 0..<3 {
            let u = (axis + 1) % 3, v = (axis + 2) % 3
            let us = samples(u), vs = samples(v)
            for side: Float in [-1, 1] {
                var places: [SIMD3<Float>] = [], outs: [SIMD3<Float>] = []
                for a in us {
                    for b in vs {
                        var p = SIMD3<Float>(0, 0, 0)
                        p[axis] = side * half[axis]
                        p[u] = a
                        p[v] = b
                        let q = simd_clamp(p, SIMD3<Float>(repeating: 0) - inner, inner)
                        let n = simd_normalize(p - q)
                        var shaped: SIMD3<Float> = q + n * r
                        let rel: SIMD3<Float> = shaped / half
                        let flat = SIMD3<Float>(max(0, 1 - rel.x * rel.x), max(0, 1 - rel.y * rel.y), max(0, 1 - rel.z * rel.z))
                        if pillow {
                            let full: Float = (flat.x * flat.z).squareRoot()
                            shaped.y *= 0.22 + 0.78 * full.squareRoot()
                        }
                        if rel.y > 0 { shaped.y -= sag * flat.x * flat.z * rel.y }
                        shaped.x += rel.x * puff * flat.y * flat.z
                        shaped.z += rel.z * puff * flat.x * flat.y
                        places.append(at + turn.act(shaped))
                        outs.append(turn.act(n))
                    }
                }
                sheet(us.count, vs.count, places, outs, Array(repeating: color, count: places.count), lay: axis)
            }
        }
        weld(from: start)
    }

    /// A round cord through `path`, `thick` at its start and `thin` at its end.
    mutating func cord(_ path: [SIMD3<Float>], _ thick: Float, _ thin: Float, _ color: SIMD3<Float>, sides: Int = 4) {
        if path.count < 2 { return }
        var places: [SIMD3<Float>] = [], outs: [SIMD3<Float>] = []
        var side = SIMD3<Float>(1, 0, 0)
        for i in path.indices {
            let along = simd_normalize(path[min(path.count - 1, i + 1)] - path[max(0, i - 1)])
            side -= along * simd_dot(side, along)
            if simd_length_squared(side) < 1e-4 {
                side = simd_cross(along, SIMD3<Float>(0, 0, 1))
                if simd_length_squared(side) < 1e-4 { side = simd_cross(along, SIMD3<Float>(0, 1, 0)) }
            }
            side = simd_normalize(side)
            let up = simd_cross(along, side)
            let radius: Float = thick + (thin - thick) * Float(i) / Float(path.count - 1)
            for k in 0...sides {
                let a: Float = Float(k) / Float(sides) * 2 * Float.pi
                let out: SIMD3<Float> = side * cos(a) + up * sin(a)
                places.append(path[i] + out * radius)
                outs.append(out)
            }
        }
        sheet(path.count, sides + 1, places, outs, Array(repeating: color, count: places.count))
    }

    /// A ball stretched to `size`. `shape` may push each point about; it gets the way out of the middle and the point.
    mutating func ball(_ at: SIMD3<Float>, _ size: SIMD3<Float>, _ color: SIMD3<Float>, rows: Int, sides: Int,
                       turn: simd_quatf = simd_quatf(angle: 0, axis: SIMD3<Float>(0, 1, 0)),
                       shape: (SIMD3<Float>, SIMD3<Float>) -> SIMD3<Float> = { _, p in p },
                       paint: ((SIMD3<Float>) -> SIMD3<Float>)? = nil) {
        var places: [SIMD3<Float>] = [], outs: [SIMD3<Float>] = [], tones: [SIMD3<Float>] = []
        let start = points.count
        for r in 0...rows {
            let down: Float = Float(r) / Float(rows) * Float.pi
            for c in 0...sides {
                let around: Float = Float(c % sides) / Float(sides) * 2 * Float.pi
                let way = SIMD3<Float>(sin(down) * sin(around), cos(down), sin(down) * cos(around))
                let place: SIMD3<Float> = at + turn.act(shape(way, way * size))
                places.append(place)
                outs.append(turn.act(simd_normalize(way / size)))
                tones.append(paint?(place) ?? color)
            }
        }
        sheet(rows + 1, sides + 1, places, outs, tones)
        weld(from: start)
    }

    /// A surface turned on a wheel about the upright line through `at`. `profile` is radius and height from the foot up,
    /// over the rim and down inside. Each step is its own band, so a rim stays crisp.
    mutating func lathe(_ profile: [SIMD2<Float>], at: SIMD3<Float>, sides: Int, _ color: SIMD3<Float>) {
        for j in 1..<profile.count {
            let a = profile[j - 1], b = profile[j]
            let slope = SIMD2<Float>(b.y - a.y, a.x - b.x)
            var places: [SIMD3<Float>] = [], outs: [SIMD3<Float>] = []
            for p in [a, b] {
                for k in 0...sides {
                    let t: Float = Float(k) / Float(sides) * 2 * Float.pi
                    let w = SIMD3<Float>(sin(t), 0, cos(t))
                    let flank: SIMD3<Float> = w * p.x
                    let height = SIMD3<Float>(0, p.y, 0)
                    let place: SIMD3<Float> = at + flank + height
                    places.append(place)
                    let sideways: SIMD3<Float> = w * slope.x
                    let rise: Float = slope.y + Float(1e-5)
                    let facing: SIMD3<Float> = sideways + SIMD3<Float>(0, rise, 0)
                    outs.append(simd_normalize(facing))
                }
            }
            sheet(2, sides + 1, places, outs, Array(repeating: color, count: places.count))
        }
    }

    /// A leaf from `base` going `way`, folded along its mid-rib and bent down by `droop` towards its tip.
    mutating func leaf(_ base: SIMD3<Float>, _ way: SIMD3<Float>, long: Float, wide: Float, droop: Float,
                       _ color: SIMD3<Float>, steps: Int = 4) {
        let along = simd_normalize(way)
        var side = simd_cross(along, SIMD3<Float>(0, 1, 0))
        if simd_length_squared(side) < 1e-4 { side = SIMD3<Float>(1, 0, 0) }
        side = simd_normalize(side)
        let up = simd_cross(side, along)
        var places: [SIMD3<Float>] = [], outs: [SIMD3<Float>] = [], tones: [SIMD3<Float>] = []
        for i in 0...steps {
            let t: Float = Float(i) / Float(steps)
            let middle: SIMD3<Float> = base + along * (long * t) - SIMD3<Float>(0, droop * long * t * t, 0)
            let swell: Float = sin(Float.pi * pow(t, 0.75))
            let half: Float = i == steps ? 0 : wide / 2 * max(0.08, swell)
            let lift: SIMD3<Float> = up * (half * 0.45)
            places.append(middle - side * half + lift)
            places.append(middle)
            places.append(middle + side * half + lift)
            for _ in 0..<3 { outs.append(up) }
            tones.append(color * 0.82)
            tones.append(color * 1.3)
            tones.append(color * 0.95)
        }
        sheet(steps + 1, 3, places, outs, tones)
    }

    func node(_ material: SCNMaterial) -> SCNNode? {
        if indices.isEmpty { return nil }
        let stride = MemoryLayout<SIMD4<Float>>.stride
        let data = paints.withUnsafeBufferPointer { Data(buffer: $0) }
        let painted = SCNGeometrySource(data: data, semantic: .color, vectorCount: paints.count, usesFloatComponents: true,
                                        componentsPerVector: 4, bytesPerComponent: MemoryLayout<Float>.size, dataOffset: 0, dataStride: stride)
        let sources = [SCNGeometrySource(vertices: points.map { SCNVector3($0.x, $0.y, $0.z) }),
                       SCNGeometrySource(normals: normals.map { SCNVector3($0.x, $0.y, $0.z) }),
                       SCNGeometrySource(textureCoordinates: spots.map { CGPoint(x: CGFloat($0.x), y: CGFloat($0.y)) }),
                       painted]
        let shape = SCNGeometry(sources: sources, elements: [SCNGeometryElement(indices: indices, primitiveType: .triangles)])
        shape.materials = [material]
        return SCNNode(geometry: shape)
    }
}

@MainActor
extension OfficeModels {
    private static var softKept: [String: SCNNode] = [:]
    private static var softSurfaces: [SoftSurface: SCNMaterial] = [:]

    /// A soft or growing piece, or nil for a kind not made here. Of the pond only the shore and what grows there is
    /// made: its water moves, and stays with whoever draws what moves.
    static func soft(_ kind: String, size: SIMD3<Float>, colors: [SIMD3<Float>], night: Bool) -> SCNNode? {
        let kind = kind.lowercased()
        var key = "\(kind)|\(night)|\(size.x),\(size.y),\(size.z)"
        for c in colors { key += "|\(c.x),\(c.y),\(c.z)" }
        if let kept = softKept[key] { return kept.clone() }

        var kit: SoftKit = [:]
        /// The size the piece is made at here. Only a rug is stretched; anything else is at most made smaller.
        let design: SIMD3<Float>
        /// Where the middle of the footprint lies from the point the plan builds the piece round.
        var middle = SIMD3<Float>(0, 0, 0)
        var flat = false
        switch kind {
        case "sofa":
            softSofa(&kit, colors, night)
            design = v3(3.0, 0.83, 0.96)
            middle = v3(0, 0, -0.05)
        case "armchair":
            softArmchair(&kit, colors, night)
            design = v3(1.04, 0.93, 0.92)
            middle = v3(0, 0, -0.045)
        case "beanbag":
            softBeanbag(&kit, colors, night)
            design = v3(0.94, 0.72, 0.92)
        case "rug":
            softRoundRug(&kit, colors, night)
            design = v3(3.4, 0, 3.4)
            flat = true
        case "mat":
            softMat(&kit, colors, night)
            design = v3(3.4, 0, 3.4)
            flat = true
        case "carpet":
            softLongRug(&kit, colors, night)
            design = v3(3.2, 0, 2.0)
            flat = true
        case "stripes":
            softStripes(&kit, colors, night)
            design = v3(2.8, 0, 1.8)
            flat = true
        case "plant":
            softPlant(&kit, colors, night)
            design = v3(0.5, 1.28, 0.5)
        case "tree":
            softTree(&kit, colors, night)
            design = v3(0.8, 2.0, 0.8)
            middle = v3(0.015, 0, 0.05)
        case "cactus":
            softCactus(&kit, colors, night)
            design = v3(0.5, 1.12, 0.36)
            middle = v3(-0.012, 0, 0)
        case "flowers":
            softFlowers(&kit, colors, night)
            design = v3(1.12, 0.72, 0.34)
        case "pond":
            softPond(&kit)
            design = v3(2.76, 0, 2.04)
        default:
            return nil
        }

        let inside = SCNNode()
        for surface in SoftSurface.allCases {
            guard let mesh = kit[surface], let node = mesh.node(softSurface(surface)) else { continue }
            node.castsShadow = !flat
            inside.addChildNode(node)
        }
        var stretch = SIMD3<Float>(1, 1, 1)
        if flat {
            // A rug is as wide and deep as asked, larger or smaller, and as thick as ever.
            if size.x > 0 { stretch.x = size.x / design.x }
            if size.z > 0 { stretch.z = size.z / design.z }
        } else if kind != "pond" {
            // The pond keeps its size, or its shore would leave its water.
            var fit: Float = 1
            for axis in 0..<3 where size[axis] > 0 {
                let room: Float = size[axis] / design[axis]
                // A few parts in a hundred are the difference between two ways of measuring the same piece.
                if room < 0.9 { fit = min(fit, room) }
            }
            stretch = SIMD3<Float>(repeating: fit)
        }
        inside.simdScale = stretch
        inside.simdPosition = SIMD3<Float>(0, 0, 0) - middle * stretch
        let whole = SCNNode()
        whole.addChildNode(inside)
        softKept[key] = whole
        return whole.clone()
    }

    // MARK: Surfaces

    private static func softSurface(_ which: SoftSurface) -> SCNMaterial {
        if let kept = softSurfaces[which] { return kept }
        let side = 128
        func grain(_ x: Int, _ y: Int, _ cells: Int, _ seed: UInt64) -> Float { PlaceScenery.noise(x, y, side: side, cells: cells, seed: seed) }
        func grey(_ v: Float) -> SIMD3<Float> { SIMD3<Float>(repeating: v) }
        let made: SCNMaterial
        switch which {
        case .fabric:
            // One picture covers a quarter of a metre: a weave as coarse as the toys' own.
            made = PlaceScenery.textured(side: side, across: 4, along: 4, relief: 1.4,
                height: { x, y in
                    let over = ((x / 8) + (y / 8)) % 2 == 0
                    let thread: Float = over ? sin(Float(y % 8) / 8 * Float.pi) : sin(Float(x % 8) / 8 * Float.pi)
                    return thread * 0.7 + grain(x, y, 40, 3) * 0.3
                },
                color: { x, y, h in grey(0.87 + h * 0.11 + grain(x, y, 9, 4) * 0.04) },
                rough: { _, _, h in 0.95 - h * 0.06 })
        case .pile:
            made = PlaceScenery.textured(side: side, across: 3, along: 3, relief: 2.2,
                height: { x, y in grain(x, y, 48, 5) * 0.65 + grain(x, y, 21, 6) * 0.35 },
                color: { x, y, h in grey(0.83 + h * 0.15 + grain(x, y, 5, 7) * 0.04) },
                rough: { _, _, _ in 0.97 })
        case .wood:
            // The grain runs along the picture's width.
            func rings(_ x: Int, _ y: Int) -> Float {
                let wave: Float = grain(x, y, 3, 8) * 5
                return 0.5 + 0.5 * sin(Float(y) / Float(side) * 2 * Float.pi * 11 + wave)
            }
            made = PlaceScenery.textured(side: side, across: 1.7, along: 2.4, relief: 0.35,
                height: { x, y in rings(x, y) },
                color: { x, y, h in grey(0.82 + h * 0.14 + grain(x, y, 30, 9) * 0.05) },
                rough: { _, _, h in 0.52 - h * 0.08 })
        case .glaze:
            made = PlaceScenery.finish(grey(1), rough: 0.28)
        case .leaf:
            made = PlaceScenery.finish(grey(1), rough: 0.46)
            made.isDoubleSided = true
        case .stone:
            made = PlaceScenery.textured(side: side, across: 3, along: 3, relief: 1.6,
                height: { x, y in grain(x, y, 7, 10) * 0.6 + grain(x, y, 29, 11) * 0.4 },
                color: { x, y, h in grey(0.74 + h * 0.2 + grain(x, y, 55, 12) * 0.08) },
                rough: { _, _, h in 0.9 - h * 0.15 })
        case .soil:
            made = PlaceScenery.textured(side: side, across: 5, along: 5, relief: 3,
                height: { x, y in grain(x, y, 24, 13) * 0.7 + grain(x, y, 51, 14) * 0.3 },
                color: { _, _, h in grey(0.45 + h * 0.55) },
                rough: { _, _, _ in 1 })
        }
        softSurfaces[which] = made
        return made
    }

    // MARK: Colours

    private static func softColor(_ colors: [SIMD3<Float>], _ i: Int, _ spare: UInt32, _ night: Bool) -> SIMD3<Float> {
        if i < colors.count { return colors[i] }
        return OfficeColor(spare).rgb * (night ? 0.68 : 1)
    }

    private static func softPaint(_ hex: UInt32) -> SIMD3<Float> { OfficeColor(hex).rgb }

    /// True when `b` is only a darker `a`, which is how the plan paints the back of a seat.
    private static func softShade(_ b: SIMD3<Float>, of a: SIMD3<Float>) -> Bool {
        let ratio: SIMD3<Float> = b / simd_max(a, SIMD3<Float>(repeating: 0.002))
        return ratio.max() <= 1.001 && ratio.min() >= 0.62 && ratio.max() - ratio.min() < 0.14
    }

    // MARK: Seats

    /// A closed cord round a flat rectangle with rounded corners.
    private static func softPiping(_ mesh: inout SoftMesh, middle: SIMD3<Float>, wide: Float, deep: Float, corner: Float, _ color: SIMD3<Float>) {
        var path: [SIMD3<Float>] = []
        let x: Float = wide / 2 - corner, z: Float = deep / 2 - corner
        let corners: [(Float, Float, Float)] = [(x, z, 0), (-x, z, 0.5), (-x, -z, 1), (x, -z, 1.5)]
        for (cx, cz, from) in corners {
            for i in 0...4 {
                let a: Float = (from + Float(i) / 8) * Float.pi
                path.append(middle + v3(cx + cos(a) * corner, 0, cz + sin(a) * corner))
            }
        }
        path.append(path[0])
        mesh.cord(path, 0.008, 0.008, color, sides: 4)
    }

    /// A turned wooden foot, narrower at the floor.
    private static func softFoot(_ mesh: inout SoftMesh, x: Float, z: Float, high: Float, _ color: SIMD3<Float>) {
        let profile: [SIMD2<Float>] = [SIMD2<Float>(0, 0), SIMD2<Float>(0.022, 0), SIMD2<Float>(0.028, 0.012), SIMD2<Float>(0.044, high), SIMD2<Float>(0, high)]
        mesh.lathe(profile, at: v3(x, 0, z), sides: 12, color)
    }

    private static func softSofa(_ kit: inout SoftKit, _ colors: [SIMD3<Float>], _ night: Bool) {
        let main = softColor(colors, 0, 0x3F7CAC, night)
        var back: SIMD3<Float> = main * 0.85
        var others: [SIMD3<Float>] = []
        for c in colors.dropFirst() {
            if softShade(c, of: main) { back = c } else { others.append(c) }
        }
        let dim: Float = night ? 0.68 : 1
        let paleCream: SIMD3<Float> = softPaint(0xEFE4D2) * dim
        let paleClay: SIMD3<Float> = softPaint(0xCC7650) * dim
        let cream: SIMD3<Float> = others.count >= 2 ? others[0] : paleCream
        let accent: SIMD3<Float> = others.last ?? paleClay
        let woodShade: Float = night ? 0.6 : 1
        let wood: SIMD3<Float> = softPaint(0x8A5F43) * woodShade
        var cloth = kit[.fabric] ?? SoftMesh()
        var feet = kit[.wood] ?? SoftMesh()

        // The frame the cushions rest on.
        cloth.cushion(v3(2.62, 0.19, 0.84), radius: 0.045, at: v3(0, 0.185, -0.01), color: back)
        cloth.cushion(v3(2.62, 0.52, 0.15), radius: 0.065, at: v3(0, 0.51, -0.445), color: back,
                      turn: simd_quatf(angle: -0.06, axis: v3(1, 0, 0)))
        for x: Float in [-1.38, 1.38] {
            cloth.cushion(v3(0.22, 0.42, 0.86), radius: 0.05, at: v3(x, 0.29, -0.01), color: back)
            // The roll on top of each arm.
            cloth.cushion(v3(0.24, 0.14, 0.9), radius: 0.068, at: v3(x, 0.515, 0), color: back, puff: 0.008)
            softPiping(&cloth, middle: v3(x, 0.47, 0), wide: 0.238, deep: 0.898, corner: 0.06, main * 0.7)
        }
        for i in 0..<3 {
            let x: Float = Float(i - 1) * 0.844
            cloth.cushion(v3(0.836, 0.13, 0.7), radius: 0.055, at: v3(x, 0.335, 0.075), color: main, sag: 0.018, puff: 0.012, fine: 4)
            softPiping(&cloth, middle: v3(x, 0.372, 0.075), wide: 0.822, deep: 0.69, corner: 0.055, main * 0.68)
            cloth.cushion(v3(0.826, 0.4, 0.17), radius: 0.08, at: v3(x, 0.6, -0.31), color: main,
                          turn: simd_quatf(angle: -0.13, axis: v3(1, 0, 0)), puff: 0.022, fine: 4)
        }
        // Two throw cushions, stood up in the corners and leaning back.
        let pillows: [(Float, SIMD3<Float>, Float)] = [(-1.02, cream, 0.16), (1.04, accent, -0.2)]
        for (x, color, lean) in pillows {
            let stand = simd_quatf(angle: lean, axis: v3(0, 0, 1)) * simd_quatf(angle: Float.pi / 2 - 0.28, axis: v3(1, 0, 0))
            cloth.cushion(v3(0.36, 0.15, 0.34), radius: 0.035, at: v3(x, 0.555, -0.17), color: color, turn: stand, pillow: true, fine: 4)
        }
        for x: Float in [-1.36, 1.36] {
            for z: Float in [-0.36, 0.34] { softFoot(&feet, x: x, z: z, high: 0.095, wood) }
        }
        kit[.fabric] = cloth
        kit[.wood] = feet
    }

    private static func softArmchair(_ kit: inout SoftKit, _ colors: [SIMD3<Float>], _ night: Bool) {
        let main = softColor(colors, 0, 0x3F7CAC, night)
        var back: SIMD3<Float> = main * 0.83
        let woodShade: Float = night ? 0.6 : 1
        var wood: SIMD3<Float> = softPaint(0x8A5F43) * woodShade
        for c in colors.dropFirst() {
            if softShade(c, of: main) { back = c } else { wood = c }
        }
        var cloth = kit[.fabric] ?? SoftMesh()
        var feet = kit[.wood] ?? SoftMesh()
        cloth.cushion(v3(0.72, 0.18, 0.74), radius: 0.045, at: v3(0, 0.18, 0.02), color: back)
        cloth.cushion(v3(0.8, 0.66, 0.15), radius: 0.07, at: v3(0, 0.57, -0.38), color: back,
                      turn: simd_quatf(angle: -0.09, axis: v3(1, 0, 0)))
        for x: Float in [-0.42, 0.42] {
            cloth.cushion(v3(0.18, 0.4, 0.76), radius: 0.045, at: v3(x, 0.29, 0.01), color: back)
            cloth.cushion(v3(0.205, 0.13, 0.8), radius: 0.063, at: v3(x, 0.49, 0.015), color: back, puff: 0.008)
            softPiping(&cloth, middle: v3(x, 0.446, 0.015), wide: 0.2, deep: 0.798, corner: 0.055, main * 0.68)
        }
        cloth.cushion(v3(0.65, 0.135, 0.66), radius: 0.058, at: v3(0, 0.332, 0.08), color: main, sag: 0.018, puff: 0.014, fine: 4)
        softPiping(&cloth, middle: v3(0, 0.37, 0.08), wide: 0.64, deep: 0.65, corner: 0.058, main * 0.68)
        cloth.cushion(v3(0.62, 0.42, 0.16), radius: 0.075, at: v3(0, 0.62, -0.27), color: main,
                      turn: simd_quatf(angle: -0.17, axis: v3(1, 0, 0)), puff: 0.024, fine: 4)
        for x: Float in [-0.4, 0.4] {
            for z: Float in [-0.32, 0.32] { softFoot(&feet, x: x, z: z, high: 0.095, wood) }
        }
        kit[.fabric] = cloth
        kit[.wood] = feet
    }

    private static func softBeanbag(_ kit: inout SoftKit, _ colors: [SIMD3<Float>], _ night: Bool) {
        let main = softColor(colors, 0, 0xCC7650, night)
        let back = colors.count > 1 ? colors[1] : main * 0.88
        var cloth = kit[.fabric] ?? SoftMesh()
        // The body slumps: wide and flat on the floor, hollow where one sits.
        let slump: (SIMD3<Float>, SIMD3<Float>) -> SIMD3<Float> = { way, p in
            var q = p
            let around = atan2(way.x, way.z)
            let low: Float = max(0, -way.y)
            let spread: Float = 1 + low * 0.14 + 0.025 * sin(around * 7 + way.y * 5) * (1 - abs(way.y))
            q.x *= spread
            q.z *= spread
            if way.y > 0 {
                let near: Float = way.x * way.x + (way.z - 0.22) * (way.z - 0.22)
                q.y -= 0.065 * exp(-near * 5)
            }
            q.y = max(q.y, -0.226)
            return q
        }
        cloth.ball(v3(0, 0.23, 0), v3(0.435, 0.27, 0.43), main, rows: 18, sides: 30, shape: slump)
        cloth.ball(v3(0, 0.43, -0.23), v3(0.34, 0.29, 0.18), back, rows: 12, sides: 24,
                   turn: simd_quatf(angle: -0.42, axis: v3(1, 0, 0)),
                   shape: { (way: SIMD3<Float>, p: SIMD3<Float>) -> SIMD3<Float> in
                       let waveX: Float = sin(way.x * Float(9))
                       let waveY: Float = sin(way.y * Float(7))
                       let ripple: Float = Float(0.035) * waveX * waveY
                       let swell: Float = Float(1) + ripple
                       return p * swell
                   })
        // The seams between its panels.
        for i in 0..<6 {
            let around: Float = (Float(i) + 0.5) / 6 * 2 * Float.pi
            var path: [SIMD3<Float>] = []
            for j in 1...14 {
                let down: Float = Float(j) / 16 * Float.pi
                let way = v3(sin(down) * sin(around), cos(down), sin(down) * cos(around))
                path.append(v3(0, 0.23, 0) + slump(way, way * v3(0.437, 0.272, 0.432)))
            }
            cloth.cord(path, 0.007, 0.007, main * 0.7, sides: 4)
        }
        kit[.fabric] = cloth
    }

    // MARK: Rugs

    private static let softRugTop: Float = 0.038

    /// A round rug as rings from its middle outwards. Each band is a radius to reach and its colour.
    private static func softDisc(_ mesh: inout SoftMesh, radius: Float, bands: [(Float, SIMD3<Float>)], uneven: Float) {
        let sides = 72
        var rings: [(Float, Float, SIMD3<Float>)] = []
        var inner: Float = 0
        for (outer, color) in bands {
            rings.append((inner, softRugTop, color))
            rings.append((outer, softRugTop, color))
            inner = outer
        }
        let edge = bands.last?.1 ?? v3(0.5, 0.5, 0.5)
        rings.append((radius - 0.022, softRugTop, edge))
        rings.append((radius - 0.007, softRugTop - 0.005, edge))
        rings.append((radius, softRugTop - 0.013, edge * 0.9))
        rings.append((radius - 0.006, 0.017, edge * 0.6))
        var places: [SIMD3<Float>] = [], outs: [SIMD3<Float>] = [], tones: [SIMD3<Float>] = []
        for (r, y, color) in rings {
            let rim: Float = max(0, min(1, (r - radius + 0.1) / 0.1))
            for k in 0...sides {
                let a: Float = Float(k % sides) / Float(sides) * 2 * Float.pi
                let wave: Float = sin(a * 7 + 1) * 0.5 + sin(a * 17) * 0.3 + sin(a * 31 + 2) * 0.2
                let reach: Float = r + wave * uneven * rim
                places.append(v3(sin(a) * reach, y, cos(a) * reach))
                let lean: Float = y < softRugTop ? 1.5 : 0
                outs.append(v3(sin(a) * lean, 1, cos(a) * lean))
                tones.append(color)
            }
        }
        mesh.sheet(rings.count, sides + 1, places, outs, tones, lay: 1)
    }

    /// A small flat shape of four corners lying on a rug, given going round it.
    private static func softPatch(_ mesh: inout SoftMesh, _ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>, _ d: SIMD3<Float>, _ color: SIMD3<Float>) {
        let up = v3(0, 1, 0)
        mesh.sheet(2, 2, [a, b, d, c], [up, up, up, up], [color, color, color, color], lay: 1)
    }

    private static func softRoundRug(_ kit: inout SoftKit, _ colors: [SIMD3<Float>], _ night: Bool) {
        let edge = softColor(colors, 0, 0xE5C3C1, night)
        let field = softColor(colors, 1, 0xF5DDDB, night)
        var pile = kit[.pile] ?? SoftMesh()
        softDisc(&pile, radius: 1.694, bands: [(1.22, field), (1.27, edge), (1.47, field), (1.5, field * 0.9), (1.66, edge)], uneven: 0.005)
        // A ring of small diamonds in the border.
        for i in 0..<40 {
            let a: Float = Float(i) / 40 * 2 * Float.pi
            let out = v3(sin(a), 0, cos(a)), side = v3(cos(a), 0, -sin(a))
            let middle: SIMD3<Float> = out * 1.58 + v3(0, softRugTop + 0.0012, 0)
            softPatch(&pile, middle - out * 0.055, middle + side * 0.04, middle + out * 0.055, middle - side * 0.04, field)
        }
        kit[.pile] = pile
    }

    private static func softMat(_ kit: inout SoftKit, _ colors: [SIMD3<Float>], _ night: Bool) {
        let color = colors.first ?? softPaint(night ? 0x4A4F57 : 0xE6E2DA)
        var pile = kit[.pile] ?? SoftMesh()
        softDisc(&pile, radius: 1.7, bands: [(1.52, color), (1.55, color * 0.9), (1.66, color)], uneven: 0)
        kit[.pile] = pile
    }

    /// The outline of a rectangle with rounded corners, closed, on the floor.
    private static func softOutline(_ halfW: Float, _ halfD: Float, _ corner: Float) -> [SIMD2<Float>] {
        var ring: [SIMD2<Float>] = []
        let c = max(0.004, min(corner, min(halfW, halfD)))
        let x = halfW - c, z = halfD - c
        let corners: [(Float, Float, Float)] = [(x, z, 0), (-x, z, 0.5), (-x, -z, 1), (x, -z, 1.5)]
        for (cx, cz, from) in corners {
            for i in 0...5 {
                let a: Float = (from + Float(i) / 10) * Float.pi
                ring.append(SIMD2<Float>(cx + cos(a) * c, cz + sin(a) * c))
            }
        }
        ring.append(ring[0])
        return ring
    }

    private static func softLongRug(_ kit: inout SoftKit, _ colors: [SIMD3<Float>], _ night: Bool) {
        let edge = softColor(colors, 0, 0x85B3D3, night)
        let field = softColor(colors, 1, 0xAFD2EA, night)
        let band = softColor(colors, 2, 0x8FC1E3, night)
        var pile = kit[.pile] ?? SoftMesh()
        let halfW: Float = 1.54, halfD: Float = 1.0, top = softRugTop
        let foot: SIMD3<Float> = edge * 0.6, side: SIMD3<Float> = edge * 0.9
        let under: Float = top - 0.013, brim: Float = top - 0.005
        // Inset from the edge, height, colour.
        let steps: [(Float, Float, SIMD3<Float>)] = [
            (0.006, 0.017, foot), (0, under, side), (0.008, brim, edge), (0.022, top, edge),
            (0.11, top, edge), (0.11, top, field), (0.14, top, field), (0.14, top, edge), (0.17, top, edge), (0.17, top, field),
            (0.6, top, field), (0.99, top, field),
        ]
        var places: [SIMD3<Float>] = [], outs: [SIMD3<Float>] = [], tones: [SIMD3<Float>] = []
        var columns = 0
        for (inset, y, color) in steps {
            let ring = softOutline(halfW - inset, halfD - inset, 0.08 - inset * 0.4)
            columns = ring.count
            for p in ring {
                places.append(v3(p.x, y, p.y))
                let lean: Float = y < top ? 1.5 : 0
                outs.append(v3(p.x / halfW * lean, 1, p.y / halfD * lean))
                tones.append(color)
            }
        }
        pile.sheet(steps.count, columns, places, outs, tones, lay: 1)
        for x: Float in [-1.1, 1.1] {
            let y = top + 0.0012
            softPatch(&pile, v3(x - 0.06, y, -0.83), v3(x + 0.06, y, -0.83), v3(x + 0.06, y, 0.83), v3(x - 0.06, y, 0.83), band)
        }
        // Fringe at both ends.
        var dice = PlaceScenery.Dice(17)
        for end: Float in [-1, 1] {
            for i in 0..<44 {
                let z: Float = -0.93 + Float(i) * 0.0433
                let from: Float = end * (halfW - 0.012)
                let to: Float = end * (halfW + dice.next(0.042, 0.06))
                let sway: Float = dice.next(-0.012, 0.012)
                softPatch(&pile, v3(from, 0.03, z - 0.009), v3(to, 0.022, z + sway - 0.006),
                          v3(to, 0.022, z + sway + 0.006), v3(from, 0.03, z + 0.009), field)
            }
        }
        kit[.pile] = pile
    }

    /// Ten stripes exactly where the plan has them; only the pile and the soft edge are new.
    private static func softStripes(_ kit: inout SoftKit, _ colors: [SIMD3<Float>], _ night: Bool) {
        let cream = softColor(colors, 0, 0xEFE4D2, night)
        let tint = softColor(colors, 1, 0xCC7650, night)
        var pile = kit[.pile] ?? SoftMesh()
        let top = softRugTop, low = softRugTop - 0.014
        for i in 0..<10 {
            let from: Float = -1.4 + Float(i) * 0.28
            var xs: [(Float, Float)] = [(from, top), (from + 0.28, top)]
            if i == 0 { xs = [(-1.4, low), (-1.388, top), (from + 0.28, top)] }
            if i == 9 { xs = [(from, top), (1.388, top), (1.4, low)] }
            let zs: [(Float, Float)] = [(-0.9, low), (-0.888, top), (0.888, top), (0.9, low)]
            var places: [SIMD3<Float>] = [], outs: [SIMD3<Float>] = [], tones: [SIMD3<Float>] = []
            for (z, zy) in zs {
                for (x, xy) in xs {
                    places.append(v3(x, min(xy, zy), z))
                    outs.append(v3(0, 1, 0))
                    tones.append(i % 2 == 1 ? tint : cream)
                }
            }
            pile.sheet(zs.count, xs.count, places, outs, tones, lay: 1)
        }
        kit[.pile] = pile
    }

    // MARK: Plants

    private static let softGreens: [UInt32] = [0x5E9A56, 0x79B268, 0x4C8450]

    private static func softGreen(_ dice: inout PlaceScenery.Dice, _ i: Int) -> SIMD3<Float> {
        softPaint(softGreens[i % 3]) * dice.next(0.78, 1.05)
    }

    /// A glazed pot with a rim, on its saucer, filled with soil to just below the top.
    private static func softPot(_ kit: inout SoftKit, _ color: SIMD3<Float>, foot: Float, mouth: Float, high: Float) {
        var glaze = kit[.glaze] ?? SoftMesh()
        var soil = kit[.soil] ?? SoftMesh()
        let saucer: [SIMD2<Float>] = [SIMD2<Float>(0, 0.002), SIMD2<Float>(foot + 0.032, 0.002), SIMD2<Float>(foot + 0.058, 0.032),
                                      SIMD2<Float>(foot + 0.044, 0.034), SIMD2<Float>(foot + 0.026, 0.018), SIMD2<Float>(0, 0.018)]
        glaze.lathe(saucer, at: v3(0, 0, 0), sides: 14, color * 0.85)
        let pot: [SIMD2<Float>] = [SIMD2<Float>(foot, 0.018), SIMD2<Float>(foot + 0.012, 0.032), SIMD2<Float>(mouth, high - 0.05),
                                   SIMD2<Float>(mouth + 0.015, high - 0.043), SIMD2<Float>(mouth + 0.015, high - 0.006), SIMD2<Float>(mouth + 0.003, high),
                                   SIMD2<Float>(mouth - 0.018, high - 0.006), SIMD2<Float>(mouth - 0.026, high - 0.05)]
        glaze.lathe(pot, at: v3(0, 0, 0), sides: 14, color)
        let earth: [SIMD2<Float>] = [SIMD2<Float>(mouth - 0.022, high - 0.042), SIMD2<Float>(0, high - 0.022)]
        soil.lathe(earth, at: v3(0, 0, 0), sides: 14, softPaint(0x5B4636))
        kit[.glaze] = glaze
        kit[.soil] = soil
    }

    /// Which of three plants grows in a pot of this colour. By hue, so it is the same plant by night as by day.
    private static func softSpecies(_ c: SIMD3<Float>) -> Int {
        let high = c.max()
        if high - c.min() < high * 0.15 { return 1 }
        if c.y >= high { return 0 }
        if c.z >= high { return 2 }
        return c.y > c.z * 1.3 ? 2 : 0
    }

    private static func softPlant(_ kit: inout SoftKit, _ colors: [SIMD3<Float>], _ night: Bool) {
        let tint = softColor(colors, 0, 0xCC7650, night)
        softPot(&kit, tint, foot: 0.14, mouth: 0.19, high: 0.35)
        var green = kit[.leaf] ?? SoftMesh()
        let species = softSpecies(tint)
        var dice = PlaceScenery.Dice(UInt64(23 + species))
        switch species {
        case 0:
            // Broad leaves, each at the end of its own arching stem.
            for i in 0..<18 {
                let a: Float = Float(i) * 2.4 + dice.next(-0.25, 0.25)
                let up: Float = Float(i) / 17
                let out = v3(cos(a), 0, sin(a))
                let reach: Float = 0.1 - up * 0.07 + dice.next(-0.015, 0.015)
                let high: Float = 0.52 + up * 0.5 + dice.next(-0.04, 0.04)
                let root: SIMD3<Float> = out * 0.035 + v3(0, 0.31, 0)
                let tip: SIMD3<Float> = out * reach + v3(0, high, 0)
                let bend: SIMD3<Float> = out * (reach * 0.25) + v3(0, 0.31 + (high - 0.31) * 0.7, 0)
                green.cord([root, bend, tip], 0.009, 0.005, softPaint(0x4C8450), sides: 3)
                let way: SIMD3<Float> = out + v3(0, 0.25 + up * 0.9, 0)
                green.leaf(tip, way, long: dice.next(0.17, 0.21), wide: dice.next(0.11, 0.145), droop: 0.35, softGreen(&dice, i))
            }
        case 1:
            // Upright blades with pale edges.
            for i in 0..<22 {
                let a: Float = Float(i) * 2.4
                let out = v3(cos(a), 0, sin(a))
                let base: SIMD3<Float> = out * dice.next(0.015, 0.1) + v3(0, 0.31, 0)
                let lean: Float = dice.next(0.05, 0.2)
                let long: Float = dice.next(0.45, 0.92)
                let way: SIMD3<Float> = out * lean + v3(0, 1, 0)
                green.leaf(base, way, long: long, wide: dice.next(0.06, 0.085), droop: lean * 0.25, softGreen(&dice, i), steps: 5)
            }
        default:
            // A rubber plant: glossy ovals up a few stems.
            for s in 0..<3 {
                let a: Float = Float(s) * 2.1
                let out = v3(cos(a), 0, sin(a))
                let high: Float = 1.14 - Float(s) * 0.2
                let root: SIMD3<Float> = out * 0.04 + v3(0, 0.3, 0)
                let middle: SIMD3<Float> = out * 0.075 + v3(0, (0.3 + high) / 2, 0)
                let top: SIMD3<Float> = out * 0.07 + v3(0, high, 0)
                green.cord([root, middle, top], 0.014, 0.007, softPaint(0x7A5B40), sides: 3)
                for i in 0..<7 {
                    let t: Float = 0.22 + Float(i) * 0.13
                    let on: SIMD3<Float> = t < 0.5 ? simd_mix(root, middle, SIMD3<Float>(repeating: t * 2))
                                                   : simd_mix(middle, top, SIMD3<Float>(repeating: t * 2 - 1))
                    let turn: Float = a + Float(i) * 2.4
                    let way = v3(cos(turn), dice.next(0.25, 0.75), sin(turn))
                    green.leaf(on, way, long: dice.next(0.15, 0.19), wide: dice.next(0.09, 0.11), droop: 0.3, softGreen(&dice, i + s))
                }
            }
        }
        kit[.leaf] = green
    }

    /// A crown of small leaves round `at`.
    private static func softCrown(_ mesh: inout SoftMesh, at: SIMD3<Float>, radius: Float, count: Int, _ dice: inout PlaceScenery.Dice) {
        for i in 0..<count {
            let y: Float = 1 - 2 * (Float(i) + 0.5) / Float(count)
            let ring: Float = max(0, 1 - y * y).squareRoot()
            let a: Float = Float(i) * 2.4
            let way = v3(cos(a) * ring, y, sin(a) * ring)
            let deep: Float = dice.next(0.55, 0.9)
            let base: SIMD3<Float> = at + way * (radius * deep) * v3(1, 0.9, 1)
            let lie: SIMD3<Float> = way + v3(dice.next(-0.7, 0.7), dice.next(-0.5, 0.5), dice.next(-0.7, 0.7))
            let shade: Float = 0.8 + 0.25 * way.y
            mesh.leaf(base, lie, long: dice.next(0.11, 0.15), wide: dice.next(0.065, 0.09), droop: 0.25,
                      softGreen(&dice, i) * shade, steps: 2)
        }
    }

    private static func softTree(_ kit: inout SoftKit, _ colors: [SIMD3<Float>], _ night: Bool) {
        let tint = softColor(colors, 0, 0xEFE4D2, night)
        var glaze = kit[.glaze] ?? SoftMesh()
        var soil = kit[.soil] ?? SoftMesh()
        var wood = kit[.wood] ?? SoftMesh()
        var green = kit[.leaf] ?? SoftMesh()
        // A square planter: four walls, a rim and short feet.
        for z: Float in [-0.23, 0.23] { glaze.cushion(v3(0.5, 0.38, 0.045), radius: 0.018, at: v3(0, 0.22, z), color: tint, fine: 1) }
        for x: Float in [-0.23, 0.23] { glaze.cushion(v3(0.045, 0.38, 0.43), radius: 0.018, at: v3(x, 0.22, 0), color: tint, fine: 1) }
        for z: Float in [-0.235, 0.235] { glaze.cushion(v3(0.53, 0.045, 0.06), radius: 0.018, at: v3(0, 0.415, z), color: tint, fine: 1) }
        for x: Float in [-0.235, 0.235] { glaze.cushion(v3(0.06, 0.045, 0.43), radius: 0.018, at: v3(x, 0.415, 0), color: tint, fine: 1) }
        for x: Float in [-0.19, 0.19] {
            for z: Float in [-0.19, 0.19] { glaze.cushion(v3(0.08, 0.04, 0.08), radius: 0.014, at: v3(x, 0.02, z), color: tint * 0.8, fine: 1) }
        }
        soil.cushion(v3(0.43, 0.06, 0.43), radius: 0.02, at: v3(0, 0.37, 0), color: softPaint(0x5B4636), fine: 1)
        let bark = colors.count > 1 ? colors[1] : softPaint(0x7A5B40)
        wood.cord([v3(0, 0.38, 0), v3(0.015, 0.7, 0.005), v3(-0.008, 1.0, 0), v3(0.01, 1.3, 0.01)], 0.058, 0.032, bark, sides: 8)
        var dice = PlaceScenery.Dice(31)
        let crowns: [(SIMD3<Float>, Float, Int)] = [
            (v3(0, 1.45, 0), 0.4, 150), (v3(-0.24, 1.25, 0.1), 0.29, 85), (v3(0.25, 1.28, -0.05), 0.31, 90),
            (v3(0.04, 1.74, 0.02), 0.27, 75), (v3(0.05, 1.3, 0.24), 0.26, 65),
        ]
        for (middle, radius, count) in crowns {
            let fork = v3(0, 1.02, 0)
            let bend: SIMD3<Float> = (fork + middle) / 2 + v3(0, 0.04, 0)
            wood.cord([fork, bend, middle], 0.024, 0.008, bark, sides: 5)
            softCrown(&green, at: middle, radius: radius, count: count, &dice)
        }
        kit[.glaze] = glaze
        kit[.soil] = soil
        kit[.wood] = wood
        kit[.leaf] = green
    }

    /// A ribbed cactus stem from `from` to `to`, rounded at its top.
    private static func softStem(_ mesh: inout SoftMesh, from: Float, to: Float, x: Float, radius: Float, _ color: SIMD3<Float>) {
        let sides = 27, rows = 12
        var places: [SIMD3<Float>] = [], outs: [SIMD3<Float>] = [], tones: [SIMD3<Float>] = []
        for j in 0...rows {
            let t: Float = Float(j) / Float(rows)
            let y: Float = from + (to - from) * t
            let left: Float = min(radius, to - y)
            let round: Float = max(0, radius * radius - (radius - left) * (radius - left)).squareRoot()
            for k in 0...sides {
                let a: Float = Float(k % sides) / Float(sides) * 2 * Float.pi
                let rib: Float = cos(a * 9)
                let r: Float = round * (1 + rib * 0.11)
                let out = v3(sin(a), 0, cos(a))
                places.append(v3(x, y, 0) + out * r)
                let rise: Float = (radius - left) / radius
                let flatten: Float = Float(1) - rise * Float(0.8)
                let flank: SIMD3<Float> = out * flatten
                let facing: SIMD3<Float> = flank + v3(0, rise, 0)
                outs.append(facing)
                let tone: Float = Float(0.92) + Float(0.22) * rib
                let shaded: SIMD3<Float> = color * tone
                tones.append(shaded)
            }
        }
        mesh.sheet(rows + 1, sides + 1, places, outs, tones)
    }

    private static func softCactus(_ kit: inout SoftKit, _ colors: [SIMD3<Float>], _ night: Bool) {
        let tint = softColor(colors, 0, 0xCC7650, night)
        softPot(&kit, tint, foot: 0.13, mouth: 0.18, high: 0.29)
        var green = kit[.leaf] ?? SoftMesh()
        let skin = softPaint(0x4C8450)
        softStem(&green, from: 0.25, to: 1.08, x: 0, radius: 0.12, skin)
        // The two arms bend out and then up.
        green.cord([v3(-0.09, 0.66, 0), v3(-0.21, 0.67, 0), v3(-0.265, 0.74, 0), v3(-0.27, 0.86, 0)], 0.052, 0.062, skin, sides: 10)
        green.ball(v3(-0.27, 0.86, 0), v3(0.062, 0.085, 0.062), skin, rows: 7, sides: 10)
        green.cord([v3(0.09, 0.52, 0), v3(0.19, 0.53, 0), v3(0.245, 0.6, 0), v3(0.25, 0.71, 0)], 0.048, 0.057, skin, sides: 10)
        green.ball(v3(0.25, 0.71, 0), v3(0.057, 0.078, 0.057), skin, rows: 7, sides: 10)
        let bloom = colors.count > 2 ? colors[colors.count - 1] : softPaint(0xD66F94)
        for i in 0..<9 {
            let a: Float = Float(i) / 9 * 2 * Float.pi
            green.leaf(v3(0, 1.075, 0), v3(cos(a), 0.8, sin(a)), long: 0.07, wide: 0.035, droop: 0.25, bloom, steps: 2)
        }
        green.ball(v3(0, 1.09, 0), v3(0.018, 0.018, 0.018), softPaint(0xF2E58C), rows: 5, sides: 8)
        kit[.leaf] = green
    }

    private static func softFlowers(_ kit: inout SoftKit, _ colors: [SIMD3<Float>], _ night: Bool) {
        let tint = softColor(colors, 0, 0xDDBE95, night)
        var wood = kit[.wood] ?? SoftMesh()
        var soil = kit[.soil] ?? SoftMesh()
        var green = kit[.leaf] ?? SoftMesh()
        // Planks with a gap between them, held by four posts.
        var dice = PlaceScenery.Dice(53)
        for row in 0..<3 {
            let y: Float = 0.068 + Float(row) * 0.104
            for z: Float in [-0.14, 0.14] {
                wood.cushion(v3(1.06, 0.096, 0.026), radius: 0.008, at: v3(0, y, z), color: tint * dice.next(0.9, 1.06), fine: 1)
            }
            for x: Float in [-0.53, 0.53] {
                wood.cushion(v3(0.026, 0.096, 0.27), radius: 0.008, at: v3(x, y, 0), color: tint * dice.next(0.9, 1.06), fine: 1)
            }
        }
        for x: Float in [-0.53, 0.53] {
            for z: Float in [-0.14, 0.14] { wood.cushion(v3(0.05, 0.355, 0.05), radius: 0.012, at: v3(x, 0.1775, z), color: tint * 0.8, fine: 1) }
        }
        soil.cushion(v3(1.04, 0.05, 0.25), radius: 0.018, at: v3(0, 0.32, 0), color: softPaint(0x5B4636), fine: 1)
        let petals: [UInt32] = [0xD66F94, 0xF2E58C, 0xF7F5F0, 0xB4614B, 0x8FC1E3]
        let dim: Float = night ? 0.68 : 1
        for i in 0..<9 {
            let x: Float = -0.44 + Float(i) * 0.11
            let z: Float = Float(i % 3 - 1) * 0.07
            let high: Float = 0.2 + Float(i * 5 % 4) * 0.04
            let head = v3(x + dice.next(-0.02, 0.02), 0.36 + high, z + dice.next(-0.02, 0.02))
            let bend = v3(x + dice.next(-0.015, 0.015), 0.34 + high * 0.5, z)
            green.cord([v3(x, 0.33, z), bend, head], 0.009, 0.007, softPaint(0x5E9A56), sides: 3)
            for turn in 0..<3 {
                let a: Float = Float(turn) * 2.1 + Float(i)
                green.leaf(v3(x, 0.35, z), v3(cos(a), 0.9, sin(a)), long: dice.next(0.1, 0.15), wide: 0.055, droop: 0.45,
                           softGreen(&dice, i + turn))
            }
            let color: SIMD3<Float> = softPaint(petals[i % 5]) * dim
            for p in 0..<6 {
                let a: Float = Float(p) / 6 * 2 * Float.pi + Float(i)
                green.leaf(head, v3(cos(a), 0.35, sin(a)), long: 0.065, wide: 0.05, droop: 0.2, color, steps: 3)
            }
            green.ball(head + v3(0, 0.012, 0), v3(0.02, 0.016, 0.02), softPaint(0xF2C94C) * dim, rows: 5, sides: 8)
        }
        kit[.wood] = wood
        kit[.soil] = soil
        kit[.leaf] = green
    }

    // MARK: The pond

    /// A rough stone, dark and wet where it meets the water.
    private static func softRock(_ mesh: inout SoftMesh, at: SIMD3<Float>, size: SIMD3<Float>, turn: Float, _ color: SIMD3<Float>,
                                 rows: Int, sides: Int, _ dice: inout PlaceScenery.Dice) {
        let one = dice.next(0, 6), two = dice.next(0, 6)
        mesh.ball(at, size, color, rows: rows, sides: sides, turn: simd_quatf(angle: turn, axis: v3(0, 1, 0)),
                  shape: { way, p in
                      let broad: Float = sin(way.x * 3.1 + one) * sin(way.z * 3.7 + two)
                      let fine: Float = sin(way.y * 5 + way.x * 4 + two)
                      let lumps: Float = broad * 0.16 + fine * 0.08
                      return p * (1 + lumps)
                  },
                  paint: { place in place.y < 0.085 ? color * 0.4 : color })
    }

    private static func softPond(_ kit: inout SoftKit) {
        var stone = kit[.stone] ?? SoftMesh()
        var green = kit[.leaf] ?? SoftMesh()
        var dice = PlaceScenery.Dice(67)
        let greys: [UInt32] = [0xA9A79F, 0xBDBAB0, 0x96958F]
        for i in 0..<17 {
            let a: Float = Float(i) / 17 * 2 * Float.pi
            let size = v3(dice.next(0.17, 0.215), dice.next(0.095, 0.14), dice.next(0.13, 0.165))
            softRock(&stone, at: v3(cos(a) * 1.18, 0.06, sin(a) * 0.82), size: size, turn: -a + Float.pi / 2 + dice.next(-0.3, 0.3),
                     softPaint(greys[i % 3]) * dice.next(0.85, 1.05), rows: 7, sides: 12, &dice)
            // A pebble in the gap to the next one.
            let b: Float = a + Float.pi / 17
            let small: Float = dice.next(0.045, 0.075)
            softRock(&stone, at: v3(cos(b) * 1.22, 0.035, sin(b) * 0.86), size: v3(small, small * 0.65, small * 0.9), turn: b,
                     softPaint(greys[(i + 1) % 3]) * 0.9, rows: 5, sides: 8, &dice)
        }
        // Reeds and cattails along the far left shore.
        for i in 0..<9 {
            let a: Float = 3.5 + Float(i) * 0.17
            let x: Float = cos(a), z: Float = sin(a) * 0.68
            let lean: Float = Float(i % 3 - 1) * 0.06
            let high: Float = 0.74 + Float(i % 3) * 0.16
            let top = v3(x - lean, high, z)
            green.cord([v3(x, 0.05, z), v3(x - lean * 0.3, high * 0.55, z), top], 0.013, 0.008, softPaint(softGreens[i % 3]), sides: 4)
            if i % 2 == 1 {
                let head: [SIMD2<Float>] = [SIMD2<Float>(0, 0), SIMD2<Float>(0.028, 0.02), SIMD2<Float>(0.034, 0.08), SIMD2<Float>(0.028, 0.14), SIMD2<Float>(0, 0.16)]
                green.lathe(head, at: top - v3(0, 0.06, 0), sides: 8, softPaint(0x7A5238))
                green.cord([top + v3(0, 0.09, 0), top + v3(-lean * 0.2, 0.17, 0)], 0.005, 0.002, softPaint(0xB9A46A), sides: 3)
            }
            for blade in 0..<2 {
                let turn: Float = Float(i) * 1.9 + Float(blade) * 2.6
                green.leaf(v3(x, 0.06, z), v3(cos(turn) * 0.25, 1, sin(turn) * 0.25), long: dice.next(0.42, 0.72), wide: 0.035,
                           droop: 0.2, softGreen(&dice, i + blade), steps: 5)
            }
        }
        // Lily pads, each with its notch, floating just over the water.
        let pads: [(Float, Float, Float)] = [(0.45, 0.2, 0.17), (0.1, 0.42, 0.12), (-0.35, 0.25, 0.14)]
        for (n, pad) in pads.enumerated() {
            let (x, z, radius) = pad
            let sides = 22
            var places: [SIMD3<Float>] = [], outs: [SIMD3<Float>] = [], tones: [SIMD3<Float>] = []
            let darken: Float = Float(1) - Float(n) * Float(0.1)
            let green3: SIMD3<Float> = softPaint(0x79B268) * darken
            let rings: [(Float, Float, Float)] = [(0, 0.088, 1.25), (0.55, 0.087, 0.95), (0.93, 0.089, 0.85), (1, 0.096, 1.05)]
            for (reach, y, shade) in rings {
                for k in 0...sides {
                    let a: Float = Float(n) * 2.3 + 0.18 + Float(k) / Float(sides) * (2 * Float.pi - 0.36)
                    places.append(v3(x + cos(a) * radius * reach, y, z + sin(a) * radius * reach))
                    outs.append(v3(0, 1, 0))
                    // Veins: every other spoke a little paler.
                    let vein: Float = k % 3 == 0 ? 1.12 : 1
                    let paleness: Float = shade * vein
                    let toned: SIMD3<Float> = green3 * paleness
                    tones.append(toned)
                }
            }
            green.sheet(rings.count, sides + 1, places, outs, tones)
        }
        let heart = v3(0.45, 0.095, 0.2)
        for ring in 0..<2 {
            for p in 0..<8 {
                let a: Float = (Float(p) + Float(ring) * 0.5) / 8 * 2 * Float.pi
                let rise: Float = ring == 0 ? 0.35 : 1.1
                green.leaf(heart, v3(cos(a), rise, sin(a)), long: ring == 0 ? 0.08 : 0.06, wide: 0.036, droop: 0.05,
                           softPaint(0xF0B9C6) * (ring == 0 ? 0.9 : 1), steps: 3)
            }
        }
        green.ball(heart + v3(0, 0.025, 0), v3(0.017, 0.013, 0.017), softPaint(0xF2E58C), rows: 5, sides: 8)
        kit[.stone] = stone
        kit[.leaf] = green
    }
}
