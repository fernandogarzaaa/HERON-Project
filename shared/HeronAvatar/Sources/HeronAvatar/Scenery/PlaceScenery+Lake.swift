import CoreGraphics
import Foundation
import SceneKit
import simd

extension PlaceScenery {
    // MARK: Lake

    /// A quiet lake shore: pebbly banks with old trees to both sides, reeds, rocks and driftwood at the water's edge,
    /// a weathered jetty, lilies, a wooded far shore and three ranges of hills fading into the air.
    static func lake(_ p: Palette) -> Built {
        var dice = Dice(41)
        let root = SCNNode()
        // Deep water is darker than the sky it mirrors, so the shallows and the far shore read against it.
        root.addChildNode(water(simd_mix(p.colors[5], p.colors[6], SIMD3<Float>(repeating: 0.7)) * 0.62, mirror: 0.36))

        // One mesh for each surface, so thousands of things cost only a dozen draws.
        var land = LakeMesh(), bank = LakeMesh(), beach = LakeMesh(), wood = LakeMesh(), plank = LakeMesh(), rock = LakeMesh(), flora = LakeMesh()
        var shallows = LakeMesh(), haze = LakeMesh()
        // Crowns close by, and those across the water which the air has already paled.
        var leaves = LakeCrowns(), distant = LakeCrowns()
        let small = lakeBall(0), ball = lakeBall(1), fine = lakeBall(2)
        // Where something stands on the ground: x, z and how wide. The ground is darker there.
        var feet: [SIMD3<Float>] = []

        lakeHills(&dice, land: &land, leaves: &distant)
        lakeShore(&dice, bank: &bank, leaves: &distant, wood: &wood, flora: &flora)
        lakeTrees(&dice, leaves: &leaves, wood: &wood, feet: &feet)
        lakeRocks(&dice, fine: fine, ball: ball, small: small, rock: &rock, shallows: &shallows, feet: &feet)
        lakeJetty(&dice, plank: &plank, shallows: &shallows)
        lakeDriftwood(&dice, plank: &plank, feet: &feet)
        lakeReeds(&dice, flora: &flora)
        lakePads(&dice, flora: &flora)
        lakeBeach(beach: &beach, shallows: &shallows, feet: feet)
        lakeHaze(haze: &haze)

        let beachPaint = lakeSand(p)
        root.addChildNode(land.node(lakeAtlas(p)))
        root.addChildNode(bank.node(lakeMeadow(p)))
        root.addChildNode(beach.node(beachPaint))
        // Leaf green, leaning a little to the hour's own ground, and never so blue that it turns teal.
        var green = simd_mix(SIMD3<Float>(0.135, 0.215, 0.035), simd_mix(p.near, p.ground, SIMD3<Float>(repeating: 0.5)), SIMD3<Float>(repeating: 0.16))
        green.z = min(green.z, green.y * 0.32)
        let across = simd_mix(green, p.far, SIMD3<Float>(repeating: 0.1))
        root.addChildNode(leaves.mass.node(lakeFoliage(green, seed: 101)))
        root.addChildNode(leaves.edge.node(lakeSprigLeaves(green, seed: 103)))
        root.addChildNode(distant.mass.node(lakeFoliage(across, seed: 111)))
        root.addChildNode(distant.edge.node(lakeSprigLeaves(across, seed: 113)))
        root.addChildNode(wood.node(lakeBark()))
        root.addChildNode(plank.node(lakeTimber(p)))
        root.addChildNode(rock.node(lakeStone(p)))
        root.addChildNode(flora.node(lakeFlora(p)))

        // The two see-through sheets lie just over the water. They hide nothing behind them.
        let ramp = lakeRamp()
        let bed = lakeVeil(shallows, beachPaint, ramp: ramp)
        root.addChildNode(bed)
        let pale = SCNMaterial()
        pale.lightingModel = .constant
        pale.diffuse.contents = OfficeColor(rgb: simd_mix(p.low, p.far, SIMD3<Float>(repeating: 0.25))).platformColor
        pale.transparency = 0.5
        root.addChildNode(lakeVeil(haze, pale, ramp: ramp))

        settle(root)
        let air = simd_mix(p.low, p.far, SIMD3<Float>(repeating: 0.35))
        // The sky takes screen colours, so it meets the haze without a seam.
        let picture = sky(top: shown(p.top), low: shown(p.low), air: shown(air), night: p.night, clouds: p.night ? 0 : 7)
        return Built(node: root, sky: picture, air: OfficeColor(rgb: air).platformColor, airFrom: 32, airTo: p.night ? 560 : 470)
    }

    // MARK: Lake meshes

    /// Shared points and triangles, gathered by hand. Counter-clockwise faces the viewer.
    /// Each point has a tint that multiplies the picture there, for shade and wet that the picture can't know about.
    private struct LakeMesh {
        var points: [SCNVector3] = []
        var normals: [SCNVector3] = []
        var spots: [CGPoint] = []
        var tints: [SIMD3<Float>] = []
        var order: [UInt32] = []

        mutating func point(_ at: SIMD3<Float>, _ out: SIMD3<Float>, _ spot: CGPoint = .zero, _ tint: SIMD3<Float> = SIMD3<Float>(1, 1, 1)) -> UInt32 {
            points.append(SCNVector3(at))
            normals.append(SCNVector3(out))
            spots.append(spot)
            tints.append(tint)
            return UInt32(points.count - 1)
        }

        mutating func triangle(_ a: UInt32, _ b: UInt32, _ c: UInt32) {
            order.append(a)
            order.append(b)
            order.append(c)
        }

        /// A flat face, for petals and the ends of beams.
        mutating func face(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>, _ spot: CGPoint, _ tint: SIMD3<Float> = SIMD3<Float>(1, 1, 1)) {
            let out = simd_normalize(simd_cross(b - a, c - a))
            let i = point(a, out, spot, tint), j = point(b, out, spot, tint), k = point(c, out, spot, tint)
            triangle(i, j, k)
        }

        func node(_ material: SCNMaterial) -> SCNNode {
            let shade = tints.withUnsafeBufferPointer { Data(buffer: $0) }
            let colors = SCNGeometrySource(data: shade, semantic: .color, vectorCount: tints.count, usesFloatComponents: true,
                                           componentsPerVector: 3, bytesPerComponent: 4, dataOffset: 0, dataStride: MemoryLayout<SIMD3<Float>>.stride)
            let sources = [SCNGeometrySource(vertices: points), SCNGeometrySource(normals: normals), SCNGeometrySource(textureCoordinates: spots), colors]
            let faces = SCNGeometryElement(indices: order, primitiveType: .triangles)
            let shape = SCNGeometry(sources: sources, elements: [faces])
            shape.materials = [material]
            return SCNNode(geometry: shape)
        }
    }

    /// A ball of radius one: its points and triangles.
    private struct LakeBall {
        var points: [SIMD3<Float>]
        var faces: [Int]
    }

    /// Twenty triangles, each cut in four as often as asked.
    private static func lakeBall(_ cuts: Int) -> LakeBall {
        let t: Float = 1.618034
        var points: [SIMD3<Float>] = [
            SIMD3<Float>(-1, t, 0), SIMD3<Float>(1, t, 0), SIMD3<Float>(-1, -t, 0), SIMD3<Float>(1, -t, 0),
            SIMD3<Float>(0, -1, t), SIMD3<Float>(0, 1, t), SIMD3<Float>(0, -1, -t), SIMD3<Float>(0, 1, -t),
            SIMD3<Float>(t, 0, -1), SIMD3<Float>(t, 0, 1), SIMD3<Float>(-t, 0, -1), SIMD3<Float>(-t, 0, 1)]
        points = points.map { simd_normalize($0) }
        var faces: [Int] = [
            0, 11, 5, 0, 5, 1, 0, 1, 7, 0, 7, 10, 0, 10, 11,
            1, 5, 9, 5, 11, 4, 11, 10, 2, 10, 7, 6, 7, 1, 8,
            3, 9, 4, 3, 4, 2, 3, 2, 6, 3, 6, 8, 3, 8, 9,
            4, 9, 5, 2, 4, 11, 6, 2, 10, 8, 6, 7, 9, 8, 1]
        for _ in 0..<cuts {
            var halves: [Int: Int] = [:]
            var next: [Int] = []
            func half(_ a: Int, _ b: Int) -> Int {
                let key = min(a, b) * 10000 + max(a, b)
                if let found = halves[key] { return found }
                points.append(simd_normalize(points[a] + points[b]))
                halves[key] = points.count - 1
                return points.count - 1
            }
            for i in stride(from: 0, to: faces.count, by: 3) {
                let a = faces[i], b = faces[i + 1], c = faces[i + 2]
                let ab = half(a, b), bc = half(b, c), ca = half(c, a)
                next.append(contentsOf: [a, ab, ca, b, bc, ab])
                next.append(contentsOf: [c, ca, bc, ab, bc, ca])
            }
            faces = next
        }
        return LakeBall(points: points, faces: faces)
    }

    /// Crowns come in two meshes: the soft masses of leaves, and the cut-out sprigs that ragged their edges.
    private struct LakeCrowns {
        var mass = LakeMesh()
        var edge = LakeMesh()
    }

    /// Light on a leaf by where it is in its crown: dark underneath and inside, bright on top and outside.
    private static func lakeShade(_ at: SIMD3<Float>, crown: SIMD3<Float>, reach: SIMD3<Float>) -> Float {
        let from: SIMD3<Float> = (at - crown) / reach
        let high: Float = min(1, max(0, from.y * 0.65 + 0.5))
        let deep: Float = min(1, simd_length(from))
        return (0.46 + high * 0.72) * (0.55 + deep * 0.45)
    }

    /// Each tree has its own green: most plain, some yellower or darker, a few warmer.
    private static func lakeHue(_ dice: inout Dice) -> SIMD3<Float> {
        let hues: [SIMD3<Float>] = [SIMD3<Float>(1, 1, 1), SIMD3<Float>(1.3, 1.14, 0.8), SIMD3<Float>(0.7, 0.76, 0.8), SIMD3<Float>(1.1, 1.16, 0.9), SIMD3<Float>(1, 1, 1),
                                    SIMD3<Float>(0.84, 0.9, 0.9), SIMD3<Float>(1.2, 1.1, 0.8), SIMD3<Float>(1.62, 1.08, 0.6)]
        return hues[min(hues.count - 1, Int(dice.next(0, Float(hues.count))))]
    }

    /// A rounded mass of leaves with a lumpy outline. Its normals lean toward those of the whole `crown`, so that several
    /// masses shade as one soft volume. It has `2 * columns * (rows - 1)` triangles.
    private static func lakeMass(at: SIMD3<Float>, size: SIMD3<Float>, crown: SIMD3<Float>, reach: SIMD3<Float>, columns: Int, rows: Int,
                                 uneven: Float, tint: SIMD3<Float>, _ dice: inout Dice, into mesh: inout LakeMesh) {
        let first = UInt32(mesh.points.count)
        let phase = SIMD3<Float>(dice.next(0, 6.28), dice.next(0, 6.28), dice.next(0, 6.28))
        // One picture of leaves covers a little over two metres, a whole number of times round.
        let round: Float = max(1, (size.x * 2.8).rounded())
        let down: Float = max(1, (size.y * 1.4).rounded())
        for j in 0...rows {
            let lat: Float = Float(j) / Float(rows) * Float.pi
            for i in 0...columns {
                let lon: Float = Float(i % columns) / Float(columns) * 2 * Float.pi + phase.x
                let way = SIMD3<Float>(sin(lat) * sin(lon), cos(lat), sin(lat) * cos(lon))
                let broad: Float = sin(way.x * 3.9 + phase.x) * sin(way.y * 3.3 + phase.y) * sin(way.z * 4.1 + phase.z)
                let fine: Float = sin(way.x * 7.3 + phase.z) * sin(way.z * 6.7 + phase.y)
                let swell: Float = 1 + uneven * (broad * 1.5 + fine * 0.8)
                let place: SIMD3<Float> = at + way * size * swell
                let own = simd_normalize(way / size)
                let whole = simd_normalize((place - crown) / reach + SIMD3<Float>(0, 0.001, 0))
                let out = simd_normalize(own * 0.4 + whole * 0.6)
                let light: Float = lakeShade(place, crown: crown, reach: reach) * (1 + fine * 0.14)
                let spot = CGPoint(x: CGFloat(Float(i) / Float(columns) * round + phase.y), y: CGFloat(Float(j) / Float(rows) * down))
                _ = mesh.point(place, out, spot, tint * light)
            }
        }
        let wide = columns + 1
        for j in 0..<rows {
            for i in 0..<columns {
                let a = first + UInt32(j * wide + i)
                let b = a + 1, c = a + UInt32(wide), d = c + 1
                // At the two poles one of the pair has no size, and is left out.
                if j < rows - 1 { mesh.triangle(a, c, d) }
                if j > 0 { mesh.triangle(a, d, b) }
            }
        }
    }

    /// Small sprigs of leaves standing round a mass: flat cards, cut to the shape of their leaves, each turned roughly
    /// to the viewer. `half` is half a card's width.
    private static func lakeCards(_ count: Int, at: SIMD3<Float>, size: SIMD3<Float>, crown: SIMD3<Float>, reach: SIMD3<Float>, half: Float,
                                  tint: SIMD3<Float>, _ dice: inout Dice, into mesh: inout LakeMesh) {
        for _ in 0..<count {
            let raw = SIMD3<Float>(dice.next(-1, 1), dice.next(-0.8, 1), dice.next(-0.35, 0.9))
            let way = simd_normalize(raw)
            let place: SIMD3<Float> = at + way * size * dice.next(0.9, 1.18)
            lakeCard(at: place, crown: crown, reach: reach, half: half * dice.next(0.75, 1.25), tint: tint * dice.next(0.85, 1.18), &dice, into: &mesh)
        }
    }

    private static func lakeCard(at: SIMD3<Float>, crown: SIMD3<Float>, reach: SIMD3<Float>, half: Float, tint: SIMD3<Float>,
                                 _ dice: inout Dice, into mesh: inout LakeMesh) {
        let viewer = simd_normalize(SIMD3<Float>(0, 1.5, 4) - at)
        let lean = SIMD3<Float>(dice.next(-0.45, 0.45), dice.next(-0.35, 0.35), 0)
        let face = simd_normalize(viewer + lean)
        let right = simd_normalize(simd_cross(SIMD3<Float>(0, 1, 0), face))
        let up = simd_cross(face, right)
        let turn = dice.next(0, 6.28)
        let one: SIMD3<Float> = (right * cos(turn) + up * sin(turn)) * half
        let two: SIMD3<Float> = (up * cos(turn) - right * sin(turn)) * half
        let from: SIMD3<Float> = (at - crown) / reach + SIMD3<Float>(0, 0.001, 0)
        let out = simd_normalize(simd_normalize(from) + SIMD3<Float>(0, 0.25, 0.3))
        let shade: SIMD3<Float> = tint * lakeShade(at, crown: crown, reach: reach)
        let a = mesh.point(at - one - two, out, CGPoint(x: 0, y: 1), shade)
        let b = mesh.point(at + one - two, out, CGPoint(x: 1, y: 1), shade)
        let c = mesh.point(at + one + two, out, CGPoint(x: 1, y: 0), shade)
        let d = mesh.point(at - one + two, out, CGPoint(x: 0, y: 0), shade)
        mesh.triangle(a, b, c)
        mesh.triangle(a, c, d)
    }

    /// A sheet of points laid row by row from front to back, with normals rounded over its neighbours.
    private static func lakeSheet(_ grid: [SIMD3<Float>], columns: Int, rows: Int, into mesh: inout LakeMesh, spot: (Int, Int) -> CGPoint,
                                  tint: (Int, Int) -> SIMD3<Float> = { _, _ in SIMD3<Float>(1, 1, 1) }) {
        let wide = columns + 1
        var normals = [SIMD3<Float>](repeating: SIMD3<Float>(0, 0, 0), count: grid.count)
        var faces: [Int] = []
        for j in 0..<rows {
            for i in 0..<columns {
                let a = j * wide + i
                let b = a + 1, c = a + wide + 1, d = a + wide
                faces.append(contentsOf: [a, b, c, a, c, d])
            }
        }
        for i in stride(from: 0, to: faces.count, by: 3) {
            let a = faces[i], b = faces[i + 1], c = faces[i + 2]
            let out = simd_cross(grid[b] - grid[a], grid[c] - grid[a])
            normals[a] += out
            normals[b] += out
            normals[c] += out
        }
        let first = UInt32(mesh.points.count)
        for (i, at) in grid.enumerated() {
            _ = mesh.point(at, simd_normalize(normals[i]), spot(i % wide, i / wide), tint(i % wide, i / wide))
        }
        for i in stride(from: 0, to: faces.count, by: 3) {
            mesh.triangle(first + UInt32(faces[i]), first + UInt32(faces[i + 1]), first + UInt32(faces[i + 2]))
        }
    }

    // MARK: Lake hills

    /// Smooth noise along a line, one bump to a unit.
    private static func lakeWave(_ u: Float, seed: UInt64) -> Float {
        noise(Int((u * 64).rounded()), 17, side: 65536, cells: 1024, seed: seed)
    }

    /// Three rounded ranges, each higher than the one before so all show. Clumps of trees roughen the nearest one.
    private static func lakeHills(_ dice: inout Dice, land: inout LakeMesh, leaves: inout LakeCrowns) {
        // Where the ridge stands, how far its foot comes forward, height, distance between tops, half width.
        let ranges: [(z: Float, depth: Float, high: Float, spacing: Float, half: Float)] = [
            (-395, 80, 50, 120, 300), (-225, 65, 25, 74, 220), (-118, 40, 12, 40, 160),
        ]
        let columns = 80, rows = 10
        for (band, range) in ranges.enumerated() {
            let seed = UInt64(band * 7 + 61)
            var tops: [SIMD3<Float>] = []
            var x = -range.half
            while x < range.half {
                // Where it is, how tall, how wide.
                tops.append(SIMD3<Float>(x, range.high * dice.next(0.55, 1), range.spacing * dice.next(0.9, 1.5)))
                x += range.spacing * dice.next(0.6, 1.05)
            }
            var grid: [SIMD3<Float>] = []
            for j in 0...rows {
                let t = Float(j) / Float(rows)
                for i in 0...columns {
                    let px = -range.half + Float(i) / Float(columns) * range.half * 2
                    var ridge = range.high * 0.22
                    for top in tops {
                        let part = max(0, 1 - abs(px - top.x) / top.z)
                        let dome = part * part * (3 - 2 * part)
                        ridge = max(ridge, top.y * dome)
                    }
                    ridge += (lakeWave(px / (range.spacing * 0.3), seed: seed) - 0.5) * range.high * 0.16
                    let spur = lakeWave(px / (range.spacing * 0.24) + t * 1.4, seed: seed &+ 1) - 0.5
                    let flank = sin(t * Float.pi)
                    let rise = sin(t * Float.pi / 2)
                    let y = ridge * rise * rise + spur * range.high * 0.2 * flank - 0.4
                    let pz = range.z + range.depth * (1 - t) + spur * range.depth * 0.3 * flank
                    grid.append(SIMD3<Float>(px, y, pz))
                }
            }
            lakeSheet(grid, columns: columns, rows: rows, into: &land) { i, j in
                lakeSpot(band, Float(i) / Float(columns), Float(j) / Float(rows))
            }

            guard band == 2 else { continue }
            let wide = columns + 1
            for _ in 0..<40 {
                let i = Int(dice.next(20, 60.99)), j = Int(dice.next(3, 10.4))
                let foot = grid[min(j, rows) * wide + i] + SIMD3<Float>(dice.next(-1.5, 1.5), 0, dice.next(-0.6, 0.6))
                let hue = lakeHue(&dice)
                for _ in 0..<2 {
                    let size = dice.next(1, 1.8)
                    let at = foot + SIMD3<Float>(dice.next(-1.4, 1.4), size * 0.6 - 0.3, dice.next(-0.5, 0.5))
                    let round = SIMD3<Float>(size, size * 0.95, size)
                    lakeMass(at: at, size: round, crown: at, reach: round, columns: 6, rows: 4, uneven: 0.18, tint: hue, &dice, into: &leaves.mass)
                }
            }
        }
    }

    // MARK: Lake shore

    /// Where the far water's edge lies: a wavy line that comes forward at both sides, like a bay.
    private static func lakeEdge(_ x: Float) -> Float {
        let reach: Float = min(20, max(0, abs(x) - 14) * 0.4)
        return -37 + reach + 1.6 * sin(x * 0.23 + 1) + 0.8 * sin(x * 0.61)
    }

    /// How high the bank is, so far behind the water's edge.
    private static func lakeRise(_ x: Float, _ back: Float) -> Float {
        let climb = min(1, max(0, back / 5))
        let swell: Float = 0.35 * sin(x * 0.17 + back * 0.11) * min(1, back / 10)
        return PlaceScenery.waterLevel - 0.12 + climb * 0.75 + back * 0.028 + swell
    }

    /// The grassy bank across the water, with trees in loose groups, bushes, meadow flowers and a belt of reeds at its foot.
    private static func lakeShore(_ dice: inout Dice, bank: inout LakeMesh, leaves: inout LakeCrowns, wood: inout LakeMesh, flora: inout LakeMesh) {
        let columns = 80, half: Float = 140
        let backs: [Float] = [0, 0.3, 0.8, 1.4, 2, 3, 4, 5.5, 7, 8.5, 10, 11.5, 13, 16, 19, 23, 30, 38, 48, 60]
        var grid: [SIMD3<Float>] = []
        for back in backs {
            for i in 0...columns {
                let x = -half + Float(i) / Float(columns) * half * 2
                grid.append(SIMD3<Float>(x, lakeRise(x, back), lakeEdge(x) - back))
            }
        }
        // One meadow picture covers 64 m along the shore. It is finest near the water.
        lakeSheet(grid, columns: columns, rows: backs.count - 1, into: &bank, spot: { i, j in
            let x: Float = -half + Float(i) / Float(columns) * half * 2
            let v: Float = min(0.996, max(0.004, (backs[j] / 60).squareRoot()))
            return CGPoint(x: CGFloat(x / 64), y: CGFloat(v))
        })

        // x, how far back, how many, how tall. The middle stays low and far, to look through to the hills.
        let clumps: [(Float, Float, Int, Float)] = [
            (-7.5, 6, 6, 4.6), (7, 9, 6, 5), (-1.5, 21, 4, 3.4), (-14, 11, 6, 5.6), (13.5, 5, 5, 4.4), (3, 26, 3, 3.6),
            (-22, 5, 6, 5), (22, 12, 6, 5.8), (-33, 9, 4, 6), (33, 7, 4, 5.4), (-48, 12, 3, 6.5), (49, 10, 3, 6.2),
        ]
        for (x, back, count, tall) in clumps {
            for _ in 0..<count {
                let px = x + dice.next(-3.2, 3.2), deep = max(2, back + dice.next(-3, 3))
                let foot = SIMD3<Float>(px, lakeRise(px, deep) - 0.15, lakeEdge(px) - deep)
                let high = tall * dice.next(0.7, 1.15)
                let seen = abs(px) < 14
                lakeTree(at: foot, tall: high, lumps: seen ? 4 : 3, cards: seen ? 12 : 8, &dice, leaf: &leaves, wood: &wood)
            }
        }
        // Firs stand behind and between, darker and pointed.
        let firs: [(Float, Float)] = [(-11, 17), (-9.6, 19), (10.5, 18), (11.8, 15), (9, 20), (-18, 20), (-19.5, 17), (18, 23), (-28, 19), (-26, 22), (28, 20), (40, 22), (-41, 21), (-4.5, 30)]
        for (x, back) in firs {
            let foot = SIMD3<Float>(x, lakeRise(x, back) - 0.15, lakeEdge(x) - back)
            lakeFir(at: foot, tall: dice.next(4, 6.6), &dice, leaf: &leaves, wood: &wood)
        }
        // Low bushes along the top of the bank, a few together.
        for n in 0..<12 {
            let x = -30 + Float(n) * 5.4 + dice.next(-1.6, 1.6), back = dice.next(1.4, 5)
            let hue = lakeHue(&dice)
            let size = dice.next(0.45, 0.85)
            let heart = SIMD3<Float>(x, lakeRise(x, back) + size * 0.1, lakeEdge(x) - back)
            let reach = SIMD3<Float>(size * 2.1, size * 0.8, size * 1.4)
            for k in 0..<3 {
                let side: Float = Float(k - 1) * size * 1.05
                let part: Float = size * (k == 1 ? 1 : dice.next(0.6, 0.8))
                let at = heart + SIMD3<Float>(side, part * 0.12, dice.next(-0.3, 0.3))
                let round = SIMD3<Float>(part * 1.05, part * 0.66, part * 0.9)
                lakeMass(at: at, size: round, crown: heart, reach: reach, columns: 8, rows: 5, uneven: 0.16, tint: hue, &dice, into: &leaves.mass)
                lakeCards(9, at: at, size: round, crown: heart, reach: reach, half: size * 0.34, tint: hue, &dice, into: &leaves.edge)
            }
        }
        // Patches of taller grass in the meadow.
        for _ in 0..<30 {
            let x = dice.next(-24, 24), back = dice.next(1, 15)
            let foot = SIMD3<Float>(x, lakeRise(x, back) - 0.04, lakeEdge(x) - back)
            lakeTuft(at: foot, blades: 8, tall: dice.next(0.25, 0.55), wide: 0.07, spread: 0.45, &dice, into: &flora)
        }
        // Wildflowers in drifts, white and yellow.
        for drift in 0..<24 {
            let x = dice.next(-22, 22), back = dice.next(1, 13)
            let spot = CGPoint(x: drift % 2 == 0 ? 0.47 : 0.34, y: 0.75)
            for _ in 0..<8 {
                let px = x + dice.next(-1.1, 1.1), deep = max(0.6, back + dice.next(-0.8, 0.8))
                let at = SIMD3<Float>(px, lakeRise(px, deep) + dice.next(0.07, 0.17), lakeEdge(px) - deep)
                let r = dice.next(0.04, 0.065)
                let left = at - SIMD3<Float>(r, 0, 0), right = at + SIMD3<Float>(r, 0, 0)
                flora.face(left, right, at + SIMD3<Float>(0, r, -r * 0.4), spot)
                flora.face(right, left, at - SIMD3<Float>(0, r * 0.7, -r * 0.4), spot)
            }
        }
        // The reed belt at the waterline, here and there with cattails.
        for i in 0..<70 {
            if dice.next(0, 1) < 0.25 { continue }
            let x = -35 + Float(i) + dice.next(-0.4, 0.4)
            let root = SIMD3<Float>(x, PlaceScenery.waterLevel - 0.05, lakeEdge(x) + dice.next(0, 0.5))
            lakeTuft(at: root, blades: 11, tall: dice.next(0.65, 1.2), wide: 0.085, spread: 0.5, &dice, into: &flora)
            if i % 7 == 0 {
                let foot = root + SIMD3<Float>(dice.next(-0.35, 0.35), 0, dice.next(-0.15, 0.15))
                lakeCattail(at: foot, tall: dice.next(0.9, 1.2), thick: 0.06, &dice, flora: &flora)
            }
        }
    }

    /// A broad-leaved tree across the water: a tapered trunk, boughs, and a crown of overlapping leaf masses with
    /// sprigs round them and sky between.
    private static func lakeTree(at: SIMD3<Float>, tall: Float, lumps: Int, cards: Int, _ dice: inout Dice, leaf: inout LakeCrowns, wood: inout LakeMesh) {
        let radius: Float = tall * 0.042
        let flare: SIMD3<Float> = at + SIMD3<Float>(0, tall * 0.07, 0)
        let neck: SIMD3<Float> = at + SIMD3<Float>(dice.next(-0.03, 0.03) * tall, tall * 0.56, 0)
        lakeLimb(from: at, to: flare, radius: radius * 1.9, end: radius, sides: 6, into: &wood)
        lakeLimb(from: flare, to: neck, radius: radius, end: radius * 0.5, sides: 6, into: &wood)
        let wide = tall * dice.next(0.24, 0.31)
        let hue = lakeHue(&dice)
        let middle = at + SIMD3<Float>(0, tall * 0.68, 0)
        let fork: SIMD3<Float> = at + SIMD3<Float>(0, tall * 0.3, 0)
        let reach = SIMD3<Float>(wide * 1.45, tall * 0.32, wide * 1.3)
        // Where each mass sits from the middle of the crown, in widths of it.
        let places: [SIMD3<Float>] = [SIMD3<Float>(-0.78, -0.24, 0.2), SIMD3<Float>(0.8, -0.1, 0.15), SIMD3<Float>(0.02, 0.6, 0), SIMD3<Float>(0.04, -0.04, 0.3)]
        for (n, place) in places.prefix(lumps).enumerated() {
            let size = wide * dice.next(0.62, 0.8)
            let wander = SIMD3<Float>(dice.next(-0.2, 0.2), dice.next(-0.18, 0.18), 0)
            let centre: SIMD3<Float> = middle + (place + wander) * wide
            let round = SIMD3<Float>(size, size * 0.8, size * 0.9)
            if n < 3 { lakeLimb(from: fork, to: centre, radius: radius * 0.55, end: radius * 0.14, sides: 4, into: &wood) }
            lakeMass(at: centre, size: round * 0.86, crown: middle, reach: reach, columns: lumps > 3 ? 8 : 7, rows: lumps > 3 ? 5 : 4,
                     uneven: 0.2, tint: hue, &dice, into: &leaf.mass)
            lakeCards(cards, at: centre, size: round * 0.94, crown: middle, reach: reach, half: wide * 0.3, tint: hue, &dice, into: &leaf.edge)
        }
    }

    /// A fir: a trunk and five tiers of drooping boughs, each narrower than the one under it, ragged at their tips.
    private static func lakeFir(at: SIMD3<Float>, tall: Float, _ dice: inout Dice, leaf: inout LakeCrowns, wood: inout LakeMesh) {
        lakeLimb(from: at, to: at + SIMD3<Float>(0, tall * 0.5, 0), radius: tall * 0.035, end: tall * 0.014, sides: 6, into: &wood)
        let around = 12
        let hue: SIMD3<Float> = SIMD3<Float>(0.66, 0.76, 0.66) * dice.next(0.85, 1.15)
        let crown = at + SIMD3<Float>(0, tall * 0.55, 0)
        let reach = SIMD3<Float>(tall * 0.24, tall * 0.48, tall * 0.24)
        for tier in 0..<5 {
            let f = Float(tier)
            let base: Float = tall * (0.16 + f * 0.152), top: Float = tall * (0.46 + f * 0.135)
            let radius: Float = tall * (0.23 - f * 0.039)
            let crest = at + SIMD3<Float>(0, top, 0)
            let apex = leaf.mass.point(crest, SIMD3<Float>(0, 1, 0), CGPoint(x: 0.5, y: 0), hue * 0.5)
            var inner: [UInt32] = [], outer: [UInt32] = []
            let turn = dice.next(0, 6.28)
            for k in 0...around {
                let wrapped = k % around
                let a = turn + Float(wrapped) / Float(around) * 2 * Float.pi
                let long = wrapped % 2 == 0
                let r: Float = radius * (long ? 1.04 : 0.68)
                let droop: Float = tall * (long ? -0.05 : 0.015)
                let mid: SIMD3<Float> = at + SIMD3<Float>(cos(a) * r * 0.52, base + (top - base) * 0.38, sin(a) * r * 0.52)
                let tip: SIMD3<Float> = at + SIMD3<Float>(cos(a) * r, base + droop, sin(a) * r)
                let steep = simd_normalize(SIMD3<Float>(cos(a), 0.75, sin(a)))
                let flat = simd_normalize(SIMD3<Float>(cos(a), 0.35, sin(a)))
                let u = CGFloat(Float(k) / Float(around) * 3)
                inner.append(leaf.mass.point(mid, steep, CGPoint(x: u, y: 0.4), hue * 0.86))
                outer.append(leaf.mass.point(tip, flat, CGPoint(x: u, y: 0.85), hue * (long ? 1.15 : 0.7)))
            }
            for k in 0..<around {
                let n = k + 1
                leaf.mass.triangle(apex, inner[n], inner[k])
                leaf.mass.triangle(inner[k], inner[n], outer[n])
                leaf.mass.triangle(inner[k], outer[n], outer[k])
            }
            // Eight sprigs along the near half of the tier's rim, where the outline shows.
            for k in 0..<8 {
                let a: Float = (Float(k) / 7 * 1.24 - 0.12) * Float.pi + dice.next(-0.15, 0.15)
                let r: Float = radius * dice.next(0.78, 0.98)
                let place: SIMD3<Float> = at + SIMD3<Float>(cos(a) * r, base + dice.next(-0.02, 0.05) * tall, sin(a) * r)
                lakeCard(at: place, crown: crown, reach: reach, half: radius * 0.3, tint: hue * 1.1, &dice, into: &leaf.edge)
            }
        }
    }

    /// A round tapered piece of wood or stalk from one point to another, smooth all round and open at both ends.
    /// With a `spot` the whole piece takes that one place in its picture.
    private static func lakeLimb(from: SIMD3<Float>, to: SIMD3<Float>, radius: Float, end: Float, sides: Int, spot: CGPoint? = nil,
                                 tint: SIMD3<Float> = SIMD3<Float>(1, 1, 1), into mesh: inout LakeMesh) {
        let axis = simd_normalize(to - from)
        // Any direction that doesn't run along the piece will do to start the circle from.
        let aside = abs(axis.z) > 0.9 ? SIMD3<Float>(1, 0, 0) : SIMD3<Float>(0, 0, 1)
        let one = simd_normalize(simd_cross(axis, aside))
        let two = simd_cross(one, axis)
        let long: Float = simd_distance(from, to)
        let first = UInt32(mesh.points.count)
        for k in 0...sides {
            let a = Float(k) / Float(sides) * 2 * Float.pi
            let out: SIMD3<Float> = one * cos(a) + two * sin(a)
            let u = CGFloat(Float(k) / Float(sides))
            _ = mesh.point(from + out * radius, out, spot ?? CGPoint(x: u, y: CGFloat(from.y / 1.5)), tint)
            _ = mesh.point(to + out * end, out, spot ?? CGPoint(x: u, y: CGFloat((from.y + long) / 1.5)), tint)
        }
        for k in 0..<sides {
            let a = first + UInt32(k * 2)
            let b = a + 2
            mesh.triangle(b, a, a + 1)
            mesh.triangle(b, a + 1, b + 1)
        }
    }

    /// A cattail: a green stalk, a brown velvet head and the thin spike above it.
    private static func lakeCattail(at: SIMD3<Float>, tall: Float, thick: Float, _ dice: inout Dice, flora: inout LakeMesh) {
        let green = CGPoint(x: 0.12, y: 0.45), brown = CGPoint(x: 0.44, y: 0.75)
        let neck = at + SIMD3<Float>(dice.next(-0.06, 0.06), tall, 0)
        let low = neck + SIMD3<Float>(0, 0.035, 0)
        let high = neck + SIMD3<Float>(0, 0.2, 0)
        let crown = neck + SIMD3<Float>(0, 0.235, 0)
        lakeLimb(from: at, to: neck, radius: thick * 0.3, end: thick * 0.25, sides: 4, spot: green, into: &flora)
        lakeLimb(from: neck, to: low, radius: thick * 0.3, end: thick, sides: 6, spot: brown, into: &flora)
        lakeLimb(from: low, to: high, radius: thick, end: thick, sides: 6, spot: brown, into: &flora)
        lakeLimb(from: high, to: crown, radius: thick, end: thick * 0.2, sides: 6, spot: brown, into: &flora)
        lakeLimb(from: crown, to: crown + SIMD3<Float>(0, 0.09, 0), radius: thick * 0.22, end: 0.002, sides: 3, spot: green, into: &flora)
    }

    // MARK: Lake banks

    /// Where the near water meets land, as a distance from the middle, on one side (-1 left, 1 right). A headland
    /// comes in on each side behind the characters, and the banks open out to meet the far shore.
    private static func lakeNearEdge(_ side: Float, _ z: Float) -> Float {
        // z and distance, from front to back.
        let right: [SIMD2<Float>] = [SIMD2(14, 3.7), SIMD2(6, 3.8), SIMD2(1, 4.6), SIMD2(-4, 5.3), SIMD2(-9, 4.9), SIMD2(-14, 5.3), SIMD2(-19, 4.4), SIMD2(-23, 5), SIMD2(-28, 7.5), SIMD2(-34, 11.5), SIMD2(-41, 16)]
        let left: [SIMD2<Float>] = [SIMD2(14, 3.8), SIMD2(7, 3.7), SIMD2(2, 4.3), SIMD2(-3, 4.8), SIMD2(-8, 5.4), SIMD2(-14, 5), SIMD2(-20, 3.9), SIMD2(-24, 4.6), SIMD2(-29, 7.8), SIMD2(-35, 12), SIMD2(-41, 16)]
        let knots = side > 0 ? right : left
        var far: Float = knots[knots.count - 1].y
        for i in 1..<knots.count where z >= knots[i].x {
            let a = knots[i - 1], b = knots[i]
            let part: Float = min(1, max(0, (a.x - z) / (a.x - b.x)))
            far = a.y + (b.y - a.y) * part
            break
        }
        let wobble: Float = 0.2 * sin(z * 1.3 + side) + 0.1 * sin(z * 3.1 + side * 2)
        return far + wobble
    }

    /// A point of a near bank: `inland` from the water's edge, negative out under the water.
    private static func lakeGround(_ side: Float, _ z: Float, _ inland: Float) -> SIMD3<Float> {
        let level = PlaceScenery.waterLevel
        var y: Float = level + inland * 0.2
        if inland > 0 {
            let lumps: Float = lakeWave(inland * 0.9 + z * 0.7, seed: 141) - 0.5 + (lakeWave(z * 1.9 - inland * 0.4, seed: 143) - 0.5) * 0.5
            y = level + min(inland, 1) * 0.09 + max(0, inland - 1) * 0.085 + lumps * 0.16 * min(1, inland)
            // The banks sink where they meet the far shore, so that one lies over them.
            y = level + (y - level) * min(1, max(0.25, (z + 41) / 11))
        }
        return SIMD3<Float>(side * (lakeNearEdge(side, z) + inland), y, z)
    }

    /// A place in the sand picture: along the shore, and from under the water up to the grass.
    private static func lakeSandSpot(_ z: Float, _ inland: Float) -> CGPoint {
        let v: Float = min(0.996, max(0.004, (max(0, inland + 1.4) / 19.4).squareRoot()))
        return CGPoint(x: CGFloat(z / 5), y: CGFloat(v))
    }

    /// Both near banks, and the clear shallows along them where the bed shows through.
    private static func lakeBeach(beach: inout LakeMesh, shallows: inout LakeMesh, feet: [SIMD3<Float>]) {
        let inlands: [Float] = [-1.4, -0.6, -0.15, 0.1, 0.35, 0.65, 1, 1.45, 2.1, 3, 4.3, 6.5, 10, 18]
        let wet: [Float] = [-1.7, -1, -0.45, 0.06]
        let rows = 72, front: Float = 14, long: Float = 55
        for side in [Float(-1), Float(1)] {
            // Columns always run from left to right, so both sheets face up.
            let across: [Float] = side > 0 ? inlands : Array(inlands.reversed())
            let thin: [Float] = side > 0 ? wet : Array(wet.reversed())
            var grid: [SIMD3<Float>] = []
            var veil: [SIMD3<Float>] = []
            for j in 0...rows {
                let z: Float = front - Float(j) / Float(rows) * long
                for inland in across { grid.append(lakeGround(side, z, inland)) }
                for inland in thin {
                    let x: Float = side * (lakeNearEdge(side, z) + inland)
                    veil.append(SIMD3<Float>(x, PlaceScenery.waterLevel + 0.004, z))
                }
            }
            lakeSheet(grid, columns: across.count - 1, rows: rows, into: &beach, spot: { i, j in
                lakeSandSpot(front - Float(j) / Float(rows) * long, across[i])
            }, tint: { i, j in
                let at = grid[j * across.count + i]
                // Broad patches, so the repeating picture never shows.
                let broad: Float = lakeWave(at.z * 0.31 + at.x * 0.17, seed: 145) * 0.6 + lakeWave(at.x * 0.53 - at.z * 0.11, seed: 147) * 0.4
                var light: Float = 0.78 + broad * 0.44
                for foot in feet {
                    let off: Float = simd_distance(SIMD2<Float>(at.x, at.z), SIMD2<Float>(foot.x, foot.y))
                    if off < foot.z { light *= 0.5 + 0.5 * off / foot.z }
                }
                return SIMD3<Float>(light, light * (0.97 + broad * 0.06), light * 0.98)
            })
            lakeSheet(veil, columns: thin.count - 1, rows: rows, into: &shallows, spot: { i, j in
                lakeSandSpot(front - Float(j) / Float(rows) * long, thin[i] * 0.82)
            }, tint: { i, _ in
                // Deeper water takes the red out first.
                let deep: Float = min(1, max(0, -thin[i] / 1.7))
                return SIMD3<Float>(0.85 - deep * 0.45, 0.9 - deep * 0.3, 0.88 - deep * 0.25)
            })
        }
        // Clear patches in the foreground, where pebbles show on the bed beside the characters.
        let pools: [SIMD3<Float>] = [SIMD3<Float>(-2.3, 1.2, 1.1), SIMD3<Float>(2.6, 0.2, 1), SIMD3<Float>(-1.9, 3.4, 1.2), SIMD3<Float>(1.8, 2.8, 0.9), SIMD3<Float>(-3, -3.4, 0.9), SIMD3<Float>(3.4, -4.4, 1.1)]
        for pool in pools {
            lakeDisc(at: SIMD2<Float>(pool.x, pool.y), radius: pool.z, strength: 0.17, tint: SIMD3<Float>(0.5, 0.66, 0.6), into: &shallows)
        }
    }

    /// A soft round patch on the water, strongest in the middle (`strength` up to 0.27) and gone at its rim.
    private static func lakeDisc(at: SIMD2<Float>, radius: Float, strength: Float, tint: SIMD3<Float>, into mesh: inout LakeMesh) {
        let around = 14, up = SIMD3<Float>(0, 1, 0)
        let y = PlaceScenery.waterLevel + 0.005
        let centre = mesh.point(SIMD3<Float>(at.x, y, at.y), up, CGPoint(x: CGFloat(at.x / 5), y: CGFloat(strength)), tint)
        var ring: [UInt32] = []
        for k in 0...around {
            let a = Float(k) / Float(around) * 2 * Float.pi
            let r: Float = radius * (1 + 0.22 * sin(a * 3 + at.x) + 0.14 * sin(a * 5 + at.y))
            let place = SIMD3<Float>(at.x + cos(a) * r, y, at.y + sin(a) * r)
            ring.append(mesh.point(place, up, CGPoint(x: CGFloat(place.x / 5), y: 0.004), tint))
        }
        for k in 0..<around { mesh.triangle(centre, ring[k + 1], ring[k]) }
    }

    /// A soft pale band on the water under the far shore, where the low sky lies on it.
    private static func lakeHaze(haze: inout LakeMesh) {
        let columns = 60, half: Float = 90
        // How far out from the shore, and how strong there.
        let bands: [SIMD2<Float>] = [SIMD2(9, 0.004), SIMD2(5, 0.09), SIMD2(2.4, 0.22), SIMD2(0.9, 0.12)]
        var grid: [SIMD3<Float>] = []
        for band in bands {
            for i in 0...columns {
                let x = -half + Float(i) / Float(columns) * half * 2
                grid.append(SIMD3<Float>(x, PlaceScenery.waterLevel + 0.006, lakeEdge(x) + band.x))
            }
        }
        lakeSheet(grid, columns: columns, rows: bands.count - 1, into: &haze, spot: { i, j in
            CGPoint(x: CGFloat(Float(i) / Float(columns)), y: CGFloat(bands[j].y))
        })
    }

    // MARK: Lake trees

    /// The old trees on the near banks. Their feet are noted for the shade under them.
    private static func lakeTrees(_ dice: inout Dice, leaves: inout LakeCrowns, wood: inout LakeMesh, feet: inout [SIMD3<Float>]) {
        // Side, z, how far inland, how tall.
        let trees: [(Float, Float, Float, Float)] = [
            (-1, -20.5, 1.2, 4.6), (1, -19.5, 1.3, 5.2), (-1, -12.5, 2.4, 5.6), (1, -24.5, 1.8, 4.2), (1, -9, 3.6, 6), (-1, -5, 4, 6.2), (-1, -27, 2, 4.4),
        ]
        for (side, z, inland, tall) in trees {
            let ground = lakeGround(side, z, inland)
            feet.append(SIMD3<Float>(ground.x, ground.z, tall * 0.2))
            lakeOldTree(at: ground - SIMD3<Float>(0, 0.08, 0), tall: tall, lean: -side * dice.next(0.02, 0.09), &dice, leaf: &leaves, wood: &wood)
        }
    }

    /// A tree seen from close by: a bent trunk that swells into roots, boughs that fork, and on each a mass of
    /// leaves ringed with sprigs, with gaps between the masses where the wood shows.
    private static func lakeOldTree(at: SIMD3<Float>, tall: Float, lean: Float, _ dice: inout Dice, leaf: inout LakeCrowns, wood: inout LakeMesh) {
        let radius: Float = tall * 0.045, sides = 10
        let heights: [Float] = [0, 0.025, 0.06, 0.11, 0.2, 0.32, 0.45, 0.58]
        let turn = dice.next(0, 6.28)
        var grid: [SIMD3<Float>] = []
        for h in heights {
            let low: Float = max(0, 1 - h / 0.14)
            for k in 0...sides {
                let a = Float(k) / Float(sides) * 2 * Float.pi
                // Five ridges at the foot, which run on into the roots.
                let ridge: Float = max(0, cos(a * 5 + turn))
                let thick: Float = radius * (1 - h * 0.75) * (1 + low * low * (0.5 + ridge * 1.1))
                let bend: Float = lean * tall * h * h + sin(h * 9 + turn) * radius * 0.2
                grid.append(at + SIMD3<Float>(bend + cos(a) * thick, h * tall, -sin(a) * thick))
            }
        }
        lakeSheet(grid, columns: sides, rows: heights.count - 1, into: &wood, spot: { i, j in
            CGPoint(x: CGFloat(Float(i) / Float(sides)), y: CGFloat(heights[j] * tall / 1.5))
        }, tint: { _, j in
            // Damp and shaded where it leaves the ground.
            let light: Float = 0.55 + min(1, heights[j] / 0.18) * 0.45
            return SIMD3<Float>(light, light, light)
        })
        for root in 0..<5 {
            let a = (Float(root) * 2 * Float.pi - turn) / 5
            let out = SIMD3<Float>(cos(a), 0, -sin(a))
            let start: SIMD3<Float> = at + out * radius * 1.2 + SIMD3<Float>(0, tall * 0.035, 0)
            let knee: SIMD3<Float> = at + out * radius * dice.next(2.4, 3.2) + SIMD3<Float>(0, 0.09, 0)
            let end: SIMD3<Float> = at + out * radius * dice.next(3.8, 5) + SIMD3<Float>(0, -0.05, 0)
            lakeLimb(from: start, to: knee, radius: radius * 0.55, end: radius * 0.3, sides: 6, tint: SIMD3<Float>(0.75, 0.75, 0.75), into: &wood)
            lakeLimb(from: knee, to: end, radius: radius * 0.3, end: radius * 0.06, sides: 6, tint: SIMD3<Float>(0.65, 0.65, 0.65), into: &wood)
        }
        let top: SIMD3<Float> = at + SIMD3<Float>(lean * tall * 0.34, tall * 0.56, 0)
        // Where each mass of leaves sits from the top of the trunk, in parts of the height, and how big it is.
        let masses: [SIMD4<Float>] = [
            SIMD4(-0.27, -0.04, 0.03, 0.16), SIMD4(0.26, 0.0, -0.02, 0.17), SIMD4(-0.15, 0.17, -0.06, 0.18), SIMD4(0.13, 0.2, 0.06, 0.17),
            SIMD4(0.01, 0.34, 0, 0.15), SIMD4(0.02, 0.08, 0.16, 0.15), SIMD4(-0.03, 0.09, -0.17, 0.17),
        ]
        let hue = lakeHue(&dice)
        let crown: SIMD3<Float> = top + SIMD3<Float>(0, tall * 0.12, 0)
        let reach = SIMD3<Float>(tall * 0.42, tall * 0.34, tall * 0.4)
        for mass in masses {
            let wander = SIMD3<Float>(dice.next(-0.04, 0.04), dice.next(-0.03, 0.03), dice.next(-0.03, 0.03))
            let centre: SIMD3<Float> = top + (SIMD3<Float>(mass.x, mass.y, mass.z) + wander) * tall
            let fork: SIMD3<Float> = at + SIMD3<Float>(lean * tall * 0.2, tall * dice.next(0.33, 0.5), 0)
            let elbow: SIMD3<Float> = (fork + centre) * 0.5 + SIMD3<Float>(0, tall * 0.035, 0)
            lakeLimb(from: fork, to: elbow, radius: radius * 0.5, end: radius * 0.3, sides: 6, into: &wood)
            lakeLimb(from: elbow, to: centre, radius: radius * 0.3, end: radius * 0.08, sides: 6, into: &wood)
            let size: Float = tall * mass.w
            let round = SIMD3<Float>(size, size * 0.7, size)
            lakeMass(at: centre, size: round * 0.82, crown: crown, reach: reach, columns: 8, rows: 5, uneven: 0.22, tint: hue * 0.92, &dice, into: &leaf.mass)
            lakeCards(38, at: centre, size: round, crown: crown, reach: reach, half: size * 0.3, tint: hue, &dice, into: &leaf.edge)
        }
    }

    // MARK: Lake shore things

    /// A stone: a ball pushed in and out into flats and knobs, mossy on top and dark where it is wet.
    private static func lakeBoulder(_ ball: LakeBall, at: SIMD3<Float>, size: SIMD3<Float>, mossy: Bool, _ dice: inout Dice, into mesh: inout LakeMesh) {
        let phase = SIMD3<Float>(dice.next(0, 6.28), dice.next(0, 6.28), dice.next(0, 6.28))
        let turn = dice.next(0, 6.28), c = cos(turn), s = sin(turn)
        var places: [SIMD3<Float>] = []
        for way in ball.points {
            let big: Float = sin(way.x * 2.3 + phase.x) * sin(way.y * 2.1 + phase.y) + sin(way.z * 2.6 + phase.z) * 0.6
            let knob: Float = sin(way.x * 6.1 + phase.z) * sin(way.z * 5.3 + phase.y) * sin(way.y * 5.7 + phase.x)
            let swell: Float = 1 + big * 0.17 + knob * 0.09
            // Flatter underneath than on top.
            var own: SIMD3<Float> = way * size * swell
            if own.y < 0 { own.y *= 0.6 }
            places.append(at + SIMD3<Float>(own.x * c + own.z * s, own.y, own.z * c - own.x * s))
        }
        var normals = [SIMD3<Float>](repeating: SIMD3<Float>(0, 0, 0), count: places.count)
        for i in stride(from: 0, to: ball.faces.count, by: 3) {
            let a = ball.faces[i], b = ball.faces[i + 1], d = ball.faces[i + 2]
            let out = simd_cross(places[b] - places[a], places[d] - places[a])
            normals[a] += out
            normals[b] += out
            normals[d] += out
        }
        let first = UInt32(mesh.points.count)
        let shade = dice.next(0.75, 1.2)
        for (i, place) in places.enumerated() {
            let up: Float = min(1, max(0, ball.points[i].y * 0.5 + 0.5))
            let v: Float = mossy ? 0.97 - up * 0.94 : 0.75 - up * 0.25
            let along: Float = (place.x + place.z * 0.7 + place.y * 0.4) * 0.6
            _ = mesh.point(place, simd_normalize(normals[i]), CGPoint(x: CGFloat(along), y: CGFloat(v)), SIMD3<Float>(shade, shade, shade))
        }
        for i in stride(from: 0, to: ball.faces.count, by: 3) {
            mesh.triangle(first + UInt32(ball.faces[i]), first + UInt32(ball.faces[i + 1]), first + UInt32(ball.faces[i + 2]))
        }
    }

    /// Boulders half in the water, stones along the banks and a scatter of pebbles.
    private static func lakeRocks(_ dice: inout Dice, fine: LakeBall, ball: LakeBall, small: LakeBall, rock: inout LakeMesh, shallows: inout LakeMesh, feet: inout [SIMD3<Float>]) {
        // Standing in the water: x, z, size.
        let stones: [SIMD3<Float>] = [
            SIMD3<Float>(-3.9, -10, 0.46), SIMD3<Float>(-4.5, -10.7, 0.27), SIMD3<Float>(4.4, -13.2, 0.42), SIMD3<Float>(-2.9, -2.3, 0.22),
            SIMD3<Float>(3.4, -2.6, 0.17), SIMD3<Float>(6.4, -30, 0.9), SIMD3<Float>(-7.4, -31, 1.1)]
        for stone in stones {
            let size = stone.z
            let at = SIMD3<Float>(stone.x, PlaceScenery.waterLevel + size * 0.06, stone.y)
            lakeBoulder(fine, at: at, size: SIMD3<Float>(size, size * 0.66, size * 0.82), mossy: true, &dice, into: &rock)
            lakeBoulder(ball, at: at + SIMD3<Float>(size * 0.9, -size * 0.12, size * 0.3), size: SIMD3<Float>(size, size * 0.6, size) * 0.38, mossy: true, &dice, into: &rock)
            lakeDisc(at: SIMD2<Float>(stone.x, stone.y), radius: size * 1.9, strength: 0.25, tint: SIMD3<Float>(0.3, 0.38, 0.33), into: &shallows)
        }
        // On the banks: side, z, how far inland, size.
        let banked: [(Float, Float, Float, Float)] = [
            (-1, -6.4, 0.1, 0.5), (1, -3.2, 0.3, 0.38), (-1, -15.4, 0.4, 0.6), (1, -9.8, 0, 0.55), (-1, -20.8, -0.1, 0.5),
            (1, -20.6, 0.1, 0.65), (1, 2.5, 0.5, 0.34), (-1, 1.2, 0.6, 0.42), (-1, -10.8, 1.5, 0.3)]
        for (side, z, inland, size) in banked {
            let ground = lakeGround(side, z, inland)
            feet.append(SIMD3<Float>(ground.x, ground.z, size * 1.7))
            lakeBoulder(fine, at: ground + SIMD3<Float>(0, size * 0.18, 0), size: SIMD3<Float>(size, size * 0.62, size * 0.85), mossy: true, &dice, into: &rock)
            let next = lakeGround(side, z + size * 1.1, inland + dice.next(-0.2, 0.3))
            lakeBoulder(ball, at: next + SIMD3<Float>(0, size * 0.05, 0), size: SIMD3<Float>(0.46, 0.28, 0.4) * size, mossy: false, &dice, into: &rock)
        }
        for _ in 0..<100 {
            let side: Float = dice.next(0, 1) < 0.5 ? -1 : 1
            let z = dice.next(-24, 6), inland = dice.next(-0.08, 1.15)
            let size = dice.next(0.035, 0.11)
            let ground = lakeGround(side, z, inland)
            lakeBoulder(small, at: ground + SIMD3<Float>(0, size * 0.2, 0), size: SIMD3<Float>(size, size * 0.55, size * 0.75), mossy: false, &dice, into: &rock)
        }
    }

    /// A squared timber from one end to the other, its four long edges cut off so they catch the light.
    private static func lakeBeam(from: SIMD3<Float>, to: SIMD3<Float>, wide: Float, thick: Float, tint: SIMD3<Float>, shift: Float, into mesh: inout LakeMesh) {
        let axis = simd_normalize(to - from)
        let aside = abs(axis.y) > 0.9 ? SIMD3<Float>(1, 0, 0) : SIMD3<Float>(0, 1, 0)
        let across = simd_normalize(simd_cross(aside, axis))
        let up = simd_cross(axis, across)
        let w = wide / 2, t = thick / 2, cut: Float = min(w, t) * 0.3
        let high: Float = t - cut, under: Float = cut - t, inner: Float = w - cut, outer: Float = cut - w
        let ring: [SIMD2<Float>] = [SIMD2(w, under), SIMD2(w, high), SIMD2(inner, t), SIMD2(outer, t), SIMD2(-w, high), SIMD2(-w, under), SIMD2(outer, -t), SIMD2(inner, -t)]
        let long: Float = simd_distance(from, to)
        var round: Float = 0
        for k in 0..<ring.count {
            let a = ring[k], b = ring[(k + 1) % ring.count]
            let here: SIMD3<Float> = across * a.x + up * a.y, there: SIMD3<Float> = across * b.x + up * b.y
            let step: Float = simd_distance(here, there)
            let out = simd_normalize(simd_cross(there - here, axis))
            let near = CGFloat(shift + round * 1.6), next = CGFloat(shift + (round + step) * 1.6)
            let i = mesh.point(from + here, out, CGPoint(x: CGFloat(shift), y: near), tint)
            let j = mesh.point(from + there, out, CGPoint(x: CGFloat(shift), y: next), tint)
            let m = mesh.point(to + there, out, CGPoint(x: CGFloat(shift + long * 0.8), y: next), tint)
            let n = mesh.point(to + here, out, CGPoint(x: CGFloat(shift + long * 0.8), y: near), tint)
            mesh.triangle(i, j, m)
            mesh.triangle(i, m, n)
            round += step
        }
        // The sawn ends, darker than the faces.
        let end = tint * 0.6
        for k in 1..<(ring.count - 1) {
            let a: SIMD3<Float> = across * ring[0].x + up * ring[0].y
            let b: SIMD3<Float> = across * ring[k].x + up * ring[k].y
            let c: SIMD3<Float> = across * ring[k + 1].x + up * ring[k + 1].y
            mesh.face(from + a, from + c, from + b, CGPoint(x: 0.3, y: 0.3), end)
            mesh.face(to + a, to + b, to + c, CGPoint(x: 0.6, y: 0.6), end)
        }
    }

    /// A weathered jetty reaching in from the right bank, well behind everyone: loose planks with gaps on two
    /// beams, and round posts standing in the water.
    private static func lakeJetty(_ dice: inout Dice, plank: inout LakeMesh, shallows: inout LakeMesh) {
        let z: Float = -15.6, deck: Float = PlaceScenery.waterLevel + 0.3
        let tip: Float = 1.7, shore: Float = lakeNearEdge(1, z) + 0.9
        for side in [Float(-0.48), Float(0.48)] {
            lakeBeam(from: SIMD3<Float>(tip + 0.08, deck - 0.1, z + side), to: SIMD3<Float>(shore, deck - 0.1, z + side), wide: 0.1, thick: 0.14,
                     tint: SIMD3<Float>(0.5, 0.48, 0.45), shift: side, into: &plank)
        }
        var x = tip
        while x < shore {
            let wide = dice.next(0.19, 0.26)
            let high = deck + dice.next(-0.012, 0.012)
            let front = z + 0.7 + dice.next(-0.07, 0.09), back = z - 0.7 + dice.next(-0.09, 0.07)
            let shade = dice.next(0.72, 1.18)
            lakeBeam(from: SIMD3<Float>(x + wide / 2 + dice.next(-0.012, 0.012), high, back), to: SIMD3<Float>(x + wide / 2, high + dice.next(-0.012, 0.012), front),
                     wide: wide, thick: 0.065, tint: SIMD3<Float>(shade, shade * 0.98, shade * 0.95), shift: dice.next(0, 1), into: &plank)
            x += wide + dice.next(0.018, 0.04)
        }
        // Posts in pairs. The two at the tip stand taller, to tie a boat to.
        for (n, along) in [Float(1.75), 3.05, 4.4, 5.6].enumerated() {
            for side in [Float(-0.66), Float(0.66)] {
                let high: Float = deck + (n == 0 ? dice.next(0.34, 0.5) : dice.next(0.03, 0.14))
                let foot = SIMD3<Float>(along + dice.next(-0.05, 0.05), PlaceScenery.waterLevel - 0.15, z + side)
                let head = SIMD3<Float>(foot.x + dice.next(-0.03, 0.03), high, foot.z)
                let line = SIMD3<Float>(foot.x, PlaceScenery.waterLevel + 0.07, foot.z)
                // Black and wet where the water reaches.
                lakeLimb(from: foot, to: line, radius: 0.1, end: 0.098, sides: 9, tint: SIMD3<Float>(0.28, 0.3, 0.24), into: &plank)
                lakeLimb(from: line, to: head, radius: 0.098, end: 0.088, sides: 9, tint: SIMD3<Float>(0.68, 0.64, 0.58), into: &plank)
                lakeLimb(from: head, to: head + SIMD3<Float>(0, 0.022, 0), radius: 0.088, end: 0.004, sides: 9, tint: SIMD3<Float>(0.95, 0.9, 0.8), into: &plank)
                lakeDisc(at: SIMD2<Float>(foot.x, foot.z), radius: 0.28, strength: 0.25, tint: SIMD3<Float>(0.25, 0.3, 0.26), into: &shallows)
            }
        }
    }

    /// Bleached branches washed up where the bank meets the water.
    private static func lakeDriftwood(_ dice: inout Dice, plank: inout LakeMesh, feet: inout [SIMD3<Float>]) {
        // Side, z at one end, inland there, z at the other, inland there, thickness.
        let logs: [(Float, Float, Float, Float, Float, Float)] = [(-1, -4.4, 1.1, -7.2, -0.6, 0.15), (1, -1.4, 0.8, -4.6, -0.2, 0.11), (-1, -17, 0.9, -18.8, -0.7, 0.13)]
        let pale = SIMD3<Float>(1.35, 1.3, 1.2)
        for (side, z0, in0, z1, in1, thick) in logs {
            let a = lakeGround(side, z0, in0) + SIMD3<Float>(0, thick * 0.7, 0)
            var b = lakeGround(side, z1, in1)
            b.y = max(b.y, PlaceScenery.waterLevel - 0.02)
            var last = a
            let parts = 6
            for k in 1...parts {
                let t = Float(k) / Float(parts)
                let crook = SIMD3<Float>(dice.next(-0.09, 0.09), dice.next(-0.03, 0.05), dice.next(-0.07, 0.07))
                let next: SIMD3<Float> = simd_mix(a, b, SIMD3<Float>(repeating: t)) + (k == parts ? SIMD3<Float>(0, 0, 0) : crook)
                let from: Float = thick * (1 - (t - 1 / Float(parts)) * 0.55), to: Float = thick * (1 - t * 0.55)
                lakeLimb(from: last, to: next, radius: from, end: to, sides: 8, tint: pale, into: &plank)
                if k == 2 || k == 4 {
                    let stub = SIMD3<Float>(dice.next(-0.3, 0.3), dice.next(0.18, 0.42), dice.next(-0.3, 0.3))
                    lakeLimb(from: next, to: next + stub, radius: to * 0.5, end: 0.012, sides: 5, tint: pale, into: &plank)
                }
                feet.append(SIMD3<Float>(next.x, next.z, thick * 3.5))
                last = next
            }
            // The broken ends.
            lakeLimb(from: a, to: a + simd_normalize(a - b) * 0.05, radius: thick, end: 0.01, sides: 8, tint: pale * 0.55, into: &plank)
        }
    }

    /// Curved blades that lean out from one root, facing the viewer. Some are bent over.
    private static func lakeTuft(at: SIMD3<Float>, blades: Int, tall: Float, wide: Float, spread: Float, _ dice: inout Dice, into mesh: inout LakeMesh) {
        for _ in 0..<blades {
            let root = at + SIMD3<Float>(dice.next(-spread, spread), 0, dice.next(-spread, spread) * 0.5)
            let high = tall * dice.next(0.55, 1)
            let bent = dice.next(0, 1) < 0.22
            let sway: Float = bent ? 0.6 : 0.28
            let lean = SIMD3<Float>(dice.next(-sway, sway), 0, dice.next(-0.12, 0.12)) * high
            let across = SIMD3<Float>(wide * 0.5, 0, dice.next(-0.4, 0.4) * wide)
            let one: SIMD3<Float> = root + lean * 0.2 + SIMD3<Float>(0, high * 0.48, 0)
            let two: SIMD3<Float> = root + lean * 0.55 + SIMD3<Float>(0, high * 0.84, 0)
            let tip: SIMD3<Float> = root + lean * (bent ? 1.15 : 1) + SIMD3<Float>(0, high * (bent ? 0.68 : 1), 0)
            let face = simd_normalize(simd_cross(across, one - root))
            let out = simd_normalize(face + SIMD3<Float>(0, 0.6, 0))
            let foot = CGPoint(x: 0.12, y: 0.97), mid = CGPoint(x: 0.12, y: 0.55), upper = CGPoint(x: 0.12, y: 0.25), top = CGPoint(x: 0.12, y: 0.03)
            // No two blades are quite the same green, and some have dried.
            let dry: Float = dice.next(0, 1) < 0.14 ? 1 : 0
            let light = dice.next(0.75, 1.15)
            let tint = SIMD3<Float>(light + dry * 0.35, light, light - dry * 0.25)
            let a = mesh.point(root - across * 0.7, out, foot, tint), b = mesh.point(root + across * 0.7, out, foot, tint)
            let c = mesh.point(one - across, out, mid, tint), d = mesh.point(one + across, out, mid, tint)
            let e = mesh.point(two - across * 0.65, out, upper, tint), f = mesh.point(two + across * 0.65, out, upper, tint)
            let g = mesh.point(tip, out, top, tint)
            mesh.triangle(a, b, d)
            mesh.triangle(a, d, c)
            mesh.triangle(c, d, f)
            mesh.triangle(c, f, e)
            mesh.triangle(e, f, g)
        }
    }

    /// Reeds and cattails at the water's edge, and grass that thickens up the banks.
    private static func lakeReeds(_ dice: inout Dice, flora: inout LakeMesh) {
        let level = PlaceScenery.waterLevel - 0.04
        // Low tufts close by in the shallows: x, z.
        let low: [SIMD2<Float>] = [SIMD2(-2.9, -4.5), SIMD2(-3.5, -8), SIMD2(3.2, -6), SIMD2(4, -10.5), SIMD2(-4.6, -12.5), SIMD2(3.1, -0.8), SIMD2(-3.3, 0.6), SIMD2(5.2, -3.5)]
        for spot in low {
            let root = SIMD3<Float>(spot.x, level, spot.y)
            lakeTuft(at: root, blades: 18, tall: 0.46, wide: 0.028, spread: 0.22, &dice, into: &flora)
        }
        // Tall clumps with cattails along the banks: side, z, how far out from the edge, height.
        let clumps: [(Float, Float, Float, Float)] = [
            (-1, -16.4, 0.4, 1.5), (-1, -17.6, -0.1, 1.2), (1, -21.6, 0.5, 1.7), (1, -17.8, 0.1, 1.1), (-1, -9.2, 0.35, 1.4),
            (1, -6.8, 0.3, 1.3), (-1, -2.4, 0.2, 1.1), (1, -12, 0.4, 1.5), (-1, -25.6, 0.5, 1.3), (1, -29, 0.4, 1.4), (1, 1.4, 0.1, 0.8)]
        for (side, z, out, tall) in clumps {
            let root = SIMD3<Float>(side * (lakeNearEdge(side, z) - out), level, z)
            lakeTuft(at: root, blades: 26, tall: tall, wide: 0.05, spread: 0.5, &dice, into: &flora)
            for _ in 0..<2 {
                let foot = root + SIMD3<Float>(dice.next(-0.4, 0.4), 0, dice.next(-0.2, 0.2))
                let high = tall * dice.next(0.75, 1.05)
                lakeCattail(at: foot, tall: high, thick: 0.035, &dice, flora: &flora)
            }
        }
        for _ in 0..<70 {
            let side: Float = dice.next(0, 1) < 0.5 ? -1 : 1
            let z = dice.next(-27, 5), inland = dice.next(1, 4.2)
            let foot = lakeGround(side, z, inland) - SIMD3<Float>(0, 0.03, 0)
            lakeTuft(at: foot, blades: 6, tall: dice.next(0.14, 0.42), wide: 0.026, spread: 0.24, &dice, into: &flora)
        }
    }

    /// Groups of lily pads lying on the water, some with a flower, and a few fallen leaves adrift. They keep clear
    /// of the pads the bots live on.
    private static func lakePads(_ dice: inout Dice, flora: inout LakeMesh) {
        let groups: [SIMD2<Float>] = [SIMD2(-3.4, -5.6), SIMD2(3.8, -7.6), SIMD2(-4.1, -14.5), SIMD2(3.4, -18), SIMD2(-1.8, -21), SIMD2(4.6, -11), SIMD2(-4, -6.8), SIMD2(2.2, -27)]
        let up = SIMD3<Float>(0, 1, 0), around = 14
        for group in groups {
            for n in 0..<6 {
                let x = group.x + dice.next(-0.8, 0.8), z = group.y + dice.next(-0.9, 0.9)
                // Each lies a hair higher than the last, so two that overlap don't flicker.
                let y = PlaceScenery.waterLevel + 0.01 + Float(n) * 0.001
                let middle = SIMD3<Float>(x, y, z)
                let radius = dice.next(0.13, 0.27), turn = dice.next(0, 6.28)
                let light = dice.next(0.78, 1.15), old: Float = dice.next(0, 1) < 0.18 ? 0.5 : 0
                let tint = SIMD3<Float>(light + old, light, light - old * 0.3)
                let centre = flora.point(middle, up, CGPoint(x: 0.75, y: 0.25), tint)
                var ring: [UInt32] = []
                // The ring stops short of a full turn, which leaves the notch. The rim curls up a little.
                for k in 0...around {
                    let a = turn + Float(k) / Float(around) * 5.75
                    let wave: Float = 0.006 + 0.007 * max(0, sin(a * 3 + turn))
                    let rim = middle + SIMD3<Float>(cos(a) * radius, wave, sin(a) * radius)
                    let spot = CGPoint(x: CGFloat(0.75 + cos(a) * 0.23), y: CGFloat(0.25 + sin(a) * 0.23))
                    ring.append(flora.point(rim, up, spot, tint))
                }
                for k in 0..<around { flora.triangle(centre, ring[k + 1], ring[k]) }
                if n == 0 { lakeFlower(at: middle + SIMD3<Float>(0, 0.012, 0), into: &flora) }
            }
        }
        for _ in 0..<26 {
            let x = dice.next(-3.6, 3.6), z = dice.next(-9, 3.5)
            // None where the characters are.
            if abs(x) < 1.4 && z > -5 { continue }
            let a = dice.next(0, 6.28), long = dice.next(0.045, 0.08)
            let at = SIMD3<Float>(x, PlaceScenery.waterLevel + 0.011, z)
            let way = SIMD3<Float>(cos(a), 0, sin(a)) * long, side = SIMD3<Float>(-sin(a), 0, cos(a)) * (long * 0.48)
            let tint = SIMD3<Float>(dice.next(0.55, 0.85), dice.next(0.4, 0.65), 0.35)
            let spot = CGPoint(x: 0.34, y: 0.75)
            flora.face(at + way, at - side, at - way, spot, tint)
            flora.face(at + way, at - way, at + side, spot, tint)
        }
    }

    /// A water lily: two rings of pointed petals, the inner ones standing higher.
    private static func lakeFlower(at: SIMD3<Float>, into mesh: inout LakeMesh) {
        for ring in 0..<2 {
            let long: Float = ring == 0 ? 0.13 : 0.085
            let lift: Float = ring == 0 ? 0.045 : 0.09
            for k in 0..<7 {
                let a = (Float(k) + Float(ring) * 0.5) / 7 * 2 * Float.pi
                let out = SIMD3<Float>(cos(a), 0, sin(a))
                let side = SIMD3<Float>(-out.z, 0, out.x) * (long * 0.28)
                let mid = at + out * (long * 0.5) + SIMD3<Float>(0, lift * 0.4, 0)
                let tip = at + out * long + SIMD3<Float>(0, lift, 0)
                let white = CGPoint(x: 0.28, y: 0.75)
                mesh.face(at, mid + side, tip, white)
                mesh.face(at, tip, mid - side, white)
            }
        }
    }

    // MARK: Lake colours

    /// A place in the hills' picture, which is three strips one above the other. `u` runs along a strip, `s` from its foot to its top.
    private static func lakeSpot(_ band: Int, _ u: Float, _ s: Float) -> CGPoint {
        let along = min(1, max(0, u)), up = min(1, max(0, s))
        // A margin round each strip keeps its neighbours from bleeding in when the picture is seen small.
        let v: Float = (Float(band) + 0.1 + 0.8 * (1 - up)) / 3
        return CGPoint(x: CGFloat(along), y: CGFloat(v))
    }

    /// Strips from the top: far, middle and near hills. Woods below and meadows above, fields with hedgerows on the
    /// middle range, and the further ones already lean to the hour's distant colours.
    private static func lakeAtlas(_ p: Palette) -> SCNMaterial {
        let side = 512
        var color = [UInt8](repeating: 255, count: side * side * 4)
        let tints: [SIMD3<Float>] = [p.far, p.far, p.near]
        let shares: [Float] = [0.5, 0.2, 0.1]
        for y in 0..<side {
            let row: Float = (Float(y) + 0.5) / Float(side) * 3
            let band = min(2, Int(row))
            let s: Float = min(1, max(0, 1 - (row - Float(band) - 0.1) / 0.8))
            for x in 0..<side {
                let broad = noise(x, y, side: side, cells: 22, seed: 71)
                let speck = noise(x, y, side: side, cells: 190, seed: 73)
                let meadow = simd_mix(SIMD3<Float>(0.15, 0.27, 0.065), SIMD3<Float>(0.28, 0.35, 0.1), SIMD3<Float>(repeating: broad))
                var tone: SIMD3<Float> = meadow * (0.86 + speck * 0.28)
                if band == 1 { tone = lakeFields(x, y, s, tone, speck) }
                let clump = noise(x, y, side: side, cells: 40, seed: 83)
                let crowns = noise(x, y, side: side, cells: 110, seed: 85)
                let mass: Float = broad * 0.55 + clump * 0.3 + crowns * 0.15
                let woods: Float = min(1, max(0, (mass - 0.31 - s * 0.35) * 8))
                let dark: SIMD3<Float> = SIMD3<Float>(0.04, 0.11, 0.045) * (0.35 + crowns * 1.2 + speck * 0.2)
                tone = simd_mix(tone, dark, SIMD3<Float>(repeating: woods))
                tone = simd_mix(tone, tints[band], SIMD3<Float>(repeating: shares[band]))
                let screen = shown(tone)
                let i = (y * side + x) * 4
                (color[i], color[i + 1], color[i + 2]) = (byte(screen.x), byte(screen.y), byte(screen.z))
            }
        }
        let material = SCNMaterial()
        material.lightingModel = .physicallyBased
        material.metalness.contents = NSNumber(value: 0)
        material.roughness.contents = NSNumber(value: 0.95)
        material.diffuse.contents = image(color, side)
        material.diffuse.mipFilter = .linear
        material.diffuse.maxAnisotropy = 4
        return material
    }

    /// A patchwork of fields, each its own green or hay colour, with broken dark hedges between them.
    private static func lakeFields(_ x: Int, _ y: Int, _ s: Float, _ grass: SIMD3<Float>, _ speck: Float) -> SIMD3<Float> {
        let bend: Float = noise(x, y, side: 512, cells: 9, seed: 91) - 0.5
        let across: Float = Float(x) / 34 + bend * 1.7 + s * 1.3
        let upward: Float = s * 3.6 + bend * 1.2 + Float(x) / 190
        let column = Int(across.rounded(.down)), line = Int(upward.rounded(.down))
        let kind = noise((column + 640) % 64, (line + 640) % 64, side: 64, cells: 64, seed: 93)
        var tone = grass
        if kind > 0.68 { tone = SIMD3<Float>(0.36, 0.34, 0.13) * (0.9 + speck * 0.2) }
        if kind < 0.3 { tone = grass * 0.74 }
        let edge: Float = min(across - Float(column), (upward - Float(line)) * 0.8)
        if edge < 0.08 && speck > 0.25 { tone = SIMD3<Float>(0.045, 0.1, 0.04) }
        return tone
    }

    /// The bank's meadow: 64 m along the shore and 60 m back, finest near the water. Mown patches light and dark,
    /// clover, a worn path and wet earth at the water's edge.
    private static func lakeMeadow(_ p: Palette) -> SCNMaterial {
        let side = 512
        let near = p.near
        let material = textured(side: side, across: 1, along: 1, relief: 1.4, height: { x, y in
            let tuft = noise(x, y, side: side, cells: 90, seed: 121)
            let grain = noise(x, y, side: side, cells: 200, seed: 122)
            return tuft * 0.6 + grain * 0.4
        }, color: { x, y, h in
            let u: Float = (Float(x) + 0.5) / Float(side), v: Float = (Float(y) + 0.5) / Float(side)
            let back: Float = v * v * 60
            let broad = noise(x, y, side: side, cells: 9, seed: 123)
            let patch = noise(x, y, side: side, cells: 27, seed: 124)
            let mown: Float = min(1, max(0, (broad * 0.6 + patch * 0.4 - 0.5) * 3.5 + 0.5))
            var tone = simd_mix(SIMD3<Float>(0.13, 0.235, 0.05), SIMD3<Float>(0.31, 0.38, 0.11), SIMD3<Float>(repeating: mown))
            let clover = noise(x, y, side: side, cells: 40, seed: 125)
            let thick: Float = min(1, max(0, (clover - 0.66) * 7))
            tone = simd_mix(tone, SIMD3<Float>(0.09, 0.22, 0.085), SIMD3<Float>(repeating: thick))
            tone *= 0.62 + h * 0.76
            let turn: Float = u * 2 * Float.pi
            let way: Float = 8.5 + 2.2 * sin(turn * 2) + 0.7 * sin(turn * 5 + 1)
            let off: Float = abs(back - way) + (patch - 0.5) * 0.7
            let worn: Float = min(1, max(0, (0.65 - off) * 3))
            let earth: SIMD3<Float> = SIMD3<Float>(0.3, 0.23, 0.13) * (0.75 + h * 0.5)
            tone = simd_mix(tone, earth, SIMD3<Float>(repeating: worn))
            let wet: Float = min(1, max(0, (0.6 - back + (patch - 0.5)) * 3))
            tone = simd_mix(tone, SIMD3<Float>(0.09, 0.075, 0.045), SIMD3<Float>(repeating: wet))
            tone = simd_mix(tone, near, SIMD3<Float>(repeating: 0.05))
            return shown(tone)
        }, rough: { _, _, h in 0.85 + h * 0.12 })
        material.normal.intensity = 0.7
        return material
    }

    /// Cells like pebbles or leaves, `wide` by `high` pixels, which wrap around `side`. For each point: how far it is
    /// from the middle of its cell, how far from the border with the next one, and a number of the cell's own.
    private static func lakeCells(side: Int, wide: Int, high: Int, seed: UInt64) -> [SIMD3<Float>] {
        let columns = side / wide, rows = side / high
        var middles: [SIMD3<Float>] = []
        var dice = Dice(seed)
        for _ in 0..<(columns * rows) { middles.append(SIMD3<Float>(dice.next(0.1, 0.9), dice.next(0.1, 0.9), dice.next(0, 1))) }
        var made = [SIMD3<Float>](repeating: SIMD3<Float>(0, 0, 0), count: side * side)
        for y in 0..<side {
            let row = y / high, down = Float(y) / Float(high)
            for x in 0..<side {
                let column = x / wide, across = Float(x) / Float(wide)
                var first: Float = 9, second: Float = 9, kind: Float = 0
                for j in (row - 1)...(row + 1) {
                    for i in (column - 1)...(column + 1) {
                        let one = middles[((j + rows) % rows) * columns + (i + columns) % columns]
                        let dx: Float = across - (Float(i) + one.x), dy: Float = down - (Float(j) + one.y)
                        let far: Float = (dx * dx + dy * dy).squareRoot()
                        if far < first {
                            second = first
                            first = far
                            kind = one.z
                        } else if far < second {
                            second = far
                        }
                    }
                }
                made[y * side + x] = SIMD3<Float>(first, second - first, kind)
            }
        }
        return made
    }

    /// The near banks, from under the water at the top of the picture to the grass at its foot: dark bed, wet sand,
    /// dry sand strewn with pebbles, then turf that breaks into it in patches. Five metres along the shore.
    private static func lakeSand(_ p: Palette) -> SCNMaterial {
        let side = 512
        let near = p.near
        // Eight centimetres along the shore, and about as much up it near the water.
        let cells = lakeCells(side: side, wide: 8, high: 4, seed: 151)
        var inland = [Float](repeating: 0, count: side)
        for y in 0..<side {
            let v = (Float(y) + 0.5) / Float(side)
            inland[y] = v * v * 19.4 - 1.4
        }
        // How much turf, and how much pebble, at a point.
        func turf(_ x: Int, _ y: Int) -> Float {
            let ragged: Float = (noise(x, y, side: side, cells: 11, seed: 153) - 0.5) * 1.9 + (noise(x, y, side: side, cells: 43, seed: 154) - 0.5) * 0.8
            return min(1, max(0, (inland[y] - 1.35 + ragged) * 1.8))
        }
        func pebble(_ x: Int, _ y: Int) -> Float {
            let cell = cells[y * side + x]
            let drift = noise(x, y, side: side, cells: 15, seed: 155)
            guard cell.z + drift * 0.8 > 0.92 else { return 0 }
            let size: Float = 0.38 + cell.z * 0.24
            let off: Float = cell.x / size
            return max(0, 1 - off * off)
        }
        let material = textured(side: side, across: 1, along: 1, relief: 2.2, height: { x, y in
            let grain = noise(x, y, side: side, cells: 180, seed: 156)
            let tufts = noise(x, y, side: side, cells: 96, seed: 157)
            let green = turf(x, y)
            let bare: Float = grain * 0.18 + pebble(x, y).squareRoot() * 0.7
            let grown: Float = tufts * 0.7 + grain * 0.3
            return bare + (grown - bare) * green
        }, color: { x, y, _ in
            let grain = noise(x, y, side: side, cells: 180, seed: 156)
            let broad = noise(x, y, side: side, cells: 7, seed: 158)
            let d = inland[y]
            var tone: SIMD3<Float> = simd_mix(SIMD3<Float>(0.31, 0.24, 0.15), SIMD3<Float>(0.42, 0.34, 0.22), SIMD3<Float>(repeating: broad)) * (0.72 + grain * 0.56)
            let stone = pebble(x, y)
            if stone > 0 {
                let kind = (cells[y * side + x].z * 7.3).truncatingRemainder(dividingBy: 1)
                var own: SIMD3<Float> = simd_mix(SIMD3<Float>(0.13, 0.125, 0.115), SIMD3<Float>(0.46, 0.43, 0.37), SIMD3<Float>(repeating: kind))
                if kind > 0.82 { own = SIMD3<Float>(0.28, 0.14, 0.09) }
                tone = own * (0.55 + stone * 0.55 + grain * 0.12)
            } else if pebble(x, max(0, y - 2)) > 0.3 {
                // Each pebble's shade on the sand beside it.
                tone *= 0.6
            }
            // Dark and rich where the water has just been.
            let wet: Float = min(1, max(0, (0.5 - d + (broad - 0.5) * 0.5) * 2.6))
            tone *= simd_mix(SIMD3<Float>(1, 1, 1), SIMD3<Float>(0.42, 0.4, 0.37), SIMD3<Float>(repeating: wet))
            let green = turf(x, y)
            if green > 0 {
                let tufts = noise(x, y, side: side, cells: 96, seed: 157)
                let patch = noise(x, y, side: side, cells: 23, seed: 159)
                var grass: SIMD3<Float> = simd_mix(SIMD3<Float>(0.085, 0.15, 0.038), SIMD3<Float>(0.24, 0.29, 0.085), SIMD3<Float>(repeating: patch))
                grass *= 0.4 + tufts * 0.9 + grain * 0.35
                // Dead stalks and soil between the blades.
                if grain > 0.72 { grass = SIMD3<Float>(0.27, 0.21, 0.1) * (0.6 + tufts * 0.6) }
                grass = simd_mix(grass, near, SIMD3<Float>(repeating: 0.08))
                tone = simd_mix(tone, grass, SIMD3<Float>(repeating: green))
            }
            return shown(tone)
        }, rough: { x, y, h in
            let wet: Float = min(1, max(0, (0.5 - inland[y]) * 2.6))
            return 0.93 - wet * 0.62 + h * 0.06 + turf(x, y) * 0.04
        })
        return material
    }

    /// Timber grey with years out in the rain: long grain, dark checks and paler raised fibres.
    private static func lakeTimber(_ p: Palette) -> SCNMaterial {
        let side = 256
        let near = p.near
        return textured(side: side, across: 1, along: 1, relief: 2, height: { x, y in
            let grain = noise(x, y * 9, side: side, cells: 7, seed: 161)
            let fibre = noise(x, y * 5, side: side, cells: 40, seed: 162)
            let check = noise(x, y * 12, side: side, cells: 5, seed: 163)
            let split: Float = check > 0.74 ? 0.45 : 0
            return grain * 0.6 + fibre * 0.4 - split
        }, color: { x, y, h in
            let broad = noise(x, y, side: side, cells: 5, seed: 164)
            var tone: SIMD3<Float> = simd_mix(SIMD3<Float>(0.2, 0.16, 0.115), SIMD3<Float>(0.25, 0.235, 0.21), SIMD3<Float>(repeating: broad))
            tone *= max(0.18, 0.35 + h * 1.25)
            tone = simd_mix(tone, near, SIMD3<Float>(repeating: 0.06))
            return shown(tone)
        }, rough: { _, _, h in 0.93 - max(0, h) * 0.18 })
    }

    /// Stone, from moss at the top of the picture to the black wet line at its foot.
    private static func lakeStone(_ p: Palette) -> SCNMaterial {
        let side = 256
        let near = p.near
        // How mossy a point is: a ragged edge a third of the way down.
        func moss(_ x: Int, _ y: Int) -> Float {
            let v: Float = (Float(y) + 0.5) / Float(side)
            let ragged: Float = (noise(x, y, side: side, cells: 9, seed: 171) - 0.5) * 0.65 + (noise(x, y, side: side, cells: 37, seed: 172) - 0.5) * 0.3
            return min(1, max(0, (0.27 - v + ragged) * 9))
        }
        return textured(side: side, across: 1, along: 1, relief: 2.6, height: { x, y in
            let lump = noise(x, y, side: side, cells: 11, seed: 173)
            let pit = noise(x, y, side: side, cells: 52, seed: 174)
            let seam = noise(x, y, side: side, cells: 7, seed: 175)
            let crack: Float = max(0, 0.06 - abs(seam - 0.5)) * 6
            let stone: Float = lump * 0.6 + pit * 0.4 - crack
            let soft: Float = noise(x, y, side: side, cells: 80, seed: 176) * 0.5 + 0.4
            return stone + (soft - stone) * moss(x, y)
        }, color: { x, y, h in
            let v: Float = (Float(y) + 0.5) / Float(side)
            let broad = noise(x, y, side: side, cells: 6, seed: 177)
            let speck = noise(x, y, side: side, cells: 100, seed: 178)
            var tone: SIMD3<Float> = simd_mix(SIMD3<Float>(0.14, 0.13, 0.11), SIMD3<Float>(0.27, 0.255, 0.22), SIMD3<Float>(repeating: broad))
            tone *= max(0.25, 0.5 + h * 0.8 + (speck - 0.5) * 0.7)
            let lichen = noise(x, y, side: side, cells: 19, seed: 179)
            if lichen > 0.7 && speck > 0.4 { tone = SIMD3<Float>(0.36, 0.37, 0.27) * (0.7 + speck * 0.5) }
            let green: SIMD3<Float> = simd_mix(SIMD3<Float>(0.055, 0.11, 0.022), SIMD3<Float>(0.17, 0.22, 0.045), SIMD3<Float>(repeating: speck))
            tone = simd_mix(tone, green, SIMD3<Float>(repeating: moss(x, y)))
            let wet: Float = min(1, max(0, (v - 0.72 + (broad - 0.5) * 0.12) * 9))
            tone *= 1 - wet * 0.65
            tone = simd_mix(tone, near, SIMD3<Float>(repeating: 0.07))
            return shown(tone)
        }, rough: { x, y, h in
            let v: Float = (Float(y) + 0.5) / Float(side)
            let wet: Float = min(1, max(0, (v - 0.72) * 9))
            return 0.86 - h * 0.1 + moss(x, y) * 0.12 - wet * 0.55
        })
    }

    /// Everything soft that grows, in one picture. At the left a blade, deep green at the foot and yellow at the tip;
    /// beside it a pink petal, a yellow one and a cattail's brown velvet; at the top right a lily pad with its veins.
    private static func lakeFlora(_ p: Palette) -> SCNMaterial {
        let side = 256
        let near = p.near
        let material = textured(side: side, across: 1, along: 1, relief: 0.6, height: { x, y in
            noise(x * 4, y, side: side, cells: 48, seed: 181)
        }, color: { x, y, h in
            let u: Float = (Float(x) + 0.5) / Float(side), v: Float = (Float(y) + 0.5) / Float(side)
            var tone: SIMD3<Float>
            if u < 0.25 {
                let s: Float = 1 - v
                tone = simd_mix(SIMD3<Float>(0.07, 0.125, 0.03), SIMD3<Float>(0.33, 0.35, 0.095), SIMD3<Float>(repeating: s))
                tone *= 0.75 + h * 0.5
                tone = simd_mix(tone, near, SIMD3<Float>(repeating: 0.08))
            } else if u < 0.3125 {
                tone = SIMD3<Float>(0.76, 0.62, 0.64) * (0.85 + h * 0.25)
            } else if u < 0.375 {
                tone = SIMD3<Float>(0.68, 0.5, 0.07) * (0.85 + h * 0.3)
            } else if u < 0.5 {
                tone = SIMD3<Float>(0.15, 0.068, 0.025) * (0.5 + h)
            } else {
                let dx: Float = (u - 0.75) / 0.23, dy: Float = (v - 0.25) / 0.23
                let off: Float = (dx * dx + dy * dy).squareRoot()
                let around: Float = atan2(dy, dx)
                let vein: Float = abs(sin(around * 7)) < 0.13 + 0.1 * (1 - min(1, off)) ? 1 : 0
                let blotch = noise(x, y, side: side, cells: 24, seed: 182)
                tone = simd_mix(SIMD3<Float>(0.045, 0.14, 0.04), SIMD3<Float>(0.12, 0.24, 0.055), SIMD3<Float>(repeating: blotch))
                tone *= 1 + vein * 0.55
                // The rim is browned.
                let rim: Float = min(1, max(0, (off - 0.82) * 6))
                tone = simd_mix(tone, SIMD3<Float>(0.19, 0.13, 0.04), SIMD3<Float>(repeating: rim * blotch))
            }
            return shown(tone)
        }, rough: { x, _, h in x < side / 2 ? 0.78 : 0.42 + h * 0.2 })
        material.isDoubleSided = true
        return material
    }

    /// How see-through the sheets on the water are, by the row of the sand picture: nothing at its top, most at the
    /// water's edge, which lies a little more than a quarter of the way down.
    private static func lakeRamp() -> CGImage {
        picture(CGSize(width: 4, height: 256)) { c in
            let solid: [CGFloat] = [0, 0.3, 0.9, 0.9]
            let colors = solid.map { CGColor(srgbRed: 1, green: 1, blue: 1, alpha: $0) }
            let places: [CGFloat] = [0, 0.16, 0.28, 1]
            if let fall = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors as CFArray, locations: places) {
                c.drawLinearGradient(fall, start: .zero, end: CGPoint(x: 0, y: 256), options: [])
            }
        }
    }

    /// A see-through sheet over the water, painted like `paint` and faded by `ramp`.
    private static func lakeVeil(_ mesh: LakeMesh, _ paint: SCNMaterial, ramp: CGImage) -> SCNNode {
        let thin = SCNMaterial()
        thin.lightingModel = paint.lightingModel
        thin.diffuse.contents = paint.diffuse.contents
        (thin.diffuse.wrapS, thin.diffuse.wrapT) = (.repeat, .clamp)
        thin.diffuse.mipFilter = .linear
        if paint.lightingModel == .physicallyBased {
            thin.metalness.contents = NSNumber(value: 0)
            thin.roughness.contents = NSNumber(value: 0.35)
        }
        thin.transparency = paint.transparency
        thin.transparent.contents = ramp
        (thin.transparent.wrapS, thin.transparent.wrapT) = (.clamp, .clamp)
        thin.writesToDepthBuffer = false
        fadeWhole(thin)
        let node = mesh.node(thin)
        node.renderingOrder = 1
        return node
    }

    /// Small pointed leaves strewn over one another, over the whole picture or within `within` of its middle, where
    /// they must stay clear of the edges. For each point: how high its leaf lies (0 where there is none) and the
    /// leaf's own number.
    private static func lakeStrewn(side: Int, count: Int, long: Float, within: Float?, seed: UInt64) -> [SIMD2<Float>] {
        var made = [SIMD2<Float>](repeating: SIMD2<Float>(0, 0), count: side * side)
        var dice = Dice(seed)
        let whole = Float(side)
        for n in 0..<count {
            var cx = dice.next(0, whole), cy = dice.next(0, whole)
            if let within {
                let a = dice.next(0, 6.28), r: Float = within * dice.next(0, 1).squareRoot()
                cx = whole / 2 + cos(a) * r
                cy = whole / 2 + sin(a) * r
            }
            let turn = dice.next(0, 6.28), c = cos(turn), s = sin(turn)
            let half: Float = long * dice.next(0.75, 1.25)
            let kind = dice.next(0, 1)
            let level: Float = 0.3 + 0.5 * Float(n) / Float(count)
            let far = Int(half) + 1
            for dy in -far...far {
                for dx in -far...far {
                    let along: Float = (Float(dx) * c + Float(dy) * s) / half
                    guard abs(along) < 1 else { continue }
                    let off: Float = abs(Float(dy) * c - Float(dx) * s)
                    let edge: Float = half * 0.55 * (1 - along * along)
                    guard off <= edge else { continue }
                    let dome: Float = 1 - off / max(edge, 0.001)
                    let rib: Float = off < 0.7 ? 0.05 : 0
                    let x = (Int(cx) + dx + side) % side, y = (Int(cy) + dy + side) % side
                    made[y * side + x] = SIMD2<Float>(level + dome * 0.18 - rib, kind)
                }
            }
        }
        return made
    }

    /// One leaf's colour: its own shade of green, some yellower, lighter the higher it lies.
    private static func lakeLeafTone(_ base: SIMD3<Float>, _ leaf: SIMD2<Float>) -> SIMD3<Float> {
        let light: Float = (0.4 + leaf.x * 0.95) * (0.72 + leaf.y * 0.62)
        let yellow: Float = max(0, leaf.y - 0.55)
        return base * light * SIMD3<Float>(1 + yellow * 0.75, 1 + yellow * 0.25, 1 - yellow * 0.3)
    }

    /// The leaves on a mass: many small ones with shade between them.
    private static func lakeFoliage(_ base: SIMD3<Float>, seed: UInt64) -> SCNMaterial {
        let side = 256
        let leaves = lakeStrewn(side: side, count: 1100, long: 10, within: nil, seed: seed)
        let material = textured(side: side, across: 1, along: 1, relief: 2, height: { x, y in
            leaves[y * side + x].x
        }, color: { x, y, _ in
            let leaf = leaves[y * side + x]
            return shown(leaf.x > 0 ? lakeLeafTone(base, leaf) : base * 0.38)
        }, rough: { _, _, h in 0.9 - h * 0.12 })
        material.normal.intensity = 0.6
        // The firs' boughs are open underneath.
        material.isDoubleSided = true
        return material
    }

    /// A sprig of leaves with nothing between and round them, for the ragged edge of a crown.
    private static func lakeSprigLeaves(_ base: SIMD3<Float>, seed: UInt64) -> SCNMaterial {
        let side = 128
        let leaves = lakeStrewn(side: side, count: 52, long: 11, within: 50, seed: seed)
        var bytes = [UInt8](repeating: 0, count: side * side * 4)
        for (n, leaf) in leaves.enumerated() where leaf.x > 0 {
            let screen = shown(lakeLeafTone(base, leaf))
            (bytes[n * 4], bytes[n * 4 + 1], bytes[n * 4 + 2], bytes[n * 4 + 3]) = (byte(screen.x), byte(screen.y), byte(screen.z), 255)
        }
        let material = SCNMaterial()
        material.lightingModel = .physicallyBased
        material.metalness.contents = NSNumber(value: 0)
        material.roughness.contents = NSNumber(value: 0.85)
        if let data = CGDataProvider(data: Data(bytes) as CFData) {
            material.diffuse.contents = CGImage(width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: side * 4,
                                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                                                provider: data, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        }
        (material.diffuse.wrapS, material.diffuse.wrapT) = (.clamp, .clamp)
        material.diffuse.mipFilter = .linear
        // Cut out rather than see-through: what is left is solid, so the cards need no sorting.
        material.shaderModifiers = [.surface: """
        #pragma body
        if (_surface.diffuse.a < 0.4) { discard_fragment(); }
        _surface.diffuse = float4(_surface.diffuse.rgb / _surface.diffuse.a, 1.0);
        """]
        return material
    }

    /// Furrowed bark with a little grey lichen.
    private static func lakeBark() -> SCNMaterial {
        let side = 256
        return textured(side: side, across: 2, along: 1, relief: 2.8, height: { x, y in
            let furrow = noise(x * 3, y, side: side, cells: 6, seed: 131)
            let crack: Float = min(1, abs(furrow - 0.5) * 4)
            let grain = noise(x, y, side: side, cells: 48, seed: 132)
            let plate = noise(x, y * 3, side: side, cells: 9, seed: 133)
            return crack * 0.6 + grain * 0.2 + plate * 0.2
        }, color: { x, y, h in
            var tone: SIMD3<Float> = SIMD3<Float>(0.155, 0.115, 0.075) * (0.25 + h * 1.15)
            let lichen = noise(x, y, side: side, cells: 14, seed: 134)
            if lichen > 0.68 && h > 0.5 { tone = simd_mix(tone, SIMD3<Float>(0.2, 0.22, 0.15), SIMD3<Float>(repeating: 0.7)) }
            return shown(tone)
        }, rough: { _, _, _ in 0.92 })
    }
}
