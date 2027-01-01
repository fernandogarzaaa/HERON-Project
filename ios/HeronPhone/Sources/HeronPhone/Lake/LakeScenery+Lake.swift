#if os(iOS)
import HeronAvatar
import HeronPlaces
import SceneKit
import UIKit

extension LakeScenery {
    // MARK: Lake

    /// Calm water with reeds and lilies at the sides, a wooded shore across it, and three ranges of green hills fading into the air.
    static func lake(_ p: Palette) -> Built {
        var dice = Dice(41)
        let root = SCNNode()
        root.addChildNode(water(simd_mix(p.colors[5], p.colors[6], SIMD3<Float>(repeating: 0.6))))

        // One mesh for each surface, so hundreds of things cost only a few draws. Land and leaves share one picture.
        var land = LakeMesh(), wood = LakeMesh(), rock = LakeMesh(), reed = LakeMesh(), pad = LakeMesh(), bloom = LakeMesh()
        let small = lakeBall(0), ball = lakeBall(1)

        lakeHills(&dice, ball: small, land: &land)
        lakeShore(&dice, ball: ball, land: &land, wood: &wood, reed: &reed)
        lakeNear(&dice, ball: ball, land: &land, wood: &wood, rock: &rock, reed: &reed)
        lakePads(&dice, pad: &pad, bloom: &bloom)

        // A little of the hour's own near colour, so stone and reeds belong to it.
        let stone = simd_mix(SIMD3<Float>(0.17, 0.165, 0.145), p.near, SIMD3<Float>(repeating: 0.15))
        let green = simd_mix(SIMD3<Float>(0.15, 0.25, 0.06), p.near, SIMD3<Float>(repeating: 0.1))
        let blade = finish(green, rough: 0.75)
        blade.isDoubleSided = true
        let leaf = finish(SIMD3<Float>(0.06, 0.2, 0.06), rough: 0.5)
        leaf.isDoubleSided = true
        let petal = finish(SIMD3<Float>(0.78, 0.64, 0.66), rough: 0.6)
        petal.isDoubleSided = true

        root.addChildNode(land.node(lakeAtlas(p)))
        root.addChildNode(wood.node(finish(SIMD3<Float>(0.11, 0.068, 0.04), rough: 0.9)))
        root.addChildNode(rock.node(finish(stone, rough: 0.82)))
        root.addChildNode(reed.node(blade))
        root.addChildNode(pad.node(leaf))
        root.addChildNode(bloom.node(petal))

        settle(root)
        let air = simd_mix(p.low, p.far, SIMD3<Float>(repeating: 0.35))
        // The sky takes screen colours, so it meets the haze without a seam.
        let picture = sky(top: shown(p.top), low: shown(p.low), air: shown(air), night: p.night, clouds: p.night ? 0 : 7)
        return Built(node: root, sky: picture, air: OfficeColor(rgb: air).platformColor, airFrom: 40, airTo: p.night ? 600 : 520)
    }

    // MARK: Lake meshes

    /// Shared points and triangles, gathered by hand. Counter-clockwise faces the viewer.
    private struct LakeMesh {
        var points: [SCNVector3] = []
        var normals: [SCNVector3] = []
        var spots: [CGPoint] = []
        var order: [UInt32] = []

        mutating func point(_ at: SIMD3<Float>, _ out: SIMD3<Float>, _ spot: CGPoint = .zero) -> UInt32 {
            points.append(SCNVector3(at.x, at.y, at.z))
            normals.append(SCNVector3(out.x, out.y, out.z))
            spots.append(spot)
            return UInt32(points.count - 1)
        }

        mutating func triangle(_ a: UInt32, _ b: UInt32, _ c: UInt32) {
            order.append(a)
            order.append(b)
            order.append(c)
        }

        /// A flat face, for wood and blades.
        mutating func face(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>) {
            let out = simd_normalize(simd_cross(b - a, c - a))
            let i = point(a, out), j = point(b, out), k = point(c, out)
            triangle(i, j, k)
        }

        func node(_ material: SCNMaterial) -> SCNNode {
            let sources = [SCNGeometrySource(vertices: points), SCNGeometrySource(normals: normals), SCNGeometrySource(textureCoordinates: spots)]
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

    /// A lumpy ball: a crown of leaves, a bush or a stone. `tone` picks its green in the picture.
    private static func lakeBlob(_ ball: LakeBall, at: SIMD3<Float>, size: SIMD3<Float>, uneven: Float, tone: Float, _ dice: inout Dice, into mesh: inout LakeMesh) {
        let first = UInt32(mesh.points.count)
        for way in ball.points {
            let swell: Float = 1 + dice.next(-uneven, uneven)
            let out = simd_normalize(way / size)
            let u = tone + (way.x + way.z) * 0.025
            let s = 0.5 + way.y * 0.5
            _ = mesh.point(at + way * size * swell, out, lakeSpot(4, u, s))
        }
        for i in stride(from: 0, to: ball.faces.count, by: 3) {
            mesh.triangle(first + UInt32(ball.faces[i]), first + UInt32(ball.faces[i + 1]), first + UInt32(ball.faces[i + 2]))
        }
    }

    /// A sheet of points laid row by row from front to back, with normals rounded over its neighbours.
    private static func lakeSheet(_ grid: [SIMD3<Float>], columns: Int, rows: Int, band: Int, into mesh: inout LakeMesh) {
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
            let u = Float(i % wide) / Float(columns), s = Float(i / wide) / Float(rows)
            _ = mesh.point(at, simd_normalize(normals[i]), lakeSpot(band, u, s))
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

    /// Three rounded ranges, each higher than the one before so all show. Small crowns roughen the nearest one.
    private static func lakeHills(_ dice: inout Dice, ball: LakeBall, land: inout LakeMesh) {
        // Where the ridge stands, how far its foot comes forward, height, distance between tops, half width.
        let ranges: [(z: Float, depth: Float, high: Float, spacing: Float, half: Float)] = [
            (-395, 80, 50, 120, 300), (-225, 65, 25, 74, 220), (-118, 40, 12, 40, 160),
        ]
        let columns = 100, rows = 11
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
            lakeSheet(grid, columns: columns, rows: rows, band: band, into: &land)

            guard band == 2 else { continue }
            let wide = columns + 1
            for _ in 0..<210 {
                let i = Int(dice.next(25, 75.99)), j = Int(dice.next(3, 11.4))
                let at = grid[min(j, rows) * wide + i] + SIMD3<Float>(dice.next(-1.5, 1.5), dice.next(-0.5, 0), dice.next(-0.6, 0.6))
                let size = dice.next(0.7, 1.5)
                lakeBlob(ball, at: at, size: SIMD3<Float>(size, size * 0.9, size), uneven: 0.2, tone: dice.next(0.05, 0.5), &dice, into: &land)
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
        return LakeWorld.water - 0.12 + climb * 0.75 + back * 0.028 + swell
    }

    /// The grassy bank across the water, with trees in loose groups, bushes and a belt of reeds at its foot.
    private static func lakeShore(_ dice: inout Dice, ball: LakeBall, land: inout LakeMesh, wood: inout LakeMesh, reed: inout LakeMesh) {
        let columns = 100, half: Float = 140
        let backs: [Float] = [0, 0.8, 2, 4, 7, 13, 23, 38, 60]
        var grid: [SIMD3<Float>] = []
        for back in backs {
            for i in 0...columns {
                let x = -half + Float(i) / Float(columns) * half * 2
                grid.append(SIMD3<Float>(x, lakeRise(x, back), lakeEdge(x) - back))
            }
        }
        lakeSheet(grid, columns: columns, rows: backs.count - 1, band: 3, into: &land)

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
                lakeTree(ball, at: foot, tall: high, &dice, land: &land, wood: &wood)
            }
        }
        // Firs stand behind and between, darker and pointed.
        let firs: [(Float, Float)] = [(-11, 17), (-9.6, 19), (10.5, 18), (11.8, 15), (9, 20), (-18, 20), (-19.5, 17), (18, 23), (-28, 19), (-26, 22), (28, 20), (40, 22), (-41, 21), (-4.5, 30)]
        for (x, back) in firs {
            let foot = SIMD3<Float>(x, lakeRise(x, back) - 0.15, lakeEdge(x) - back)
            lakeFir(at: foot, tall: dice.next(4, 6.6), &dice, land: &land, wood: &wood)
        }
        // Bushes along the top of the bank.
        for i in 0..<54 {
            let x = -40 + Float(i) * 1.5 + dice.next(-0.8, 0.8), back = dice.next(1.2, 5)
            let size = dice.next(0.35, 0.9)
            let at = SIMD3<Float>(x, lakeRise(x, back) + size * 0.3, lakeEdge(x) - back)
            lakeBlob(ball, at: at, size: SIMD3<Float>(size * 1.3, size * 0.8, size), uneven: 0.22, tone: dice.next(0.2, 0.9), &dice, into: &land)
        }
        // The reed belt at the waterline.
        for i in 0..<70 {
            if dice.next(0, 1) < 0.25 { continue }
            let x = -35 + Float(i) + dice.next(-0.4, 0.4)
            let root = SIMD3<Float>(x, LakeWorld.water - 0.05, lakeEdge(x) + dice.next(0, 0.5))
            lakeTuft(at: root, blades: 12, tall: dice.next(0.6, 1.1), wide: 0.045, spread: 0.5, &dice, into: &reed)
        }
    }

    /// A broad-leaved tree: a short trunk and a crown of a few lumps.
    private static func lakeTree(_ ball: LakeBall, at: SIMD3<Float>, tall: Float, _ dice: inout Dice, land: inout LakeMesh, wood: inout LakeMesh) {
        lakeStem(at: at, radius: tall * 0.035, high: tall * 0.45, into: &wood)
        let tone = dice.next(0.08, 0.92), wide = tall * dice.next(0.24, 0.31)
        let middle = at + SIMD3<Float>(0, tall * 0.62, 0)
        lakeBlob(ball, at: middle, size: SIMD3<Float>(wide, tall * 0.28, wide), uneven: 0.18, tone: tone, &dice, into: &land)
        let lumps: [SIMD3<Float>] = [SIMD3<Float>(-0.75, -0.2, 0.25), SIMD3<Float>(0.75, -0.08, 0.2), SIMD3<Float>(0.12, 0.72, 0)]
        for lump in lumps {
            let size = wide * dice.next(0.58, 0.76)
            let at = middle + lump * wide + SIMD3<Float>(dice.next(-0.2, 0.2), dice.next(-0.2, 0.2), 0) * wide
            lakeBlob(ball, at: at, size: SIMD3<Float>(size, size * 0.85, size), uneven: 0.24, tone: tone, &dice, into: &land)
        }
    }

    /// A fir: a trunk and three skirts of boughs, each smaller than the one under it.
    private static func lakeFir(at: SIMD3<Float>, tall: Float, _ dice: inout Dice, land: inout LakeMesh, wood: inout LakeMesh) {
        lakeStem(at: at, radius: tall * 0.028, high: tall * 0.3, into: &wood)
        let around = 11, tone = dice.next(0, 0.12)
        for tier in 0..<3 {
            let f = Float(tier)
            let base = tall * (0.16 + f * 0.24), top = tall * (0.6 + f * 0.2)
            let radius = tall * (0.23 - f * 0.055)
            let apex = land.point(at + SIMD3<Float>(0, top, 0), SIMD3<Float>(0, 1, 0), lakeSpot(4, tone, 0.75))
            var ring: [UInt32] = []
            for k in 0..<around {
                let a = Float(k) / Float(around) * 2 * Float.pi
                let r = radius * (k % 2 == 0 ? 1 : 0.78) * dice.next(0.9, 1.1)
                let out = simd_normalize(SIMD3<Float>(cos(a), 0.45, sin(a)))
                ring.append(land.point(at + SIMD3<Float>(cos(a) * r, base, sin(a) * r), out, lakeSpot(4, tone, 0.25)))
            }
            for k in 0..<around { land.triangle(apex, ring[(k + 1) % around], ring[k]) }
        }
    }

    /// A round post or trunk with an open foot and a flat top.
    private static func lakeStem(at: SIMD3<Float>, radius: Float, high: Float, into wood: inout LakeMesh) {
        let rise = SIMD3<Float>(0, high, 0)
        for k in 0..<6 {
            let a = Float(k) / 6 * 2 * Float.pi, b = Float(k + 1) / 6 * 2 * Float.pi
            let here = at + SIMD3<Float>(cos(a), 0, sin(a)) * radius, there = at + SIMD3<Float>(cos(b), 0, sin(b)) * radius
            wood.face(there, here, here + rise)
            wood.face(there, here + rise, there + rise)
            wood.face(at + rise, there + rise, here + rise)
        }
    }

    // MARK: Lake edges

    /// Thin blades that lean out from one root, facing the viewer.
    private static func lakeTuft(at: SIMD3<Float>, blades: Int, tall: Float, wide: Float, spread: Float, _ dice: inout Dice, into mesh: inout LakeMesh) {
        for _ in 0..<blades {
            let root = at + SIMD3<Float>(dice.next(-spread, spread), 0, dice.next(-spread, spread) * 0.5)
            let high = tall * dice.next(0.55, 1)
            let lean = SIMD3<Float>(dice.next(-0.25, 0.25), 0, dice.next(-0.12, 0.12)) * high
            let across = SIMD3<Float>(wide * 0.5, 0, dice.next(-0.4, 0.4) * wide)
            let middle = root + lean * 0.35 + SIMD3<Float>(0, high * 0.65, 0)
            let tip = root + lean + SIMD3<Float>(0, high, 0)
            mesh.face(root - across, root + across, middle + across * 0.7)
            mesh.face(root - across, middle + across * 0.7, middle - across * 0.7)
            mesh.face(middle - across * 0.7, middle + across * 0.7, tip)
        }
    }

    /// Reeds, cattails, mossy rocks and old posts to both sides. What could hide a character stays under half a metre.
    private static func lakeNear(_ dice: inout Dice, ball: LakeBall, land: inout LakeMesh, wood: inout LakeMesh, rock: inout LakeMesh, reed: inout LakeMesh) {
        let level = LakeWorld.water - 0.04
        // Low tufts close by: x, z.
        let low: [SIMD2<Float>] = [SIMD2(-2.9, -4.5), SIMD2(-3.5, -8), SIMD2(3.2, -6), SIMD2(4, -10.5), SIMD2(-4.6, -12.5), SIMD2(3.1, -0.8), SIMD2(-3.3, 0.6), SIMD2(5.2, -3.5)]
        for spot in low {
            let root = SIMD3<Float>(spot.x, level, spot.y)
            lakeTuft(at: root, blades: 14, tall: 0.46, wide: 0.022, spread: 0.22, &dice, into: &reed)
        }
        // Tall clumps with cattails, further out: x, z, height.
        let clumps: [SIMD3<Float>] = [
            SIMD3<Float>(-4.3, -16, 1.5), SIMD3<Float>(-5.2, -17.5, 1.2), SIMD3<Float>(4.9, -19, 1.7), SIMD3<Float>(5.8, -17.6, 1.1),
            SIMD3<Float>(-7.6, -9, 1.4), SIMD3<Float>(7.8, -7, 1.3), SIMD3<Float>(-8.4, -3, 1.1), SIMD3<Float>(8.8, -12, 1.6),
            SIMD3<Float>(-6.6, -26, 1.3), SIMD3<Float>(7.4, -29, 1.4), SIMD3<Float>(-10, -18, 1.6), SIMD3<Float>(11, -22, 1.5)]
        for clump in clumps {
            let root = SIMD3<Float>(clump.x, level, clump.y), tall = clump.z
            lakeTuft(at: root, blades: 30, tall: tall, wide: 0.04, spread: 0.55, &dice, into: &reed)
            for _ in 0..<3 {
                let foot = root + SIMD3<Float>(dice.next(-0.4, 0.4), 0, dice.next(-0.2, 0.2))
                let high = tall * dice.next(0.75, 1.05)
                lakeStem(at: foot, radius: 0.009, high: high, into: &wood)
                lakeStem(at: foot + SIMD3<Float>(0, high, 0), radius: 0.032, high: 0.2, into: &wood)
                lakeStem(at: foot + SIMD3<Float>(0, high + 0.2, 0), radius: 0.006, high: 0.09, into: &wood)
            }
        }
        // Rocks breaking the surface: x, z, size. Moss sits on top of each.
        let stones: [SIMD3<Float>] = [
            SIMD3<Float>(-3.9, -10, 0.42), SIMD3<Float>(-4.5, -10.6, 0.25), SIMD3<Float>(4.4, -13.5, 0.38),
            SIMD3<Float>(-2.8, -2.2, 0.2), SIMD3<Float>(7.2, -20, 0.9), SIMD3<Float>(-8.8, -23, 1.1)]
        for stone in stones {
            let size = stone.z
            let at = SIMD3<Float>(stone.x, LakeWorld.water + size * 0.08, stone.y)
            lakeBlob(ball, at: at, size: SIMD3<Float>(size, size * 0.55, size * 0.8), uneven: 0.09, tone: 0, &dice, into: &rock)
            let moss = at + SIMD3<Float>(-size * 0.1, size * 0.36, 0)
            lakeBlob(ball, at: moss, size: SIMD3<Float>(size * 0.68, size * 0.25, size * 0.55), uneven: 0.08, tone: 0.55, &dice, into: &land)
        }
        // Old mooring posts: x, z, height.
        let posts: [SIMD3<Float>] = [SIMD3<Float>(-3.6, -6.4, 0.45), SIMD3<Float>(-4, -7, 0.32), SIMD3<Float>(5.4, -15.5, 0.9), SIMD3<Float>(6, -16.4, 0.7)]
        for post in posts {
            lakeStem(at: SIMD3<Float>(post.x, level, post.y), radius: 0.08, high: post.z, into: &wood)
        }
    }

    /// Groups of lily pads lying on the water, some with a flower. They keep clear of the pads the bots live on.
    private static func lakePads(_ dice: inout Dice, pad: inout LakeMesh, bloom: inout LakeMesh) {
        let groups: [SIMD2<Float>] = [SIMD2(-3.4, -5.6), SIMD2(3.8, -7.6), SIMD2(-4.4, -14.5), SIMD2(3.6, -16.5), SIMD2(-1.8, -21), SIMD2(6.4, -11), SIMD2(-6.5, -6), SIMD2(2.2, -27)]
        let up = SIMD3<Float>(0, 1, 0), around = 11
        for group in groups {
            for n in 0..<6 {
                let x = group.x + dice.next(-0.8, 0.8), z = group.y + dice.next(-0.9, 0.9)
                // Each lies a hair higher than the last, so two that overlap don't flicker.
                let y = LakeWorld.water + 0.008 + Float(n) * 0.001
                let middle = SIMD3<Float>(x, y, z)
                let radius = dice.next(0.13, 0.27), turn = dice.next(0, 6.28)
                let centre = pad.point(middle, up)
                var ring: [UInt32] = []
                // The ring stops short of a full turn, which leaves the notch.
                for k in 0...around {
                    let a = turn + Float(k) / Float(around) * 5.75
                    ring.append(pad.point(middle + SIMD3<Float>(cos(a), 0, sin(a)) * radius, up))
                }
                for k in 0..<around { pad.triangle(centre, ring[k + 1], ring[k]) }
                if n == 0 { lakeFlower(at: middle + SIMD3<Float>(0, 0.01, 0), into: &bloom) }
            }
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
                mesh.face(at, mid + side, tip)
                mesh.face(at, tip, mid - side)
            }
        }
    }

    // MARK: Lake colours

    /// A place in the shared picture, which is five strips one above the other. `u` runs along a strip, `s` from its foot to its top.
    private static func lakeSpot(_ band: Int, _ u: Float, _ s: Float) -> CGPoint {
        let along = min(1, max(0, u)), up = min(1, max(0, s))
        // A margin round each strip keeps its neighbours from bleeding in when the picture is seen small.
        let v = (Float(band) + 0.1 + 0.8 * (1 - up)) / 5
        return CGPoint(x: CGFloat(along), y: CGFloat(v))
    }

    /// Strips from the top: far, middle and near hills, the bank, and leaves. Hills are woods below and meadows above,
    /// and the further ones already lean to the hour's distant colours.
    private static func lakeAtlas(_ p: Palette) -> SCNMaterial {
        let side = 512
        var color = [UInt8](repeating: 255, count: side * side * 4)
        let tints: [SIMD3<Float>] = [p.far, p.far, p.near, p.near]
        let shares: [Float] = [0.5, 0.2, 0.1, 0.04]
        for y in 0..<side {
            let row = (Float(y) + 0.5) / Float(side) * 5
            let band = min(4, Int(row))
            let s = min(1, max(0, 1 - (row - Float(band) - 0.1) / 0.8))
            for x in 0..<side {
                let broad = noise(x, y, side: side, cells: 22, seed: 71)
                let speck = noise(x, y, side: side, cells: 128, seed: 73)
                var tone: SIMD3<Float>
                if band == 4 {
                    // Leaves: a different green along the strip, darker low in a crown.
                    let which = noise(x, 0, side: side, cells: 11, seed: 79)
                    let deep = SIMD3<Float>(0.035, 0.105, 0.04), fresh = SIMD3<Float>(0.13, 0.23, 0.05)
                    let mixed = simd_mix(deep, fresh, SIMD3<Float>(repeating: which))
                    let light: Float = 0.6 + s * 0.65 + (speck - 0.5) * 0.7
                    tone = mixed * light
                } else {
                    let meadow = simd_mix(SIMD3<Float>(0.15, 0.27, 0.065), SIMD3<Float>(0.28, 0.35, 0.1), SIMD3<Float>(repeating: broad))
                    tone = meadow * (0.93 + speck * 0.14)
                    if band < 3 {
                        let clump = noise(x, y, side: side, cells: 40, seed: 83)
                        let mass = broad * 0.65 + clump * 0.35
                        let woods = min(1, max(0, (mass - 0.3 - s * 0.35) * 7))
                        let dark = SIMD3<Float>(0.04, 0.11, 0.045) * (0.65 + speck * 0.7)
                        tone = simd_mix(tone, dark, SIMD3<Float>(repeating: woods))
                    } else {
                        // Wet earth where the bank meets the water.
                        let wet = min(1, max(0, (0.09 - s) * 16))
                        tone = simd_mix(tone, SIMD3<Float>(0.09, 0.075, 0.045), SIMD3<Float>(repeating: wet))
                    }
                    tone = simd_mix(tone, tints[band], SIMD3<Float>(repeating: shares[band]))
                }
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
}
#endif
