import CoreGraphics
import Foundation
import SceneKit
import simd

extension PlaceScenery {
    // MARK: Beach

    /// A sheltered lagoon seen from the shallows: rippled sand under clear water, two arms of sand with coconut palms,
    /// a rocky end, dune grass, islets, and headlands and islands in the haze far out to sea.
    static func beach(_ p: Palette) -> Built {
        var dice = Dice(41)
        let root = SCNNode()
        let air = simd_mix(p.low, p.far, SIMD3<Float>(repeating: 0.2))
        // How the hour lights and colours things, read from the sky at the horizon, so sand does not stay noon-bright at night.
        let bright: Float = simd_dot(p.low, SIMD3<Float>(0.21, 0.72, 0.07))
        let cast: SIMD3<Float> = p.low / max(p.low.x, max(p.low.y, max(p.low.z, 0.001)))
        let gain: SIMD3<Float> = simd_mix(SIMD3<Float>(repeating: 1), cast, SIMD3<Float>(repeating: 0.3)) * min(1, 0.5 + bright * 0.62)

        // Deep water is a quiet blue. The clear, pale water near the sand is a see-through sheet laid on it.
        let deep: SIMD3<Float> = p.colors[6] * SIMD3<Float>(0.55, 0.34, 0.46)
        let sea = water(deep, mirror: 0.26)
        // Drawn first, then the clear shallows on it, then everything else: so the dark patch under a character's
        // feet lies on the shallows and is not washed out by them.
        sea.renderingOrder = -3
        root.addChildNode(sea)

        // One mesh for each material, so thousands of things cost only a few draws.
        var sand = BeachMesh(), wet = BeachMesh(), leaf = BeachMesh(), bark = BeachMesh(), stone = BeachMesh(), small = BeachMesh()
        var surf = BeachMesh(), jungle = BeachMesh(), hills = BeachMesh()
        // What stands far out keeps out of the shadow picture.
        var farLeaf = BeachMesh(), farBark = BeachMesh(), farStone = BeachMesh()

        for side in [Float(-1), Float(1)] {
            beachArm(side, sand: &sand, wet: &wet, surf: &surf)
            beachGrove(side, &dice, leaf: &leaf, bark: &bark, sand: &sand)
            beachPlants(side, &dice, small: &small, jungle: &jungle)
            beachStrand(side, &dice, small: &small, stone: &stone)
            beachShallows(side, &dice, stone: &stone, bark: &bark, leaf: &leaf)
        }
        beachHead(&dice, stone: &stone)

        // Islets: x, z, size. All stand far behind the swimmers.
        let islets: [SIMD3<Float>] = [SIMD3<Float>(-6.2, -43, 2.3), SIMD3<Float>(7.4, -61, 3.1), SIMD3<Float>(-11, -68, 1.7)]
        for (i, one) in islets.enumerated() {
            beachIslet(SIMD3<Float>(one.x, PlaceScenery.waterLevel, one.y), size: one.z, palm: i < 2, &dice, stone: &farStone, leaf: &farLeaf, bark: &farBark)
        }
        beachBar(SIMD3<Float>(2.6, PlaceScenery.waterLevel, -52), long: 6.5, deep: 2.2, sand: &sand, surf: &surf)

        // A headland and two islands. The further one is, the more of the air's colour it takes.
        let forest: SIMD3<Float> = simd_mix(SIMD3<Float>(0.03, 0.105, 0.045), p.far, SIMD3<Float>(repeating: 0.14)) * gain
        let cliff: SIMD3<Float> = SIMD3<Float>(0.26, 0.2, 0.13) * gain
        func hazed(_ c: SIMD3<Float>, _ much: Float) -> SIMD3<Float> { simd_mix(c, air, SIMD3<Float>(repeating: much)) }
        beachIsle(x: -66, z: -170, wide: 96, deep: 40, high: 13, peak: 0.34, seed: 71, green: hazed(forest, 0.16), cliff: hazed(cliff, 0.16), into: &hills)
        beachIsle(x: -14, z: -300, wide: 130, deep: 46, high: 22, peak: 0.56, seed: 61, green: hazed(forest, 0.4), cliff: hazed(cliff, 0.42), into: &hills)
        beachIsle(x: 70, z: -390, wide: 160, deep: 60, high: 21, peak: 0.38, seed: 67, green: hazed(forest, 0.58), cliff: hazed(cliff, 0.6), into: &hills)

        // Sand, two of it: dry and dull behind, darker and glossier where the sea has just been.
        let sandTone: SIMD3<Float> = SIMD3<Float>(0.56, 0.43, 0.27)
        let dry = beachSand(shown(sandTone))
        let damp = beachCopy(dry)
        damp.roughness.contents = NSNumber(value: 0.28)
        let green = beachLeafSkin()
        let brown = beachBarkSkin()
        let rock = beachStone()
        let bits = finish(SIMD3<Float>(1, 1, 1), rough: 0.72)
        bits.isDoubleSided = true
        let bush = beachCopy(green)
        bush.diffuse.contentsTransform = PlaceScenery.scale(3, 3)
        bush.normal.contentsTransform = PlaceScenery.scale(3, 3)
        bush.roughness.contentsTransform = PlaceScenery.scale(3, 3)
        bush.isDoubleSided = true
        let far = finish(SIMD3<Float>(1, 1, 1), rough: 0.96)

        // Only what is near casts shadows; the shadow picture reaches about 34 m.
        let near: [SCNNode] = [sand.node(dry, gain: gain), wet.node(damp, gain: gain), leaf.node(green, gain: gain), bark.node(brown, gain: gain),
                               stone.node(rock, gain: gain), small.node(bits, gain: gain)]
        // The far hills carry their colour, haze and all, in their points.
        let behind: [SCNNode] = [jungle.node(bush, gain: gain), farLeaf.node(green, gain: gain), farBark.node(brown, gain: gain),
                                 farStone.node(rock, gain: gain), hills.node(far, gain: SIMD3<Float>(repeating: 1))]
        for one in near + behind { root.addChildNode(one) }

        // The clear water near shore, and the broken white line where it meets the sand.
        let bedTone: SIMD3<Float> = simd_mix(sandTone * gain, p.colors[5] * SIMD3<Float>(0.4, 0.62, 0.72), SIMD3<Float>(repeating: 0.44))
        let shallows = beachShallowSheet(shown(bedTone), caustic: p.night ? 0.02 : 0.16)
        shallows.renderingOrder = -2
        root.addChildNode(shallows)
        let froth = beachFroth(SIMD3<Float>(0.8, 0.84, 0.84))
        let foam = surf.node(froth, gain: gain)
        foam.renderingOrder = 2
        root.addChildNode(foam)

        settle(root)
        for one in near where one.geometry?.firstMaterial !== damp { one.castsShadow = true }

        let picture = sky(top: shown(p.top), low: shown(p.low), air: shown(air), night: p.night, clouds: p.night ? 0 : 9)
        // Clear air over the sea, so the horizon stays a crisp line. The far land carries its own haze.
        return Built(node: root, sky: picture, air: OfficeColor(rgb: air).platformColor, airFrom: 60, airTo: p.night ? 1200 : 1000)
    }

    // MARK: Beach meshes

    /// Triangles gathered before they become one piece of geometry, each point with its own colour, which the material's
    /// picture is multiplied by. Counter-clockwise faces the viewer.
    private struct BeachMesh {
        var points: [SIMD3<Float>] = []
        var uvs: [CGPoint] = []
        var colors: [SIMD3<Float>] = []
        var indices: [UInt32] = []
        /// Pairs of points at the same place, which must share a normal.
        var seams: [(Int, Int)] = []
        /// The colour of what is added next.
        var color = SIMD3<Float>(1, 1, 1)

        mutating func triangle(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>) {
            let first = UInt32(points.count)
            points.append(contentsOf: [a, b, c])
            uvs.append(contentsOf: [CGPoint(x: 0, y: 0), CGPoint(x: 1, y: 0), CGPoint(x: 0.5, y: 1)])
            colors.append(contentsOf: [color, color, color])
            indices.append(contentsOf: [first, first + 1, first + 2])
        }

        /// A sheet of `cols` by `rows` cells. It faces the way "along u" crossed with "along v" points.
        /// With `flat` the picture is laid from above, at that many repeats a metre; else `tile` times over the sheet.
        mutating func sheet(_ cols: Int, _ rows: Int, closed: Bool = false, flat: Float? = nil, tile: SIMD2<Float> = SIMD2<Float>(1, 1),
                            point: (Float, Float) -> SIMD3<Float>) {
            let start = points.count, wide = cols + 1
            for j in 0...rows {
                for i in 0...cols {
                    let u = Float(i) / Float(cols), v = Float(j) / Float(rows)
                    let at = point(u, v)
                    points.append(at)
                    colors.append(color)
                    if let flat {
                        uvs.append(CGPoint(x: CGFloat(at.x * flat), y: CGFloat(at.z * flat)))
                    } else {
                        uvs.append(CGPoint(x: CGFloat(u * tile.x), y: CGFloat(v * tile.y)))
                    }
                }
            }
            for j in 0..<rows {
                for i in 0..<cols {
                    let a = UInt32(start + j * wide + i), b = a + 1, c = a + UInt32(wide), d = c + 1
                    indices.append(contentsOf: [a, b, c, b, d, c])
                }
            }
            if closed { for j in 0...rows { seams.append((start + j * wide, start + j * wide + cols)) } }
        }

        /// Colours the points added since there were `start` of them, by where they are.
        mutating func paint(since start: Int, _ shade: (SIMD3<Float>) -> SIMD3<Float>) {
            for i in start..<points.count { colors[i] = shade(points[i]) }
        }

        func node(_ material: SCNMaterial, gain: SIMD3<Float>) -> SCNNode {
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
            let outward: [SCNVector3] = normals.map { n -> SCNVector3 in
                let length = simd_length(n)
                let unit = length > 0 ? n / length : SIMD3<Float>(0, 1, 0)
                return SCNVector3(unit)
            }
            let tints: [SIMD4<Float>] = colors.map { SIMD4<Float>($0.x * gain.x, $0.y * gain.y, $0.z * gain.z, 1) }
            let bytes: Data = tints.withUnsafeBufferPointer { Data(buffer: $0) }
            let tinted = SCNGeometrySource(data: bytes, semantic: .color, vectorCount: tints.count, usesFloatComponents: true,
                                           componentsPerVector: 4, bytesPerComponent: MemoryLayout<Float>.size,
                                           dataOffset: 0, dataStride: MemoryLayout<SIMD4<Float>>.stride)
            let shape = SCNGeometry(sources: [SCNGeometrySource(vertices: vertices), SCNGeometrySource(normals: outward),
                                              SCNGeometrySource(textureCoordinates: uvs), tinted],
                                    elements: [SCNGeometryElement(indices: indices, primitiveType: .triangles)])
            shape.materials = [material]
            return SCNNode(geometry: shape)
        }
    }

    // MARK: Beach shore

    /// How far from the middle the water's edge lies. It draws in to frame the view, then opens to the sea.
    private static func beachShore(_ side: Float, _ z: Float) -> Float {
        let wave: Float = 0.5 * sin(z * 0.23 + side) + 0.25 * sin(z * 0.61 + side * 2) + 0.1 * sin(z * 1.9 + side)
        // Drawn in far enough that a tall phone screen still sees sand and palms at both sides.
        let pinch: Float = 3.4 * exp(-pow((z + 27) / 14, 2))
        let open: Float = z < -46 ? (z + 46) * (z + 46) * 0.02 : 0
        return 9.6 + wave - pinch + open
    }

    /// Height of the sand, `inland` metres from the water's edge. The far end of each arm dips under the sea.
    private static func beachHeight(_ inland: Float, _ z: Float) -> Float {
        let knots: [SIMD2<Float>] = [SIMD2<Float>(-1.5, -0.18), SIMD2<Float>(0, 0), SIMD2<Float>(1.2, 0.11), SIMD2<Float>(3.5, 0.36),
                                     SIMD2<Float>(6, 0.8), SIMD2<Float>(9, 0.95), SIMD2<Float>(18, 1.5), SIMD2<Float>(40, 1.9)]
        var high: Float = inland < knots[0].x ? knots[0].y : knots[knots.count - 1].y
        for i in 1..<knots.count where inland >= knots[i - 1].x && inland <= knots[i].x {
            let t: Float = (inland - knots[i - 1].x) / (knots[i].x - knots[i - 1].x)
            high = knots[i - 1].y + (knots[i].y - knots[i - 1].y) * t
        }
        // Dunes behind, and trodden unevenness on the dry sand.
        let roll: Float = inland > 3 ? min(1, (inland - 3) / 2) * 0.16 * sin(z * 0.53 + inland * 0.8) : 0
        let trodden: Float = inland > 1.2 ? 0.035 * sin(z * 2.9 + inland * 2.3) * sin(z * 1.3 - inland * 3.7) : 0
        let sink: Float = max(0, -z - 62) * 0.2
        return PlaceScenery.waterLevel + high + roll + trodden - sink
    }

    /// A point of one arm.
    private static func beachSpot(_ side: Float, _ inland: Float, _ z: Float, lift: Float = 0) -> SIMD3<Float> {
        SIMD3<Float>(side * (beachShore(side, z) + inland), beachHeight(inland, z) + lift, z)
    }

    /// How far up the sand the last wave reached: a ragged line.
    private static func beachTide(_ z: Float) -> Float { 1.05 + 0.28 * sin(z * 0.9) + 0.14 * sin(z * 2.7 + 1) }

    /// Wet sand at the edge, dry sand behind it, and two thin lines of surf.
    private static func beachArm(_ side: Float, sand: inout BeachMesh, wet: inout BeachMesh, surf: inout BeachMesh) {
        let near: Float = 24, far: Float = -76
        // The rows run the other way on the left, so both arms face up.
        let first: Float = side > 0 ? near : far
        let last: Float = side > 0 ? far : near
        let wetStart = wet.points.count
        wet.sheet(5, 80, flat: 1.0 / 3) { u, v in
            let z: Float = first + (last - first) * v
            return beachSpot(side, -1.5 + (beachTide(z) + 1.5) * u, z)
        }
        wet.paint(since: wetStart) { at in
            // Darkest at the water, drying towards the tide line.
            let inland: Float = abs(at.x) - beachShore(side, at.z)
            let dried: Float = min(1, max(0, inland / beachTide(at.z)))
            return simd_mix(SIMD3<Float>(0.4, 0.37, 0.33), SIMD3<Float>(0.72, 0.69, 0.65), SIMD3<Float>(repeating: dried * dried))
        }
        let dryStart = sand.points.count
        sand.sheet(16, 80, flat: 1.0 / 3) { u, v in
            let z: Float = first + (last - first) * v
            let edge: Float = beachTide(z)
            return beachSpot(side, edge + (40 - edge) * u * u, z)
        }
        sand.paint(since: dryStart) { at in
            // Broad patches, larger than the picture of the sand, so that it does not read as a tile.
            let patch: Float = 0.07 * sin(at.x * 0.9 + at.z * 0.37) * sin(at.z * 0.71 - at.x * 0.23) + 0.04 * sin(at.z * 2.1 + at.x * 1.7)
            let inland: Float = abs(at.x) - beachShore(side, at.z)
            // Old leaves and soil darken it under the bushes.
            let soil: Float = min(1, max(0, (inland - 6) / 5))
            return simd_mix(SIMD3<Float>(repeating: 1 + patch), SIMD3<Float>(0.5, 0.48, 0.36), SIMD3<Float>(repeating: soil))
        }
        // The foam at the edge, and a fainter line a step further out. The picture repeats every two metres along it.
        let lines: [SIMD3<Float>] = [SIMD3<Float>(-0.28, 0.2, 2), SIMD3<Float>(-1.05, -0.78, 1)]
        for (k, line) in lines.enumerated() {
            let cols = Int(line.z), rows = k == 0 ? 150 : 100
            surf.sheet(cols, rows, tile: SIMD2<Float>(1, 50)) { u, v in
                let z: Float = first + (last - first) * v
                let wander: Float = 0.1 * sin(z * 1.7 + side + Float(k) * 2) + 0.06 * sin(z * 4.3)
                var at = beachSpot(side, line.x + (line.y - line.x) * u + wander, z, lift: 0.012)
                // Foam floats: it never goes under the water, except where the arm itself does.
                if z > -62 { at.y = max(at.y, PlaceScenery.waterLevel + 0.009 - Float(k) * 0.002) }
                return at
            }
        }
    }

    // MARK: Beach plants

    /// The palms of one arm. Those further out lean well over the water, which brings their crowns into a narrow view.
    private static func beachGrove(_ side: Float, _ dice: inout Dice, leaf: inout BeachMesh, bark: inout BeachMesh, sand: inout BeachMesh) {
        // z, metres from the water, height.
        let right: [SIMD3<Float>] = [SIMD3<Float>(-4, 2.8, 5.4), SIMD3<Float>(-14, 3.6, 6.4), SIMD3<Float>(-23, 1.5, 5.2), SIMD3<Float>(-32, 2.4, 6.6),
                                     SIMD3<Float>(-40, 1.3, 4.8), SIMD3<Float>(-50, 2.6, 6.0)]
        let left: [SIMD3<Float>] = [SIMD3<Float>(-7, 3.4, 6), SIMD3<Float>(-19, 1.8, 5), SIMD3<Float>(-28, 3.0, 7), SIMD3<Float>(-37, 1.4, 5.6),
                                    SIMD3<Float>(-48, 2.2, 6.2)]
        for one in side > 0 ? right : left {
            let base = beachSpot(side, one.y, one.x, lift: -0.06)
            // Near ones stay upright enough to keep their leaves clear of the characters.
            let over: Float = one.x > -16 ? dice.next(0.6, 1.1) : dice.next(1.8, 2.8)
            let lean = SIMD3<Float>(-side * over, 0, dice.next(-0.8, 0.8))
            beachPalm(base, tall: one.z, lean: lean, fine: one.x > -34, &dice, leaf: &leaf, bark: &bark)
            // A darker collar of heaped sand and litter, so the trunk grows out of the ground.
            let start = sand.points.count
            sand.sheet(10, 2, flat: 1.0 / 3) { u, v in
                let angle: Float = -u * 2 * Float.pi
                let reach: Float = 0.75 - 0.55 * v
                let x: Float = base.x + cos(angle) * reach, z: Float = base.z + sin(angle) * reach
                let ground: Float = beachHeight(abs(x) - beachShore(side, z), z)
                return SIMD3<Float>(x, ground + 0.015 + 0.09 * v * v, z)
            }
            sand.paint(since: start) { at in
                let from: Float = simd_length(SIMD2<Float>(at.x - base.x, at.z - base.z))
                let clear: Float = min(1, max(0, (from - 0.2) / 0.55))
                return simd_mix(SIMD3<Float>(0.46, 0.4, 0.31), SIMD3<Float>(0.98, 0.98, 0.98), SIMD3<Float>(repeating: clear))
            }
        }
    }

    /// A coconut palm: one curved trunk ringed with old leaf scars, a crown of leaves, a dead one hanging, and nuts.
    private static func beachPalm(_ base: SIMD3<Float>, tall: Float, lean: SIMD3<Float>, fine: Bool, _ dice: inout Dice,
                                  leaf: inout BeachMesh, bark: inout BeachMesh) {
        let rows = fine ? 30 : 16
        let thick: Float = 0.9 + 0.2 * min(1, tall / 6)
        let start = bark.points.count
        bark.sheet(fine ? 9 : 7, rows, closed: true, tile: SIMD2<Float>(2, tall * 1.4)) { u, v in
            let bow: Float = v * (2 - v)
            let middle = base + lean * bow + SIMD3<Float>(0, tall * v, 0)
            let along = simd_normalize(lean * (2 - 2 * v) + SIMD3<Float>(0, tall, 0))
            let first = simd_normalize(simd_cross(along, SIMD3<Float>(1, 0, -1)))
            let second = simd_cross(along, first)
            let angle: Float = u * 2 * Float.pi
            let step: Float = Int((v * Float(rows)).rounded()) % 2 == 0 ? 1.13 : 0.93
            let flare: Float = 1 + 0.7 * exp(-v * 14)
            let radius: Float = (0.17 - 0.07 * v) * thick * step * flare
            return middle + (first * cos(angle) + second * sin(angle)) * radius
        }
        bark.paint(since: start) { at in
            let up: Float = min(1, max(0, (at.y - base.y) / tall))
            let band: Float = 0.88 + 0.16 * sin((at.y - base.y) * 23 + at.x * 3)
            return simd_mix(SIMD3<Float>(0.25, 0.18, 0.11), SIMD3<Float>(0.3, 0.24, 0.15), SIMD3<Float>(repeating: up)) * band
        }

        let top = base + lean + SIMD3<Float>(0, tall, 0)
        let size: Float = min(1.05, tall / 5.5)
        let count = fine ? 12 : 10
        let leaves = fine ? 22 : 12
        for i in 0..<count {
            let turn: Float = Float(i) / Float(count) * 2 * Float.pi + dice.next(-0.25, 0.25)
            let young = i % 3 == 0
            let tilt: Float = young ? dice.next(0.6, 1.0) : dice.next(-0.2, 0.35)
            let turned = simd_quatf(angle: turn, axis: SIMD3<Float>(0, 1, 0)) * simd_quatf(angle: tilt, axis: SIMD3<Float>(0, 0, 1))
            // New leaves are lighter and yellower than old ones.
            let fresh: Float = young ? 1 : dice.next(0, 0.6)
            leaf.color = simd_mix(SIMD3<Float>(0.055, 0.17, 0.035), SIMD3<Float>(0.17, 0.33, 0.06), SIMD3<Float>(repeating: fresh))
            beachFrond(top, turned, size: size * dice.next(0.9, 1.1), leaves: leaves, into: &leaf)
        }
        let round: Float = dice.next(0, 6.28)
        let hung = simd_quatf(angle: round, axis: SIMD3<Float>(0, 1, 0)) * simd_quatf(angle: Float(-0.95), axis: SIMD3<Float>(0, 0, 1))
        leaf.color = SIMD3<Float>(0.24, 0.16, 0.07)
        beachFrond(top, hung, size: size * 0.8, leaves: leaves, into: &leaf)
        bark.color = SIMD3<Float>(0.16, 0.2, 0.05)
        for i in 0..<4 {
            let angle: Float = Float(i) * 1.6 + round
            let at = top + SIMD3<Float>(cos(angle) * 0.18, -0.16 - 0.04 * Float(i % 2), sin(angle) * 0.18)
            beachLump(at, SIMD3<Float>(0.12, 0.15, 0.12), seed: Float(i), cols: 6, rows: 4, into: &bark)
        }
        bark.color = SIMD3<Float>(1, 1, 1)
        leaf.color = SIMD3<Float>(1, 1, 1)
    }

    /// Where the rib of a palm leaf is, from its stem (0) to its tip (1). It rises, then hangs.
    private static func beachRib(_ t: Float) -> SIMD3<Float> {
        SIMD3<Float>(3 * t, 1.4 * t - 2.1 * t * t, 0)
    }

    /// One palm leaf: a rib and many thin leaflets to both sides, each bent and drooping, all real geometry.
    private static func beachFrond(_ at: SIMD3<Float>, _ turn: simd_quatf, size: Float, leaves: Int, into mesh: inout BeachMesh) {
        func placed(_ point: SIMD3<Float>) -> SIMD3<Float> { at + turn.act(point * size) }
        mesh.sheet(5, 1) { u, v in
            placed(beachRib(u) + SIMD3<Float>(0, 0, (0.5 - v) * 0.09 * (1.1 - u)))
        }
        // Fewer leaflets are each wider, so a small bush is as full as a crown.
        let half: Float = 0.42 / Float(leaves + 1)
        for i in 1...leaves {
            let t: Float = Float(i) / Float(leaves + 1)
            let long: Float = 0.92 * sin(t * 2.7 + 0.25)
            let a = placed(beachRib(t - half)), b = placed(beachRib(t + half))
            for side in [Float(-1), Float(1)] {
                let ragged: Float = 0.06 * sin(Float(i) * 2.7 + side)
                let middle = beachRib(t) + SIMD3<Float>(0.3 * long, -0.1 * long + ragged, side * 0.48 * long)
                let wide = SIMD3<Float>(half * 2.4, 0, 0)
                let c = placed(middle - wide), d = placed(middle + wide)
                let end = placed(beachRib(t) + SIMD3<Float>(0.62 * long, -0.46 * long + ragged * 2, side * 0.76 * long))
                // Both halves face up.
                if side < 0 {
                    mesh.triangle(a, b, d)
                    mesh.triangle(a, d, c)
                    mesh.triangle(c, d, end)
                } else {
                    mesh.triangle(a, d, b)
                    mesh.triangle(a, c, d)
                    mesh.triangle(c, end, d)
                }
            }
        }
    }

    /// A thick green edge behind the sand, and clumps of dune grass on the rise in front of it.
    private static func beachPlants(_ side: Float, _ dice: inout Dice, small: inout BeachMesh, jungle: inout BeachMesh) {
        for i in 0..<14 {
            let z: Float = 14 - Float(i) * 5.6 + dice.next(-1.5, 1.5)
            let inland: Float = i % 2 == 0 ? dice.next(8, 11) : dice.next(12, 18)
            let size: Float = dice.next(1.4, 2.6)
            let at = beachSpot(side, inland, z, lift: size * 0.35)
            let tone: Float = dice.next(0, 1)
            jungle.color = simd_mix(SIMD3<Float>(0.03, 0.1, 0.03), SIMD3<Float>(0.08, 0.2, 0.045), SIMD3<Float>(repeating: tone))
            let start = jungle.points.count
            beachLump(at, SIMD3<Float>(size, size * 0.85, size * 1.3), seed: Float(i) * 1.7, cols: 9, rows: 6, into: &jungle)
            let own = jungle.color
            // Dark underneath, where no sky reaches.
            jungle.paint(since: start) { spot in own * min(1.2, max(0.3, 0.7 + (spot.y - at.y) / size)) }
            // Long leaves break the round outline.
            let crown = at + SIMD3<Float>(0, size * 0.55, 0)
            jungle.color = own * 1.4
            for k in 0..<3 {
                let turn: Float = Float(k) * 2.1 + dice.next(-0.5, 0.5)
                let turned = simd_quatf(angle: turn, axis: SIMD3<Float>(0, 1, 0)) * simd_quatf(angle: dice.next(0.3, 0.9), axis: SIMD3<Float>(0, 0, 1))
                beachFrond(crown, turned, size: size * 0.55, leaves: 7, into: &jungle)
            }
        }
        for i in 0..<60 {
            // More of them near the camera, where they are seen singly.
            let z: Float = i % 3 == 0 ? dice.next(-55, -20) : dice.next(-22, 10)
            let inland: Float = dice.next(3.1, 8)
            let foot = beachSpot(side, inland, z, lift: -0.03)
            let tall: Float = dice.next(0.3, 0.75)
            let dead: Float = dice.next(0, 1)
            let blade = simd_mix(SIMD3<Float>(0.13, 0.25, 0.07), SIMD3<Float>(0.4, 0.33, 0.14), SIMD3<Float>(repeating: dead))
            for _ in 0..<16 {
                let turn: Float = dice.next(0, 6.28), high: Float = tall * dice.next(0.6, 1.15)
                let out = SIMD3<Float>(cos(turn), 0, sin(turn))
                let across = SIMD3<Float>(-out.z, 0, out.x) * 0.014
                let start = foot + out * dice.next(0, 0.14)
                let knee = start + out * (high * 0.22) + SIMD3<Float>(0, high * 0.75, 0)
                let tip = start + out * (high * 0.72) + SIMD3<Float>(0, high * 0.9, 0)
                small.color = blade * dice.next(0.8, 1.15)
                small.triangle(start - across, start + across, knee + across * 0.6)
                small.triangle(start - across, knee + across * 0.6, knee - across * 0.6)
                small.triangle(knee - across * 0.6, knee + across * 0.6, tip)
            }
        }
        small.color = SIMD3<Float>(1, 1, 1)
    }

    // MARK: Beach strand

    /// What the sea leaves behind: pebbles, ribbed shells and ribbons of weed along the tide line.
    private static func beachStrand(_ side: Float, _ dice: inout Dice, small: inout BeachMesh, stone: inout BeachMesh) {
        for i in 0..<60 {
            let z: Float = i % 3 == 0 ? dice.next(-42, -16) : dice.next(-18, 10)
            let inland: Float = i % 4 == 0 ? dice.next(-0.15, 0.25) : dice.next(0.4, 3.2)
            let size: Float = dice.next(0.03, 0.11)
            let at = beachSpot(side, inland, z, lift: size * 0.18)
            let tone: Float = dice.next(0, 1)
            stone.color = simd_mix(SIMD3<Float>(0.08, 0.075, 0.07), SIMD3<Float>(0.5, 0.44, 0.36), SIMD3<Float>(repeating: tone))
            beachLump(at, SIMD3<Float>(size * 1.3, size * 0.55, size), seed: Float(i) * 1.9, cols: 5, rows: 3, into: &stone)
        }
        stone.color = SIMD3<Float>(1, 1, 1)
        for i in 0..<45 {
            let z: Float = dice.next(-24, 10)
            let inland: Float = beachTide(z) + dice.next(-0.45, 0.55)
            let size: Float = dice.next(0.045, 0.1)
            let centre = beachSpot(side, inland, z, lift: 0.008)
            let turn: Float = dice.next(0, 6.28)
            small.color = i % 3 == 0 ? SIMD3<Float>(0.6, 0.33, 0.24) : SIMD3<Float>(0.72, 0.63, 0.5)
            // A fan with ribs, humped in the middle.
            small.sheet(8, 1) { u, v in
                let angle: Float = turn - u * 2.5
                let rib: Float = Int((u * 8).rounded()) % 2 == 0 ? 1 : 0.8
                let reach: Float = size * (1 - v) * (0.9 + 0.1 * rib)
                let lift: Float = v * size * 0.42 * rib
                return centre + SIMD3<Float>(cos(angle) * reach, lift, sin(angle) * reach)
            }
        }
        for _ in 0..<28 {
            let z: Float = dice.next(-30, 10)
            let inland: Float = beachTide(z) + dice.next(-0.2, 0.15)
            let heart = beachSpot(side, inland, z)
            small.color = SIMD3<Float>(0.055, 0.075, 0.02) * dice.next(0.7, 1.5)
            for _ in 0..<4 {
                let turn: Float = dice.next(-0.7, 0.7) + 1.57, long: Float = dice.next(0.18, 0.5), bend: Float = dice.next(0, 6.28)
                let way = SIMD3<Float>(cos(turn), 0, sin(turn))
                let across = simd_cross(way, SIMD3<Float>(0, 1, 0))
                small.sheet(1, 4) { u, v in
                    let curl: Float = 0.07 * sin(v * 5 + bend)
                    let wide: Float = 0.022 * (1 - v * 0.8)
                    var at = heart + way * (long * v) + across * (curl + (u - 0.5) * 2 * wide)
                    at.y = beachHeight(abs(at.x) - beachShore(side, at.z), at.z) + 0.012
                    return at
                }
            }
        }
        small.color = SIMD3<Float>(1, 1, 1)
    }

    // MARK: Beach stones

    /// Rounded rocks in the shallows, bleached driftwood and fallen palm leaves on the sand.
    private static func beachShallows(_ side: Float, _ dice: inout Dice, stone: inout BeachMesh, bark: inout BeachMesh, leaf: inout BeachMesh) {
        for i in 0..<10 {
            let z: Float = 4 - Float(i) * 5.6 + dice.next(-2, 2)
            let size: Float = dice.next(0.22, 0.65)
            // Never so far in that it comes near a character.
            let x: Float = max(5.2 + size, beachShore(side, z) - dice.next(-0.4, 1.3))
            let at = SIMD3<Float>(side * x, PlaceScenery.waterLevel + size * 0.05, z)
            beachBoulder(at, SIMD3<Float>(size * 1.2, size * 0.75, size), cols: 10, rows: 7, &dice, into: &stone)
        }
        // z of each piece of driftwood.
        let driftAt: [Float] = [-1.5, -11, -21, -34]
        for (i, lies) in driftAt.enumerated() {
            let z: Float = lies + dice.next(-2, 2)
            let from = beachSpot(side, dice.next(1.5, 2.6), z, lift: 0.07)
            let far: Float = dice.next(1.2, 2.4)
            var to = from + SIMD3<Float>(side * dice.next(-0.5, 0.6), 0, -far)
            to.y = beachHeight(abs(to.x) - beachShore(side, to.z), to.z) + 0.04
            let grey: Float = dice.next(0.8, 1.15)
            bark.color = SIMD3<Float>(0.36, 0.3, 0.23) * grey
            let thick: Float = i % 2 == 0 ? 0.13 : 0.09
            let bend = SIMD3<Float>(side * dice.next(-0.3, 0.3), 0.08, 0)
            beachLimb(from, to, bend: bend, low: thick, high: thick * 0.45, cols: 8, rows: 10, into: &bark)
            for k in 0..<2 {
                let along: Float = 0.35 + 0.3 * Float(k)
                let fork = from + (to - from) * along + bend * (4 * along * (1 - along))
                let end = fork + SIMD3<Float>(dice.next(-0.55, 0.55), dice.next(0.12, 0.4), dice.next(-0.4, 0.4))
                beachLimb(fork, end, bend: SIMD3<Float>(0, 0.1, 0), low: thick * 0.4, high: 0.012, cols: 6, rows: 4, into: &bark)
            }
        }
        bark.color = SIMD3<Float>(1, 1, 1)
        // A dry leaf that came down, lying flat.
        let at = beachSpot(side, 2.6, side > 0 ? -9 : -15, lift: 0.07)
        let lie = simd_quatf(angle: side > 0 ? Float(2.2) : Float(0.7), axis: SIMD3<Float>(0, 1, 0)) * simd_quatf(angle: Float(0.12), axis: SIMD3<Float>(0, 0, 1))
        leaf.color = SIMD3<Float>(0.27, 0.17, 0.07)
        beachFrond(at, lie, size: 0.5, leaves: 20, into: &leaf)
        leaf.color = SIMD3<Float>(1, 1, 1)
    }

    /// The rocky end of the right arm: a heap of weathered blocks running down into the water.
    private static func beachHead(_ dice: inout Dice, stone: inout BeachMesh) {
        // z, metres from the water (negative is in it), size.
        let blocks: [SIMD3<Float>] = [SIMD3<Float>(-25.5, -0.3, 1.25), SIMD3<Float>(-27.5, 0.6, 1.7), SIMD3<Float>(-27, -1.2, 0.8),
                                      SIMD3<Float>(-29.5, -0.2, 1.1), SIMD3<Float>(-24, 0.5, 0.75), SIMD3<Float>(-30.5, 1.6, 1.4),
                                      SIMD3<Float>(-23.2, -0.9, 0.42), SIMD3<Float>(-28.6, -1.7, 0.4), SIMD3<Float>(-26, 2, 0.9),
                                      SIMD3<Float>(-32, -0.6, 0.6)]
        for one in blocks {
            let size = one.z
            var at = beachSpot(1, one.y, one.x)
            at.y = max(at.y, PlaceScenery.waterLevel) + size * 0.22
            beachBoulder(at, SIMD3<Float>(size, size * 0.8, size * 0.9), cols: 16, rows: 10, &dice, into: &stone)
        }
    }

    /// A weathered block: a lumpy ball with some sides broken off flat, dark and wet at the water, pale where the sun is.
    private static func beachBoulder(_ at: SIMD3<Float>, _ size: SIMD3<Float>, cols: Int, rows: Int, _ dice: inout Dice, into mesh: inout BeachMesh) {
        var cuts: [SIMD4<Float>] = []
        for _ in 0..<6 {
            let way = simd_normalize(SIMD3<Float>(dice.next(-1, 1), dice.next(-0.3, 1), dice.next(-1, 1)) + SIMD3<Float>(0, 0.001, 0))
            cuts.append(SIMD4<Float>(way.x, way.y, way.z, dice.next(0.62, 0.86)))
        }
        let seed: Float = dice.next(0, 6.28)
        let start = mesh.points.count
        mesh.sheet(cols, rows, closed: true, tile: SIMD2<Float>(max(1, size.x * 2), max(1, size.y * 1.5))) { u, v in
            let turn: Float = -u * 2 * Float.pi, up: Float = v * Float.pi
            var d = SIMD3<Float>(cos(turn) * sin(up), -cos(up), sin(-turn) * sin(up))
            let broad: Float = 0.18 * sin(d.x * 2.9 + seed) * sin(d.y * 2.3 + seed * 2) + 0.12 * sin(d.z * 3.7 - seed)
            let fine: Float = 0.07 * sin(d.x * 8.1 + d.y * 6.3 + seed) * sin(d.z * 7.4 + seed)
            d *= 1 + broad + fine
            for cut in cuts {
                let way = SIMD3<Float>(cut.x, cut.y, cut.z)
                let over: Float = simd_dot(d, way) - cut.w
                if over > 0 { d -= way * (over * 0.92) }
            }
            return at + d * size
        }
        let tone = mesh.color
        let warm: Float = dice.next(0.85, 1.15)
        mesh.paint(since: start) { spot in
            let high: Float = spot.y - PlaceScenery.waterLevel
            let dry: Float = min(1, max(0, (high - 0.06) * 5))
            let sun: Float = min(1, max(0, (spot.y - at.y) / max(0.05, size.y)))
            let blotch: Float = 0.12 * sin(spot.x * 4.3 + spot.z * 3.1) * sin(spot.y * 5.7 + spot.x * 2.2)
            let face = simd_mix(SIMD3<Float>(0.2, 0.17, 0.135), SIMD3<Float>(0.36, 0.31, 0.24), SIMD3<Float>(repeating: sun)) * (warm + blotch)
            return simd_mix(SIMD3<Float>(0.055, 0.052, 0.04), face, SIMD3<Float>(repeating: dry)) * tone
        }
    }

    /// A bent, tapering, knotted piece of wood.
    private static func beachLimb(_ from: SIMD3<Float>, _ to: SIMD3<Float>, bend: SIMD3<Float>, low: Float, high: Float, cols: Int, rows: Int,
                                  into mesh: inout BeachMesh) {
        let run = to - from
        let long: Float = simd_length(run)
        mesh.sheet(cols, rows, closed: true, tile: SIMD2<Float>(1, max(1, long * 1.5))) { u, v in
            let along = simd_normalize(run + bend * (4 - 8 * v))
            let first = simd_normalize(simd_cross(along, SIMD3<Float>(1, 0.1, -1)))
            let second = simd_cross(along, first)
            let angle: Float = u * 2 * Float.pi
            let knot: Float = 1 + 0.18 * sin(v * 17 + angle) * sin(v * 7 + 1)
            let radius: Float = (low + (high - low) * v) * knot
            let middle = from + run * v + bend * (4 * v * (1 - v))
            return middle + (first * cos(angle) + second * sin(angle)) * radius
        }
    }

    /// A lumpy rounded body, for pebbles, bushes and coconuts.
    private static func beachLump(_ at: SIMD3<Float>, _ size: SIMD3<Float>, seed: Float, cols: Int, rows: Int, into mesh: inout BeachMesh) {
        mesh.sheet(cols, rows, closed: true) { u, v in
            let turn: Float = -u * 2 * Float.pi, up: Float = v * Float.pi
            let d = SIMD3<Float>(cos(turn) * sin(up), -cos(up), sin(-turn) * sin(up))
            // Waves over the direction, not over the sheet, so the two ends meet.
            let broad: Float = 0.16 * sin(d.x * 3.1 + seed) * sin(d.y * 2.7 + seed * 2)
            let fine: Float = 0.1 * sin(d.z * 5.3 + d.x * 4.1 + seed)
            let swell: Float = 1 + broad + fine
            return at + d * size * swell
        }
    }

    /// A few rocks standing out of the lagoon, with bushes and sometimes a palm on top.
    private static func beachIslet(_ at: SIMD3<Float>, size: Float, palm: Bool, _ dice: inout Dice, stone: inout BeachMesh, leaf: inout BeachMesh,
                                   bark: inout BeachMesh) {
        beachBoulder(at, SIMD3<Float>(size, size * 0.65, size * 0.8), cols: 16, rows: 10, &dice, into: &stone)
        for i in 0..<4 {
            let angle: Float = Float(i) * 1.7 + dice.next(-0.4, 0.4)
            let little: Float = size * dice.next(0.25, 0.45)
            let spot = at + SIMD3<Float>(cos(angle) * size, little * 0.1, sin(angle) * size * 0.7)
            beachBoulder(spot, SIMD3<Float>(little, little * 0.75, little), cols: 10, rows: 7, &dice, into: &stone)
        }
        let top = at + SIMD3<Float>(0, size * 0.48, 0)
        for i in 0..<9 {
            let turn: Float = Float(i) * 0.7 + dice.next(-0.3, 0.3)
            let turned = simd_quatf(angle: turn, axis: SIMD3<Float>(0, 1, 0)) * simd_quatf(angle: dice.next(0.1, 0.9), axis: SIMD3<Float>(0, 0, 1))
            leaf.color = SIMD3<Float>(0.07, 0.19, 0.045) * dice.next(0.8, 1.4)
            beachFrond(top, turned, size: size * 0.32, leaves: 9, into: &leaf)
        }
        leaf.color = SIMD3<Float>(1, 1, 1)
        if palm {
            let lean = SIMD3<Float>(dice.next(-1.6, 1.6), 0, 0.4)
            beachPalm(top, tall: size * 1.7, lean: lean, fine: false, &dice, leaf: &leaf, bark: &bark)
        }
    }

    /// A low bar of sand with foam around it.
    private static func beachBar(_ centre: SIMD3<Float>, long: Float, deep: Float, sand: inout BeachMesh, surf: inout BeachMesh) {
        // The turn runs clockwise seen from above, so the faces look up.
        func oval(_ u: Float, _ out: Float, _ y: Float) -> SIMD3<Float> {
            let angle: Float = -u * 2 * Float.pi
            let ragged: Float = 1 + 0.08 * sin(angle * 3) + 0.05 * sin(angle * 7)
            let reach: Float = out * ragged
            return centre + SIMD3<Float>(cos(angle) * long * reach, y, sin(angle) * deep * reach)
        }
        sand.sheet(40, 4, flat: 1.0 / 3) { u, v in
            let out: Float = 1.06 - 1.06 * v
            return oval(u, out, 0.2 * (1 - out * out))
        }
        surf.sheet(40, 1, tile: SIMD2<Float>(1, 14)) { u, v in
            oval(u, 1.12 - 0.14 * v, 0.012)
        }
    }

    // MARK: Beach islands

    /// A green island: ridges and gullies, a skyline rough with trees, and a strip of bare rock at the water.
    private static func beachIsle(x: Float, z: Float, wide: Float, deep: Float, high: Float, peak: Float, seed: UInt64,
                                  green: SIMD3<Float>, cliff: SIMD3<Float>, into mesh: inout BeachMesh) {
        let start = mesh.points.count
        mesh.sheet(60, 10) { u, v in
            let main: Float = pow(max(0, 1 - abs(u - peak) / 0.46), 1.6)
            let other: Float = peak > 0.5 ? 0.2 : 0.78
            let shoulder: Float = 0.5 * pow(max(0, 1 - abs(u - other) / 0.26), 1.2)
            let ends: Float = sin(u * Float.pi)
            let across: Float = pow(max(0, sin(v * Float.pi)), 0.7)
            let px = Int(u * 255), py = Int(v * 255)
            let gully: Float = noise(px, py, side: 256, cells: 11, seed: seed) - 0.5
            let trees: Float = noise(px, py, side: 256, cells: 60, seed: seed + 1) - 0.5
            let body: Float = max(main, shoulder) + 0.14 * ends
            let rough: Float = 1 + 0.55 * gully + 0.22 * trees
            let y: Float = high * body * across * rough
            let depth: Float = deep * (0.25 + 0.75 * ends)
            return SIMD3<Float>(x + (u - 0.5) * wide + gully * 3, y - 0.4, z + (0.5 - v) * depth + gully * 6)
        }
        mesh.paint(since: start) { at in
            let mottle: Float = 1 + 0.22 * sin(at.x * 0.7 + at.y * 1.3) * sin(at.x * 0.23 - at.y * 0.9)
            let bare: Float = min(1, max(0, 1.6 - at.y * 0.8))
            return simd_mix(green * mottle, cliff, SIMD3<Float>(repeating: bare))
        }
    }

    // MARK: Beach surfaces

    /// A second material with the same pictures, to change one thing about it.
    private static func beachCopy(_ of: SCNMaterial) -> SCNMaterial {
        let made = SCNMaterial()
        made.lightingModel = .physicallyBased
        made.metalness.contents = NSNumber(value: 0)
        for (from, to) in [(of.diffuse, made.diffuse), (of.normal, made.normal), (of.roughness, made.roughness)] {
            to.contents = from.contents
            to.contentsTransform = from.contentsTransform
            (to.wrapS, to.wrapT) = (from.wrapS, from.wrapT)
            to.mipFilter = .linear
            to.maxAnisotropy = 8
        }
        return made
    }

    /// A picture with holes in it. `at` gives a screen colour and how solid it is there.
    private static func beachCutout(_ side: Int, _ at: (Int, Int) -> (SIMD3<Float>, Float)) -> CGImage {
        var bytes = [UInt8](repeating: 0, count: side * side * 4)
        for y in 0..<side {
            for x in 0..<side {
                let i = (y * side + x) * 4
                let (c, solid) = at(x, y)
                let a: Float = min(1, max(0, solid))
                (bytes[i], bytes[i + 1], bytes[i + 2], bytes[i + 3]) = (byte(c.x * a), byte(c.y * a), byte(c.z * a), byte(a))
            }
        }
        if let provider = CGDataProvider(data: Data(bytes) as CFData),
           let made = CGImage(width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
                              bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue), provider: provider,
                              decode: nil, shouldInterpolate: true, intent: .defaultIntent) {
            return made
        }
        return image([0, 0, 0, 0], 1)!
    }

    /// Dry sand, three metres to a picture: wind ripples that wander and fork, trodden hollows, grain and bits of shell.
    /// `tone` is a screen colour.
    private static func beachSand(_ tone: SIMD3<Float>) -> SCNMaterial {
        let side = 512
        var dice = Dice(7)
        // Hollows as feet leave them: x, y, long, across, in pixels.
        var treads: [SIMD4<Float>] = []
        for _ in 0..<22 {
            treads.append(SIMD4<Float>(dice.next(0, 512), dice.next(0, 512), dice.next(13, 24), dice.next(8, 13)))
        }
        func hollow(_ x: Int, _ y: Int) -> Float {
            var deepest: Float = 0
            for tread in treads {
                var dx: Float = abs(Float(x) - tread.x), dy: Float = abs(Float(y) - tread.y)
                dx = min(dx, Float(side) - dx)
                dy = min(dy, Float(side) - dy)
                if dx > tread.z * 1.4 || dy > tread.z * 1.4 { continue }
                let r: Float = (dx * dx) / (tread.w * tread.w) + (dy * dy) / (tread.z * tread.z)
                // A dip with a low rim pushed up around it.
                let dip: Float = r < 1 ? 1 - r : 0
                let rim: Float = max(0, 1 - abs(r - 1.35) * 2.6) * 0.25
                if abs(dip - rim) > abs(deepest) { deepest = dip - rim }
            }
            return deepest
        }
        return textured(side: side, across: 1, along: 1, relief: 3.2, height: { x, y in
            let bend: Float = noise(x, y, side: side, cells: 5, seed: 3) * 2.2 + noise(x, y, side: side, cells: 12, seed: 4) * 0.8
            let phase: Float = Float(x) / Float(side) * 19 + Float(y) / Float(side) * 3 + bend
            let wave: Float = 0.5 + 0.5 * sin(phase * 2 * Float.pi)
            // The wind has not combed everywhere alike.
            let combed: Float = min(1, max(0, noise(x, y, side: side, cells: 3, seed: 8) * 2.2 - 0.5))
            let lumps: Float = noise(x, y, side: side, cells: 24, seed: 9)
            let grain: Float = noise(x, y, side: side, cells: 230, seed: 5)
            return 0.3 + 0.3 * wave * wave * combed + 0.14 * lumps + 0.07 * grain - 0.22 * hollow(x, y)
        }, color: { x, y, h in
            let speck: Float = noise(x, y, side: side, cells: 256, seed: 6)
            let patch: Float = (noise(x, y, side: side, cells: 4, seed: 7) - 0.5) * 0.08
            let shade: Float = 0.86 + 0.24 * h + (speck - 0.5) * 0.14 + patch
            // Here and there a dark grain or a white crumb of shell.
            if speck > 0.84 { return tone * shade * 1.2 }
            if speck < 0.14 { return tone * shade * 0.76 }
            return tone * shade
        }, rough: { x, y, h in 0.97 - 0.1 * h - 0.12 * max(0, noise(x, y, side: side, cells: 190, seed: 10) - 0.75) })
    }

    /// The sand under the clear water, thinning into the deep: rippled bed, small stones, and the net of light the
    /// ripples of the surface throw on it. `tone` is a screen colour.
    private static func beachShallowSheet(_ tone: SIMD3<Float>, caustic: Float) -> SCNNode {
        let side = 256
        var dice = Dice(13)
        // Stones and shells on the bed: x, y, radius in pixels, and how light.
        var spots: [SIMD4<Float>] = []
        for _ in 0..<60 {
            spots.append(SIMD4<Float>(dice.next(0, 256), dice.next(0, 256), dice.next(1.5, 5), dice.next(0.62, 1.3)))
        }
        func pebble(_ x: Int, _ y: Int) -> SIMD2<Float> {
            for spot in spots {
                var dx: Float = abs(Float(x) - spot.x), dy: Float = abs(Float(y) - spot.y)
                dx = min(dx, Float(side) - dx)
                dy = min(dy, Float(side) - dy)
                if dx > spot.z || dy > spot.z { continue }
                let r: Float = (dx * dx + dy * dy) / (spot.z * spot.z)
                if r < 1 { return SIMD2<Float>(sqrt(1 - r), spot.w) }
            }
            return SIMD2<Float>(0, 1)
        }
        // Forty-eight by ninety-six metres, three metres to a picture.
        let bed = textured(side: side, across: 16, along: 32, relief: 1.8, height: { x, y in
            let bend: Float = noise(x, y, side: side, cells: 4, seed: 41) * 1.8
            let wave: Float = 0.5 + 0.5 * sin((Float(y) / Float(side) * 13 + bend) * 2 * Float.pi)
            return 0.3 + 0.35 * wave + 0.25 * pebble(x, y).x
        }, color: { x, y, h in
            let warpX = x + Int(noise(x, y, side: side, cells: 6, seed: 42) * 34)
            let warpY = y + Int(noise(x, y, side: side, cells: 6, seed: 43) * 34)
            let one: Float = 1 - abs(noise(warpX, warpY, side: side, cells: 9, seed: 44) - 0.5) * 2
            let net: Float = pow(max(0, one), 9)
            let stone = pebble(x, y)
            let shade: Float = 0.84 + 0.28 * h + net * caustic
            let lit: Float = stone.x > 0 ? stone.y : 1
            return tone * shade * lit
        }, rough: { _, _, _ in 0.2 })
        // Where it is how shallow: clear by the sands, half clear where the characters stand, gone in the deep.
        let mask = beachCutout(256) { x, y in
            let wx: Float = (Float(x) + 0.5) / 256 * 48 - 24, wz: Float = (Float(y) + 0.5) / 256 * 96 - 72
            let bend: Float = (noise(x, y, side: 256, cells: 14, seed: 51) - 0.5) * 3.2
            let shore: Float = beachShore(wx < 0 ? -1 : 1, wz) - abs(wx)
            let bySand: Float = 0.9 * exp(-max(0, shore + bend * 0.5) / 2.6)
            let t: Float = min(1, max(0, (wz + bend * 3 + 30) / 30))
            let flats: Float = 0.6 * t * t * (3 - 2 * t)
            // Dark beds of sea grass out on the flats.
            let weed: Float = min(1, max(0, noise(x, y, side: 256, cells: 22, seed: 52) * 3.2 - 1.9))
            let away: Float = min(1, max(0, (abs(wx) - 2) / 3))
            let solid: Float = max(bySand, flats * (1 - 0.55 * weed * away))
            return (SIMD3<Float>(0, 0, 0), solid)
        }
        bed.transparent.contents = mask
        (bed.transparent.wrapS, bed.transparent.wrapT) = (.clamp, .clamp)
        bed.transparent.mipFilter = .linear
        bed.normal.intensity = 0.6
        bed.writesToDepthBuffer = false
        fadeWhole(bed)
        var sheet = BeachMesh()
        // The mask is laid over the whole sheet; the other pictures repeat by their own transforms.
        sheet.sheet(4, 8) { u, v in
            SIMD3<Float>(-24 + 48 * u, PlaceScenery.waterLevel + 0.004, 24 - 96 * v)
        }
        for i in sheet.points.indices {
            sheet.uvs[i] = CGPoint(x: CGFloat((sheet.points[i].x + 24) / 48), y: CGFloat((sheet.points[i].z + 72) / 96))
        }
        return sheet.node(bed, gain: SIMD3<Float>(repeating: 1))
    }

    /// Foam: a lace of small holes, thickest along its front edge and gone at both sides. `tone` is linear.
    private static func beachFroth(_ tone: SIMD3<Float>) -> SCNMaterial {
        let side = 256
        let lace = beachCutout(side) { x, y in
            let u: Float = Float(x) / Float(side - 1)
            let holes: Float = noise(x, y, side: side, cells: 38, seed: 81) * 0.65 + noise(x, y, side: side, cells: 90, seed: 82) * 0.35
            let clumps: Float = noise(x, y, side: side, cells: 9, seed: 83)
            let across: Float = max(0, sin(u * Float.pi))
            let front: Float = exp(-pow((u - 0.68) / 0.13, 2))
            let froth: Float = min(1, max(0, (holes + clumps * 0.5 - 0.62) * 4))
            let solid: Float = front * (0.35 + 0.75 * clumps) + froth * across * 0.75
            return (SIMD3<Float>(1, 1, 1), min(0.9, solid))
        }
        let material = finish(tone, rough: 0.55)
        material.transparent.contents = lace
        (material.transparent.wrapS, material.transparent.wrapT) = (.clamp, .repeat)
        material.transparent.mipFilter = .linear
        material.transparent.maxAnisotropy = 8
        material.writesToDepthBuffer = false
        material.isDoubleSided = true
        fadeWhole(material)
        return material
    }

    /// A palm leaflet's skin: fine veins along it and a paler midrib. Its colour comes from the points.
    private static func beachLeafSkin() -> SCNMaterial {
        let side = 128
        let material = textured(side: side, across: 1, along: 1, relief: 1.2, height: { x, y in
            let vein: Float = 0.5 + 0.5 * sin(Float(y) / Float(side) * 24 * Float.pi)
            let blot: Float = noise(x, y, side: side, cells: 17, seed: 91)
            return 0.6 * vein + 0.4 * blot
        }, color: { x, y, h in
            let midrib: Float = abs(Float(y) / Float(side) - 0.5) < 0.04 ? 0.12 : 0
            let blot: Float = (noise(x, y, side: side, cells: 6, seed: 92) - 0.5) * 0.3
            let shade: Float = 0.8 + 0.18 * h + midrib + blot
            return SIMD3<Float>(repeating: shade)
        }, rough: { _, _, h in 0.62 - 0.12 * h })
        material.isDoubleSided = true
        return material
    }

    /// Fibrous bark and weathered wood: long cracks and rough ridges. Its colour comes from the points.
    private static func beachBarkSkin() -> SCNMaterial {
        let side = 256
        return textured(side: side, across: 1, along: 1, relief: 2.4, height: { x, y in
            let fibre: Float = noise(x * 4, y, side: side, cells: 12, seed: 95)
            let crack: Float = min(1, abs(noise(x * 4, y, side: side, cells: 4, seed: 96) - 0.5) * 9)
            let grit: Float = noise(x, y, side: side, cells: 90, seed: 97)
            return 0.35 * fibre + 0.45 * crack + 0.2 * grit
        }, color: { x, y, h in
            let blotch: Float = (noise(x, y, side: side, cells: 7, seed: 98) - 0.5) * 0.35
            let shade: Float = 0.55 + 0.55 * h + blotch
            return SIMD3<Float>(repeating: shade)
        }, rough: { _, _, h in 0.97 - 0.12 * h })
    }

    /// Weathered shore rock: blotched, cracked and pitted. Its colour comes from the points.
    private static func beachStone() -> SCNMaterial {
        let side = 256
        return textured(side: side, across: 1, along: 1, relief: 3, height: { x, y in
            let broad: Float = noise(x, y, side: side, cells: 7, seed: 31)
            let pit: Float = noise(x, y, side: side, cells: 44, seed: 32)
            let crack: Float = min(1, abs(noise(x, y, side: side, cells: 11, seed: 34) - 0.5) * 11)
            let grain: Float = noise(x, y, side: side, cells: 110, seed: 35)
            return 0.38 * broad + 0.2 * pit + 0.3 * crack + 0.12 * grain
        }, color: { x, y, h in
            let blotch: Float = (noise(x, y, side: side, cells: 5, seed: 33) - 0.5) * 0.4
            let speck: Float = (noise(x, y, side: side, cells: 128, seed: 36) - 0.5) * 0.3
            let shade: Float = 0.55 + 0.6 * h + blotch + speck
            return SIMD3<Float>(repeating: shade)
        }, rough: { _, _, h in 0.94 - 0.14 * h })
    }
}
