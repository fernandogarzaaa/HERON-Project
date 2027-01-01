import CoreGraphics
import Foundation
import SceneKit
import simd

extension PlaceScenery {
    // MARK: Forest clearing

    /// A clearing in an old wood with a still pool in the middle, where the characters stand: a floor of soil, leaf litter and
    /// moss, roots, stones, ferns, fallen wood, broad trees, spruces and birches, and rows of trunks going back into blue haze.
    static func forest(_ p: Palette) -> Built {
        var dice = Dice(41)
        let root = SCNNode()

        // Dark peaty water, so the trunks stand in it upside down.
        let depth = simd_mix(p.colors[5], p.colors[6], SIMD3<Float>(repeating: 0.75))
        let dark = depth * SIMD3<Float>(0.2, 0.13, 0.1) + SIMD3<Float>(0.008, 0.006, 0.001)
        root.addChildNode(water(dark, mirror: 0.42))

        // One mesh to a surface, so thousands of small things cost only a few draws.
        var wood = ForestSet()
        // The trees are placed first, so the ground can be darkened where they stand.
        let trees = forestPlan(&dice)
        forestGround(trees, &wood)
        forestNearTrees(trees, &dice, &wood)
        forestFarTrees(&dice, &wood)
        forestStones(&dice, &wood)
        forestFallen(&dice, &wood)
        forestPlants(&dice, &wood)
        forestLitter(&dice, &wood)
        forestMushrooms(&dice, lit: p.night || p.hour == "dusk", &wood)
        forestShallows(&dice, &wood)

        // Every colour comes down with the hour's light, so nothing stays bright at night.
        let luminance: Float = simd_dot(p.low, SIMD3<Float>(0.21, 0.72, 0.07))
        let light: Float = 0.42 + 0.58 * min(1, luminance / 0.75)
        func tone(_ colour: SIMD3<Float>, _ other: SIMD3<Float>, _ share: Float) -> SIMD3<Float> {
            simd_mix(colour, other, SIMD3<Float>(repeating: share)) * light
        }
        func leafy(_ colour: SIMD3<Float>, rough: Float) -> SCNMaterial {
            let material = finish(colour, rough: rough)
            material.isDoubleSided = true
            return material
        }

        let bark = forestBark(tone(SIMD3<Float>(0.17, 0.125, 0.085), p.near, 0.08), moss: tone(SIMD3<Float>(0.1, 0.16, 0.035), p.near, 0.1))
        let moss = forestMoss(tone(SIMD3<Float>(0.13, 0.22, 0.035), p.near, 0.1), deep: tone(SIMD3<Float>(0.035, 0.075, 0.015), p.near, 0.1))
        let stone = forestRock(tone(SIMD3<Float>(0.2, 0.19, 0.165), p.far, 0.12), lichen: tone(SIMD3<Float>(0.33, 0.37, 0.25), p.far, 0.15))
        let pale = forestRock(tone(SIMD3<Float>(0.6, 0.58, 0.5), p.low, 0.1), lichen: tone(SIMD3<Float>(0.3, 0.3, 0.24), p.far, 0.2))
        let heart = forestEndGrain(tone(SIMD3<Float>(0.4, 0.25, 0.12), p.near, 0.06))
        let ground = forestSoil(soil: tone(SIMD3<Float>(0.085, 0.052, 0.03), p.ground, 0.06),
                                moss: tone(SIMD3<Float>(0.105, 0.175, 0.035), p.near, 0.12),
                                leaf: tone(SIMD3<Float>(0.24, 0.13, 0.048), p.near, 0.05))

        // A picture of everything, the material it wears, and whether it throws the sun's shadow.
        let parts: [(ForestMesh, SCNMaterial, Bool)] = [
            (wood.land, ground, false),
            (wood.bark, bark, true),
            (wood.shade, bark, false),
            (wood.moss, moss, true),
            (wood.rock, stone, true),
            (wood.birch, pale, true),
            (wood.heart, heart, true),
            (wood.crown, leafy(tone(SIMD3<Float>(0.105, 0.19, 0.042), p.near, 0.14), rough: 0.7), false),
            (wood.needle, leafy(tone(SIMD3<Float>(0.045, 0.105, 0.045), p.near, 0.14), rough: 0.78), false),
            (wood.fern, leafy(tone(SIMD3<Float>(0.13, 0.25, 0.045), p.near, 0.08), rough: 0.66), true),
            (wood.litter, leafy(tone(SIMD3<Float>(0.3, 0.165, 0.055), p.near, 0.05), rough: 0.62), false),
            (wood.caps, finish(tone(SIMD3<Float>(0.42, 0.045, 0.02), p.near, 0.03), rough: 0.36), true),
            (wood.stems, leafy(tone(SIMD3<Float>(0.6, 0.53, 0.38), p.low, 0.08), rough: 0.78), true),
            // The distance takes the place's own far colour, paler row by row.
            (wood.mid, finish(tone(SIMD3<Float>(0.11, 0.095, 0.075), p.far, 0.3), rough: 0.95), false),
            (wood.away, finish(tone(SIMD3<Float>(0.1, 0.1, 0.09), p.far, 0.65), rough: 1), false),
            (wood.midLeaf, leafy(tone(SIMD3<Float>(0.07, 0.15, 0.06), p.far, 0.35), rough: 0.9), false),
            (wood.awayLeaf, leafy(tone(SIMD3<Float>(0.08, 0.15, 0.1), p.far, 0.65), rough: 1), false),
        ]
        var throwers: [SCNNode] = []
        for (mesh, material, casts) in parts where !mesh.points.isEmpty {
            let node = mesh.node(material)
            if casts { throwers.append(node) }
            root.addChildNode(node)
        }
        if !wood.glow.points.isEmpty {
            let spark = SCNMaterial()
            spark.lightingModel = .constant
            spark.diffuse.contents = platformSRGB(0.6, 0.88, 0.64)
            spark.emission.contents = platformSRGB(0.6, 0.88, 0.64)
            root.addChildNode(wood.glow.node(spark))
        }

        settle(root)
        // Only low things and the trunks away from the sun's side throw shadows, so the clearing stays open to the sun.
        if forestThrowsShadows {
            for node in throwers { node.castsShadow = true }
        }
        // A bluish haze: trunk behind trunk fades, which is what makes the wood read as deep.
        let haze = simd_mix(p.far, p.low, SIMD3<Float>(repeating: 0.35))
        let air = simd_mix(haze, p.top, SIMD3<Float>(repeating: 0.3))
        let picture = sky(top: shown(p.top), low: shown(p.low), air: shown(air), night: p.night, clouds: p.night ? 0 : 3)
        return Built(node: root, sky: picture, air: OfficeColor(rgb: air).platformColor, airFrom: 17, airTo: 135)
    }

    /// One switch for the place's own shadows.
    private static let forestThrowsShadows = true

    // MARK: Forest meshes

    /// Points and triangles of one surface, each point with a shade that multiplies the material. Normals are worked out at the end.
    private struct ForestMesh {
        var points: [SIMD3<Float>] = []
        var uvs: [CGPoint] = []
        var shades: [SIMD3<Float>] = []
        var indices: [UInt32] = []
        /// Pairs of points at the same place, which must share a normal.
        var seams: [(Int, Int)] = []
        /// The shade of the points added next.
        var tint = SIMD3<Float>(1, 1, 1)

        mutating func point(_ at: SIMD3<Float>, _ u: Float, _ v: Float, _ shade: SIMD3<Float>) {
            points.append(at)
            uvs.append(CGPoint(x: CGFloat(u), y: CGFloat(v)))
            shades.append(shade)
        }

        /// A thin flat triangle, turned towards `facing`.
        mutating func blade(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>, facing: SIMD3<Float> = SIMD3<Float>(0, 1, 0)) {
            let first = UInt32(points.count)
            point(a, 0, 0, tint)
            point(b, 0.2, 0, tint)
            point(c, 0.1, 0.2, tint)
            if simd_dot(simd_cross(b - a, c - a), facing) >= 0 {
                indices.append(contentsOf: [first, first + 1, first + 2])
            } else {
                indices.append(contentsOf: [first, first + 2, first + 1])
            }
        }

        /// A pointed leaf from its stalk to its tip, `half` of its width to each side.
        mutating func leaf(_ base: SIMD3<Float>, _ tip: SIMD3<Float>, _ half: SIMD3<Float>, facing: SIMD3<Float> = SIMD3<Float>(0, 1, 0)) {
            let first = UInt32(points.count)
            let middle = base + (tip - base) * 0.42
            point(base, 0, 0, tint)
            point(middle + half, 0.1, 0.1, tint)
            point(tip, 0.2, 0, tint)
            point(middle - half, 0.1, -0.1, tint)
            if simd_dot(simd_cross(middle + half - base, tip - base), facing) >= 0 {
                indices.append(contentsOf: [first, first + 1, first + 2, first, first + 2, first + 3])
            } else {
                indices.append(contentsOf: [first, first + 2, first + 1, first, first + 3, first + 2])
            }
        }

        /// A sheet of `cols` by `rows` cells going round. `shade` gives the shade at a place on the sheet.
        mutating func round(_ cols: Int, _ rows: Int, repeatU: Float, repeatV: Float, shade: (Float, Float) -> SIMD3<Float>, at: (Float, Float) -> SIMD3<Float>) {
            let start = points.count, wide = cols + 1
            for j in 0...rows {
                for i in 0...cols {
                    let u = Float(i) / Float(cols), v = Float(j) / Float(rows)
                    point(at(u, v), u * repeatU, v * repeatV, shade(u, v))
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

        /// A trunk, limb or log: it bends by `bend` half way, tapers, and spreads into `flare` with buttresses at its foot.
        /// `foot` darkens the first half metre, where soil and damp climb it.
        mutating func limb(_ from: SIMD3<Float>, _ to: SIMD3<Float>, _ thick: Float, _ thin: Float, sides: Int, parts: Int,
                           flare: Float = 0, bend: SIMD3<Float> = SIMD3<Float>(0, 0, 0), foot: Float = 0, uneven: Float = 0.06) {
            let run = to - from
            let long = simd_length(run)
            if long < 0.001 { return }
            let axis = run / long
            let other: SIMD3<Float> = abs(axis.z) < 0.9 ? SIMD3<Float>(0, 0, 1) : SIMD3<Float>(1, 0, 0)
            let first = simd_normalize(simd_cross(axis, other))
            let second = simd_cross(first, axis)
            let base = tint
            let turn: Float = from.x * 2.3 + from.z * 1.7
            let around: Float = max(1, (thick * 6.28 / 0.9).rounded())
            // Rings sit closer together at the foot, where the shape changes.
            func along(_ v: Float) -> Float { flare > 0 ? v * v * 0.6 + v * 0.4 : v }
            let start = points.count
            let tiles: Float = max(1, long / 1.5)
            round(sides, parts, repeatU: around, repeatV: tiles, shade: { _, v in
                let high: Float = along(v) * long
                let dirt: Float = foot * max(0, 1 - high / 0.7)
                return base * (1 - dirt)
            }, at: { u, v in
                let angle = u * 2 * Float.pi
                let t = along(v)
                let near: Float = max(0, 1 - t * long / 1.3)
                let lobe: Float = max(0, cos(angle * 4 + turn))
                let spread: Float = thick * flare * near * near * (0.45 + 1.1 * lobe * lobe)
                let rough: Float = 1 + uneven * (sin(angle * 5 + t * long * 1.9 + turn) + 0.6 * sin(angle * 3 - t * long * 4.1))
                let r: Float = (thick + (thin - thick) * t) * rough + spread
                let out = first * cos(angle) - second * sin(angle)
                let curve = bend * sin(t * Float.pi)
                return from + run * t + curve + out * r
            })
            // The picture follows the true height, not the ring number, so bark is not squashed at the foot.
            for k in start..<points.count {
                let ring = (k - start) / (sides + 1)
                uvs[k].y = CGFloat(along(Float(ring) / Float(parts)) * tiles)
            }
        }

        /// A lumpy ball: a boulder or a cushion. Its top takes `top` as a shade and its underside darkens into the ground.
        mutating func lump(_ centre: SIMD3<Float>, _ size: SIMD3<Float>, cols: Int, rows: Int, uneven: Float, seed: Float,
                           top: SIMD3<Float>, under: Float) {
            let base = tint
            func way(_ u: Float, _ v: Float) -> SIMD3<Float> {
                let turn = u * 2 * Float.pi, up = v * Float.pi
                return SIMD3<Float>(cos(turn) * sin(up), -cos(up), -sin(turn) * sin(up))
            }
            round(cols, rows, repeatU: max(1, (size.x * 5).rounded()), repeatV: max(1, (size.x * 2.5).rounded()), shade: { u, v in
                let w = way(u, v)
                let cover: Float = min(1, max(0, (w.y - 0.35 + 0.25 * sin(w.x * 5 + seed) * sin(w.z * 4 + seed)) * 2.5))
                let earth: Float = under * min(1, max(0, 0.35 - w.y))
                return simd_mix(base, base * top, SIMD3<Float>(repeating: cover)) * (1 - earth)
            }, at: { u, v in
                let w = way(u, v)
                let broad: Float = sin(w.x * 3.3 + seed) * sin(w.y * 2.9 + seed * 2)
                let fine: Float = sin(w.z * 5.7 + w.x * 4.3 + seed)
                let edge: Float = sin(w.y * 9.1 + w.z * 7.3 - w.x * 8.2 + seed)
                let swell: Float = 1 + uneven * (broad + 0.6 * fine + 0.4 * edge)
                // Flattened faces give a stone its planes.
                let face: Float = min(swell, 1 + uneven * 0.5)
                return centre + w * size * face
            })
        }

        /// A loose mass of leaves with gaps between them, darker inside and below, lighter on top.
        mutating func sprig(_ centre: SIMD3<Float>, _ size: SIMD3<Float>, count: Int, long: Float, _ dice: inout Dice) {
            let base = tint
            for _ in 0..<count {
                let turn = dice.next(0, 6.28), high = dice.next(-1, 1)
                let flat = max(0, 1 - high * high).squareRoot()
                let way = SIMD3<Float>(cos(turn) * flat, high, sin(turn) * flat)
                let out = dice.next(0.35, 1.05)
                let at = centre + way * size * out
                let point = simd_normalize(SIMD3<Float>(way.x + dice.next(-0.6, 0.6), dice.next(-0.7, 0.3), way.z + dice.next(-0.6, 0.6)))
                let side = simd_normalize(simd_cross(point, SIMD3<Float>(dice.next(-0.5, 0.5), 1, dice.next(0.1, 0.9))))
                let lit: Float = 0.62 + 0.35 * out + 0.28 * high + dice.next(-0.12, 0.12)
                tint = base * SIMD3<Float>(lit * dice.next(0.9, 1.25), lit, lit * 0.9)
                let length = long * dice.next(0.7, 1.25)
                leaf(at, at + point * length, side * (length * 0.3), facing: SIMD3<Float>(0.2, 0.7, 0.7))
            }
            tint = base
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
            let vertices: [SCNVector3] = points.map { SCNVector3($0) }
            let upright: [SCNVector3] = normals.map { n -> SCNVector3 in
                let length = simd_length(n)
                let unit: SIMD3<Float> = length > 0 ? n / length : SIMD3<Float>(0, 1, 0)
                return SCNVector3(unit)
            }
            let colours = shades.withUnsafeBufferPointer { Data(buffer: $0) }
            let colour = SCNGeometrySource(data: colours, semantic: .color, vectorCount: shades.count, usesFloatComponents: true,
                                           componentsPerVector: 3, bytesPerComponent: MemoryLayout<Float>.size, dataOffset: 0,
                                           dataStride: MemoryLayout<SIMD3<Float>>.stride)
            let sources = [SCNGeometrySource(vertices: vertices), SCNGeometrySource(normals: upright), SCNGeometrySource(textureCoordinates: uvs), colour]
            let shape = SCNGeometry(sources: sources, elements: [SCNGeometryElement(indices: indices, primitiveType: .triangles)])
            shape.materials = [material]
            return SCNNode(geometry: shape)
        }
    }

    /// Every surface of the wood.
    private struct ForestSet {
        var land = ForestMesh()
        /// Bark that throws shadows, and bark that does not: twigs, and the trunks on the sun's side.
        var bark = ForestMesh(), shade = ForestMesh()
        var moss = ForestMesh(), rock = ForestMesh(), birch = ForestMesh(), heart = ForestMesh()
        var crown = ForestMesh(), needle = ForestMesh(), fern = ForestMesh(), litter = ForestMesh()
        var caps = ForestMesh(), stems = ForestMesh(), glow = ForestMesh()
        var mid = ForestMesh(), away = ForestMesh(), midLeaf = ForestMesh(), awayLeaf = ForestMesh()
    }

    // MARK: Forest ground

    /// Where the water ends behind the clearing.
    private static func forestFarShore(_ x: Float) -> Float {
        let broad: Float = 1.1 * sin(x * 0.31 + 0.6)
        let small: Float = 0.55 * sin(x * 0.93 + 1)
        return -16.2 + broad + small
    }

    /// How far to each side the water reaches.
    private static func forestSideShore(_ z: Float) -> Float {
        let broad: Float = 0.7 * sin(z * 0.41)
        let small: Float = 0.4 * sin(z * 1.27 + 2)
        return 6.3 + broad + small
    }

    /// How far a point is from the water's edge, on the dry side.
    private static func forestInland(_ x: Float, _ z: Float) -> Float {
        max(forestFarShore(x) - z, abs(x) - forestSideShore(z))
    }

    /// Smooth noise at any point, one bump to a unit.
    private static func forestNoise(_ u: Float, _ v: Float, seed: UInt64) -> Float {
        noise(Int((u * 64).rounded()), Int((v * 64).rounded()), side: 65536, cells: 1024, seed: seed)
    }

    /// The height of the ground. Below the water inside the pool, then a short lip, a gentle rise, hummocks and tussocks.
    private static func forestHeight(_ x: Float, _ z: Float) -> Float {
        let inland = forestInland(x, z)
        let level = PlaceScenery.waterLevel - 0.05
        if inland < 0 { return level + max(inland, -2) * 0.2 }
        let lip: Float = min(inland, 1.2) * 0.22
        let rise: Float = max(0, inland - 1.2) * 0.04
        let hummock: Float = (forestNoise(x * 0.42, z * 0.42, seed: 61) - 0.45) * 0.7 * min(1, inland / 1.5)
        let tussock: Float = (forestNoise(x * 1.3, z * 1.3, seed: 62) - 0.4) * 0.2 * min(1, inland * 1.5)
        return level + min(lip + rise, 3.2) + hummock + tussock
    }

    private static func forestFoot(_ x: Float, _ z: Float) -> SIMD3<Float> {
        SIMD3<Float>(x, forestHeight(x, z), z)
    }

    /// One sheet of ground round the pool, finer where it is near, shaded darker where it is wet and round the trees.
    private static func forestGround(_ trees: [ForestTree], _ set: inout ForestSet) {
        let left: [Float] = [-62, -52, -43, -35, -28, -22, -18, -15.5]
        let middle: [Float] = Array(stride(from: Float(-13.6), through: 13.6, by: 0.8))
        let right: [Float] = [15.5, 18, 22, 28, 35, 43, 52, 62]
        let xs: [Float] = left + middle + right
        let front: [Float] = [22, 17, 13]
        let near: [Float] = Array(stride(from: Float(10), through: -10.4, by: -1.2))
        let bank: [Float] = Array(stride(from: Float(-11.4), through: -25.4, by: -0.7))
        let behind: [Float] = [-26.5, -28, -30, -32.5, -35, -38, -42, -47, -53, -60, -69, -80, -95, -112, -130]
        let zs: [Float] = front + near + bank + behind

        let start = set.land.points.count, wide = xs.count
        var wet: [Bool] = []
        for z in zs {
            for x in xs {
                let inland = forestInland(x, z)
                wet.append(inland < -0.9)
                // Broad light and dark, and browner or greener, so the picture's repeat does not show.
                let broad: Float = forestNoise(x * 0.23, z * 0.23, seed: 63)
                let hue: Float = forestNoise(x * 0.5, z * 0.5, seed: 64)
                var shade = simd_mix(SIMD3<Float>(1.2, 0.98, 0.85), SIMD3<Float>(0.8, 1.08, 0.82), SIMD3<Float>(repeating: hue))
                shade *= 0.7 + 0.65 * broad
                // Wet black soil along the water.
                shade *= 0.45 + 0.55 * min(1, max(0, inland / 0.9))
                for tree in trees {
                    let d = simd_distance(SIMD2<Float>(x, z), SIMD2<Float>(tree.x, tree.z))
                    if d < tree.thick * 4 { shade *= 0.55 + 0.45 * d / (tree.thick * 4) }
                }
                set.land.point(forestFoot(x, z), x * 0.25, z * 0.25, shade)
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
                for k in corners { set.land.indices.append(UInt32(start + k)) }
            }
        }
    }

    // MARK: Forest trees

    private struct ForestTree {
        let x: Float, z: Float
        /// 0 a broad tree, 1 a spruce, 2 a birch.
        let kind: Int
        let thick: Float, tall: Float
    }

    /// Where the near trees stand: behind the pool and along both sides.
    private static func forestPlan(_ dice: inout Dice) -> [ForestTree] {
        var trees: [ForestTree] = []
        // x, how far behind the water's edge, kind, thickness, height.
        let back: [(Float, Float, Int, Float, Float)] = [
            (-14.5, 4, 0, 0.5, 17), (-11.2, 2.4, 1, 0.27, 11), (-9.4, 7, 2, 0.16, 12), (-7.4, 2.8, 0, 0.62, 19), (-5.2, 8.5, 1, 0.34, 14),
            (-3.6, 3.6, 2, 0.15, 11), (-1.9, 10, 0, 0.4, 18), (1.4, 12.5, 1, 0.3, 13), (3.5, 4.4, 0, 0.47, 18), (5.6, 2.2, 2, 0.18, 12),
            (6.8, 8, 1, 0.33, 15), (9.2, 3, 0, 0.66, 21), (11.8, 6.5, 1, 0.3, 12), (14.6, 2.6, 0, 0.36, 15), (-2.9, 14, 1, 0.24, 9),
        ]
        for one in back {
            let x = one.0 + dice.next(-0.4, 0.4)
            trees.append(ForestTree(x: x, z: forestFarShore(x) - one.1, kind: one.2, thick: one.3, tall: one.4))
        }
        // z, how far from the water's edge, kind, thickness. Left first, then right.
        let sides: [(Float, Float, Int, Float)] = [
            (-13.5, 1.9, 0, 0.55), (-8.6, 4.2, 1, 0.3), (-4.4, 2.2, 2, 0.17), (0.4, 3.4, 0, 0.6), (5.6, 2.6, 1, 0.34),
        ]
        for (i, one) in sides.enumerated() {
            for side in [Float(-1), Float(1)] {
                let z = one.0 + side * 1.1 + dice.next(-0.5, 0.5)
                let kind = side < 0 ? one.2 : [1, 0, 0, 2, 0][i]
                trees.append(ForestTree(x: side * (forestSideShore(z) + one.1), z: z, kind: kind, thick: one.3 * dice.next(0.85, 1.15), tall: dice.next(11, 19)))
            }
        }
        return trees
    }

    private static func forestNearTrees(_ trees: [ForestTree], _ dice: inout Dice, _ set: inout ForestSet) {
        for tree in trees {
            // A trunk right of the pool would lay its shadow across the clearing, so it throws none.
            let sunny = tree.x > 5 && tree.z > -15
            var trunk = sunny ? set.shade : set.bark
            let foot = forestFoot(tree.x, tree.z) - SIMD3<Float>(0, 0.18, 0)
            let lean = SIMD3<Float>(dice.next(-0.05, 0.05) * tree.tall, tree.tall, dice.next(-0.03, 0.03) * tree.tall)
            let top = foot + lean
            let bend = SIMD3<Float>(dice.next(-0.25, 0.25), 0, dice.next(-0.15, 0.15))
            func on(_ high: Float) -> SIMD3<Float> {
                let t = min(1, max(0, high / tree.tall))
                return foot + lean * t + bend * sin(t * Float.pi)
            }
            switch tree.kind {
            case 1:
                trunk.tint = SIMD3<Float>(1.12, 0.86, 0.72)
                trunk.limb(foot, top, tree.thick, 0.04, sides: 10, parts: 8, flare: 0.55, bend: bend * 0.3, foot: 0.5)
                forestSpruce(foot, tall: tree.tall, &dice, &set)
            case 2:
                set.birch.tint = SIMD3<Float>(1, 1, 1)
                let start = set.birch.points.count
                set.birch.limb(foot, top, tree.thick, tree.thick * 0.35, sides: 10, parts: 12, flare: 0.35, bend: bend, foot: 0.7, uneven: 0.03)
                // Dark scars across the pale bark.
                for k in start..<set.birch.points.count {
                    let at = set.birch.points[k]
                    let scar: Float = sin(at.y * 13 + sin(at.x * 21 + at.z * 17) * 2) * sin(at.y * 3.1 + tree.x)
                    if scar > 0.45 { set.birch.shades[k] *= 0.28 }
                }
                for k in 0..<4 {
                    let high: Float = 4.6 + Float(k) * 1.5 + dice.next(-0.4, 0.4)
                    let at = on(high) + SIMD3<Float>(dice.next(-1.2, 1.2), dice.next(0.2, 0.9), dice.next(-0.6, 0.8))
                    trunk.tint = SIMD3<Float>(0.8, 0.75, 0.7)
                    trunk.limb(on(high - 0.5), at, tree.thick * 0.28, 0.02, sides: 4, parts: 2)
                    set.crown.tint = SIMD3<Float>(1.35, 1.25, 0.8)
                    set.crown.sprig(at, SIMD3<Float>(1.1, 0.75, 0.9), count: 38, long: 0.3, &dice)
                }
            default:
                let warm = dice.next(0.85, 1.15)
                trunk.tint = SIMD3<Float>(warm, 1, 2 - warm)
                trunk.limb(foot, top, tree.thick, tree.thick * 0.45, sides: 14, parts: 10, flare: 0.85, bend: bend, foot: 0.55)
                // Buttress roots that run out over the ground and go down into it.
                let turn = dice.next(0, 6.28)
                for k in 0..<4 {
                    let a = turn + Float(k) * 1.57 + dice.next(-0.35, 0.35)
                    let reach = tree.thick * 2.2 + dice.next(0.2, 0.9)
                    let end = forestFoot(tree.x + cos(a) * reach, tree.z + sin(a) * reach) - SIMD3<Float>(0, 0.07, 0)
                    let start = foot + SIMD3<Float>(cos(a) * tree.thick * 0.7, 0.55, sin(a) * tree.thick * 0.7)
                    let sag = SIMD3<Float>(-sin(a) * dice.next(-0.15, 0.15), -0.1, cos(a) * dice.next(-0.15, 0.15))
                    trunk.limb(start, end, tree.thick * 0.36, 0.035, sides: 6, parts: 4, bend: sag, foot: 0.4, uneven: 0.12)
                }
                // Heavy boughs, each carrying masses of leaves with sky between them.
                for k in 0..<4 {
                    let a = turn + Float(k) * 1.75 + dice.next(-0.4, 0.4)
                    let high: Float = k == 0 ? dice.next(3.6, 4.8) : 4.6 + Float(k) * 1.6 + dice.next(-0.5, 0.5)
                    let reach = dice.next(1.6, 3.2)
                    let end = on(high) + SIMD3<Float>(cos(a) * reach, dice.next(0.5, 1.4), sin(a) * reach * 0.7)
                    trunk.limb(on(high - 0.7), end, tree.thick * 0.3, 0.04, sides: 6, parts: 3, bend: SIMD3<Float>(0, 0.3, 0))
                    set.crown.tint = SIMD3<Float>(repeating: dice.next(0.85, 1.15))
                    set.crown.sprig(end, SIMD3<Float>(1.5, 0.65, 1.2), count: 40, long: 0.52, &dice)
                    let more = end + SIMD3<Float>(dice.next(-1.3, 1.3), dice.next(0.4, 1.2), dice.next(-1, 0.6))
                    set.crown.sprig(more, SIMD3<Float>(1.3, 0.6, 1.1), count: 26, long: 0.55, &dice)
                }
            }
            if sunny { set.shade = trunk } else { set.bark = trunk }
        }

        // Boughs that hang into the top corners of the picture.
        let hanging: [SIMD3<Float>] = [
            SIMD3<Float>(-7.6, 5.6, -13), SIMD3<Float>(7.9, 6, -15), SIMD3<Float>(-8.8, 5.8, -6), SIMD3<Float>(9, 5.4, -8),
            SIMD3<Float>(-4.6, 7.4, -21), SIMD3<Float>(3.2, 8, -24), SIMD3<Float>(9.6, 7.2, -23), SIMD3<Float>(-11.5, 6.8, -22),
        ]
        for at in hanging {
            set.crown.tint = SIMD3<Float>(repeating: dice.next(0.8, 1.1))
            set.crown.sprig(at, SIMD3<Float>(1.9, 0.6, 1.3), count: 55, long: 0.46, &dice)
            set.crown.sprig(at + SIMD3<Float>(dice.next(-1.5, 1.5), 0.8, -0.6), SIMD3<Float>(1.6, 0.7, 1.2), count: 30, long: 0.5, &dice)
        }
    }

    /// Tiers of drooping boughs, each a rib with needle sprays to both sides.
    private static func forestSpruce(_ foot: SIMD3<Float>, tall: Float, _ dice: inout Dice, _ set: inout ForestSet) {
        let turn = dice.next(0, 6.28)
        for tier in 0..<9 {
            let f = Float(tier) / 9
            let high: Float = 1.9 + (tall - 2.2) * f
            let radius: Float = (tall * 0.17 + 0.4) * (1 - f * 0.8)
            for k in 0..<7 {
                let a = turn + Float(tier) * 0.47 + Float(k) / 7 * 2 * Float.pi + dice.next(-0.25, 0.25)
                let reach = radius * dice.next(0.7, 1.15)
                let out = SIMD3<Float>(cos(a), 0, sin(a))
                let across = SIMD3<Float>(-sin(a), 0, cos(a))
                let start = foot + SIMD3<Float>(0, high + dice.next(-0.25, 0.25), 0)
                func rib(_ t: Float) -> SIMD3<Float> {
                    // Down from the trunk, then up a little at the tip.
                    let y: Float = reach * (-0.55 * t + 0.3 * t * t)
                    return start + out * (reach * t) + SIMD3<Float>(0, y, 0)
                }
                let lit = dice.next(0.7, 1.3)
                set.needle.tint = SIMD3<Float>(lit * 0.95, lit, lit)
                for i in 0..<4 {
                    let t = Float(i) / 4
                    let wide: Float = reach * 0.3 * (1 - t * 0.6)
                    let a0 = rib(t), a1 = rib(t + 0.34)
                    let tip = rib(t + 0.2) - SIMD3<Float>(0, wide * 0.35, 0)
                    set.needle.blade(a0, a1, tip + across * wide, facing: SIMD3<Float>(0, 0.8, 0.6))
                    set.needle.blade(a0, a1, tip - across * wide, facing: SIMD3<Float>(0, 0.8, 0.6))
                }
            }
        }
    }

    /// Three rows of trunks going back into the haze, each plainer and paler than the one before.
    private static func forestFarTrees(_ dice: inout Dice, _ set: inout ForestSet) {
        for i in 0..<24 {
            let x: Float = -32 + 64 * (Float(i) + dice.next(0.1, 0.9)) / 24
            let z = dice.next(-44, -33)
            let foot = forestFoot(x, z) - SIMD3<Float>(0, 0.2, 0)
            let tall = dice.next(11, 20), thick = dice.next(0.18, 0.46)
            let top = foot + SIMD3<Float>(dice.next(-0.7, 0.7), tall, 0)
            set.mid.limb(foot, top, thick, thick * 0.5, sides: 7, parts: 3, flare: 0.6, bend: SIMD3<Float>(dice.next(-0.2, 0.2), 0, 0))
            if i % 3 == 0 {
                forestCone(&set.midLeaf, foot, tall: tall, wide: tall * 0.17, low: 1.8, tiers: 6, &dice)
            } else {
                set.midLeaf.tint = SIMD3<Float>(repeating: dice.next(0.8, 1.15))
                set.midLeaf.sprig(foot + SIMD3<Float>(dice.next(-1, 1), dice.next(6, 8.5), 0.4), SIMD3<Float>(2.6, 1.5, 1.6), count: 55, long: 0.8, &dice)
                set.midLeaf.sprig(foot + SIMD3<Float>(dice.next(-1.5, 1.5), dice.next(9, 12), 0), SIMD3<Float>(2.8, 1.7, 1.8), count: 35, long: 0.9, &dice)
            }
        }
        // x span, nearest, furthest, count.
        let rows: [(Float, Float, Float, Int)] = [(100, -50, -72, 34), (170, -76, -125, 46)]
        for (n, row) in rows.enumerated() {
            for i in 0..<row.3 {
                let x: Float = -row.0 / 2 + row.0 * (Float(i) + dice.next(0, 1)) / Float(row.3)
                let z = dice.next(row.2, row.1)
                let foot = forestFoot(x, z) - SIMD3<Float>(0, 0.3, 0)
                let tall = dice.next(13, 24), thick = dice.next(0.25, 0.55)
                let top = foot + SIMD3<Float>(dice.next(-0.6, 0.6), tall, 0)
                if n == 0 {
                    set.away.limb(foot, top, thick, thick * 0.4, sides: 5, parts: 2)
                } else {
                    set.away.limb(foot, top, thick, thick * 0.4, sides: 4, parts: 1)
                }
                if i % 2 == 0 {
                    forestCone(&set.awayLeaf, foot, tall: tall, wide: tall * 0.19, low: 2.5, tiers: 6, &dice)
                } else {
                    set.awayLeaf.sprig(foot + SIMD3<Float>(0, dice.next(9, 14), 0), SIMD3<Float>(3.6, 2.8, 2), count: 24, long: 1.8, &dice)
                }
            }
        }
    }

    /// A far spruce: ragged skirts, one over another.
    private static func forestCone(_ mesh: inout ForestMesh, _ foot: SIMD3<Float>, tall: Float, wide: Float, low: Float, tiers: Int, _ dice: inout Dice) {
        let turn = dice.next(0, 6.28)
        for tier in 0..<tiers {
            let f = Float(tier) / Float(tiers)
            let base: Float = low + (tall - low) * f
            let radius: Float = wide * (1 - f * 0.75)
            let apex = foot + SIMD3<Float>(0, min(tall + 0.5, base + tall * 0.24), 0)
            var ring: [SIMD3<Float>] = []
            for k in 0..<10 {
                let a = turn + Float(tier) * 0.7 + Float(k) / 10 * 2 * Float.pi
                let point = k % 2 == 0
                let r: Float = radius * (point ? 1 : 0.55) * dice.next(0.75, 1.2)
                let y: Float = point ? base - dice.next(0, 0.5) : base + tall * 0.03
                ring.append(foot + SIMD3<Float>(cos(a) * r, y, sin(a) * r))
            }
            for k in 0..<10 {
                mesh.blade(apex, ring[(k + 1) % 10], ring[k], facing: SIMD3<Float>(ring[k].x - foot.x, 1, ring[k].z - foot.z))
            }
        }
    }

    // MARK: Forest stones and fallen wood

    /// Mossy boulders bedded in the banks and breaking the water at the sides, and pebbles along the edge.
    private static func forestStones(_ dice: inout Dice, _ set: inout ForestSet) {
        let moss = SIMD3<Float>(0.6, 0.92, 0.36)
        // x, z, size. None is in a place where someone stands, and nothing near the front is tall.
        let boulders: [SIMD3<Float>] = [
            SIMD3<Float>(-6.1, -14.4, 0.85), SIMD3<Float>(-5.2, -15.6, 0.42), SIMD3<Float>(6.4, -13.6, 0.75), SIMD3<Float>(4.4, -16.4, 0.5),
            SIMD3<Float>(0.9, -17, 0.36), SIMD3<Float>(-2.6, -16.8, 0.55), SIMD3<Float>(8.4, -18.5, 1.1), SIMD3<Float>(-9.5, -17.6, 0.9),
            SIMD3<Float>(-5.6, -7.2, 0.5), SIMD3<Float>(6.1, -5.4, 0.55), SIMD3<Float>(-6.4, -1.2, 0.7), SIMD3<Float>(6.6, 0.8, 0.6),
            SIMD3<Float>(-4.5, 1.6, 0.34), SIMD3<Float>(4.7, -0.9, 0.3), SIMD3<Float>(-3.4, 3.4, 0.24), SIMD3<Float>(3.7, 2.8, 0.3),
            SIMD3<Float>(-5, -10.6, 0.3), SIMD3<Float>(5.3, -9.4, 0.28), SIMD3<Float>(12, -22, 1.4), SIMD3<Float>(-13, -24, 1.5),
        ]
        for one in boulders {
            let size = SIMD3<Float>(one.z * dice.next(0.95, 1.3), one.z * dice.next(0.52, 0.76), one.z * dice.next(0.75, 1.05))
            let ground = max(forestHeight(one.x, one.y), PlaceScenery.waterLevel - 0.06)
            set.rock.tint = SIMD3<Float>(repeating: dice.next(0.8, 1.2))
            set.rock.lump(SIMD3<Float>(one.x, ground + size.y * 0.25, one.y), size, cols: 12, rows: 8, uneven: 0.16, seed: dice.next(0, 6), top: moss, under: 1.4)
            // A cushion of moss on the bigger ones.
            if one.z > 0.45 {
                set.moss.tint = SIMD3<Float>(1, 1, 1)
                let at = SIMD3<Float>(one.x + dice.next(-0.2, 0.2) * one.z, ground + size.y * 1.05, one.y)
                set.moss.lump(at, SIMD3<Float>(size.x * 0.62, size.y * 0.3, size.z * 0.6), cols: 9, rows: 5, uneven: 0.18, seed: dice.next(0, 6), top: SIMD3<Float>(1.2, 1.15, 1), under: 0.6)
            }
        }
        // Pebbles, eight faces each, thickest along the water.
        for i in 0..<210 {
            var x = dice.next(-9, 9)
            var z = forestFarShore(x) - dice.next(-0.05, 1.3)
            if i % 2 == 0 {
                z = dice.next(-16, 7)
                x = (i % 4 == 0 ? -1 : 1) * (forestSideShore(z) + dice.next(-0.05, 1.2))
            }
            let r = dice.next(0.035, 0.12)
            let c = SIMD3<Float>(x, max(forestHeight(x, z), PlaceScenery.waterLevel - 0.02) + r * 0.15, z)
            let a = dice.next(0, 6.28)
            let long: Float = r * dice.next(1, 1.6)
            let u: SIMD3<Float> = SIMD3<Float>(cos(a), 0, sin(a)) * long
            let w: SIMD3<Float> = SIMD3<Float>(-sin(a), 0, cos(a)) * r
            let up = SIMD3<Float>(0, r * dice.next(0.45, 0.8), 0)
            set.rock.tint = SIMD3<Float>(repeating: dice.next(0.6, 1.4))
            let ring: [SIMD3<Float>] = [c + u, c + w, c - u, c - w]
            for k in 0..<4 {
                let first = ring[k], second = ring[(k + 1) % 4]
                let out: SIMD3<Float> = (first + second) * 0.5 - c
                set.rock.blade(c + up, first, second, facing: out + up)
                set.rock.blade(c - up, first, second, facing: out - up)
            }
        }
    }

    /// Fallen trunks with ringed ends and moss along their backs, broken stumps and dead twigs.
    private static func forestFallen(_ dice: inout Dice, _ set: inout ForestSet) {
        let level = PlaceScenery.waterLevel
        let logs: [(SIMD3<Float>, SIMD3<Float>, Float)] = [
            (forestFoot(-10, -19) + SIMD3<Float>(0, 0.3, 0), forestFoot(-4.2, -17.4) + SIMD3<Float>(0, 0.22, 0), 0.36),
            (forestFoot(8.8, -15.5) + SIMD3<Float>(0, 0.3, 0), SIMD3<Float>(4.6, level + 0.02, -13.9), 0.28),
            (forestFoot(-8.6, -9) + SIMD3<Float>(0, 0.24, 0), SIMD3<Float>(-4.9, level - 0.03, -11.8), 0.24),
            (forestFoot(3.4, -20.5) + SIMD3<Float>(0, 0.25, 0), forestFoot(8, -21.4) + SIMD3<Float>(0, 0.28, 0), 0.32),
        ]
        for (from, to, r) in logs {
            set.bark.tint = SIMD3<Float>(0.95, 0.92, 0.85)
            set.bark.limb(from, to, r, r * 0.8, sides: 14, parts: 8, bend: SIMD3<Float>(0, -0.05, 0.12), uneven: 0.08)
            let axis = simd_normalize(to - from)
            forestSawn(&set.heart, at: from, facing: -axis, radius: r * 0.99, &dice)
            forestSawn(&set.heart, at: to, facing: axis, radius: r * 0.8, &dice)
            for k in 0..<5 {
                let t = 0.12 + Float(k) * 0.18 + dice.next(-0.05, 0.05)
                let at = from + (to - from) * t + SIMD3<Float>(0, r * 0.72 - 0.05 * sin(t * Float.pi), 0.12 * sin(t * Float.pi))
                set.moss.tint = SIMD3<Float>(repeating: dice.next(0.85, 1.2))
                set.moss.lump(at, SIMD3<Float>(r * dice.next(0.7, 1.3), r * 0.36, r * 0.8), cols: 8, rows: 4, uneven: 0.2, seed: dice.next(0, 6), top: SIMD3<Float>(1.15, 1.1, 1), under: 0.5)
            }
        }
        // x, z, radius.
        let stumps: [SIMD3<Float>] = [SIMD3<Float>(-1.4, -18.6, 0.42), SIMD3<Float>(7.9, -10.6, 0.36), SIMD3<Float>(-8, -3.4, 0.4), SIMD3<Float>(2.6, -17.9, 0.26)]
        for one in stumps {
            let foot = forestFoot(one.x, one.y) - SIMD3<Float>(0, 0.1, 0)
            let head = foot + SIMD3<Float>(0.03, dice.next(0.45, 0.75), 0)
            set.bark.tint = SIMD3<Float>(0.9, 0.9, 0.85)
            set.bark.limb(foot, head, one.z, one.z * 0.82, sides: 16, parts: 5, flare: 0.8, foot: 0.5, uneven: 0.07)
            forestSawn(&set.heart, at: head, facing: SIMD3<Float>(0, 1, 0), radius: one.z * 0.84, &dice)
            // Splinters left where it broke.
            for k in 0..<7 {
                let a = Float(k) * 0.33 + one.x
                let at = head + SIMD3<Float>(cos(a) * one.z * 0.72, -0.03, sin(a) * one.z * 0.72)
                let side = SIMD3<Float>(-sin(a), 0, cos(a)) * 0.06
                set.bark.blade(at - side, at + side, at + SIMD3<Float>(0, dice.next(0.08, 0.28), 0), facing: SIMD3<Float>(cos(a), 0, sin(a)))
            }
        }
        // Dead twigs on the floor, each with one fork.
        for _ in 0..<130 {
            var x = dice.next(-12, 12), z = dice.next(-26, 6)
            if forestInland(x, z) < 0.2 {
                x = dice.next(-10, 10)
                z = forestFarShore(x) - dice.next(0.2, 6)
            }
            let a = dice.next(0, 6.28), long = dice.next(0.25, 0.8)
            let from = forestFoot(x, z) + SIMD3<Float>(0, 0.04, 0)
            let to = forestFoot(x + cos(a) * long, z + sin(a) * long) + SIMD3<Float>(0, 0.035, 0)
            set.shade.tint = SIMD3<Float>(repeating: dice.next(0.7, 1.5))
            set.shade.limb(from, to, 0.022, 0.008, sides: 3, parts: 1)
            let joint = from + (to - from) * 0.5
            let fork = joint + SIMD3<Float>(cos(a + 0.9) * long * 0.35, 0.05, sin(a + 0.9) * long * 0.35)
            set.shade.limb(joint, fork, 0.012, 0.005, sides: 3, parts: 1)
        }
    }

    /// The broken or sawn end of a trunk: a slightly ragged disc that shows its rings.
    private static func forestSawn(_ mesh: inout ForestMesh, at: SIMD3<Float>, facing: SIMD3<Float>, radius: Float, _ dice: inout Dice) {
        let other: SIMD3<Float> = abs(facing.y) < 0.9 ? SIMD3<Float>(0, 1, 0) : SIMD3<Float>(1, 0, 0)
        let first = simd_normalize(simd_cross(facing, other))
        let second = simd_cross(facing, first)
        let start = UInt32(mesh.points.count)
        let sides = 16
        mesh.point(at + facing * (radius * 0.08), 0.5, 0.5, SIMD3<Float>(1, 1, 1))
        for k in 0..<sides {
            let a = Float(k) / Float(sides) * 2 * Float.pi
            let r = radius * dice.next(0.9, 1.04)
            let place = at + first * (cos(a) * r) + second * (sin(a) * r) + facing * dice.next(0, radius * 0.12)
            mesh.point(place, 0.5 + cos(a) * 0.5, 0.5 + sin(a) * 0.5, SIMD3<Float>(0.85, 0.82, 0.78))
        }
        for k in 0..<sides {
            mesh.indices.append(contentsOf: [start, start + 1 + UInt32(k), start + 1 + UInt32((k + 1) % sides)])
        }
    }

    // MARK: Forest plants

    /// Ferns, small bushes and tufts of grass.
    private static func forestPlants(_ dice: inout Dice, _ set: inout ForestSet) {
        // Ferns along the far bank and the sides.
        for i in 0..<62 {
            var x: Float = -13 + 26 * (Float(i) + dice.next(0, 1)) / 62
            var z = forestFarShore(x) - dice.next(0.35, 4.5)
            if i % 4 == 0 {
                z = dice.next(-15, 5)
                x = (i % 8 == 0 ? -1 : 1) * (forestSideShore(z) + dice.next(0.35, 2.2))
            }
            forestFern(forestFoot(x, z), long: dice.next(0.55, 1.2), fronds: 7, &dice, &set.fern)
        }
        // Small ones on the stones nearest the front, at the edges of the picture.
        for at in [SIMD2<Float>(-3.4, 3.4), SIMD2<Float>(3.7, 2.8), SIMD2<Float>(-4.5, 1.6)] {
            forestFern(SIMD3<Float>(at.x, PlaceScenery.waterLevel + 0.1, at.y), long: dice.next(0.3, 0.42), fronds: 7, &dice, &set.fern)
        }

        // Bushes between the trunks and further back.
        for i in 0..<34 {
            var x: Float = -22 + 44 * (Float(i) + dice.next(0, 1)) / 34
            var z = forestFarShore(x) - dice.next(4, 17)
            if i % 5 == 0 {
                z = dice.next(-18, 4)
                x = (i % 2 == 0 ? -1 : 1) * (forestSideShore(z) + dice.next(3, 7))
            }
            let r = dice.next(0.35, 0.95)
            let at = forestFoot(x, z) + SIMD3<Float>(0, r * 0.45, 0)
            set.crown.tint = SIMD3<Float>(repeating: dice.next(0.75, 1.15))
            set.crown.sprig(at, SIMD3<Float>(r, r * 0.65, r * 0.85), count: 42, long: 0.2, &dice)
        }

        // Grass and sedge in tufts, thickest at the water's edge.
        for i in 0..<300 {
            var x = dice.next(-11, 11)
            var z = forestFarShore(x) - dice.next(0.05, 1) * dice.next(0.2, 3)
            if i % 3 == 0 {
                z = dice.next(-16, 7)
                x = (i % 2 == 0 ? -1 : 1) * (forestSideShore(z) + dice.next(0.05, 1.6))
            }
            let foot = forestFoot(x, z) - SIMD3<Float>(0, 0.03, 0)
            let lit = dice.next(0.6, 1.25)
            set.fern.tint = SIMD3<Float>(lit * dice.next(0.9, 1.5), lit, lit * 0.8)
            for _ in 0..<5 {
                let base = foot + SIMD3<Float>(dice.next(-0.08, 0.08), 0, dice.next(-0.08, 0.08))
                let tip = base + SIMD3<Float>(dice.next(-0.16, 0.16), dice.next(0.1, 0.34), dice.next(-0.14, 0.14))
                set.fern.blade(base - SIMD3<Float>(0.012, 0, 0), base + SIMD3<Float>(0.012, 0, 0), tip, facing: SIMD3<Float>(0, 0.4, 1))
            }
        }
    }

    /// A low fan of fronds, each a rib that rises and hangs, with narrow leaflets to both sides.
    private static func forestFern(_ at: SIMD3<Float>, long: Float, fronds: Int, _ dice: inout Dice, _ mesh: inout ForestMesh) {
        let turn = dice.next(0, 6.28)
        for k in 0..<fronds {
            let angle = turn + Float(k) / Float(fronds) * 2 * Float.pi + dice.next(-0.35, 0.35)
            let reach = long * dice.next(0.7, 1.15), lift = dice.next(0.8, 1.45)
            let out = SIMD3<Float>(cos(angle), 0, sin(angle))
            let across = SIMD3<Float>(-out.z, 0, out.x)
            let lit = dice.next(0.65, 1.3)
            mesh.tint = SIMD3<Float>(lit * dice.next(0.9, 1.3), lit, lit * 0.85)
            func rib(_ t: Float) -> SIMD3<Float> {
                let y: Float = reach * (lift * t - 0.85 * t * t)
                return at + out * (reach * t * 0.9) + SIMD3<Float>(0, y, 0)
            }
            for i in 1...8 {
                let t = Float(i) / 9
                let wide: Float = reach * 0.21 * sin(min(1, t * 1.15 + 0.12) * Float.pi * 0.85)
                let a = rib(t - 0.045), b = rib(t + 0.045)
                let swept = rib(t + 0.08) - SIMD3<Float>(0, wide * 0.22, 0)
                mesh.blade(a, b, swept + across * wide)
                mesh.blade(a, b, swept - across * wide)
            }
            mesh.blade(rib(0.93) + across * (reach * 0.025), rib(0.93) - across * (reach * 0.025), rib(1.1))
        }
    }

    /// Fallen leaves lying loose over the ground, tan, brown and nearly black.
    private static func forestLitter(_ dice: inout Dice, _ set: inout ForestSet) {
        for i in 0..<1300 {
            var x = dice.next(-11, 11)
            var z = forestFarShore(x) - dice.next(0, 1) * dice.next(0, 7)
            if i % 3 == 0 {
                z = dice.next(-16, 8)
                x = (i % 2 == 0 ? -1 : 1) * (forestSideShore(z) + dice.next(0, 1) * dice.next(0, 3.5))
            }
            if forestInland(x, z) < 0.05 { continue }
            let a = dice.next(0, 6.28), long = dice.next(0.09, 0.17)
            let base = forestFoot(x, z) + SIMD3<Float>(0, dice.next(0.015, 0.05), 0)
            let tip = base + SIMD3<Float>(cos(a) * long, dice.next(-0.015, 0.06), sin(a) * long)
            let lit = dice.next(0.35, 1.5)
            set.litter.tint = SIMD3<Float>(lit, lit * dice.next(0.75, 1.2), lit * dice.next(0.6, 1))
            set.litter.leaf(base, tip, SIMD3<Float>(-sin(a), dice.next(-0.25, 0.25), cos(a)) * (long * 0.34))
        }
    }

    // MARK: Forest mushrooms

    /// Small clusters in the litter and on the stumps, and a few large red ones behind the water, which this place is known by.
    private static func forestMushrooms(_ dice: inout Dice, lit: Bool, _ set: inout ForestSet) {
        // x, z of each cluster.
        let clusters: [SIMD2<Float>] = [
            SIMD2<Float>(-7.4, -10), SIMD2<Float>(7.3, -7), SIMD2<Float>(-3.4, -17.2), SIMD2<Float>(2, -17.1),
            SIMD2<Float>(5.6, -17), SIMD2<Float>(-7.6, -0.4), SIMD2<Float>(-7.3, -16.8),
        ]
        for (n, spot) in clusters.enumerated() {
            for _ in 0..<4 {
                let x = spot.x + dice.next(-0.35, 0.35), z = spot.y + dice.next(-0.3, 0.3)
                let shade: SIMD3<Float> = n % 2 == 0 ? SIMD3<Float>(1, 1, 1) : SIMD3<Float>(1.25, 4.2, 4)
                set.caps.tint = shade
                forestMushroom(forestFoot(x, z), tall: dice.next(0.1, 0.27), cols: 8, rows: 3, &dice, &set)
            }
        }

        // x, z, height.
        let giants: [SIMD3<Float>] = [
            SIMD3<Float>(-4.4, -17.3, 0.62), SIMD3<Float>(-3.9, -17.9, 0.36), SIMD3<Float>(3.4, -18.2, 0.7), SIMD3<Float>(4.1, -17.7, 0.4),
            SIMD3<Float>(-7.4, -13.5, 0.46), SIMD3<Float>(7.8, -15.4, 0.5),
        ]
        for (i, one) in giants.enumerated() {
            let foot = forestFoot(one.x, one.y)
            let tall = one.z
            set.caps.tint = SIMD3<Float>(1, 1, 1)
            forestMushroom(foot, tall: tall, cols: 16, rows: 6, &dice, &set)
            // Pale flecks on the cap.
            set.stems.tint = SIMD3<Float>(1.1, 1.1, 1.1)
            for k in 0..<12 {
                let a = Float(k) * 2.4, v: Float = 0.16 + 0.06 * Float(k)
                let wide: Float = tall * 0.46 * cos(v * Float.pi / 2)
                let high: Float = tall * (0.72 + 0.34 * sin(v * Float.pi / 2)) + 0.012
                let middle = foot + SIMD3<Float>(cos(a) * (wide + 0.006), high, sin(a) * (wide + 0.006))
                let along = SIMD3<Float>(-sin(a), 0, cos(a))
                let down = SIMD3<Float>(cos(a) * 0.8, -0.6, sin(a) * 0.8)
                let s: Float = tall * dice.next(0.025, 0.05)
                set.stems.leaf(middle - down * s, middle + down * s, along * s, facing: SIMD3<Float>(cos(a), 0.8, sin(a)))
            }
            if lit && i < 4 {
                for k in 0..<2 {
                    let a: Float = 0.7 + Float(k) * 1.5
                    let at = foot + SIMD3<Float>(cos(a) * tall * 0.3, tall * dice.next(0.55, 0.68), sin(a) * tall * 0.3)
                    set.glow.lump(at, SIMD3<Float>(repeating: 0.022), cols: 5, rows: 3, uneven: 0, seed: 0, top: SIMD3<Float>(1, 1, 1), under: 0)
                }
            }
        }
    }

    /// A pale stem that leans a little, a domed cap with a turned rim and gills under it.
    private static func forestMushroom(_ foot: SIMD3<Float>, tall: Float, cols: Int, rows: Int, _ dice: inout Dice, _ set: inout ForestSet) {
        let neck = foot + SIMD3<Float>(dice.next(-0.08, 0.08) * tall, tall * 0.75, dice.next(-0.08, 0.08) * tall)
        set.stems.tint = SIMD3<Float>(1, 1, 1)
        set.stems.limb(foot - SIMD3<Float>(0, 0.04, 0), neck, tall * 0.13, tall * 0.08, sides: 7, parts: 3, foot: 0.4)
        let wide = tall * 0.46, dome = tall * 0.34
        let rim = neck - SIMD3<Float>(0, tall * 0.03, 0)
        let shade = set.caps.tint
        set.caps.round(cols, rows, repeatU: 1, repeatV: 1, shade: { _, v in shade * (0.72 + 0.45 * v) }, at: { u, v in
            let a = u * 2 * Float.pi, up = v * Float.pi / 2
            let curl: Float = v == 0 ? -0.04 * tall : 0
            return rim + SIMD3<Float>(cos(a) * wide * cos(up), dome * sin(up) + curl, -sin(a) * wide * cos(up))
        })
        let under = rim + SIMD3<Float>(0, dome * 0.2, 0)
        for k in 0..<cols {
            let a = Float(k) / Float(cols) * 2 * Float.pi, b = Float(k + 1) / Float(cols) * 2 * Float.pi
            let here = rim + SIMD3<Float>(cos(a) * wide, -0.035 * tall, -sin(a) * wide)
            let there = rim + SIMD3<Float>(cos(b) * wide, -0.035 * tall, -sin(b) * wide)
            set.stems.tint = SIMD3<Float>(repeating: k % 2 == 0 ? 0.9 : 0.55)
            set.stems.blade(under, there, here, facing: SIMD3<Float>(0, -1, 0))
        }
    }

    // MARK: Forest water's edge

    /// Leaves afloat, lily pads and reeds. All are low, and none is where a character stands.
    private static func forestShallows(_ dice: inout Dice, _ set: inout ForestSet) {
        let level = PlaceScenery.waterLevel + 0.008
        // Fallen leaves on the pool, gathered towards its edges.
        for i in 0..<170 {
            let x = (i % 2 == 0 ? -1 : 1) * dice.next(1.7, 5.4)
            var z = dice.next(-14.5, 6)
            var at = SIMD3<Float>(x, level, z)
            if i % 3 == 0 {
                z = dice.next(0.2, 2.6)
                at = SIMD3<Float>(dice.next(-5, 5), level, forestFarShore(x) + z)
            }
            let a = dice.next(0, 6.28), long = dice.next(0.07, 0.13)
            let lit = dice.next(0.55, 1.5)
            set.litter.tint = SIMD3<Float>(lit, lit * dice.next(0.8, 1.2), lit * 0.7)
            set.litter.leaf(at, at + SIMD3<Float>(cos(a) * long, 0.004, sin(a) * long), SIMD3<Float>(-sin(a), 0, cos(a)) * (long * 0.34))
        }

        // Lily pads: round leaves with one notch.
        for i in 0..<26 {
            var x = dice.next(-6, 6)
            var z = forestFarShore(x) + dice.next(0.5, 2)
            if i % 2 == 0 {
                z = dice.next(-14, 1)
                x = (i % 4 == 0 ? -1 : 1) * dice.next(4.4, 5.2)
            }
            let middle = SIMD3<Float>(x, level + 0.004, z)
            let r = dice.next(0.11, 0.25), turn = dice.next(0, 6.28)
            set.fern.tint = SIMD3<Float>(repeating: dice.next(0.6, 1))
            for k in 0..<9 {
                let a = turn + Float(k) / 10 * 2 * Float.pi, b = turn + Float(k + 1) / 10 * 2 * Float.pi
                let here = middle + SIMD3<Float>(cos(a), 0, sin(a)) * r
                let there = middle + SIMD3<Float>(cos(b), 0, sin(b)) * r
                set.fern.blade(middle, here, there)
            }
        }

        // Reeds that bend, in clumps at the water's edge.
        for i in 0..<28 {
            var x: Float = -7 + 14 * (Float(i) + dice.next(0, 1)) / 28
            var z = forestFarShore(x) + dice.next(-0.15, 0.4)
            if i % 3 == 0 {
                z = dice.next(-15, 0)
                x = (i % 2 == 0 ? -1 : 1) * (forestSideShore(z) - dice.next(0, 0.5))
            }
            for _ in 0..<8 {
                let base = SIMD3<Float>(x + dice.next(-0.18, 0.18), PlaceScenery.waterLevel - 0.03, z + dice.next(-0.18, 0.18))
                let middle = base + SIMD3<Float>(dice.next(-0.06, 0.06), dice.next(0.2, 0.4), dice.next(-0.05, 0.05))
                let tip = middle + SIMD3<Float>(dice.next(-0.18, 0.18), dice.next(0.02, 0.24), dice.next(-0.1, 0.1))
                let half = SIMD3<Float>(0.014, 0, 0)
                set.fern.tint = SIMD3<Float>(dice.next(0.8, 1.6), dice.next(0.8, 1.15), 0.8)
                let front = SIMD3<Float>(0, 0, 1)
                set.fern.blade(base - half, base + half, middle + half * 0.7, facing: front)
                set.fern.blade(base - half, middle + half * 0.7, middle - half * 0.7, facing: front)
                set.fern.blade(middle - half * 0.7, middle + half * 0.7, tip, facing: front)
            }
        }
    }

    // MARK: Forest surfaces

    /// The floor: dark crumbly soil, cushions of moss, and on both a litter of real-sized leaves, twigs and grit.
    /// One picture covers four metres. The colours are linear light.
    private static func forestSoil(soil: SIMD3<Float>, moss: SIMD3<Float>, leaf: SIMD3<Float>) -> SCNMaterial {
        let side = 512
        var colour = [SIMD3<Float>](repeating: SIMD3<Float>(0, 0, 0), count: side * side)
        var high = [Float](repeating: 0, count: side * side)
        var coarse = [Float](repeating: 0.95, count: side * side)
        let earth = shown(soil), green = shown(moss), brown = shown(leaf)
        for y in 0..<side {
            for x in 0..<side {
                let i = y * side + x
                let crumb: Float = noise(x, y, side: side, cells: 96, seed: 71)
                let clod: Float = noise(x, y, side: side, cells: 24, seed: 72)
                let patch: Float = noise(x, y, side: side, cells: 5, seed: 73) + (noise(x, y, side: side, cells: 37, seed: 74) - 0.5) * 0.45
                let cover: Float = min(1, max(0, (patch - 0.46) * 5))
                let tuft: Float = noise(x, y, side: side, cells: 150, seed: 75)
                let bare = earth * (0.6 + 0.8 * crumb)
                let velvet = green * (0.5 + 0.65 * tuft + 0.35 * clod)
                colour[i] = simd_mix(bare, velvet, SIMD3<Float>(repeating: cover))
                high[i] = clod * 0.18 + crumb * 0.1 + cover * (0.2 + tuft * 0.16)
            }
        }
        // A flat thing lying on the ground, wrapped so the picture repeats.
        func lay(_ cx: Int, _ cy: Int, long: Float, wide: Float, turn: Float, tone: SIMD3<Float>, lift: Float, gloss: Float) {
            let reach = Int(long.rounded(.up))
            let c = cos(turn), s = sin(turn)
            for dy in -reach...reach {
                for dx in -reach...reach {
                    let u = Float(dx) * c + Float(dy) * s, v = -Float(dx) * s + Float(dy) * c
                    let d: Float = (u * u) / (long * long) + (v * v) / (wide * wide)
                    if d > 1 { continue }
                    let i = ((cy + dy + side) % side) * side + (cx + dx + side) % side
                    let vein: Float = abs(v) < 0.6 ? 1.25 : 1 - 0.3 * d
                    colour[i] = tone * vein
                    high[i] = lift + (v / wide) * (v / wide) * 0.08
                    coarse[i] = gloss
                }
            }
        }
        var dice = Dice(97)
        for n in 0..<1500 {
            let x = Int(dice.next(0, 511)), y = Int(dice.next(0, 511))
            let lit = dice.next(0.45, 1.35)
            let tone = brown * SIMD3<Float>(lit, lit * dice.next(0.82, 1.15), lit * dice.next(0.7, 1.05))
            let long = dice.next(4, 9)
            lay(x, y, long: long, wide: long * dice.next(0.4, 0.62), turn: dice.next(0, 6.28), tone: tone, lift: 0.36 + Float(n) / 6000, gloss: dice.next(0.6, 0.85))
        }
        for _ in 0..<170 {
            let x = Int(dice.next(0, 511)), y = Int(dice.next(0, 511))
            lay(x, y, long: dice.next(10, 24), wide: 1.5, turn: dice.next(0, 6.28), tone: earth * dice.next(0.7, 1.7), lift: 0.66, gloss: 0.9)
        }
        for _ in 0..<420 {
            let x = Int(dice.next(0, 511)), y = Int(dice.next(0, 511))
            let grey = dice.next(0.28, 0.5)
            let r = dice.next(1.2, 3)
            lay(x, y, long: r * 1.25, wide: r, turn: dice.next(0, 6.28), tone: SIMD3<Float>(grey, grey * 0.94, grey * 0.84) * (0.4 + earth.x * 2), lift: 0.5, gloss: 0.72)
        }
        return textured(side: side, across: 1, along: 1, relief: 2.6, height: { x, y in high[y * side + x] },
                        color: { x, y, _ in colour[y * side + x] }, rough: { x, y, _ in coarse[y * side + x] })
    }

    /// Bark in long plates with deep furrows between them, and moss in patches.
    private static func forestBark(_ tint: SIMD3<Float>, moss: SIMD3<Float>) -> SCNMaterial {
        let side = 256
        let wood = shown(tint), green = shown(moss)
        return textured(side: side, across: 1, along: 1, relief: 5, height: { x, y in
            let wander: Float = (noise(x, y, side: side, cells: 12, seed: 80) - 0.5) * 26
            // Four times as many across as along, so the furrows run up the trunk.
            let furrow: Float = noise((x + Int(wander) + side) * 4, y, side: side, cells: 5, seed: 81)
            let split: Float = noise(x, y * 2, side: side, cells: 20, seed: 82)
            let plate: Float = min(1, abs(furrow - 0.5) * 5)
            let cross: Float = min(1, abs(split - 0.5) * 9)
            let grain: Float = noise(x * 3, y, side: side, cells: 64, seed: 83)
            return plate * (0.6 + 0.16 * cross) + grain * 0.24
        }, color: { x, y, h in
            let shade: Float = 0.35 + 0.95 * h
            let patch: Float = noise(x, y, side: side, cells: 5, seed: 84) + (noise(x, y, side: side, cells: 48, seed: 85) - 0.5) * 0.4
            let cover: Float = min(1, max(0, (patch - 0.62) * 6))
            return simd_mix(wood * shade, green * (0.6 + 0.6 * h), SIMD3<Float>(repeating: cover))
        }, rough: { _, _, h in 0.97 - 0.14 * h })
    }

    /// Moss: soft cushions of very fine shoots.
    private static func forestMoss(_ tint: SIMD3<Float>, deep: SIMD3<Float>) -> SCNMaterial {
        let side = 256
        let green = shown(tint), low = shown(deep)
        return textured(side: side, across: 1, along: 1, relief: 2.4, height: { x, y in
            let cushion: Float = noise(x, y, side: side, cells: 7, seed: 86)
            let shoot: Float = noise(x, y, side: side, cells: 48, seed: 87)
            let fine: Float = noise(x, y, side: side, cells: 110, seed: 88)
            return cushion * 0.4 + shoot * 0.35 + fine * 0.25
        }, color: { x, y, h in
            let yellow: Float = noise(x, y, side: side, cells: 4, seed: 89)
            let mix: Float = min(1, max(0, (h - 0.2) * 1.8))
            return simd_mix(low, green * SIMD3<Float>(0.85 + 0.45 * yellow, 1.05, 0.9), SIMD3<Float>(repeating: mix))
        }, rough: { _, _, h in 0.98 - 0.08 * h })
    }

    /// Weathered stone with grit, cracks and pale lichen. With light colours it is also the bark of a birch.
    private static func forestRock(_ tint: SIMD3<Float>, lichen: SIMD3<Float>) -> SCNMaterial {
        let side = 256
        let stone = shown(tint), crust = shown(lichen)
        return textured(side: side, across: 1, along: 1, relief: 3, height: { x, y in
            let body: Float = noise(x, y, side: side, cells: 6, seed: 101)
            let grit: Float = noise(x, y, side: side, cells: 64, seed: 102)
            let seam: Float = min(1, abs(noise(x, y, side: side, cells: 9, seed: 103) - 0.5) * 10)
            return body * 0.45 + grit * 0.2 + seam * 0.35
        }, color: { x, y, h in
            let shade: Float = 0.55 + 0.65 * h + (noise(x, y, side: side, cells: 128, seed: 104) - 0.5) * 0.3
            let patch: Float = noise(x, y, side: side, cells: 8, seed: 105) + (noise(x, y, side: side, cells: 40, seed: 106) - 0.5) * 0.5
            let cover: Float = min(1, max(0, (patch - 0.63) * 7))
            return simd_mix(stone * shade, crust * shade, SIMD3<Float>(repeating: cover))
        }, rough: { _, _, h in 0.93 - 0.15 * h })
    }

    /// The rings, cracks and dark rind of a cut trunk.
    private static func forestEndGrain(_ tint: SIMD3<Float>) -> SCNMaterial {
        let side = 256
        let wood = shown(tint)
        func out(_ x: Int, _ y: Int) -> Float {
            let dx = Float(x - 128), dy = Float(y - 128)
            return (dx * dx + dy * dy).squareRoot() / 128
        }
        func ring(_ x: Int, _ y: Int) -> Float {
            let wobble: Float = (noise(x, y, side: side, cells: 9, seed: 111) - 0.5) * 0.09
            return 0.5 + 0.5 * sin((out(x, y) + wobble) * 95)
        }
        func crack(_ x: Int, _ y: Int) -> Float {
            let angle = atan2(Float(y - 128), Float(x - 128))
            let wave: Float = sin(angle * 5 + noise(x, y, side: side, cells: 14, seed: 112) * 5)
            return max(0, wave - 0.94) * 16 * min(1, out(x, y) * 1.6)
        }
        return textured(side: side, across: 1, along: 1, relief: 2, height: { x, y in
            ring(x, y) * 0.25 + noise(x, y, side: side, cells: 80, seed: 113) * 0.2 + 0.5 - crack(x, y) * 0.5
        }, color: { x, y, _ in
            let from = out(x, y)
            var shade: Float = 0.7 + 0.4 * ring(x, y)
            shade *= 1 - 0.65 * min(1, crack(x, y))
            if from > 0.86 { shade *= 0.35 }
            return wood * shade
        }, rough: { _, _, _ in 0.88 })
    }
}
