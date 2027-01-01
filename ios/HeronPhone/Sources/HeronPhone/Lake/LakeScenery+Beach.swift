#if os(iOS)
import HeronAvatar
import HeronPlaces
import SceneKit
import UIKit

extension LakeScenery {
    // MARK: Beach

    /// A sheltered lagoon seen from the shallows: two arms of sand with coconut palms, rocky islets, and green islands far out to sea.
    static func beach(_ p: Palette) -> Built {
        var dice = Dice(41)
        let root = SCNNode()

        // Between the deep and the shallow colour of the place, so the lagoon stays clear at every hour.
        // Deeper and bluer than the place's own colours, which read as mint paint over a whole sea.
        let lagoon = simd_mix(p.colors[6], p.colors[5], SIMD3<Float>(repeating: 0.35)) * SIMD3<Float>(0.42, 0.62, 0.72)
        root.addChildNode(water(lagoon, mirror: 0.28))

        // One mesh for each material, so hundreds of things cost only a few draws.
        var sand = BeachMesh(), wet = BeachMesh(), leaf = BeachMesh(), wood = BeachMesh()
        var rock = BeachMesh(), surf = BeachMesh(), jungle = BeachMesh()

        for side in [Float(-1), Float(1)] {
            beachArm(side, sand: &sand, wet: &wet, surf: &surf)
            beachGrove(side, &dice, leaf: &leaf, wood: &wood)
            beachPlants(side, &dice, leaf: &leaf, jungle: &jungle)
            beachShallows(side, &dice, rock: &rock, wood: &wood)
        }

        // Islets: x, z, size. All stand far behind the swimmers.
        let islets: [SIMD3<Float>] = [SIMD3<Float>(-6.2, -43, 2.3), SIMD3<Float>(7.4, -61, 3.1), SIMD3<Float>(-11, -68, 1.7)]
        for (i, one) in islets.enumerated() {
            beachIslet(SIMD3<Float>(one.x, LakeWorld.water, one.y), size: one.z, palm: i < 2, &dice, rock: &rock, leaf: &leaf, wood: &wood)
        }
        beachBar(SIMD3<Float>(2.6, LakeWorld.water, -52), long: 6.5, deep: 2.2, sand: &sand, surf: &surf)

        // The far islands. Both stay inside what the camera draws.
        beachIsle(x: -30, z: -255, wide: 120, deep: 46, high: 20, peak: 0.56, seed: 61, jungle: &jungle)
        beachIsle(x: 58, z: -370, wide: 150, deep: 60, high: 20, peak: 0.38, seed: 67, jungle: &jungle)

        let dry = beachSand(shown(SIMD3<Float>(0.7, 0.57, 0.39)))
        let damp = finish(SIMD3<Float>(0.33, 0.25, 0.15), rough: 0.3)
        let green = finish(SIMD3<Float>(0.09, 0.27, 0.05), rough: 0.62)
        green.isDoubleSided = true
        // Trunks, driftwood and dead leaves share one brown.
        let brown = finish(SIMD3<Float>(0.29, 0.2, 0.11), rough: 0.9)
        brown.isDoubleSided = true
        let stone = beachStone(shown(simd_mix(SIMD3<Float>(0.24, 0.2, 0.16), p.near, SIMD3<Float>(repeating: 0.15))))
        let foam = finish(SIMD3<Float>(0.82, 0.85, 0.84), rough: 0.6)
        let hills = finish(simd_mix(SIMD3<Float>(0.035, 0.12, 0.045), p.far, SIMD3<Float>(repeating: 0.14)), rough: 0.95)

        root.addChildNode(sand.node(dry))
        root.addChildNode(wet.node(damp))
        root.addChildNode(leaf.node(green))
        root.addChildNode(wood.node(brown))
        root.addChildNode(rock.node(stone))
        root.addChildNode(surf.node(foam))
        root.addChildNode(jungle.node(hills))

        settle(root)
        let air = simd_mix(p.low, p.far, SIMD3<Float>(repeating: 0.2))
        let picture = sky(top: shown(p.top), low: shown(p.low), air: shown(air), night: p.night, clouds: p.night ? 0 : 8)
        return Built(node: root, sky: picture, air: OfficeColor(rgb: air).platformColor, airFrom: 45, airTo: p.night ? 800 : 600)
    }

    // MARK: Beach meshes

    /// Triangles gathered before they become one piece of geometry. Counter-clockwise faces the viewer.
    private struct BeachMesh {
        var points: [SIMD3<Float>] = []
        var uvs: [CGPoint] = []
        var indices: [UInt32] = []
        /// Pairs of points at the same place, which must share a normal.
        var seams: [(Int, Int)] = []

        mutating func triangle(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>) {
            let first = UInt32(points.count)
            points.append(contentsOf: [a, b, c])
            uvs.append(contentsOf: [CGPoint(x: 0, y: 0), CGPoint(x: 1, y: 0), CGPoint(x: 0.5, y: 1)])
            indices.append(contentsOf: [first, first + 1, first + 2])
        }

        /// A sheet of `cols` by `rows` cells. It faces the way "along u" crossed with "along v" points.
        /// With `flat` the picture is laid from above, at that many repeats a metre.
        mutating func sheet(_ cols: Int, _ rows: Int, closed: Bool = false, flat: Float? = nil, point: (Float, Float) -> SIMD3<Float>) {
            let start = points.count, wide = cols + 1
            for j in 0...rows {
                for i in 0...cols {
                    let u = Float(i) / Float(cols), v = Float(j) / Float(rows)
                    let at = point(u, v)
                    points.append(at)
                    if let flat {
                        uvs.append(CGPoint(x: CGFloat(at.x * flat), y: CGFloat(at.z * flat)))
                    } else {
                        uvs.append(CGPoint(x: CGFloat(u), y: CGFloat(v)))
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
            let outward: [SCNVector3] = normals.map { n -> SCNVector3 in
                let length = simd_length(n)
                let unit = length > 0 ? n / length : SIMD3<Float>(0, 1, 0)
                return SCNVector3(unit.x, unit.y, unit.z)
            }
            let shape = SCNGeometry(sources: [SCNGeometrySource(vertices: vertices), SCNGeometrySource(normals: outward), SCNGeometrySource(textureCoordinates: uvs)],
                                    elements: [SCNGeometryElement(indices: indices, primitiveType: .triangles)])
            shape.materials = [material]
            return SCNNode(geometry: shape)
        }
    }

    // MARK: Beach shore

    /// How far from the middle the water's edge lies. It draws in to frame the view, then opens to the sea.
    private static func beachShore(_ side: Float, _ z: Float) -> Float {
        let wave: Float = 0.5 * sin(z * 0.23 + side) + 0.25 * sin(z * 0.61 + side * 2)
        let pinch: Float = 1.7 * exp(-pow((z + 36) / 13, 2))
        let open: Float = z < -48 ? (z + 48) * (z + 48) * 0.02 : 0
        return 9.6 + wave - pinch + open
    }

    /// Height of the sand, `inland` metres from the water's edge. The far end of each arm dips under the sea.
    private static func beachHeight(_ inland: Float, _ z: Float) -> Float {
        let knots: [SIMD2<Float>] = [SIMD2<Float>(-1.5, -0.18), SIMD2<Float>(0, 0), SIMD2<Float>(1.2, 0.12), SIMD2<Float>(3.5, 0.38),
                                     SIMD2<Float>(9, 0.85), SIMD2<Float>(18, 1.4), SIMD2<Float>(40, 1.9)]
        var high: Float = inland < knots[0].x ? knots[0].y : knots[knots.count - 1].y
        for i in 1..<knots.count where inland >= knots[i - 1].x && inland <= knots[i].x {
            let t: Float = (inland - knots[i - 1].x) / (knots[i].x - knots[i - 1].x)
            high = knots[i - 1].y + (knots[i].y - knots[i - 1].y) * t
        }
        let roll: Float = inland > 3 ? 0.09 * sin(z * 0.53 + inland * 0.8) : 0
        let sink: Float = max(0, -z - 62) * 0.2
        return LakeWorld.water + high + roll - sink
    }

    /// A point of one arm.
    private static func beachSpot(_ side: Float, _ inland: Float, _ z: Float, lift: Float = 0) -> SIMD3<Float> {
        SIMD3<Float>(side * (beachShore(side, z) + inland), beachHeight(inland, z) + lift, z)
    }

    /// Wet sand at the edge, dry sand behind it, and a thin line of surf.
    private static func beachArm(_ side: Float, sand: inout BeachMesh, wet: inout BeachMesh, surf: inout BeachMesh) {
        let near: Float = 24, far: Float = -76
        // The rows run the other way on the left, so both arms face up.
        let first: Float = side > 0 ? near : far
        let last: Float = side > 0 ? far : near
        wet.sheet(3, 66) { u, v in
            beachSpot(side, -1.5 + 2.7 * u, first + (last - first) * v)
        }
        sand.sheet(12, 66, flat: 0.5) { u, v in
            beachSpot(side, 1.2 + 38.8 * u * u, first + (last - first) * v)
        }
        surf.sheet(1, 150) { u, v in
            let z: Float = first + (last - first) * v
            let reach: Float = 0.16 + 0.1 * sin(z * 1.7 + side) + 0.06 * sin(z * 4.3)
            let inland: Float = -0.14 + (reach + 0.14) * u
            var at = beachSpot(side, inland, z, lift: 0.012)
            // Foam floats: it never goes under the water, except where the arm itself does.
            if z > -62 { at.y = max(at.y, LakeWorld.water + 0.008) }
            return at
        }
    }

    // MARK: Beach plants

    /// The palms of one arm. Those further out lean well over the water, which brings their crowns into a narrow view.
    private static func beachGrove(_ side: Float, _ dice: inout Dice, leaf: inout BeachMesh, wood: inout BeachMesh) {
        // z, metres from the water, height.
        let right: [SIMD3<Float>] = [SIMD3<Float>(-4, 2.8, 5.4), SIMD3<Float>(-14, 4.2, 6.4), SIMD3<Float>(-23, 1.6, 5.2), SIMD3<Float>(-31, 2.4, 6.6),
                                     SIMD3<Float>(-39, 1.3, 4.8), SIMD3<Float>(-47, 3.2, 6.2), SIMD3<Float>(-55, 1.8, 5.4)]
        let left: [SIMD3<Float>] = [SIMD3<Float>(-7, 3.4, 6), SIMD3<Float>(-19, 2.2, 5), SIMD3<Float>(-27, 3.6, 7), SIMD3<Float>(-35, 1.4, 5.6),
                                    SIMD3<Float>(-43, 2.6, 6.4), SIMD3<Float>(-52, 1.5, 4.8)]
        for one in side > 0 ? right : left {
            let base = beachSpot(side, one.y, one.x, lift: -0.1)
            // Near ones stay upright enough to keep their leaves clear of the characters.
            let over: Float = one.x > -18 ? dice.next(0.6, 1.1) : dice.next(2.2, 3.4)
            let lean = SIMD3<Float>(-side * over, 0, dice.next(-0.8, 0.8))
            beachPalm(base, tall: one.z, lean: lean, &dice, leaf: &leaf, wood: &wood)
        }
    }

    /// A coconut palm: a curved trunk in steps, a crown of leaves, and a few nuts under it.
    private static func beachPalm(_ base: SIMD3<Float>, tall: Float, lean: SIMD3<Float>, _ dice: inout Dice, leaf: inout BeachMesh, wood: inout BeachMesh) {
        var from = base
        for i in 0..<9 {
            let t: Float = Float(i + 1) / 9
            let bow: Float = t * (2 - t)
            let to = base + lean * bow + SIMD3<Float>(0, tall * t, 0)
            let radius: Float = 0.17 - Float(i) * 0.008
            beachStem(from, to, low: radius * 0.92, high: radius * 1.18, into: &wood)
            from = to
        }
        let size: Float = min(1, tall / 5.5)
        let count = 11
        for i in 0..<count {
            let turn: Float = Float(i) / Float(count) * 2 * Float.pi + dice.next(-0.25, 0.25)
            let tilt: Float = i % 3 == 0 ? dice.next(0.55, 0.9) : dice.next(-0.15, 0.35)
            let turned = simd_quatf(angle: turn, axis: SIMD3<Float>(0, 1, 0)) * simd_quatf(angle: tilt, axis: SIMD3<Float>(0, 0, 1))
            beachFrond(from, turned, size: size * dice.next(0.88, 1.08), leaves: 18, into: &leaf)
        }
        // One dried leaf hangs down.
        let round: Float = dice.next(0, 6.28)
        let hung = simd_quatf(angle: round, axis: SIMD3<Float>(0, 1, 0)) * simd_quatf(angle: Float(-0.9), axis: SIMD3<Float>(0, 0, 1))
        beachFrond(from, hung, size: size * 0.8, leaves: 12, into: &wood)
        for i in 0..<3 {
            let angle: Float = Float(i) * 2.1 + round
            let at = from + SIMD3<Float>(cos(angle) * 0.17, -0.17, sin(angle) * 0.17)
            beachLump(at, SIMD3<Float>(0.13, 0.15, 0.13), seed: Float(i), cols: 6, rows: 4, into: &wood)
        }
    }

    /// One piece of a trunk, wider at its top, so each piece shows as a step.
    private static func beachStem(_ from: SIMD3<Float>, _ to: SIMD3<Float>, low: Float, high: Float, into mesh: inout BeachMesh) {
        let along = simd_normalize(to - from)
        let first = simd_normalize(simd_cross(along, SIMD3<Float>(1, 0, -1)))
        let second = simd_cross(along, first)
        mesh.sheet(8, 1, closed: true) { u, v in
            let angle: Float = u * 2 * Float.pi
            let out = first * cos(angle) + second * sin(angle)
            let radius: Float = low + (high - low) * v
            let middle = from + (to - from) * (v * 1.04)
            return middle + out * radius
        }
    }

    /// Where the rib of a palm leaf is, from its stem (0) to its tip (1). It rises, then hangs.
    private static func beachRib(_ t: Float) -> SIMD3<Float> {
        SIMD3<Float>(3 * t, 1.4 * t - 2.1 * t * t, 0)
    }

    /// One palm leaf: a rib and narrow leaflets to both sides, all real geometry.
    private static func beachFrond(_ at: SIMD3<Float>, _ turn: simd_quatf, size: Float, leaves: Int, into mesh: inout BeachMesh) {
        func placed(_ point: SIMD3<Float>) -> SIMD3<Float> { at + turn.act(point * size) }
        mesh.sheet(6, 1) { u, v in
            placed(beachRib(u) + SIMD3<Float>(0, 0, (0.5 - v) * 0.08 * (1.1 - u)))
        }
        // Fewer leaflets are each wider, so a small bush is as full as a crown.
        let half: Float = 0.5 / Float(leaves + 1)
        for i in 1...leaves {
            let t: Float = Float(i) / Float(leaves + 1)
            let long: Float = 0.85 * sin(t * 2.7 + 0.25)
            let a = placed(beachRib(t - half)), b = placed(beachRib(t + half))
            for side in [Float(-1), Float(1)] {
                let end = beachRib(t) + SIMD3<Float>(0.5 * long, -0.4 * long, side * 0.7 * long)
                mesh.triangle(a, b, placed(end))
            }
        }
    }

    /// A thick green edge behind the sand, and tufts of beach grass in front of it.
    private static func beachPlants(_ side: Float, _ dice: inout Dice, leaf: inout BeachMesh, jungle: inout BeachMesh) {
        for i in 0..<28 {
            let z: Float = 16 - Float(i) * 3 + dice.next(-1, 1)
            let inland: Float = i % 2 == 0 ? dice.next(7, 11) : dice.next(12, 19)
            let size: Float = dice.next(1.1, 2.3)
            let at = beachSpot(side, inland, z, lift: size * 0.35)
            beachLump(at, SIMD3<Float>(size, size * 0.8, size), seed: Float(i) * 1.7, cols: 9, rows: 6, into: &jungle)
            // Leaves break the round outline.
            let crown = at + SIMD3<Float>(0, size * 0.55, 0)
            for k in 0..<4 {
                let turn: Float = Float(k) * 1.57 + dice.next(-0.5, 0.5)
                let turned = simd_quatf(angle: turn, axis: SIMD3<Float>(0, 1, 0)) * simd_quatf(angle: dice.next(0.2, 0.8), axis: SIMD3<Float>(0, 0, 1))
                beachFrond(crown, turned, size: size * 0.5, leaves: 7, into: &leaf)
            }
        }
        for _ in 0..<44 {
            let z: Float = dice.next(-58, 8)
            let inland: Float = dice.next(2.4, 7.5)
            let root = beachSpot(side, inland, z, lift: -0.02)
            for _ in 0..<9 {
                let turn: Float = dice.next(0, 6.28), high: Float = dice.next(0.25, 0.6)
                let out = SIMD3<Float>(cos(turn), 0, sin(turn))
                let across = SIMD3<Float>(-out.z, 0, out.x) * 0.022
                let tip = root + out * (high * 0.5) + SIMD3<Float>(0, high, 0)
                leaf.triangle(root - across, root + across, tip)
            }
        }
    }

    // MARK: Beach stones

    /// Rounded rocks in the shallows and driftwood on the sand.
    private static func beachShallows(_ side: Float, _ dice: inout Dice, rock: inout BeachMesh, wood: inout BeachMesh) {
        for i in 0..<13 {
            let z: Float = 4 - Float(i) * 4.6 + dice.next(-1.5, 1.5)
            let size: Float = dice.next(0.22, 0.7)
            // Never so far in that it comes near a character.
            let x: Float = max(7.4 + size, beachShore(side, z) - dice.next(-0.4, 1.4))
            let at = SIMD3<Float>(side * x, LakeWorld.water + size * 0.1, z)
            beachLump(at, SIMD3<Float>(size * 1.2, size * 0.7, size), seed: Float(i) * 2.3, cols: 10, rows: 6, into: &rock)
        }
        for i in 0..<4 {
            let z: Float = -5 - Float(i) * 12 + dice.next(-3, 3)
            let from = beachSpot(side, dice.next(1.4, 2.6), z, lift: 0.08)
            let run = SIMD3<Float>(dice.next(-0.6, 0.6), dice.next(0, 0.12), dice.next(1, 2.2))
            let to = from + run
            beachStem(from, to, low: 0.11, high: 0.06, into: &wood)
            let fork = from + run * 0.55
            beachStem(fork, fork + SIMD3<Float>(dice.next(-0.5, 0.5), 0.3, 0.35), low: 0.05, high: 0.02, into: &wood)
        }
    }

    /// A lumpy rounded body, for rocks, bushes and coconuts.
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
    private static func beachIslet(_ at: SIMD3<Float>, size: Float, palm: Bool, _ dice: inout Dice, rock: inout BeachMesh, leaf: inout BeachMesh, wood: inout BeachMesh) {
        beachLump(at, SIMD3<Float>(size, size * 0.55, size * 0.8), seed: size * 3, cols: 16, rows: 9, into: &rock)
        for i in 0..<4 {
            let angle: Float = Float(i) * 1.7 + dice.next(-0.4, 0.4)
            let small: Float = size * dice.next(0.25, 0.45)
            let spot = at + SIMD3<Float>(cos(angle) * size, small * 0.1, sin(angle) * size * 0.7)
            beachLump(spot, SIMD3<Float>(small, small * 0.75, small), seed: Float(i) + size, cols: 10, rows: 6, into: &rock)
        }
        let top = at + SIMD3<Float>(0, size * 0.48, 0)
        for i in 0..<9 {
            let turn: Float = Float(i) * 0.7 + dice.next(-0.3, 0.3)
            let turned = simd_quatf(angle: turn, axis: SIMD3<Float>(0, 1, 0)) * simd_quatf(angle: dice.next(0.1, 0.9), axis: SIMD3<Float>(0, 0, 1))
            beachFrond(top, turned, size: size * 0.32, leaves: 9, into: &leaf)
        }
        if palm {
            let lean = SIMD3<Float>(dice.next(-1.6, 1.6), 0, 0.4)
            beachPalm(top, tall: size * 1.6, lean: lean, &dice, leaf: &leaf, wood: &wood)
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
        sand.sheet(40, 4, flat: 0.5) { u, v in
            let out: Float = 1.06 - 1.06 * v
            return oval(u, out, 0.2 * (1 - out * out))
        }
        surf.sheet(40, 1) { u, v in
            oval(u, 1.07 - 0.09 * v, 0.012)
        }
    }

    // MARK: Beach islands

    /// A green island with a volcano's hollow flanks and a lower shoulder, rough with trees along its skyline.
    private static func beachIsle(x: Float, z: Float, wide: Float, deep: Float, high: Float, peak: Float, seed: UInt64, jungle: inout BeachMesh) {
        jungle.sheet(72, 14) { u, v in
            let main: Float = pow(max(0, 1 - abs(u - peak) / 0.46), 1.6)
            let other: Float = peak > 0.5 ? 0.2 : 0.78
            let shoulder: Float = 0.45 * pow(max(0, 1 - abs(u - other) / 0.26), 1.2)
            let ends: Float = sin(u * Float.pi)
            let across: Float = pow(max(0, sin(v * Float.pi)), 0.85)
            let px = Int(u * 255), py = Int(v * 255)
            let gully: Float = noise(px, py, side: 256, cells: 11, seed: seed) - 0.5
            let trees: Float = noise(px, py, side: 256, cells: 48, seed: seed + 1) - 0.5
            let body: Float = max(main, shoulder) + 0.12 * ends
            let rough: Float = 1 + 0.35 * gully + 0.16 * trees
            let y: Float = high * body * across * rough
            let depth: Float = deep * (0.25 + 0.75 * ends)
            return SIMD3<Float>(x + (u - 0.5) * wide, y - 0.4, z + (0.5 - v) * depth)
        }
    }

    // MARK: Beach surfaces

    /// Dry sand, two metres to a picture: soft ripples along the shore and fine grain. `tone` is a screen colour.
    private static func beachSand(_ tone: SIMD3<Float>) -> SCNMaterial {
        let side = 256
        return textured(side: side, across: 1, along: 1, relief: 1.1, height: { x, y in
            let bend: Float = noise(x, y, side: side, cells: 5, seed: 3) * 1.6 + noise(x, y, side: side, cells: 13, seed: 4) * 0.4
            let phase: Float = Float(x) / Float(side) * 14 + bend
            let wave: Float = 0.5 + 0.5 * sin(phase * 2 * Float.pi)
            let grain: Float = noise(x, y, side: side, cells: 110, seed: 5)
            return 0.2 + 0.4 * wave + 0.25 * grain
        }, color: { x, y, h in
            let speck: Float = (noise(x, y, side: side, cells: 128, seed: 6) - 0.5) * 0.08
            let patch: Float = (noise(x, y, side: side, cells: 4, seed: 7) - 0.5) * 0.06
            let shade: Float = 0.92 + 0.12 * h + speck + patch
            return tone * shade
        }, rough: { _, _, h in 0.97 - 0.08 * h })
    }

    /// Weathered shore rock: blotched and pitted. `tone` is a screen colour.
    private static func beachStone(_ tone: SIMD3<Float>) -> SCNMaterial {
        let side = 256
        return textured(side: side, across: 3, along: 2, relief: 1.6, height: { x, y in
            let broad: Float = noise(x, y, side: side, cells: 9, seed: 31)
            let pit: Float = noise(x, y, side: side, cells: 44, seed: 32)
            return 0.6 * broad + 0.4 * pit
        }, color: { x, y, h in
            let blotch: Float = (noise(x, y, side: side, cells: 5, seed: 33) - 0.5) * 0.18
            let shade: Float = 0.78 + 0.4 * h + blotch
            return tone * shade
        }, rough: { _, _, h in 0.94 - 0.14 * h })
    }
}
#endif
