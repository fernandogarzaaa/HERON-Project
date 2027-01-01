#if os(iOS)
import HeronAvatar
import HeronPlaces
import SceneKit
import UIKit

extension LakeScenery {
    // MARK: Forest pond

    /// A still pond in a clearing of an old forest: mossy banks with ferns and mushrooms, tall trunks that close into a wall, and a roof of leaves.
    static func forest(_ p: Palette) -> Built {
        var dice = Dice(41)
        let root = SCNNode()

        // Dark water, so the trunks stand in it upside down.
        let depth = simd_mix(p.colors[5], p.colors[6], SIMD3<Float>(repeating: 0.75))
        let dark = depth * SIMD3<Float>(0.2, 0.13, 0.1) + SIMD3<Float>(0.008, 0.006, 0.001)
        root.addChildNode(water(dark, mirror: 0.42))

        // One mesh for each surface, so hundreds of things cost only a few draws.
        var land = ForestMesh(), bark = ForestMesh(), foliage = ForestMesh(), greens = ForestMesh()
        var caps = ForestMesh(), stems = ForestMesh(), glow = ForestMesh()

        forestBanks(&land)
        forestTrees(&dice, bark: &bark, foliage: &foliage)
        forestConifers(&dice, bark: &bark, foliage: &foliage)
        forestUndergrowth(&dice, land: &land, foliage: &foliage, greens: &greens)
        forestLogs(bark: &bark, land: &land)
        forestMushrooms(&dice, lit: p.night || p.hour == "dusk", caps: &caps, stems: &stems, glow: &glow)
        forestShallows(&dice, greens: &greens)

        let fern = finish(simd_mix(SIMD3<Float>(0.12, 0.25, 0.055), p.near, SIMD3<Float>(repeating: 0.1)), rough: 0.72)
        fern.isDoubleSided = true
        let leaves = forestLeaves(p.near)
        leaves.isDoubleSided = true
        root.addChildNode(land.node(forestMoss(p.near)))
        root.addChildNode(bark.node(forestBark(p.near)))
        root.addChildNode(foliage.node(leaves))
        root.addChildNode(greens.node(fern))
        root.addChildNode(caps.node(finish(SIMD3<Float>(0.42, 0.035, 0.018), rough: 0.42)))
        root.addChildNode(stems.node(finish(SIMD3<Float>(0.62, 0.55, 0.4), rough: 0.8)))
        if !glow.points.isEmpty {
            let spark = SCNMaterial()
            spark.lightingModel = .constant
            spark.diffuse.contents = UIColor(red: 0.6, green: 0.88, blue: 0.64, alpha: 1)
            root.addChildNode(glow.node(spark))
        }

        settle(root)
        // Green-grey mist: trunk behind trunk fades, which is what makes the wood read as deep.
        let air = simd_mix(p.far, p.low, SIMD3<Float>(repeating: 0.3))
        let picture = sky(top: shown(p.top), low: shown(p.low), air: shown(air), night: p.night, clouds: 0)
        return Built(node: root, sky: picture, air: OfficeColor(rgb: air).platformColor, airFrom: 14, airTo: 150)
    }

    // MARK: Forest meshes

    /// Points and triangles of one surface. Counter-clockwise faces the viewer. Normals are worked out at the end.
    private struct ForestMesh {
        var points: [SIMD3<Float>] = []
        var uvs: [CGPoint] = []
        var indices: [UInt32] = []
        /// Pairs of points at the same place, which must share a normal.
        var seams: [(Int, Int)] = []

        mutating func triangle(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>) {
            let first = UInt32(points.count)
            points.append(contentsOf: [a, b, c])
            uvs.append(contentsOf: [CGPoint(x: 0, y: 0), CGPoint(x: 0.3, y: 0), CGPoint(x: 0.15, y: 0.3)])
            indices.append(contentsOf: [first, first + 1, first + 2])
        }

        /// A thin leaf, turned to face the sky.
        mutating func leaf(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>) {
            if simd_cross(b - a, c - a).y >= 0 {
                triangle(a, b, c)
            } else {
                triangle(a, c, b)
            }
        }

        /// A sheet of `cols` by `rows` cells going round. It faces the way "along u" crossed with "along v" points.
        mutating func round(_ cols: Int, _ rows: Int, repeatU: Float, repeatV: Float, point: (Float, Float) -> SIMD3<Float>) {
            let start = points.count, wide = cols + 1
            for j in 0...rows {
                for i in 0...cols {
                    let u = Float(i) / Float(cols), v = Float(j) / Float(rows)
                    points.append(point(u, v))
                    uvs.append(CGPoint(x: CGFloat(u * repeatU), y: CGFloat(v * repeatV)))
                }
            }
            for j in 0..<rows {
                for i in 0..<cols {
                    let a = UInt32(start + j * wide + i)
                    let b = a + 1, c = a + UInt32(wide)
                    let d = c + 1
                    indices.append(contentsOf: [a, b, c, b, d, c])
                }
            }
            for j in 0...rows { seams.append((start + j * wide, start + j * wide + cols)) }
        }

        /// A limb from one point to another, thinner at the far end. `flare` widens its foot, as a trunk does.
        mutating func limb(_ from: SIMD3<Float>, _ to: SIMD3<Float>, _ thick: Float, _ thin: Float, sides: Int, parts: Int, flare: Float = 0, closed: Bool = false) {
            let run = to - from
            let long = simd_length(run)
            let axis = run / long
            let other: SIMD3<Float> = abs(axis.z) < 0.9 ? SIMD3<Float>(0, 0, 1) : SIMD3<Float>(1, 0, 0)
            let first = simd_normalize(simd_cross(axis, other))
            let second = simd_cross(first, axis)
            round(sides, parts, repeatU: 2, repeatV: max(1, (long / 2).rounded())) { u, v in
                let angle = u * 2 * Float.pi
                // Rings sit closer together at the foot, where the shape changes.
                let t: Float = flare > 0 ? v * v : v
                let foot = max(0, 1 - t * long / 1.4)
                let r = thick + (thin - thick) * t + thick * flare * foot * foot
                let out = first * cos(angle) - second * sin(angle)
                return from + run * t + out * r
            }
            if closed {
                for k in 0..<sides {
                    let a = Float(k) / Float(sides) * 2 * Float.pi, b = Float(k + 1) / Float(sides) * 2 * Float.pi
                    let here = first * cos(a) - second * sin(a), there = first * cos(b) - second * sin(b)
                    triangle(to, to + here * thin, to + there * thin)
                    triangle(from, from + there * thick, from + here * thick)
                }
            }
        }

        /// A lumpy ball: a crown of leaves, a bush or a boulder, by its surface and size.
        mutating func blob(_ centre: SIMD3<Float>, _ size: SIMD3<Float>, cols: Int, rows: Int, uneven: Float, seed: Float, repeats: Float) {
            round(cols, rows, repeatU: repeats * 2, repeatV: repeats) { u, v in
                let turn = u * 2 * Float.pi, up = v * Float.pi
                let way = SIMD3<Float>(cos(turn) * sin(up), -cos(up), -sin(turn) * sin(up))
                // Waves over the direction, not over the sheet, so the two ends meet.
                let broad: Float = sin(way.x * 3.3 + seed) * sin(way.y * 2.9 + seed * 2)
                let fine: Float = sin(way.z * 5.7 + way.x * 4.3 + seed)
                let edge: Float = sin(way.y * 9.1 + way.z * 7.3 - way.x * 8.2 + seed)
                let swell: Float = 1 + uneven * (broad + 0.6 * fine + 0.45 * edge)
                return centre + way * size * swell
            }
        }

        /// Loose leaves round a ball, so its outline is not smooth.
        mutating func fringe(_ centre: SIMD3<Float>, _ size: SIMD3<Float>, count: Int, long: Float, _ dice: inout Dice) {
            for _ in 0..<count {
                let turn = dice.next(0, 6.28), high = dice.next(-0.85, 0.9)
                let flat = (1 - high * high).squareRoot()
                let way = SIMD3<Float>(cos(turn) * flat, high, sin(turn) * flat)
                let at = centre + way * size * dice.next(0.95, 1.18)
                let across = SIMD3<Float>(-sin(turn), dice.next(-0.5, 0.5), cos(turn)) * (long * 0.45)
                let tip = at + way * long + SIMD3<Float>(0, -long * 0.4, 0)
                leaf(at - across, at + across, tip)
            }
        }

        func node(_ material: SCNMaterial) -> SCNNode {
            var normals = [SIMD3<Float>](repeating: SIMD3<Float>(0, 0, 0), count: points.count)
            var i = 0
            while i + 2 < indices.count {
                let a = Int(indices[i]), b = Int(indices[i + 1]), c = Int(indices[i + 2])
                let face = simd_cross(points[b] - points[a], points[c] - points[a])
                normals[a] += face
                normals[b] += face
                normals[c] += face
                i += 3
            }
            for (a, b) in seams {
                let both = normals[a] + normals[b]
                normals[a] = both
                normals[b] = both
            }
            let vertices: [SCNVector3] = points.map { SCNVector3($0.x, $0.y, $0.z) }
            let upright: [SCNVector3] = normals.map { n -> SCNVector3 in
                let length = simd_length(n)
                let unit: SIMD3<Float> = length > 0 ? n / length : SIMD3<Float>(0, 1, 0)
                return SCNVector3(unit.x, unit.y, unit.z)
            }
            let sources = [SCNGeometrySource(vertices: vertices), SCNGeometrySource(normals: upright), SCNGeometrySource(textureCoordinates: uvs)]
            let shape = SCNGeometry(sources: sources, elements: [SCNGeometryElement(indices: indices, primitiveType: .triangles)])
            shape.materials = [material]
            return SCNNode(geometry: shape)
        }
    }

    // MARK: Forest ground

    /// Where the water ends behind the clearing.
    private static func forestFarShore(_ x: Float) -> Float {
        let broad: Float = 2.6 * sin(x * 0.17 + 0.6)
        let small: Float = 1.2 * sin(x * 0.53 + 1)
        return -22 + broad + small
    }

    /// How far to each side the water reaches.
    private static func forestSideShore(_ z: Float) -> Float {
        let broad: Float = 1.2 * sin(z * 0.31)
        let small: Float = 0.7 * sin(z * 0.9)
        return 11 + broad + small
    }

    /// Smooth noise at any point, one bump to a unit.
    private static func forestNoise(_ u: Float, _ v: Float, seed: UInt64) -> Float {
        noise(Int((u * 64).rounded()), Int((v * 64).rounded()), side: 65536, cells: 1024, seed: seed)
    }

    /// The height of the ground. Below the water inside the pond, then a short steep lip and a gentle rise.
    private static func forestHeight(_ x: Float, _ z: Float) -> Float {
        let inland = max(forestFarShore(x) - z, abs(x) - forestSideShore(z))
        let level = LakeWorld.water - 0.06
        if inland < 0 { return level + max(inland, -3) * 0.15 }
        let lip: Float = min(inland, 1.5) * 0.24
        let rise: Float = max(0, inland - 1.5) * 0.035
        let hummock: Float = (forestNoise(x * 0.3, z * 0.3, seed: 61) - 0.5) * 0.8 * min(1, inland / 2)
        let tussock: Float = (forestNoise(x * 1.1, z * 1.1, seed: 62) - 0.4) * 0.22 * min(1, inland)
        return level + min(lip + rise, 3.5) + hummock + tussock
    }

    private static func forestFoot(_ x: Float, _ z: Float) -> SIMD3<Float> {
        SIMD3<Float>(x, forestHeight(x, z), z)
    }

    /// One sheet of ground round the pond, finer where it is near.
    private static func forestBanks(_ land: inout ForestMesh) {
        let left: [Float] = [-60, -54, -48, -43, -38, -34]
        let middle: [Float] = Array(stride(from: Float(-30), through: 30, by: 1.5))
        let right: [Float] = [34, 38, 43, 48, 54, 60]
        let xs: [Float] = left + middle + right
        let front: [Float] = [24, 18]
        let near: [Float] = Array(stride(from: Float(12), through: -39, by: -1.5))
        let far: [Float] = Array(stride(from: Float(-45), through: -129, by: -6))
        let zs: [Float] = front + near + far

        let start = land.points.count, wide = xs.count
        var wet: [Bool] = []
        for z in zs {
            for x in xs {
                land.points.append(forestFoot(x, z))
                land.uvs.append(CGPoint(x: CGFloat(x * 0.25), y: CGFloat(z * 0.25)))
                let inland = max(forestFarShore(x) - z, abs(x) - forestSideShore(z))
                wet.append(inland < -1.6)
            }
        }
        for j in 0..<(zs.count - 1) {
            for i in 0..<(wide - 1) {
                let a = j * wide + i
                let b = a + 1, c = a + wide
                let d = c + 1
                // Open water needs no ground under it.
                if wet[a] && wet[b] && wet[c] && wet[d] { continue }
                let corners: [Int] = [a, b, c, b, d, c]
                for k in corners { land.indices.append(UInt32(start + k)) }
            }
        }
    }

    // MARK: Forest trees

    /// Four belts of old trunks, closer together the further back they stand, each with leaves high up.
    private static func forestTrees(_ dice: inout Dice, bark: inout ForestMesh, foliage: inout ForestMesh) {
        // The bank behind the pond.
        for i in 0..<16 {
            let x: Float = -25 + 50 * (Float(i) + dice.next(0.15, 0.85)) / 16
            let z = forestFarShore(x) - dice.next(1.8, 11)
            forestTree(x, z, belt: 0, &dice, bark: &bark, foliage: &foliage)
        }
        // Both sides.
        for i in 0..<14 {
            let side: Float = i % 2 == 0 ? -1 : 1
            let z: Float = -21 + Float(i / 2) * 4.4 + dice.next(-1.5, 1.5)
            let x = side * (forestSideShore(z) + dice.next(1.4, 9))
            forestTree(x, z, belt: 0, &dice, bark: &bark, foliage: &foliage)
        }
        for i in 0..<20 {
            let x: Float = -34 + 68 * (Float(i) + dice.next(0, 1)) / 20
            forestTree(x, dice.next(-66, -36), belt: 1, &dice, bark: &bark, foliage: &foliage)
        }
        for i in 0..<28 {
            let x: Float = -55 + 110 * (Float(i) + dice.next(0, 1)) / 28
            forestTree(x, dice.next(-120, -66), belt: 2, &dice, bark: &bark, foliage: &foliage)
        }

        // Boughs that hang into the top of the picture, at the corners and across the clearing.
        let boughs: [SIMD4<Float>] = [
            SIMD4<Float>(-10.5, 6.6, -17, 2.6), SIMD4<Float>(10.8, 7.2, -19, 2.9), SIMD4<Float>(-13, 7, -8, 3), SIMD4<Float>(13.5, 6.4, -10, 3),
            SIMD4<Float>(-6.5, 9.4, -30, 3.2), SIMD4<Float>(3.5, 10.6, -34, 3.6), SIMD4<Float>(12, 9, -31, 3.1), SIMD4<Float>(-16, 8.6, -29, 3.4),
        ]
        for bough in boughs {
            let at = SIMD3<Float>(bough.x, bough.y, bough.z)
            let size = SIMD3<Float>(bough.w, bough.w * 0.45, bough.w * 0.8)
            foliage.blob(at, size, cols: 10, rows: 6, uneven: 0.18, seed: dice.next(0, 6), repeats: 3)
            foliage.fringe(at, size, count: 60, long: 0.5, &dice)
        }
    }

    private static func forestTree(_ x: Float, _ z: Float, belt: Int, _ dice: inout Dice, bark: inout ForestMesh, foliage: inout ForestMesh) {
        // Crowns start higher further back, so they stay near the top of the picture.
        let lowest: Float = 5.4 + max(0, -z - 22) * 0.11
        let tall = max(lowest + 5, dice.next(12, 30))
        let thick = dice.next(0.24, 0.56)
        let foot = forestFoot(x, z) - SIMD3<Float>(0, 0.15, 0)
        let lean = SIMD3<Float>(dice.next(-0.7, 0.7), tall, dice.next(-0.5, 0.5))
        let top = foot + lean
        let sides = belt == 0 ? 9 : 6, parts = belt == 0 ? 6 : 3
        bark.limb(foot, top, thick, thick * 0.55, sides: sides, parts: parts, flare: belt == 2 ? 0 : 0.8)

        if belt == 0 {
            // Roots that reach out over the moss.
            let turn = dice.next(0, 6.28)
            for k in 0..<3 {
                let a = turn + Float(k) * 2.1 + dice.next(-0.4, 0.4)
                let out = thick * 1.4 + dice.next(0.5, 1.3)
                let end = forestFoot(x + cos(a) * out, z + sin(a) * out) - SIMD3<Float>(0, 0.04, 0)
                let start = foot + SIMD3<Float>(cos(a) * thick * 0.6, 0.6, sin(a) * thick * 0.6)
                bark.limb(start, end, thick * 0.38, 0.04, sides: 5, parts: 2)
            }
        }

        let crowns = belt == 2 ? 1 : 2
        for k in 0..<crowns {
            let high: Float = k == 0 ? lowest + dice.next(0.4, 3) : max(lowest + 4, tall - dice.next(0, 3))
            let share = min(1, high / tall)
            let at = foot + lean * share + SIMD3<Float>(dice.next(-1.8, 1.8), 0, dice.next(-1, 1))
            let r: Float = dice.next(2.1, 3.6) + Float(belt) * 1.1
            let size = SIMD3<Float>(r, r * dice.next(0.48, 0.68), r * 0.85)
            let cols = belt == 0 ? 10 : 8, rows = belt == 0 ? 6 : 5
            foliage.blob(at, size, cols: cols, rows: rows, uneven: 0.17, seed: dice.next(0, 6), repeats: 3)
            if belt == 0 { foliage.fringe(at, size, count: 24, long: 0.55, &dice) }
            // A branch carries it.
            if belt == 0 && k == 0 { bark.limb(foot + lean * (share * 0.8), at, thick * 0.3, 0.05, sides: 5, parts: 1) }
        }
    }

    /// A few dark firs among the broad trees: skirts of boughs with ragged edges.
    private static func forestConifers(_ dice: inout Dice, bark: inout ForestMesh, foliage: inout ForestMesh) {
        // x, z, height.
        let firs: [SIMD3<Float>] = [
            SIMD3<Float>(-14, -33, 11), SIMD3<Float>(8.5, -38, 13), SIMD3<Float>(19, -30, 10), SIMD3<Float>(-4, -55, 15), SIMD3<Float>(15, -58, 16),
            SIMD3<Float>(-23, -50, 14), SIMD3<Float>(2, -78, 18), SIMD3<Float>(-17, -82, 17), SIMD3<Float>(27, -72, 16), SIMD3<Float>(-36, -44, 12),
        ]
        for fir in firs {
            let foot = forestFoot(fir.x, fir.y)
            let tall = fir.z
            bark.limb(foot, foot + SIMD3<Float>(0, tall * 0.4, 0), tall * 0.022, tall * 0.014, sides: 6, parts: 3)
            let turn = dice.next(0, 6.28)
            for tier in 0..<5 {
                let f = Float(tier) / 5
                let base: Float = tall * (0.18 + 0.66 * f)
                let radius: Float = tall * 0.2 * (1 - f * 0.68)
                let apex = foot + SIMD3<Float>(0, min(tall, base + tall * 0.3), 0)
                let under = foot + SIMD3<Float>(0, base + tall * 0.05, 0)
                var ring: [SIMD3<Float>] = []
                for k in 0..<10 {
                    let a = turn + Float(tier) * 0.7 + Float(k) / 10 * 2 * Float.pi
                    let tip = k % 2 == 0
                    let r: Float = radius * (tip ? 1 : 0.65) * dice.next(0.85, 1.15)
                    let y: Float = tip ? base : base + tall * 0.025
                    ring.append(foot + SIMD3<Float>(cos(a) * r, y, sin(a) * r))
                }
                for k in 0..<10 {
                    let n = (k + 1) % 10
                    foliage.triangle(apex, ring[n], ring[k])
                    foliage.triangle(under, ring[k], ring[n])
                }
            }
        }
    }

    // MARK: Forest floor

    /// Bushes between the nearest trunks, mossy boulders, and ferns along the water.
    private static func forestUndergrowth(_ dice: inout Dice, land: inout ForestMesh, foliage: inout ForestMesh, greens: inout ForestMesh) {
        for i in 0..<36 {
            var x: Float = -26 + 52 * (Float(i) + dice.next(0, 1)) / 36
            var z = forestFarShore(x) - dice.next(3, 14)
            // Every third one grows on a side bank.
            if i % 3 == 0 {
                z = dice.next(-20, 8)
                x = (i % 2 == 0 ? -1 : 1) * (forestSideShore(z) + dice.next(2, 7))
            }
            let r = dice.next(0.5, 1.3)
            let size = SIMD3<Float>(r, r * 0.7, r * 0.85)
            let at = forestFoot(x, z) + SIMD3<Float>(0, r * 0.4, 0)
            foliage.blob(at, size, cols: 8, rows: 4, uneven: 0.2, seed: dice.next(0, 6), repeats: 2)
            foliage.fringe(at, size, count: 16, long: 0.24, &dice)
        }

        // x, z, size. Some sit half in the water.
        let boulders: [SIMD3<Float>] = [
            SIMD3<Float>(-10.6, -12, 0.9), SIMD3<Float>(-11.8, -13.2, 0.5), SIMD3<Float>(11.4, -6, 1), SIMD3<Float>(-10.9, 1, 0.6), SIMD3<Float>(12.2, 3, 0.8),
            SIMD3<Float>(10.3, -18, 0.7), SIMD3<Float>(-12.5, -20, 1.4), SIMD3<Float>(-7.6, -23.5, 1), SIMD3<Float>(-6.4, -24.6, 0.55), SIMD3<Float>(6.2, -22.5, 0.8),
            SIMD3<Float>(1.2, -24.8, 0.5), SIMD3<Float>(15, -26, 1.6), SIMD3<Float>(-18, -27, 1.2), SIMD3<Float>(9.5, -29, 0.9), SIMD3<Float>(-1.8, -30, 1.1),
            SIMD3<Float>(13, -14, 1.3), SIMD3<Float>(-14, -5, 1.1), SIMD3<Float>(20, -34, 1.8),
        ]
        for one in boulders {
            let size = SIMD3<Float>(one.z * dice.next(0.95, 1.3), one.z * dice.next(0.55, 0.8), one.z * dice.next(0.8, 1.05))
            let at = forestFoot(one.x, one.y) + SIMD3<Float>(0, one.z * 0.2, 0)
            land.blob(at, size, cols: 10, rows: 6, uneven: 0.13, seed: dice.next(0, 6), repeats: 1)
        }

        for i in 0..<70 {
            var x: Float = -20 + 40 * (Float(i) + dice.next(0, 1)) / 70
            var z = forestFarShore(x) - dice.next(0.3, 5)
            if i % 5 < 2 {
                z = dice.next(-20, 9)
                x = (i % 2 == 0 ? -1 : 1) * (forestSideShore(z) + dice.next(0.3, 3.5))
            }
            forestFern(forestFoot(x, z), long: dice.next(0.55, 1.15), &dice, greens: &greens)
        }
    }

    /// A low fan of six leaves, each a rib that rises and hangs, with leaflets to both sides.
    private static func forestFern(_ at: SIMD3<Float>, long: Float, _ dice: inout Dice, greens: inout ForestMesh) {
        let turn = dice.next(0, 6.28)
        for k in 0..<6 {
            let angle = turn + Float(k) / 6 * 2 * Float.pi + dice.next(-0.3, 0.3)
            let reach = long * dice.next(0.75, 1.15), lift = dice.next(0.85, 1.25)
            let out = SIMD3<Float>(cos(angle), 0, sin(angle))
            let across = SIMD3<Float>(-out.z, 0, out.x)
            func rib(_ t: Float) -> SIMD3<Float> {
                let y: Float = reach * (lift * t - 0.75 * t * t)
                return at + out * (reach * t) + SIMD3<Float>(0, y, 0)
            }
            for i in 1...5 {
                let t = Float(i) / 6
                let wide: Float = reach * 0.22 * (1 - t * 0.7)
                let a = rib(t - 0.1), b = rib(t + 0.1)
                let swept = rib(t) + out * (wide * 0.5) - SIMD3<Float>(0, wide * 0.25, 0)
                greens.leaf(a, b, swept + across * wide)
                greens.leaf(a, b, swept - across * wide)
            }
            greens.leaf(rib(0.9) + across * (reach * 0.03), rib(0.9) - across * (reach * 0.03), rib(1.08))
        }
    }

    /// Fallen trunks with moss on them. Two reach into the water at the sides.
    private static func forestLogs(bark: inout ForestMesh, land: inout ForestMesh) {
        let level = LakeWorld.water
        let logs: [(SIMD3<Float>, SIMD3<Float>, Float)] = [
            (forestFoot(14, -17) + SIMD3<Float>(0, 0.3, 0), SIMD3<Float>(7.8, level + 0.06, -13.4), 0.34),
            (forestFoot(-15, -11) + SIMD3<Float>(0, 0.25, 0), SIMD3<Float>(-9.2, level - 0.02, -15.5), 0.26),
            (forestFoot(-10, -27) + SIMD3<Float>(0, 0.35, 0), forestFoot(-3.5, -25.5) + SIMD3<Float>(0, 0.3, 0), 0.42),
            (forestFoot(5, -30) + SIMD3<Float>(0, 0.4, 0), forestFoot(11, -26) + SIMD3<Float>(0, 0.3, 0), 0.38),
        ]
        for (from, to, r) in logs {
            bark.limb(from, to, r, r * 0.78, sides: 10, parts: 4, closed: true)
            // Moss cushions along its back.
            for k in 1...3 {
                let t = Float(k) * 0.24
                let at = from + (to - from) * t + SIMD3<Float>(0, r * 0.75, 0)
                land.blob(at, SIMD3<Float>(r * 1.1, r * 0.42, r * 0.9), cols: 7, rows: 4, uneven: 0.18, seed: Float(k), repeats: 1)
            }
        }
    }

    // MARK: Forest mushrooms

    /// Small clusters near the water, and a few as tall as a child further back, which this place is known by.
    private static func forestMushrooms(_ dice: inout Dice, lit: Bool, caps: inout ForestMesh, stems: inout ForestMesh, glow: inout ForestMesh) {
        // x, z of each cluster.
        let clusters: [SIMD2<Float>] = [
            SIMD2<Float>(-10.9, -9), SIMD2<Float>(11, -11.5), SIMD2<Float>(-8.5, -24), SIMD2<Float>(-4, -23.5), SIMD2<Float>(0.4, -25),
            SIMD2<Float>(4.2, -23), SIMD2<Float>(8.4, -22.8), SIMD2<Float>(-12, -2), SIMD2<Float>(12, -2), SIMD2<Float>(-13, -23),
        ]
        for spot in clusters {
            // Moved up the bank until the ground is dry.
            var at = spot
            let inland = max(forestFarShore(at.x) - at.y, abs(at.x) - forestSideShore(at.y))
            if inland < 0.6 {
                if abs(at.x) > 9 {
                    at.x += (at.x < 0 ? -1 : 1) * (0.6 - inland)
                } else {
                    at.y -= 0.6 - inland
                }
            }
            for _ in 0..<4 {
                let x = at.x + dice.next(-0.5, 0.5), z = at.y + dice.next(-0.4, 0.4)
                forestMushroom(forestFoot(x, z), tall: dice.next(0.16, 0.4), cols: 8, rows: 3, &dice, caps: &caps, stems: &stems)
            }
        }

        // x, z, height.
        let giants: [SIMD3<Float>] = [
            SIMD3<Float>(-5.6, -25.5, 0.95), SIMD3<Float>(-4.6, -26.4, 0.6), SIMD3<Float>(2.8, -27, 1), SIMD3<Float>(3.9, -26, 0.55),
            SIMD3<Float>(7.6, -27.5, 0.8), SIMD3<Float>(-12, -25, 0.85), SIMD3<Float>(13, -21, 0.7),
        ]
        for (i, one) in giants.enumerated() {
            let z = min(one.y, forestFarShore(one.x) - 1.2)
            let foot = forestFoot(one.x, z)
            let tall = one.z
            forestMushroom(foot, tall: tall, cols: 14, rows: 5, &dice, caps: &caps, stems: &stems)
            // Pale flecks on the cap.
            for k in 0..<9 {
                let a = Float(k) * 2.4, v: Float = 0.18 + 0.07 * Float(k)
                let wide: Float = tall * 0.46 * cos(v * Float.pi / 2)
                let high: Float = tall * (0.72 + 0.34 * sin(v * Float.pi / 2)) + 0.012
                let middle = foot + SIMD3<Float>(cos(a) * (wide + 0.008), high, sin(a) * (wide + 0.008))
                let along = SIMD3<Float>(-sin(a), 0, cos(a))
                let down = SIMD3<Float>(cos(a) * 0.8, -0.6, sin(a) * 0.8)
                let s: Float = tall * dice.next(0.028, 0.05)
                stems.leaf(middle + along * s, middle - down * s, middle - along * s)
                stems.leaf(middle - along * s, middle + down * s, middle + along * s)
            }
            if lit && i < 5 {
                for k in 0..<2 {
                    let a: Float = 0.7 + Float(k) * 1.5
                    let at = foot + SIMD3<Float>(cos(a) * tall * 0.3, tall * dice.next(0.55, 0.68), sin(a) * tall * 0.3)
                    glow.blob(at, SIMD3<Float>(repeating: 0.022), cols: 5, rows: 3, uneven: 0, seed: 0, repeats: 1)
                }
            }
        }
    }

    /// A pale stem that leans a little, a domed red cap and its underside.
    private static func forestMushroom(_ foot: SIMD3<Float>, tall: Float, cols: Int, rows: Int, _ dice: inout Dice, caps: inout ForestMesh, stems: inout ForestMesh) {
        let neck = foot + SIMD3<Float>(0, tall * 0.75, 0)
        let start = foot + SIMD3<Float>(dice.next(-0.08, 0.08) * tall, -0.05, dice.next(-0.08, 0.08) * tall)
        stems.limb(start, neck, tall * 0.12, tall * 0.08, sides: 6, parts: 2)
        let wide = tall * 0.46, dome = tall * 0.34
        let rim = foot + SIMD3<Float>(0, tall * 0.72, 0)
        caps.round(cols, rows, repeatU: 1, repeatV: 1) { u, v in
            let a = u * 2 * Float.pi, up = v * Float.pi / 2
            return rim + SIMD3<Float>(cos(a) * wide * cos(up), dome * sin(up), -sin(a) * wide * cos(up))
        }
        let under = rim + SIMD3<Float>(0, dome * 0.25, 0)
        for k in 0..<cols {
            let a = Float(k) / Float(cols) * 2 * Float.pi, b = Float(k + 1) / Float(cols) * 2 * Float.pi
            let here = rim + SIMD3<Float>(cos(a), 0, -sin(a)) * wide
            let there = rim + SIMD3<Float>(cos(b), 0, -sin(b)) * wide
            stems.triangle(under, there, here)
        }
    }

    // MARK: Forest water's edge

    /// Lily pads and reeds, at the sides and along the far bank. All are low, and none is where a character stands.
    private static func forestShallows(_ dice: inout Dice, greens: inout ForestMesh) {
        let level = LakeWorld.water + 0.008
        for i in 0..<48 {
            var x = dice.next(-9, 9)
            var z = forestFarShore(x) + dice.next(0.4, 3)
            if i % 2 == 0 {
                z = dice.next(-17, 4)
                x = (i % 4 == 0 ? -1 : 1) * dice.next(5.6, forestSideShore(z) - 0.4)
            }
            let middle = SIMD3<Float>(x, level, z)
            let r = dice.next(0.11, 0.27), turn = dice.next(0, 6.28)
            // A round leaf with one notch.
            for k in 0..<9 {
                let a = turn + Float(k) / 10 * 2 * Float.pi, b = turn + Float(k + 1) / 10 * 2 * Float.pi
                let here = middle + SIMD3<Float>(cos(a), 0, sin(a)) * r
                let there = middle + SIMD3<Float>(cos(b), 0, sin(b)) * r
                greens.leaf(middle, here, there)
            }
        }

        for i in 0..<36 {
            var x: Float = -13 + 26 * (Float(i) + dice.next(0, 1)) / 36
            var z = forestFarShore(x) + dice.next(-0.2, 0.6)
            if i % 3 == 0 {
                z = dice.next(-19, 2)
                x = (i % 2 == 0 ? -1 : 1) * (forestSideShore(z) - dice.next(0, 0.9))
            }
            for _ in 0..<6 {
                let base = SIMD3<Float>(x + dice.next(-0.2, 0.2), LakeWorld.water - 0.03, z + dice.next(-0.2, 0.2))
                let tip = base + SIMD3<Float>(dice.next(-0.12, 0.12), dice.next(0.22, 0.45), dice.next(-0.1, 0.1))
                greens.triangle(base - SIMD3<Float>(0.016, 0, 0), base + SIMD3<Float>(0.016, 0, 0), tip)
            }
        }
    }

    // MARK: Forest surfaces

    /// Moss in yellow-green cushions, brown leaf litter between them, and dark roots through both. Four metres to a picture.
    private static func forestMoss(_ tint: SIMD3<Float>) -> SCNMaterial {
        let side = 512
        let moss = shown(simd_mix(SIMD3<Float>(0.15, 0.25, 0.045), tint, SIMD3<Float>(repeating: 0.12)))
        let deep = shown(SIMD3<Float>(0.06, 0.12, 0.025))
        let litter = shown(SIMD3<Float>(0.17, 0.1, 0.045))
        let wood = shown(SIMD3<Float>(0.07, 0.045, 0.028))
        return textured(side: side, across: 1, along: 1, relief: 2.2, height: { x, y in
            let cushion: Float = noise(x, y, side: side, cells: 11, seed: 71)
            let tuft: Float = noise(x, y, side: side, cells: 40, seed: 72)
            let grain: Float = noise(x, y, side: side, cells: 128, seed: 73)
            return cushion * 0.55 + tuft * 0.3 + grain * 0.15
        }, color: { x, y, h in
            let green = simd_mix(deep, moss, SIMD3<Float>(repeating: min(1, h * 1.5)))
            let bare: Float = noise(x, y, side: side, cells: 6, seed: 74) + (noise(x, y, side: side, cells: 64, seed: 75) - 0.5) * 0.5
            let mix: Float = min(1, max(0, (bare - 0.55) * 6))
            let leaf: Float = 0.7 + 0.6 * noise(x, y, side: side, cells: 90, seed: 76)
            var c = simd_mix(green, litter * leaf, SIMD3<Float>(repeating: mix))
            if abs(noise(x, y, side: side, cells: 7, seed: 77) - 0.5) < 0.018 { c = wood }
            return c
        }, rough: { _, _, h in 0.97 - 0.1 * h })
    }

    /// Furrowed bark that runs up the trunk, with moss in patches.
    private static func forestBark(_ tint: SIMD3<Float>) -> SCNMaterial {
        let side = 256
        let wood = shown(simd_mix(SIMD3<Float>(0.17, 0.125, 0.085), tint, SIMD3<Float>(repeating: 0.1)))
        let moss = shown(SIMD3<Float>(0.11, 0.18, 0.045))
        return textured(side: side, across: 1, along: 1, relief: 3, height: { x, y in
            let furrow: Float = noise(x * 4, y, side: side, cells: 5, seed: 81)
            let crack: Float = min(1, abs(furrow - 0.5) * 4)
            let grain: Float = noise(x * 2, y, side: side, cells: 40, seed: 82)
            return crack * 0.75 + grain * 0.25
        }, color: { x, y, h in
            let shade: Float = 0.55 + 0.65 * h
            let patch: Float = noise(x, y, side: side, cells: 5, seed: 83)
            let cover: Float = min(1, max(0, (patch - 0.62) * 5))
            return simd_mix(wood * shade, moss * shade, SIMD3<Float>(repeating: cover))
        }, rough: { _, _, h in 0.96 - 0.1 * h })
    }

    /// Many small leaves, some catching the light and some in the shade of others.
    private static func forestLeaves(_ tint: SIMD3<Float>) -> SCNMaterial {
        let side = 256
        let shade = shown(simd_mix(SIMD3<Float>(0.055, 0.11, 0.035), tint, SIMD3<Float>(repeating: 0.12)))
        let sunny = shown(simd_mix(SIMD3<Float>(0.17, 0.28, 0.07), tint, SIMD3<Float>(repeating: 0.12)))
        return textured(side: side, across: 1, along: 1, relief: 3, height: { x, y in
            let bunch: Float = noise(x, y, side: side, cells: 8, seed: 91)
            let leaf: Float = noise(x, y, side: side, cells: 32, seed: 92)
            return bunch * 0.4 + leaf * 0.6
        }, color: { _, _, h in
            let lit: Float = min(1, max(0, (h - 0.25) * 2))
            return simd_mix(shade, sunny, SIMD3<Float>(repeating: lit))
        }, rough: { _, _, _ in 0.85 })
    }
}
#endif
