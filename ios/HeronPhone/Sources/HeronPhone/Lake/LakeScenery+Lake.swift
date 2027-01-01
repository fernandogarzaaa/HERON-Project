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

        // One mesh for each surface, so thousands of things cost only nine draws.
        var land = LakeMesh(), bank = LakeMesh(), wood = LakeMesh(), rock = LakeMesh(), reed = LakeMesh(), pad = LakeMesh(), bloom = LakeMesh()
        // Two greens of leaves: a warmer one and a deeper, bluer one.
        var leaves = [LakeMesh(), LakeMesh()]
        let small = lakeBall(0), ball = lakeBall(1)

        lakeHills(&dice, ball: small, land: &land, leaves: &leaves)
        lakeShore(&dice, ball: ball, bank: &bank, leaves: &leaves, wood: &wood, reed: &reed, bloom: &bloom)
        lakeNear(&dice, ball: ball, leaves: &leaves, wood: &wood, rock: &rock, reed: &reed)
        lakePads(&dice, pad: &pad, bloom: &bloom)

        // A little of the hour's own near colour, so stone and reeds belong to it.
        let stone = simd_mix(SIMD3<Float>(0.17, 0.165, 0.145), p.near, SIMD3<Float>(repeating: 0.15))
        let lily = finish(SIMD3<Float>(0.06, 0.2, 0.06), rough: 0.5)
        lily.isDoubleSided = true

        root.addChildNode(land.node(lakeAtlas(p)))
        root.addChildNode(bank.node(lakeMeadow(p)))
        root.addChildNode(leaves[0].node(lakeFoliage(SIMD3<Float>(0.15, 0.245, 0.055), seed: 101)))
        root.addChildNode(leaves[1].node(lakeFoliage(SIMD3<Float>(0.07, 0.165, 0.065), seed: 111)))
        root.addChildNode(wood.node(lakeBark()))
        root.addChildNode(rock.node(finish(stone, rough: 0.82)))
        root.addChildNode(reed.node(lakeBlades(p)))
        root.addChildNode(pad.node(lily))
        root.addChildNode(bloom.node(lakePetals()))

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

        /// A flat face, for petals.
        mutating func face(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>, _ spot: CGPoint) {
            let out = simd_normalize(simd_cross(b - a, c - a))
            let i = point(a, out, spot), j = point(b, out, spot), k = point(c, out, spot)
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

    /// A place in a leaf picture: it runs on across the crown, and from its dark underside to its lit top.
    private static func lakeLeafSpot(_ at: SIMD3<Float>, _ s: Float) -> CGPoint {
        let along: Float = (at.x + at.z * 0.7) * 0.33
        let down: Float = 1 - min(0.97, max(0.03, s))
        return CGPoint(x: CGFloat(along), y: CGFloat(down))
    }

    /// A softly lumpy ball. Its normals lean towards those of the whole `crown` it is part of, so that several
    /// of them shade as one soft volume. `lift` makes one tree lighter or darker than the next.
    private static func lakeBlob(_ ball: LakeBall, at: SIMD3<Float>, size: SIMD3<Float>, crown: SIMD3<Float>, reach: SIMD3<Float>, uneven: Float, lift: Float, _ dice: inout Dice, into mesh: inout LakeMesh) {
        let first = UInt32(mesh.points.count)
        let phase = SIMD3<Float>(dice.next(0, 6.28), dice.next(0, 6.28), dice.next(0, 6.28))
        for way in ball.points {
            let waves: Float = sin(way.x * 4.1 + phase.x) * sin(way.y * 3.7 + phase.y) * sin(way.z * 4.3 + phase.z)
            let swell: Float = 1 + uneven * waves * 1.3 + dice.next(-0.35, 0.35) * uneven
            let place: SIMD3<Float> = at + way * size * swell
            let own = simd_normalize(way / size)
            let whole = simd_normalize((place - crown) / reach)
            let out = simd_normalize(own * 0.45 + whole * 0.55)
            let height: Float = 0.5 + (place.y - crown.y) / reach.y * 0.5
            let s: Float = height * 0.7 + (0.5 + way.y * 0.5) * 0.3 + way.z * 0.07 + lift
            _ = mesh.point(place, out, lakeLeafSpot(place, s))
        }
        for i in stride(from: 0, to: ball.faces.count, by: 3) {
            mesh.triangle(first + UInt32(ball.faces[i]), first + UInt32(ball.faces[i + 1]), first + UInt32(ball.faces[i + 2]))
        }
    }

    /// Single leaves that stand a little out of a crown, so its outline is ragged like foliage.
    private static func lakeSprigs(_ count: Int, around: SIMD3<Float>, reach: SIMD3<Float>, leaf: Float, lift: Float, _ dice: inout Dice, into mesh: inout LakeMesh) {
        let viewer = SIMD3<Float>(0, 0.1, 1)
        for _ in 0..<count {
            let raw = SIMD3<Float>(dice.next(-1, 1), dice.next(-0.7, 1), dice.next(-0.1, 1))
            let way = simd_normalize(raw)
            let at: SIMD3<Float> = around + way * reach * dice.next(0.86, 1.02)
            let one = simd_normalize(simd_cross(way, SIMD3<Float>(0.31, 0.9, 0.3)))
            let two = simd_cross(way, one)
            let turn = dice.next(0, 6.28), size = leaf * dice.next(0.7, 1.3)
            let long: SIMD3<Float> = (one * cos(turn) + two * sin(turn)) * size
            let wide: SIMD3<Float> = (two * cos(turn) - one * sin(turn)) * (size * 0.6)
            let a: SIMD3<Float> = at + long + way * (size * 0.5)
            var b: SIMD3<Float> = at - long * 0.5 + wide
            var c: SIMD3<Float> = at - long * 0.5 - wide
            // Wound to face the viewer, whichever way it leans.
            if simd_dot(simd_cross(b - a, c - a), viewer) < 0 { swap(&b, &c) }
            let s: Float = 0.55 + way.y * 0.4 + lift
            let i = mesh.point(a, way, lakeLeafSpot(a, s))
            let j = mesh.point(b, way, lakeLeafSpot(b, s))
            let k = mesh.point(c, way, lakeLeafSpot(c, s))
            mesh.triangle(i, j, k)
        }
    }

    /// A sheet of points laid row by row from front to back, with normals rounded over its neighbours.
    private static func lakeSheet(_ grid: [SIMD3<Float>], columns: Int, rows: Int, into mesh: inout LakeMesh, spot: (Int, Int) -> CGPoint) {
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
            _ = mesh.point(at, simd_normalize(normals[i]), spot(i % wide, i / wide))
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
    private static func lakeHills(_ dice: inout Dice, ball: LakeBall, land: inout LakeMesh, leaves: inout [LakeMesh]) {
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
            lakeSheet(grid, columns: columns, rows: rows, into: &land) { i, j in
                lakeSpot(band, Float(i) / Float(columns), Float(j) / Float(rows))
            }

            guard band == 2 else { continue }
            let wide = columns + 1
            for _ in 0..<72 {
                let i = Int(dice.next(25, 75.99)), j = Int(dice.next(3, 11.4))
                let foot = grid[min(j, rows) * wide + i] + SIMD3<Float>(dice.next(-1.5, 1.5), 0, dice.next(-0.6, 0.6))
                let green = dice.next(0, 1) < 0.35 ? 0 : 1
                let lift = dice.next(-0.1, 0.1)
                for _ in 0..<3 {
                    let size = dice.next(0.65, 1.35)
                    let at = foot + SIMD3<Float>(dice.next(-1.6, 1.6), size * 0.4 - 0.3, dice.next(-0.5, 0.5))
                    let round = SIMD3<Float>(size, size * 0.9, size)
                    lakeBlob(ball, at: at, size: round, crown: at, reach: round, uneven: 0.16, lift: lift, &dice, into: &leaves[green])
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
        return LakeWorld.water - 0.12 + climb * 0.75 + back * 0.028 + swell
    }

    /// The grassy bank across the water, with trees in loose groups, bushes, meadow flowers and a belt of reeds at its foot.
    private static func lakeShore(_ dice: inout Dice, ball: LakeBall, bank: inout LakeMesh, leaves: inout [LakeMesh], wood: inout LakeMesh, reed: inout LakeMesh, bloom: inout LakeMesh) {
        let columns = 100, half: Float = 140
        let backs: [Float] = [0, 0.3, 0.8, 1.4, 2, 3, 4, 5.5, 7, 8.5, 10, 11.5, 13, 16, 19, 23, 30, 38, 48, 60]
        var grid: [SIMD3<Float>] = []
        for back in backs {
            for i in 0...columns {
                let x = -half + Float(i) / Float(columns) * half * 2
                grid.append(SIMD3<Float>(x, lakeRise(x, back), lakeEdge(x) - back))
            }
        }
        // One meadow picture covers 64 m along the shore. It is finest near the water.
        lakeSheet(grid, columns: columns, rows: backs.count - 1, into: &bank) { i, j in
            let x: Float = -half + Float(i) / Float(columns) * half * 2
            let v: Float = min(0.996, max(0.004, (backs[j] / 60).squareRoot()))
            return CGPoint(x: CGFloat(x / 64), y: CGFloat(v))
        }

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
                let close = deep < 14 && abs(px) < 19
                let sprigs = close ? 60 : (abs(px) < 27 ? 24 : 0)
                let green = dice.next(0, 1) < 0.55 ? 0 : 1
                lakeTree(ball, at: foot, tall: high, lumps: close ? 4 : 3, sprigs: sprigs, &dice, leaf: &leaves[green], wood: &wood)
            }
        }
        // Firs stand behind and between, darker and pointed.
        let firs: [(Float, Float)] = [(-11, 17), (-9.6, 19), (10.5, 18), (11.8, 15), (9, 20), (-18, 20), (-19.5, 17), (18, 23), (-28, 19), (-26, 22), (28, 20), (40, 22), (-41, 21), (-4.5, 30)]
        for (x, back) in firs {
            let foot = SIMD3<Float>(x, lakeRise(x, back) - 0.15, lakeEdge(x) - back)
            lakeFir(at: foot, tall: dice.next(4, 6.6), &dice, leaf: &leaves[1], wood: &wood)
        }
        // Low bushes along the top of the bank, a few together.
        for n in 0..<18 {
            let x = -40 + Float(n) * 4.6 + dice.next(-1.6, 1.6), back = dice.next(1.4, 5)
            let green = dice.next(0, 1) < 0.5 ? 0 : 1
            let size = dice.next(0.45, 0.85)
            let heart = SIMD3<Float>(x, lakeRise(x, back) + size * 0.1, lakeEdge(x) - back)
            let reach = SIMD3<Float>(size * 2.1, size * 0.8, size * 1.4)
            for k in 0..<3 {
                let side: Float = Float(k - 1) * size * 1.05
                let part: Float = size * (k == 1 ? 1 : dice.next(0.6, 0.8))
                let at = heart + SIMD3<Float>(side, part * 0.12, dice.next(-0.3, 0.3))
                let round = SIMD3<Float>(part * 1.15, part * 0.7, part)
                lakeBlob(ball, at: at, size: round, crown: heart, reach: reach, uneven: 0.16, lift: 0.02, &dice, into: &leaves[green])
            }
            lakeSprigs(26, around: heart + SIMD3<Float>(0, size * 0.1, 0), reach: reach * SIMD3<Float>(0.85, 0.9, 0.8), leaf: 0.1, lift: 0.05, &dice, into: &leaves[green])
        }
        // Patches of taller grass in the meadow.
        for _ in 0..<44 {
            let x = dice.next(-27, 27), back = dice.next(1, 15)
            let foot = SIMD3<Float>(x, lakeRise(x, back) - 0.04, lakeEdge(x) - back)
            lakeTuft(at: foot, blades: 8, tall: dice.next(0.25, 0.55), wide: 0.07, spread: 0.45, &dice, into: &reed)
        }
        // Wildflowers in drifts, white and yellow.
        for drift in 0..<30 {
            let x = dice.next(-24, 24), back = dice.next(1, 13)
            let spot = CGPoint(x: drift % 2 == 0 ? 0.25 : 0.75, y: 0.5)
            for _ in 0..<8 {
                let px = x + dice.next(-1.1, 1.1), deep = max(0.6, back + dice.next(-0.8, 0.8))
                let at = SIMD3<Float>(px, lakeRise(px, deep) + dice.next(0.07, 0.17), lakeEdge(px) - deep)
                let r = dice.next(0.04, 0.065)
                let left = at - SIMD3<Float>(r, 0, 0), right = at + SIMD3<Float>(r, 0, 0)
                bloom.face(left, right, at + SIMD3<Float>(0, r, -r * 0.4), spot)
                bloom.face(right, left, at - SIMD3<Float>(0, r * 0.7, -r * 0.4), spot)
            }
        }
        // The reed belt at the waterline, here and there with cattails.
        for i in 0..<70 {
            if dice.next(0, 1) < 0.25 { continue }
            let x = -35 + Float(i) + dice.next(-0.4, 0.4)
            let root = SIMD3<Float>(x, LakeWorld.water - 0.05, lakeEdge(x) + dice.next(0, 0.5))
            lakeTuft(at: root, blades: 11, tall: dice.next(0.65, 1.2), wide: 0.085, spread: 0.5, &dice, into: &reed)
            if i % 5 == 0 {
                for _ in 0..<2 {
                    let foot = root + SIMD3<Float>(dice.next(-0.35, 0.35), 0, dice.next(-0.15, 0.15))
                    lakeCattail(at: foot, tall: dice.next(0.9, 1.2), thick: 0.06, &dice, reed: &reed, wood: &wood)
                }
            }
        }
    }

    /// A broad-leaved tree: a tapered trunk, three boughs and one full crown of overlapping soft lumps.
    private static func lakeTree(_ ball: LakeBall, at: SIMD3<Float>, tall: Float, lumps: Int, sprigs: Int, _ dice: inout Dice, leaf: inout LakeMesh, wood: inout LakeMesh) {
        let radius: Float = tall * 0.04
        let flare: SIMD3<Float> = at + SIMD3<Float>(0, tall * 0.07, 0)
        let neck: SIMD3<Float> = at + SIMD3<Float>(dice.next(-0.03, 0.03) * tall, tall * 0.52, 0)
        lakeLimb(from: at, to: flare, radius: radius * 1.5, end: radius, sides: 7, into: &wood)
        lakeLimb(from: flare, to: neck, radius: radius, end: radius * 0.55, sides: 7, into: &wood)
        let wide = tall * dice.next(0.24, 0.31), lift = dice.next(-0.12, 0.1)
        let middle = at + SIMD3<Float>(0, tall * 0.64, 0)
        let fork: SIMD3<Float> = at + SIMD3<Float>(0, tall * 0.31, 0)
        let boughs: [SIMD3<Float>] = [SIMD3<Float>(-0.7, -0.15, 0.2), SIMD3<Float>(0.72, -0.05, 0.15), SIMD3<Float>(0.1, 0.35, 0.2)]
        for bough in boughs {
            lakeLimb(from: fork, to: middle + bough * wide, radius: radius * 0.5, end: radius * 0.18, sides: 5, into: &wood)
        }
        let reach = SIMD3<Float>(wide * 1.4, tall * 0.34, wide * 1.4)
        let heart = SIMD3<Float>(wide * 0.95, tall * 0.25, wide * 0.95)
        lakeBlob(ball, at: middle, size: heart, crown: middle, reach: reach, uneven: 0.15, lift: lift, &dice, into: &leaf)
        let places: [SIMD3<Float>] = [SIMD3<Float>(-0.72, -0.18, 0.25), SIMD3<Float>(0.72, -0.08, 0.2), SIMD3<Float>(0.08, 0.72, 0)]
        for (n, place) in places.prefix(lumps - 1).enumerated() {
            let size = wide * dice.next(0.62, 0.8)
            var at = middle + place * wide + SIMD3<Float>(dice.next(-0.18, 0.18), dice.next(-0.18, 0.18), 0) * wide
            if n == 2 { at.y += tall * 0.03 }
            let round = SIMD3<Float>(size, size * 0.85, size)
            lakeBlob(ball, at: at, size: round, crown: middle, reach: reach, uneven: 0.18, lift: lift, &dice, into: &leaf)
        }
        lakeSprigs(sprigs, around: middle, reach: reach * SIMD3<Float>(0.98, 0.94, 0.9), leaf: wide * 0.13, lift: lift, &dice, into: &leaf)
    }

    /// A fir: a trunk and four tiers of drooping boughs, each smaller than the one under it.
    private static func lakeFir(at: SIMD3<Float>, tall: Float, _ dice: inout Dice, leaf: inout LakeMesh, wood: inout LakeMesh) {
        lakeLimb(from: at, to: at + SIMD3<Float>(0, tall * 0.35, 0), radius: tall * 0.035, end: tall * 0.02, sides: 6, into: &wood)
        let around = 12, lift = dice.next(-0.08, 0.06)
        for tier in 0..<4 {
            let f = Float(tier)
            let base: Float = tall * (0.15 + f * 0.19), top: Float = tall * (0.52 + f * 0.16)
            let radius: Float = tall * (0.24 - f * 0.045)
            let crest = at + SIMD3<Float>(0, top, 0)
            let apex = leaf.point(crest, SIMD3<Float>(0, 1, 0), lakeLeafSpot(crest, 0.3 + lift))
            var inner: [UInt32] = [], outer: [UInt32] = []
            let turn = dice.next(0, 6.28)
            for k in 0..<around {
                let a = turn + Float(k) / Float(around) * 2 * Float.pi
                let long = k % 2 == 0
                let r: Float = radius * (long ? 1 : 0.7) * dice.next(0.88, 1.12)
                let droop: Float = tall * (long ? -0.025 : 0.025)
                let half: SIMD3<Float> = at + SIMD3<Float>(cos(a) * r * 0.5, base + (top - base) * 0.42, sin(a) * r * 0.5)
                let tip: SIMD3<Float> = at + SIMD3<Float>(cos(a) * r, base + droop, sin(a) * r)
                let steep = simd_normalize(SIMD3<Float>(cos(a), 0.8, sin(a)))
                let flat = simd_normalize(SIMD3<Float>(cos(a), 0.4, sin(a)))
                inner.append(leaf.point(half, steep, lakeLeafSpot(half, 0.55 + lift)))
                outer.append(leaf.point(tip, flat, lakeLeafSpot(tip, (long ? 0.75 : 0.3) + lift)))
            }
            for k in 0..<around {
                let n = (k + 1) % around
                leaf.triangle(apex, inner[n], inner[k])
                leaf.triangle(inner[k], inner[n], outer[n])
                leaf.triangle(inner[k], outer[n], outer[k])
            }
        }
    }

    /// A round tapered piece of wood or stalk from one point to another, smooth all round and open at both ends.
    /// With a `spot` the whole piece takes that one place in its picture.
    private static func lakeLimb(from: SIMD3<Float>, to: SIMD3<Float>, radius: Float, end: Float, sides: Int, spot: CGPoint? = nil, into mesh: inout LakeMesh) {
        let axis = simd_normalize(to - from)
        let one = simd_normalize(simd_cross(axis, SIMD3<Float>(0, 0, 1)))
        let two = simd_cross(one, axis)
        let long: Float = simd_distance(from, to)
        let first = UInt32(mesh.points.count)
        for k in 0...sides {
            let a = Float(k) / Float(sides) * 2 * Float.pi
            let out: SIMD3<Float> = one * cos(a) + two * sin(a)
            let u = CGFloat(Float(k) / Float(sides))
            _ = mesh.point(from + out * radius, out, spot ?? CGPoint(x: u, y: CGFloat(from.y / 1.5)))
            _ = mesh.point(to + out * end, out, spot ?? CGPoint(x: u, y: CGFloat((from.y + long) / 1.5)))
        }
        for k in 0..<sides {
            let a = first + UInt32(k * 2)
            let b = a + 2
            mesh.triangle(b, a, a + 1)
            mesh.triangle(b, a + 1, b + 1)
        }
    }

    /// A cattail: a green stalk, a brown velvet head and the thin spike above it.
    private static func lakeCattail(at: SIMD3<Float>, tall: Float, thick: Float, _ dice: inout Dice, reed: inout LakeMesh, wood: inout LakeMesh) {
        let green = CGPoint(x: 0.5, y: 0.45)
        let neck = at + SIMD3<Float>(dice.next(-0.06, 0.06), tall, 0)
        let low = neck + SIMD3<Float>(0, 0.035, 0)
        let high = neck + SIMD3<Float>(0, 0.2, 0)
        let crown = neck + SIMD3<Float>(0, 0.235, 0)
        lakeLimb(from: at, to: neck, radius: thick * 0.3, end: thick * 0.25, sides: 4, spot: green, into: &reed)
        lakeLimb(from: neck, to: low, radius: thick * 0.3, end: thick, sides: 6, into: &wood)
        lakeLimb(from: low, to: high, radius: thick, end: thick, sides: 6, into: &wood)
        lakeLimb(from: high, to: crown, radius: thick, end: thick * 0.2, sides: 6, into: &wood)
        lakeLimb(from: crown, to: crown + SIMD3<Float>(0, 0.09, 0), radius: thick * 0.22, end: 0.002, sides: 3, spot: green, into: &reed)
    }

    // MARK: Lake edges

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
            let foot = CGPoint(x: 0.5, y: 0.97), mid = CGPoint(x: 0.5, y: 0.55), upper = CGPoint(x: 0.5, y: 0.25), top = CGPoint(x: 0.5, y: 0.03)
            let a = mesh.point(root - across * 0.7, out, foot), b = mesh.point(root + across * 0.7, out, foot)
            let c = mesh.point(one - across, out, mid), d = mesh.point(one + across, out, mid)
            let e = mesh.point(two - across * 0.65, out, upper), f = mesh.point(two + across * 0.65, out, upper)
            let g = mesh.point(tip, out, top)
            mesh.triangle(a, b, d)
            mesh.triangle(a, d, c)
            mesh.triangle(c, d, f)
            mesh.triangle(c, f, e)
            mesh.triangle(e, f, g)
        }
    }

    /// Reeds, cattails, mossy rocks and old posts to both sides. What could hide a character stays under half a metre.
    private static func lakeNear(_ dice: inout Dice, ball: LakeBall, leaves: inout [LakeMesh], wood: inout LakeMesh, rock: inout LakeMesh, reed: inout LakeMesh) {
        let level = LakeWorld.water - 0.04
        // Low tufts close by: x, z.
        let low: [SIMD2<Float>] = [SIMD2(-2.9, -4.5), SIMD2(-3.5, -8), SIMD2(3.2, -6), SIMD2(4, -10.5), SIMD2(-4.6, -12.5), SIMD2(3.1, -0.8), SIMD2(-3.3, 0.6), SIMD2(5.2, -3.5)]
        for spot in low {
            let root = SIMD3<Float>(spot.x, level, spot.y)
            lakeTuft(at: root, blades: 18, tall: 0.46, wide: 0.028, spread: 0.22, &dice, into: &reed)
        }
        // Tall clumps with cattails, further out: x, z, height.
        let clumps: [SIMD3<Float>] = [
            SIMD3<Float>(-4.3, -16, 1.5), SIMD3<Float>(-5.2, -17.5, 1.2), SIMD3<Float>(4.9, -19, 1.7), SIMD3<Float>(5.8, -17.6, 1.1),
            SIMD3<Float>(-7.6, -9, 1.4), SIMD3<Float>(7.8, -7, 1.3), SIMD3<Float>(-8.4, -3, 1.1), SIMD3<Float>(8.8, -12, 1.6),
            SIMD3<Float>(-6.6, -26, 1.3), SIMD3<Float>(7.4, -29, 1.4), SIMD3<Float>(-10, -18, 1.6), SIMD3<Float>(11, -22, 1.5)]
        for clump in clumps {
            let root = SIMD3<Float>(clump.x, level, clump.y), tall = clump.z
            lakeTuft(at: root, blades: 32, tall: tall, wide: 0.055, spread: 0.55, &dice, into: &reed)
            for _ in 0..<3 {
                let foot = root + SIMD3<Float>(dice.next(-0.4, 0.4), 0, dice.next(-0.2, 0.2))
                let high = tall * dice.next(0.75, 1.05)
                lakeCattail(at: foot, tall: high, thick: 0.035, &dice, reed: &reed, wood: &wood)
            }
        }
        // Rocks breaking the surface: x, z, size. Moss sits on top of each.
        let stones: [SIMD3<Float>] = [
            SIMD3<Float>(-3.9, -10, 0.42), SIMD3<Float>(-4.5, -10.6, 0.25), SIMD3<Float>(4.4, -13.5, 0.38),
            SIMD3<Float>(-2.8, -2.2, 0.2), SIMD3<Float>(7.2, -20, 0.9), SIMD3<Float>(-8.8, -23, 1.1)]
        for stone in stones {
            let size = stone.z
            let at = SIMD3<Float>(stone.x, LakeWorld.water + size * 0.08, stone.y)
            let round = SIMD3<Float>(size, size * 0.55, size * 0.8)
            lakeBlob(ball, at: at, size: round, crown: at, reach: round, uneven: 0.09, lift: 0, &dice, into: &rock)
            let moss = at + SIMD3<Float>(-size * 0.1, size * 0.36, 0)
            let cap = SIMD3<Float>(size * 0.68, size * 0.25, size * 0.55)
            lakeBlob(ball, at: moss, size: cap, crown: moss, reach: cap, uneven: 0.08, lift: 0.05, &dice, into: &leaves[1])
        }
        // Old mooring posts: x, z, height.
        let posts: [SIMD3<Float>] = [SIMD3<Float>(-3.6, -6.4, 0.45), SIMD3<Float>(-4, -7, 0.32), SIMD3<Float>(5.4, -15.5, 0.9), SIMD3<Float>(6, -16.4, 0.7)]
        for post in posts {
            let foot = SIMD3<Float>(post.x, level, post.y)
            let head = foot + SIMD3<Float>(0, post.z, 0)
            lakeLimb(from: foot, to: head, radius: 0.085, end: 0.075, sides: 8, into: &wood)
            lakeLimb(from: head, to: head + SIMD3<Float>(0, 0.015, 0), radius: 0.075, end: 0.002, sides: 8, into: &wood)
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
                let white = CGPoint(x: 0.25, y: 0.5)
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

    /// Leaves in clumps: light and shade in the colour, bumps and uneven shine. Dark at the foot of the picture.
    private static func lakeFoliage(_ base: SIMD3<Float>, seed: UInt64) -> SCNMaterial {
        let side = 256
        let material = textured(side: side, across: 1, along: 1, relief: 2.4, height: { x, y in
            let clump = noise(x, y, side: side, cells: 13, seed: seed)
            let leaf = noise(x, y, side: side, cells: 40, seed: seed &+ 1)
            return clump * 0.55 + leaf * 0.45
        }, color: { x, y, h in
            let s: Float = 1 - (Float(y) + 0.5) / Float(side)
            let fleck = noise(x, y, side: side, cells: 64, seed: seed &+ 2)
            let light: Float = (0.52 + s * 0.78) * (0.35 + h * 1.3) * (0.85 + fleck * 0.3)
            let warm: Float = max(0, h - 0.55) * 0.18
            return shown(base * light + SIMD3<Float>(warm, warm, 0))
        }, rough: { _, _, h in 0.95 - h * 0.35 })
        material.normal.intensity = 0.8
        return material
    }

    /// Furrowed bark.
    private static func lakeBark() -> SCNMaterial {
        let side = 128
        return textured(side: side, across: 2, along: 1, relief: 2.5, height: { x, y in
            let furrow = noise(x * 3, y, side: side, cells: 6, seed: 131)
            let crack: Float = min(1, abs(furrow - 0.5) * 4)
            let grain = noise(x, y, side: side, cells: 48, seed: 132)
            return crack * 0.75 + grain * 0.25
        }, color: { _, _, h in
            let tone: SIMD3<Float> = SIMD3<Float>(0.15, 0.105, 0.065) * (0.35 + h * 0.95)
            return shown(tone)
        }, rough: { _, _, _ in 0.9 })
    }

    /// Reed and grass blades: deep green at the foot, yellow-green at the tip.
    private static func lakeBlades(_ p: Palette) -> SCNMaterial {
        let side = 64
        let near = p.near
        let material = textured(side: side, across: 1, along: 1, relief: 0, height: { _, _ in 0 }, color: { _, y, _ in
            let s: Float = 1 - (Float(y) + 0.5) / Float(side)
            let blade = simd_mix(SIMD3<Float>(0.12, 0.2, 0.045), SIMD3<Float>(0.4, 0.43, 0.11), SIMD3<Float>(repeating: s))
            return shown(simd_mix(blade, near, SIMD3<Float>(repeating: 0.08)))
        }, rough: { _, _, _ in 0.75 })
        material.isDoubleSided = true
        return material
    }

    /// Petals: lily pink on the left half of the picture, meadow yellow on the right.
    private static func lakePetals() -> SCNMaterial {
        let side = 16
        let material = textured(side: side, across: 1, along: 1, relief: 0, height: { _, _ in 0 }, color: { x, _, _ in
            let pink = SIMD3<Float>(0.78, 0.64, 0.66), yellow = SIMD3<Float>(0.75, 0.55, 0.06)
            return shown(x < side / 2 ? pink : yellow)
        }, rough: { _, _, _ in 0.6 })
        material.isDoubleSided = true
        return material
    }
}
#endif
