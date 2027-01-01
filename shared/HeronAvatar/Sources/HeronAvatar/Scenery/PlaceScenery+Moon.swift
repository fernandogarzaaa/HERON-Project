import CoreGraphics
import Foundation
import SceneKit
import simd

extension PlaceScenery {
    /// The surface of the Moon: grey regolith with craters, stones and boot tracks, a lander, crater rims far off, a black sky
    /// with stars, and the Earth. There is no air, so nothing fades with distance.
    static func moon(_ p: Palette) -> Built {
        let root = SCNNode()

        // Grey, with a little of the hour's own ground colour, and darker when that colour is darker.
        let weight = SIMD3<Float>(0.2126, 0.7152, 0.0722)
        let dim: Float = min(1, 0.66 + simd_dot(p.ground, weight) * 1.1)
        let tone = simd_mix(SIMD3<Float>(0.15, 0.151, 0.156), p.ground * 0.45, SIMD3<Float>(repeating: 0.18)) * dim

        // Craters as x, z, radius. The near ones are small and keep clear of where characters stand.
        let craters: [SIMD3<Float>] = [
            SIMD3(-1.75, 1.5, 0.45), SIMD3(1.9, 1.1, 0.32), SIMD3(0.9, 3.9, 0.24), SIMD3(-3.8, 2.6, 0.7), SIMD3(3.3, 3.5, 0.5),
            SIMD3(0.1, -6.4, 0.65), SIMD3(2.6, -5.7, 0.8), SIMD3(-2.6, -6.7, 0.95), SIMD3(-5.2, -8, 1.1), SIMD3(4.9, -4, 0.9),
            SIMD3(-1.2, -14, 1.4), SIMD3(2.1, -16.6, 1.8), SIMD3(-8, -15, 1.7), SIMD3(8.5, -13, 1.6),
            SIMD3(-9, -31, 4), SIMD3(5, -29, 3), SIMD3(9, -44, 6), SIMD3(-17, -57, 11), SIMD3(13, -82, 15),
            SIMD3(-31, -25, 8), SIMD3(28, -31, 9), SIMD3(-4, -104, 14), SIMD3(-55, -95, 20), SIMD3(52, -120, 18)]

        // The ground is one surface with the craters pressed into it. Points lie close where the camera is near.
        let land = moonLand(craters)
        var ground = MoonMesh()
        ground.grid(land.points, shades: land.shades, columns: land.across.count, tile: 3)
        let dust = moonRegolith(tone)
        let floor = SCNNode(geometry: ground.geometry(dust))
        floor.renderingOrder = -1
        root.addChildNode(floor)

        // Stones. A few shapes, turned and stretched, then merged so each group is drawn in one go.
        let stone = moonStone(tone * 1.08)
        var dice = Dice(23)
        var boulders: [SCNGeometry] = [], cobbles: [SCNGeometry] = [], pebbles: [SCNGeometry] = []
        for i in 0..<3 { boulders.append(moonRock(&dice, detail: 2, seed: UInt32(11 + i), stone)) }
        for i in 0..<4 { cobbles.append(moonRock(&dice, detail: 1, seed: UInt32(31 + i), stone)) }
        for i in 0..<4 { pebbles.append(moonRock(&dice, detail: 0, seed: UInt32(51 + i), stone)) }

        // x, z, size.
        var stones: [SIMD3<Float>] = [
            // The few big ones, placed by hand to frame the view without hiding anyone.
            SIMD3(-4.3, -3.6, 0.46), SIMD3(-4.9, -3, 0.2), SIMD3(4.4, -8.6, 0.58), SIMD3(3.8, -9.3, 0.22), SIMD3(-4.6, -15.5, 0.75),
            SIMD3(3.4, -21.5, 0.9), SIMD3(2.5, -22.3, 0.3), SIMD3(-9, -24, 1.3), SIMD3(11, -19, 1.1), SIMD3(-2, -34, 1.2), SIMD3(7, -55, 2.2)]
        // Small stones all over the near ground, where the camera can see each one.
        for _ in 0..<210 {
            let x = dice.next(-4.5, 4.5), z = dice.next(-14, 6), pick = dice.next(0, 1)
            stones.append(SIMD3(x, z, 0.012 + pick * pick * pick * 0.085))
        }
        // Thrown out of the craters: most lie on and just outside the rim.
        for (n, crater) in craters.enumerated() where n < 18 {
            let count = min(12, Int(crater.z * 2) + 4)
            for _ in 0..<count {
                let angle = dice.next(0, 6.283), out: Float = crater.z * dice.next(0.95, 1.6), pick = dice.next(0, 1)
                let size: Float = (0.018 + pick * pick * pick * 0.2) * (crater.z > 3 ? 2.4 : 1)
                stones.append(SIMD3(crater.x + cos(angle) * out, crater.y + sin(angle) * out, size))
            }
        }
        // And farther out.
        for _ in 0..<70 {
            let x = dice.next(-26, 26), z = dice.next(-80, -14), pick = dice.next(0, 1)
            stones.append(SIMD3(x, z, 0.08 + pick * pick * pick * pick * 0.8))
        }

        // Where characters and their homes are, so no stone pokes through one.
        let homes: [SIMD2<Float>] = [SIMD2(0, 0), SIMD2(-1.1, -3.2), SIMD2(1.34, -2.7), SIMD2(0.7, -9.2), SIMD2(-2.7, -11.5), SIMD2(3, -11),
                                     SIMD2(-1.8, -2.35), SIMD2(1.8, -2.35), SIMD2(-0.95, -4.3), SIMD2(0.95, -4.3)]
        let near = SCNNode(), far = SCNNode()
        var contact = MoonMesh()
        var triangles = 0
        for one in stones {
            let x = one.x, z = one.y
            var size = one.z
            // Nothing that stands up between the camera and the characters, or on a home.
            if z > -0.5 && abs(x) < 3 { size = min(size, 0.045) }
            if size > 0.07 && homes.contains(where: { simd_distance($0, SIMD2(x, z)) < 1.25 }) { continue }
            let shapes = size > 0.4 ? boulders : size > 0.075 ? cobbles : pebbles
            // A hard limit on what the stones may cost.
            let cost = size > 0.4 ? 320 : size > 0.075 ? 80 : 20
            if triangles + cost > 17_000 { continue }
            triangles += cost
            let rock = SCNNode(geometry: shapes[Int(dice.next(0, Float(shapes.count) - 0.001))])
            let wide = dice.next(0.85, 1.35), high = dice.next(0.55, 0.9), long = dice.next(0.8, 1.15)
            rock.simdScale = SIMD3(size * wide, size * high, size * long)
            let y = land.height(x, z)
            // Sunk into the dust.
            rock.simdPosition = SIMD3(x, y + size * high * 0.3, z)
            rock.simdEulerAngles = SIMD3(dice.next(-0.25, 0.25), dice.next(0, 6.283), dice.next(-0.25, 0.25))
            if z > -26 { near.addChildNode(rock) } else { far.addChildNode(rock) }
            if size > 0.035 && z > -40 { contact.patch(land, x: x, z: z, wide: size * 2.7, long: size * 2.4, turn: 0, lift: 0.006) }
        }
        let nearStones = near.flattenedClone()
        root.addChildNode(nearStones)
        root.addChildNode(far.flattenedClone())

        // Trails of boot prints: from the lander toward the front, and one past Heron's left.
        var tracks = MoonMesh()
        moonTrail(&tracks, land, [SIMD2(-3.3, -18), SIMD2(-1.6, -13), SIMD2(0.1, -10.8), SIMD2(-0.2, -8), SIMD2(-1.7, -5.4), SIMD2(-2.3, -2), SIMD2(-1.2, 0.4), SIMD2(-1, 2.6), SIMD2(-1.9, 5.6)])
        moonTrail(&tracks, land, [SIMD2(3.9, 2.4), SIMD2(2.4, -0.4), SIMD2(2.8, -3.4), SIMD2(2.3, -7.4), SIMD2(1.9, -10)])

        // The lander that made them, and a small instrument left out.
        let lander = moonLander(tone, night: p.night)
        lander.simdPosition = SIMD3(-3.5, land.height(-3.5, -20) - 0.04, -20)
        lander.simdEulerAngles.y = 0.5
        let landerParts = lander.flattenedClone()
        root.addChildNode(landerParts)
        for i in 0..<4 {
            let angle = Float(i) * Float.pi / 2 + Float.pi / 4 - 0.5
            contact.patch(land, x: -3.5 + cos(angle) * 1.9, z: -20 + sin(angle) * 1.9, wide: 1.1, long: 1.1, turn: 0, lift: 0.012)
        }
        let probe = moonProbe(tone)
        probe.simdPosition = SIMD3(3.2, land.height(3.2, -13.2), -13.2)
        probe.simdEulerAngles.y = -0.4
        let probeParts = probe.flattenedClone()
        root.addChildNode(probeParts)
        contact.patch(land, x: 3.2, z: -13.2, wide: 0.8, long: 0.7, turn: 0, lift: 0.01)

        root.addChildNode(SCNNode(geometry: contact.geometry(moonDecal(moonContactPicture()))))
        root.addChildNode(SCNNode(geometry: tracks.geometry(moonDecal(moonPrintPicture()))))

        // Three lines of hills and crater walls. Low where the Earth stands above them.
        root.addChildNode(moonRange(at: -96, deep: 20, width: 240, tall: 3.4, seed: 131, wall: 0, material: dust))
        root.addChildNode(moonRange(at: -185, deep: 36, width: 380, tall: 6, seed: 147, wall: -34, material: dust))
        root.addChildNode(moonRange(at: -310, deep: 34, width: 560, tall: 13, seed: 159, wall: 90, material: dust))

        root.addChildNode(moonStars())
        // Low and to the right, under the app's top bar on a tall screen and clear of the hills.
        root.addChildNode(moonEarth(at: SIMD3(33.4, 22.4, -390), radius: 10))

        settle(root)
        // The sun is the one lamp with shadows: what stands near throws hard ones on the dust.
        for thing in [nearStones, landerParts, probeParts] {
            thing.enumerateHierarchy { node, _ in node.castsShadow = true }
        }

        // No air: the sky is black down to the ground and the fog starts beyond everything.
        let black = p.top * 0.35
        return Built(node: root, sky: moonSky(shown(black)), air: OfficeColor(rgb: black).platformColor, airFrom: 900, airTo: 4000)
    }

    // MARK: Ground

    /// The ground's points, their shade, and how to find the height between them.
    fileprivate struct MoonLand {
        /// Left to right.
        let across: [Float]
        /// Near to far, so z falls.
        let along: [Float]
        let points: [SIMD3<Float>]
        let shades: [Float]

        func height(_ x: Float, _ z: Float) -> Float {
            var c = 0, r = 0
            while c < across.count - 2 && across[c + 1] < x { c += 1 }
            while r < along.count - 2 && along[r + 1] > z { r += 1 }
            let u: Float = max(0, min(1, (x - across[c]) / (across[c + 1] - across[c])))
            let v: Float = max(0, min(1, (along[r] - z) / (along[r] - along[r + 1])))
            let n = across.count
            let front: Float = points[r * n + c].y + (points[r * n + c + 1].y - points[r * n + c].y) * u
            let back: Float = points[(r + 1) * n + c].y + (points[(r + 1) * n + c + 1].y - points[(r + 1) * n + c].y) * u
            return front + (back - front) * v
        }
    }

    private static func moonLand(_ craters: [SIMD3<Float>]) -> MoonLand {
        var half: [Float] = [0]
        var reach: Float = 0
        while reach < 180 {
            reach += max(0.19, (reach - 3.5) * 0.19)
            half.append(reach)
        }
        let across: [Float] = half.dropFirst().reversed().map { -$0 } + half
        var along: [Float] = []
        var z: Float = 9
        while z > -345 {
            along.append(z)
            z -= max(0.19, (-z - 13) * 0.095)
        }
        along.append(-345)
        var points: [SIMD3<Float>] = [], shades: [Float] = []
        points.reserveCapacity(across.count * along.count)
        shades.reserveCapacity(across.count * along.count)
        for deep in along {
            for x in across {
                let here = moonGround(x, deep, craters)
                points.append(SIMD3(x, here.x, deep))
                shades.append(here.y)
            }
        }
        return MoonLand(across: across, along: along, points: points, shades: shades)
    }

    /// The height of the land at a point, and how light the dust is there (1 is the usual grey).
    private static func moonGround(_ x: Float, _ z: Float, _ craters: [SIMD3<Float>]) -> SIMD2<Float> {
        // Never quite flat, but only by a finger where characters stand.
        var high: Float = (moonValue(SIMD3(x * 1.1, z * 1.1, 0), 3) - 0.5) * 0.03 + (moonValue(SIMD3(x * 3.4, z * 3.4, 0), 5) - 0.5) * 0.012
        // Long swells farther out.
        let away: Float = max(0, min(1, max(-z - 16, abs(x) - 7) / 16))
        high += away * ((moonValue(SIMD3(x * 0.09, z * 0.09, 0), 7) - 0.5) * 1.1 + (moonValue(SIMD3(x * 0.28, z * 0.28, 0), 9) - 0.5) * 0.3)
        // Patches of darker and lighter dust at several sizes, so the repeating picture does not show.
        var shade: Float = 1 + (moonValue(SIMD3(x * 0.07, z * 0.07, 0), 11) - 0.5) * 0.34
        shade += (moonValue(SIMD3(x * 0.45, z * 0.45, 0), 13) - 0.5) * 0.24 + (moonValue(SIMD3(x * 1.7, z * 1.7, 0), 15) - 0.5) * 0.14
        // Toward the sun, flat on the ground.
        let sun = simd_normalize(SIMD2<Float>(5, 11))
        for crater in craters {
            let radius = crater.z, dx = x - crater.x, dz = z - crater.y
            var d: Float = (dx * dx + dz * dz).squareRoot() / radius
            if d > 2.2 { continue }
            // No crater is a perfect circle.
            d *= 1 + (moonValue(SIMD3(dx / radius * 2.3, dz / radius * 2.3, crater.x), 17) - 0.5) * 0.22
            let lip: Float = radius * 0.1 * exp(-(d - 1) * (d - 1) / 0.06)
            let bowl: Float = d < 1 ? radius * 0.28 * (1 - d * d) : 0
            high += lip - bowl
            // Fresh pale dust thrown over the rim.
            shade += 0.26 * exp(-(d - 1.12) * (d - 1.12) / 0.07)
            if d < 1.08 {
                // The wall on the sun's side keeps the light out of that part of the bowl. The edge is hard: there is no air.
                let sx = dx + sun.x * radius * 1.02, sz = dz + sun.y * radius * 1.02
                let q: Float = (sx * sx + sz * sz).squareRoot() / radius
                let hidden: Float = max(0, min(1, (q - 0.95) / 0.12)) * max(0, min(1, (1.08 - d) / 0.14))
                shade *= 1 - 0.7 * hidden
                shade *= 1 - 0.14 * max(0, 1 - d)
            }
        }
        return SIMD2(high, shade)
    }

    /// A value from 0 to 1 that changes smoothly through space.
    private static func moonValue(_ at: SIMD3<Float>, _ seed: UInt32) -> Float {
        let low = SIMD3<Float>(at.x.rounded(.down), at.y.rounded(.down), at.z.rounded(.down))
        let t = at - low
        let s = t * t * (SIMD3<Float>(repeating: 3) - 2 * t)
        let x = Int(low.x), y = Int(low.y), z = Int(low.z)
        func corner(_ dx: Int, _ dy: Int, _ dz: Int) -> Float {
            var h = UInt32(truncatingIfNeeded: x + dx) &* 374_761_393 &+ UInt32(truncatingIfNeeded: y + dy) &* 668_265_263
            h = h &+ UInt32(truncatingIfNeeded: z + dz) &* 1_440_662_683 &+ seed &* 2_246_822_519
            h = (h ^ (h >> 13)) &* 1_274_126_177
            h ^= h >> 16
            return Float(h & 0xFFFF) / 65535
        }
        let a: Float = corner(0, 0, 0) + (corner(1, 0, 0) - corner(0, 0, 0)) * s.x
        let b: Float = corner(0, 1, 0) + (corner(1, 1, 0) - corner(0, 1, 0)) * s.x
        let c: Float = corner(0, 0, 1) + (corner(1, 0, 1) - corner(0, 0, 1)) * s.x
        let d: Float = corner(0, 1, 1) + (corner(1, 1, 1) - corner(0, 1, 1)) * s.x
        let front: Float = a + (b - a) * s.y, back: Float = c + (d - c) * s.y
        return front + (back - front) * s.z
    }

    /// Triangles gathered into one geometry. `shades` multiply the material's own colour.
    fileprivate struct MoonMesh {
        var places: [SCNVector3] = [], normals: [SCNVector3] = []
        var marks: [CGPoint] = []
        var colors: [SIMD4<Float>] = []
        var corners: [UInt32] = []

        /// A surface through rows of points. Rows run from near to far, each from left to right.
        /// `tile` is how many metres one picture of the material covers.
        mutating func grid(_ points: [SIMD3<Float>], shades: [Float], columns: Int, tile: Float) {
            let rows = points.count / columns, base = places.count
            for r in 0..<rows {
                for c in 0..<columns {
                    let here = points[r * columns + c]
                    let left = points[r * columns + max(0, c - 1)], right = points[r * columns + min(columns - 1, c + 1)]
                    let front = points[max(0, r - 1) * columns + c], back = points[min(rows - 1, r + 1) * columns + c]
                    let n = simd_normalize(simd_cross(right - left, back - front))
                    places.append(SCNVector3(here))
                    normals.append(SCNVector3(n))
                    marks.append(CGPoint(x: CGFloat(here.x / tile), y: CGFloat(here.z / tile)))
                    let shade = shades[r * columns + c]
                    colors.append(SIMD4<Float>(shade, shade, shade, 1))
                }
            }
            for r in 0..<(rows - 1) {
                for c in 0..<(columns - 1) {
                    let a = UInt32(base + r * columns + c), b = a + 1, d = a + UInt32(columns), e = d + 1
                    corners.append(contentsOf: [a, b, d, b, e, d])
                }
            }
        }

        /// A picture laid flat on the ground, following it.
        mutating func patch(_ land: MoonLand, x: Float, z: Float, wide: Float, long: Float, turn: Float, lift: Float) {
            let base = UInt32(places.count)
            let right = SIMD2<Float>(cos(turn), -sin(turn)) * (wide / 2), ahead = SIMD2<Float>(-sin(turn), -cos(turn)) * (long / 2)
            for j in 0..<3 {
                for i in 0..<3 {
                    let at = SIMD2<Float>(x, z) + right * Float(i - 1) + ahead * Float(j - 1)
                    places.append(SCNVector3(SIMD3<Float>(at.x, land.height(at.x, at.y) + lift, at.y)))
                    normals.append(SCNVector3(SIMD3<Float>(0, 1, 0)))
                    marks.append(CGPoint(x: CGFloat(i) / 2, y: 1 - CGFloat(j) / 2))
                    colors.append(SIMD4<Float>(1, 1, 1, 1))
                }
            }
            for j in 0..<2 {
                for i in 0..<2 {
                    let a = base + UInt32(j * 3 + i), b = a + 1, d = a + 3, e = d + 1
                    corners.append(contentsOf: [a, b, d, b, e, d])
                }
            }
        }

        func geometry(_ material: SCNMaterial) -> SCNGeometry {
            let data = colors.withUnsafeBufferPointer { Data(buffer: $0) }
            let shades = SCNGeometrySource(data: data, semantic: .color, vectorCount: colors.count, usesFloatComponents: true,
                                           componentsPerVector: 4, bytesPerComponent: 4, dataOffset: 0, dataStride: MemoryLayout<SIMD4<Float>>.stride)
            let shape = SCNGeometry(sources: [SCNGeometrySource(vertices: places), SCNGeometrySource(normals: normals), SCNGeometrySource(textureCoordinates: marks), shades],
                                    elements: [SCNGeometryElement(indices: corners, primitiveType: .triangles)])
            shape.materials = [material]
            return shape
        }
    }

    /// Powdery dust: clods, grain, small pits with rims and grit lying on top.
    private static func moonRegolith(_ tone: SIMD3<Float>) -> SCNMaterial {
        let side = 512
        var dice = Dice(19)
        var high = [Float](repeating: 0.5, count: side * side)
        var speck = [Float](repeating: 0, count: side * side)
        for y in 0..<side {
            for x in 0..<side {
                let i = y * side + x
                let lumps: Float = noise(x, y, side: side, cells: 11, seed: 3) - 0.5
                let clods: Float = noise(x, y, side: side, cells: 43, seed: 5) - 0.5
                let crumbs: Float = noise(x, y, side: side, cells: 128, seed: 7) - 0.5
                let grain: Float = dice.next(-1, 1)
                high[i] += lumps * 0.22 + clods * 0.13 + crumbs * 0.06 + grain * 0.014
                speck[i] = grain * 0.07 + crumbs * 0.12 + lumps * 0.1
            }
        }
        // Pits are pressed in with a small rim; grit stands up and is a shade lighter or darker.
        for n in 0..<900 {
            let pebble = n % 3 != 0
            let cx = Int(dice.next(0, 511)), cy = Int(dice.next(0, 511))
            let radius: Float = pebble ? 1.2 + dice.next(0, 1) * dice.next(0, 1) * 4.5 : dice.next(2.5, 15) * dice.next(0.35, 1)
            let shift: Float = dice.next(-0.08, 0.2)
            let span = Int(radius * 1.5) + 1
            for dy in -span...span {
                for dx in -span...span {
                    let d: Float = Float(dx * dx + dy * dy).squareRoot() / radius
                    if d >= 1.5 { continue }
                    let i = ((cy + dy + side) % side) * side + (cx + dx + side) % side
                    if pebble {
                        if d < 1 {
                            high[i] += (1 - d * d).squareRoot() * radius * 0.04
                            speck[i] += shift
                        }
                    } else if d < 1 {
                        high[i] -= (1 - d * d) * radius * 0.022
                        speck[i] -= (1 - d) * 0.06
                    } else {
                        high[i] += (1.5 - d) * (d - 1) * radius * 0.05
                        speck[i] += (1.5 - d) * 0.07
                    }
                }
            }
        }
        let base = shown(tone)
        let material = textured(side: side, across: 1, along: 1, relief: 2.6,
                                height: { x, y in high[y * side + x] },
                                color: { x, y, _ in base * (1 + speck[y * side + x]) },
                                rough: { _, _, _ in 0.97 })
        // Dust has no shine at all. A glossy model would turn the far ground pale where it is seen almost edge on.
        material.lightingModel = .lambert
        return material
    }

    // MARK: Stones

    private static func moonStone(_ tone: SIMD3<Float>) -> SCNMaterial {
        let side = 256
        let base = shown(tone)
        let material = textured(side: side, across: 1, along: 1, relief: 2.4,
                                height: { x, y in noise(x, y, side: side, cells: 5, seed: 61) * 0.55 + noise(x, y, side: side, cells: 19, seed: 63) * 0.3
                                    + noise(x, y, side: side, cells: 64, seed: 65) * 0.15 },
                                color: { x, y, h in
                                    let fleck = noise(x, y, side: side, cells: 90, seed: 67)
                                    let light: Float = 0.72 + h * 0.55 + (fleck > 0.74 ? 0.22 : 0) - (fleck < 0.22 ? 0.16 : 0)
                                    return base * light
                                },
                                rough: { _, _, h in 0.85 + h * 0.12 })
        material.lightingModel = .lambert
        return material
    }

    /// A broken stone of radius about 1: a ball pushed in and out, with a few flat faces where pieces have split off.
    private static func moonRock(_ dice: inout Dice, detail: Int, seed: UInt32, _ material: SCNMaterial) -> SCNGeometry {
        let t: Float = 1.618
        let tips: [SIMD3<Float>] = [SIMD3(-1, t, 0), SIMD3(1, t, 0), SIMD3(-1, -t, 0), SIMD3(1, -t, 0),
                                    SIMD3(0, -1, t), SIMD3(0, 1, t), SIMD3(0, -1, -t), SIMD3(0, 1, -t),
                                    SIMD3(t, 0, -1), SIMD3(t, 0, 1), SIMD3(-t, 0, -1), SIMD3(-t, 0, 1)]
        let faces: [Int] = [0, 11, 5, 0, 5, 1, 0, 1, 7, 0, 7, 10, 0, 10, 11,
                            1, 5, 9, 5, 11, 4, 11, 10, 2, 10, 7, 6, 7, 1, 8,
                            3, 9, 4, 3, 4, 2, 3, 2, 6, 3, 6, 8, 3, 8, 9,
                            4, 9, 5, 2, 4, 11, 6, 2, 10, 8, 6, 7, 9, 8, 1]
        var ball: [SIMD3<Float>] = faces.map { simd_normalize(tips[$0]) }
        for _ in 0..<detail {
            var finer: [SIMD3<Float>] = []
            for first in stride(from: 0, to: ball.count, by: 3) {
                let a = ball[first], b = ball[first + 1], c = ball[first + 2]
                let ab = simd_normalize(a + b), bc = simd_normalize(b + c), ca = simd_normalize(c + a)
                finer.append(contentsOf: [a, ab, ca, ab, b, bc, ca, bc, c, ab, bc, ca])
            }
            ball = finer
        }
        var cuts: [(way: SIMD3<Float>, at: Float)] = []
        for _ in 0..<6 {
            let way = SIMD3<Float>(dice.next(-1, 1), dice.next(-0.6, 1), dice.next(-1, 1))
            cuts.append((way: simd_normalize(way), at: dice.next(0.62, 0.9)))
        }
        func shape(_ way: SIMD3<Float>) -> SIMD3<Float> {
            let big: Float = moonValue(way * 1.4, seed) - 0.5, small: Float = moonValue(way * 3.6, seed &+ 1) - 0.5
            var point = way * (1 + big * 0.7 + small * 0.25)
            for cut in cuts {
                let over: Float = simd_dot(point, cut.way) - cut.at
                if over > 0 { point -= cut.way * over }
            }
            return point
        }
        let points = ball.map { shape($0) }
        var mesh = MoonMesh()
        for first in stride(from: 0, to: points.count, by: 3) {
            let a = points[first], b = points[first + 1], c = points[first + 2]
            var face = simd_cross(b - a, c - a)
            face = simd_length(face) > 0.000001 ? simd_normalize(face) : ball[first]
            let flat = SIMD3<Float>(abs(face.x), abs(face.y), abs(face.z))
            for i in first..<(first + 3) {
                let point = points[i]
                mesh.corners.append(UInt32(mesh.places.count))
                mesh.places.append(SCNVector3(point))
                // Mostly flat faces, softened a little so the stone does not look like cut glass.
                mesh.normals.append(SCNVector3(simd_normalize(face * 0.75 + ball[i] * 0.25)))
                // The picture is laid on from whichever side the face looks to.
                let mark: SIMD2<Float> = flat.x > flat.y && flat.x > flat.z ? SIMD2(point.z, point.y) : flat.y > flat.z ? SIMD2(point.x, point.z) : SIMD2(point.x, point.y)
                mesh.marks.append(CGPoint(x: CGFloat(mark.x * 0.55), y: CGFloat(mark.y * 0.55)))
                mesh.colors.append(SIMD4<Float>(1, 1, 1, 1))
            }
        }
        return mesh.geometry(material)
    }

    // MARK: Marks on the ground

    private static func moonDecal(_ picture: CGImage?) -> SCNMaterial {
        let material = SCNMaterial()
        material.lightingModel = .constant
        material.diffuse.contents = picture
        material.diffuse.mipFilter = .linear
        material.diffuse.maxAnisotropy = 8
        material.writesToDepthBuffer = false
        return material
    }

    /// A soft dark ring for where something rests in the dust.
    private static func moonContactPicture() -> CGImage? {
        let side = 64
        var bytes = [UInt8](repeating: 0, count: side * side * 4)
        for y in 0..<side {
            for x in 0..<side {
                let u: Float = (Float(x) + 0.5) / 32 - 1, v: Float = (Float(y) + 0.5) / 32 - 1
                let d: Float = (u * u + v * v).squareRoot()
                let fall: Float = max(0, min(1, (1 - d) / 0.6))
                // Black already, so only how much it covers is needed.
                bytes[(y * side + x) * 4 + 3] = byte(0.6 * fall * fall * (3 - 2 * fall))
            }
        }
        return moonClearPicture(bytes, wide: side, tall: side)
    }

    /// A boot print: a long sole pressed in, with cross ribs, and dust pushed up round it.
    private static func moonPrintPicture() -> CGImage? {
        let wide = 64, tall = 128
        var bytes = [UInt8](repeating: 0, count: wide * tall * 4)
        for y in 0..<tall {
            for x in 0..<wide {
                let u: Float = (Float(x) + 0.5) / Float(wide) * 2 - 1, v: Float = (Float(y) + 0.5) / Float(tall) * 2 - 1
                let across: Float = u / 0.68, along: Float = v / 0.86
                let d: Float = pow(across * across * across * across + along * along * along * along, 0.25)
                let crumbs = noise(x, y, side: 128, cells: 31, seed: 91)
                var dark: Float = 0
                if d < 1 {
                    let rib = sin(v * 24) > 0.1
                    dark = rib ? 0.56 : 0.24
                    // The edge on the sun's side is deepest in shadow.
                    dark += max(0, u) * max(0, d - 0.55) * 0.5
                    dark *= max(0, min(1, (1 - d) / 0.08))
                }
                dark += max(0, 1 - abs(d - 1.12) / 0.3) * crumbs * 0.28
                bytes[(y * wide + x) * 4 + 3] = byte(min(0.75, dark))
            }
        }
        return moonClearPicture(bytes, wide: wide, tall: tall)
    }

    /// Prints left and right of a walked line, a step apart.
    private static func moonTrail(_ mesh: inout MoonMesh, _ land: MoonLand, _ way: [SIMD2<Float>]) {
        var dice = Dice(41)
        var left = false
        var carried: Float = 0
        for i in 1..<way.count {
            let from = way[i - 1], to = way[i]
            let length = simd_distance(from, to)
            let ahead = (to - from) / length
            let aside = SIMD2<Float>(-ahead.y, ahead.x)
            var gone = carried
            while gone < length {
                left.toggle()
                let sway: Float = (left ? 0.13 : -0.13) + dice.next(-0.03, 0.03)
                let at = from + ahead * gone + aside * sway
                let turn = atan2(-ahead.x, -ahead.y) + dice.next(-0.12, 0.12)
                mesh.patch(land, x: at.x, z: at.y, wide: 0.24, long: 0.46, turn: turn, lift: 0.009)
                gone += 0.44 + dice.next(-0.04, 0.04)
            }
            carried = gone - length
        }
    }

    // MARK: Things left there

    /// Crinkled gold foil.
    private static func moonFoil(_ tint: SIMD3<Float>) -> SCNMaterial {
        let side = 256
        let base = shown(tint)
        let material = textured(side: side, across: 2, along: 1, relief: 5,
                                height: { x, y in
                                    let folds: Float = abs(noise(x, y, side: side, cells: 7, seed: 101) - 0.5) * 1.2
                                    return folds + abs(noise(x, y, side: side, cells: 23, seed: 103) - 0.5) * 0.5
                                },
                                color: { x, y, h in base * (0.75 + h * 0.5 + noise(x, y, side: side, cells: 4, seed: 105) * 0.15) },
                                rough: { x, y, _ in 0.28 + noise(x, y, side: side, cells: 9, seed: 107) * 0.25 })
        material.metalness.contents = NSNumber(value: Float(0.85))
        return material
    }

    private static func moonStrut(_ from: SIMD3<Float>, _ to: SIMD3<Float>, _ radius: Float, _ material: SCNMaterial) -> SCNNode {
        let length = simd_distance(from, to)
        let rod = SCNCylinder(radius: CGFloat(radius), height: CGFloat(length))
        rod.radialSegmentCount = 8
        rod.materials = [material]
        let node = SCNNode(geometry: rod)
        node.simdPosition = (from + to) / 2
        node.simdOrientation = simd_quatf(from: SIMD3<Float>(0, 1, 0), to: simd_normalize(to - from))
        return node
    }

    private static func moonDrum(bottom: Float, top: Float, height: Float, sides: Int, _ material: SCNMaterial, at: SIMD3<Float>) -> SCNNode {
        let shape = SCNCone(topRadius: CGFloat(top), bottomRadius: CGFloat(bottom), height: CGFloat(height))
        shape.radialSegmentCount = sides
        shape.materials = [material]
        let node = SCNNode(geometry: shape)
        node.simdPosition = at
        return node
    }

    /// A landing stage on four legs, wrapped in gold foil, with a cabin, a dish and a ladder.
    private static func moonLander(_ tone: SIMD3<Float>, night: Bool) -> SCNNode {
        let lander = SCNNode()
        // `tone` is about 0.15 by day; things made by people are lighter than the dust, and darken with it.
        let light = tone.y / 0.15
        let foil = moonFoil(SIMD3<Float>(0.62, 0.38, 0.1) * light)
        let metal = finish(SIMD3<Float>(0.4, 0.41, 0.43) * light, rough: 0.42, metal: 0.7)
        let white = finish(SIMD3<Float>(0.44, 0.44, 0.43) * light, rough: 0.6)
        let dark = finish(SIMD3<Float>(0.025, 0.025, 0.03) * light, rough: 0.5, metal: 0.4)

        lander.addChildNode(moonDrum(bottom: 1.16, top: 1.16, height: 0.82, sides: 8, foil, at: SIMD3(0, 1.22, 0)))
        lander.addChildNode(moonDrum(bottom: 1.22, top: 1.22, height: 0.07, sides: 8, metal, at: SIMD3(0, 1.66, 0)))
        lander.addChildNode(moonDrum(bottom: 0.5, top: 0.24, height: 0.46, sides: 12, dark, at: SIMD3(0, 0.6, 0)))
        // The cabin above.
        lander.addChildNode(moonDrum(bottom: 0.82, top: 0.64, height: 0.86, sides: 8, white, at: SIMD3(0.05, 2.12, 0)))
        lander.addChildNode(moonDrum(bottom: 0.64, top: 0.3, height: 0.24, sides: 8, metal, at: SIMD3(0.05, 2.67, 0)))
        let pane = finish(SIMD3<Float>(0.02, 0.03, 0.05), rough: 0.12, metal: 0.3)
        if night { pane.emission.contents = platformSRGB(1, 0.78, 0.48) }
        for side in [-1, 1] as [Float] {
            lander.addChildNode(box(0.22, 0.2, 0.04, pane, at: SIMD3(0.05 + side * 0.17, 2.22, 0.73)))
        }
        for i in 0..<4 {
            let angle = Float(i) * Float.pi / 2 + Float.pi / 4
            let out = SIMD3<Float>(cos(angle), 0, sin(angle))
            let foot = out * 1.9 + SIMD3<Float>(0, 0.08, 0)
            lander.addChildNode(moonStrut(foot, out * 1.05 + SIMD3<Float>(0, 1.6, 0), 0.055, foil))
            let knee = out * 1.5 + SIMD3<Float>(0, 0.72, 0)
            for bend in [-0.55, 0.55] as [Float] {
                let hip = SIMD3<Float>(cos(angle + bend) * 1.08, 0.88, sin(angle + bend) * 1.08)
                lander.addChildNode(moonStrut(knee, hip, 0.026, metal))
            }
            lander.addChildNode(moonDrum(bottom: 0.3, top: 0.23, height: 0.08, sides: 16, metal, at: out * 1.9 + SIMD3<Float>(0, 0.04, 0)))
        }
        // The ladder down the front.
        for x in [-0.2, 0.2] as [Float] {
            lander.addChildNode(moonStrut(SIMD3(x, 0.28, 1.62), SIMD3(x, 1.68, 1.18), 0.022, metal))
        }
        for i in 0..<6 {
            let t = Float(i) / 5.5
            lander.addChildNode(moonStrut(SIMD3(-0.2, 0.34 + t * 1.3, 1.6 - t * 0.42), SIMD3(0.2, 0.34 + t * 1.3, 1.6 - t * 0.42), 0.016, metal))
        }
        // A dish on a short arm and a thin mast.
        lander.addChildNode(moonStrut(SIMD3(-0.6, 2.4, 0), SIMD3(-1.1, 2.85, 0.1), 0.02, metal))
        let dish = moonDrum(bottom: 0.07, top: 0.34, height: 0.14, sides: 16, white, at: SIMD3(-1.13, 2.9, 0.12))
        dish.simdEulerAngles = SIMD3(0.7, 0, 0.35)
        lander.addChildNode(dish)
        lander.addChildNode(moonStrut(SIMD3(0.4, 2.65, -0.1), SIMD3(0.55, 3.35, -0.15), 0.012, metal))
        return lander
    }

    /// A small station: a foil-wrapped drum with two sun panels and an aerial.
    private static func moonProbe(_ tone: SIMD3<Float>) -> SCNNode {
        let probe = SCNNode()
        let light = tone.y / 0.15
        let foil = moonFoil(SIMD3<Float>(0.5, 0.5, 0.52) * light)
        let metal = finish(SIMD3<Float>(0.4, 0.41, 0.43) * light, rough: 0.42, metal: 0.7)
        let cells = finish(SIMD3<Float>(0.015, 0.025, 0.07) * light, rough: 0.22, metal: 0.5)
        probe.addChildNode(moonDrum(bottom: 0.2, top: 0.17, height: 0.26, sides: 12, foil, at: SIMD3(0, 0.22, 0)))
        probe.addChildNode(moonDrum(bottom: 0.21, top: 0.1, height: 0.07, sides: 12, metal, at: SIMD3(0, 0.38, 0)))
        for i in 0..<3 {
            let angle = Float(i) * 2.094 + 0.5
            probe.addChildNode(moonStrut(SIMD3(cos(angle) * 0.3, 0, sin(angle) * 0.3), SIMD3(cos(angle) * 0.14, 0.18, sin(angle) * 0.14), 0.014, metal))
        }
        for side in [-1, 1] as [Float] {
            let panel = SCNNode()
            panel.simdPosition = SIMD3(side * 0.5, 0.3, 0)
            panel.simdEulerAngles = SIMD3(0.6, 0, side * -0.08)
            panel.addChildNode(box(0.56, 0.015, 0.36, cells, at: .zero))
            for x in [-0.14, 0, 0.14] as [Float] { panel.addChildNode(box(0.006, 0.019, 0.36, metal, at: SIMD3(x, 0, 0))) }
            panel.addChildNode(box(0.57, 0.022, 0.012, metal, at: SIMD3(0, 0, 0.18)))
            panel.addChildNode(box(0.57, 0.022, 0.012, metal, at: SIMD3(0, 0, -0.18)))
            probe.addChildNode(panel)
        }
        probe.addChildNode(moonStrut(SIMD3(0, 0.4, 0), SIMD3(0.04, 0.98, 0), 0.008, metal))
        return probe
    }

    // MARK: Far off

    /// A line of worn hills and crater walls: it rises from its front foot to a ragged crest and drops behind.
    /// `wall` is where a high stretch of crater wall stands, as x; 0 is none.
    private static func moonRange(at z: Float, deep: Float, width: Float, tall: Float, seed: UInt32, wall: Float, material: SCNMaterial) -> SCNNode {
        let columns = 130
        let rows: [SIMD2<Float>] = [SIMD2(1, 0), SIMD2(0.86, 0.16), SIMD2(0.7, 0.36), SIMD2(0.55, 0.5), SIMD2(0.42, 0.72), SIMD2(0.3, 0.76),
                                    SIMD2(0.16, 0.95), SIMD2(0, 1), SIMD2(-0.25, 0.8), SIMD2(-0.6, 0.35), SIMD2(-0.9, -0.1)]
        // The line from the camera to the Earth crosses this range here.
        let clear: Float = 0.084 * (8 - z), room: Float = 0.075 * (8 - z)
        var points: [SIMD3<Float>] = [], shades: [Float] = []
        for (r, row) in rows.enumerated() {
            for c in 0..<columns {
                let x = (Float(c) / Float(columns - 1) - 0.5) * width
                let along = x / width
                let broad: Float = moonValue(SIMD3(along * 7, 0, 0), seed), fine: Float = moonValue(SIMD3(along * 23, 0, 0), seed &+ 1)
                var crest: Float = tall * (0.25 + broad * broad * 1.1 + fine * 0.2)
                if wall != 0 { crest += tall * 0.65 * exp(-(x - wall) * (x - wall) / (width * width * 0.006)) }
                let toEarth: Float = (x - clear) / room
                crest *= 1 - 0.75 * exp(-toEarth * toEarth)
                // Gullies and shoulders, so the slopes have shapes for the light to find.
                let lumps: Float = moonValue(SIMD3(along * 40, Float(r) * 0.75, 0), seed &+ 2) - 0.5
                let grit: Float = moonValue(SIMD3(along * 110, Float(r) * 1.9, 0), seed &+ 3) - 0.5
                let y: Float = crest * row.y + tall * (lumps * 0.24 + grit * 0.08) * max(0, row.y) - 0.35
                points.append(SIMD3(x, r == 0 ? -0.9 : y, z + deep * row.x + (lumps * 0.5 + grit * 0.15) * deep * 0.4))
                let patch: Float = moonValue(SIMD3(along * 17, Float(r) * 0.4, 0), seed &+ 4)
                shades.append(r == 0 ? 1 : 0.78 + patch * 0.4 + grit * 0.3 + (row.y > 0.9 ? 0.1 : 0))
            }
        }
        var mesh = MoonMesh()
        mesh.grid(points, shades: shades, columns: columns, tile: 14)
        return SCNNode(geometry: mesh.geometry(material))
    }

    /// Stars as single dots, so they stay sharp however large the sky is shown.
    private static func moonStars() -> SCNNode {
        let stars = SCNNode()
        var dice = Dice(29)
        let kinds: [(count: Int, size: CGFloat, color: SIMD3<Float>)] = [
            (900, 0.7, SIMD3(0.42, 0.45, 0.52)), (320, 1.1, SIMD3(0.72, 0.74, 0.8)), (60, 1.7, SIMD3(1, 0.95, 0.86))]
        for kind in kinds {
            var places: [SCNVector3] = []
            var corners: [UInt32] = []
            for n in 0..<kind.count {
                // Most are ahead and low, where the camera looks; the rest all round.
                let turn: Float = n % 3 == 0 ? dice.next(-3.14, 3.14) : dice.next(-0.95, 0.95)
                let up: Float = n % 3 == 0 ? dice.next(0.01, 1.4) : 0.006 + dice.next(0, 1) * dice.next(0, 0.5)
                let way = SIMD3<Float>(sin(turn) * cos(up), sin(up), -cos(turn) * cos(up))
                corners.append(UInt32(places.count))
                places.append(SCNVector3(way * 415))
            }
            let element = SCNGeometryElement(indices: corners, primitiveType: .point)
            element.pointSize = kind.size
            element.minimumPointScreenSpaceRadius = kind.size * 0.8
            element.maximumPointScreenSpaceRadius = kind.size * 1.3
            let shape = SCNGeometry(sources: [SCNGeometrySource(vertices: places)], elements: [element])
            let paint = SCNMaterial()
            paint.lightingModel = .constant
            paint.diffuse.contents = platformSRGB(CGFloat(kind.color.x), CGFloat(kind.color.y), CGFloat(kind.color.z))
            paint.emission.contents = platformSRGB(CGFloat(kind.color.x * 0.4), CGFloat(kind.color.y * 0.4), CGFloat(kind.color.z * 0.4))
            shape.materials = [paint]
            stars.addChildNode(SCNNode(geometry: shape))
        }
        return stars
    }

    /// The Earth as a picture facing the camera: seas, land, ice and swirls of cloud, day on the sun's side and night on the other,
    /// with the thin blue of its air round the lit edge. It makes its own light, so it is the same at every hour.
    private static func moonEarth(at: SIMD3<Float>, radius: Float) -> SCNNode {
        let side = 256, disc: Float = 0.92
        var bytes = [UInt8](repeating: 0, count: side * side * 4)
        // From the upper right, as the sun lights the ground, and far enough round to show the night side.
        let sun = simd_normalize(SIMD3<Float>(0.74, 0.44, 0.5))
        let tilt = simd_quatf(angle: 0.4, axis: simd_normalize(SIMD3<Float>(0.5, 0.2, 1)))
        let spin = simd_quatf(angle: 2.1, axis: SIMD3<Float>(0, 1, 0))
        let blue = SIMD3<Float>(0.36, 0.6, 1)
        func layers(_ at: SIMD3<Float>, _ seed: UInt32) -> Float {
            var sum: Float = 0, part: Float = 0.5, size: Float = 1
            for i in 0..<5 {
                sum += moonValue(at * size, seed &+ UInt32(i)) * part
                part *= 0.5
                size *= 2.07
            }
            return sum / 0.97
        }
        func smooth(_ from: Float, _ to: Float, _ v: Float) -> Float {
            let t: Float = max(0, min(1, (v - from) / (to - from)))
            return t * t * (3 - 2 * t)
        }
        for py in 0..<side {
            for px in 0..<side {
                let u: Float = (Float(px) + 0.5) / Float(side) * 2 - 1, v: Float = 1 - (Float(py) + 0.5) / Float(side) * 2
                let d: Float = (u * u + v * v).squareRoot()
                let cover: Float = max(0, min(1, (disc - d) * Float(side) / 2 + 0.5))
                // The glow of the air just outside the edge.
                let limb: Float = max(0, min(1, simd_dot(SIMD3<Float>(u, v, 0) / max(d, 0.001), sun) * 0.9 + 0.25))
                let halo: Float = d < 1 ? exp(-max(0, d - disc) / 0.022) * 0.6 * limb : 0
                var color = SIMD3<Float>(repeating: 0)
                if cover > 0 {
                    let r: Float = min(1, d / disc)
                    let flat = SIMD2<Float>(u, v) / max(d, 0.001) * r
                    let n = SIMD3<Float>(flat.x, flat.y, max(0, 1 - r * r).squareRoot())
                    let q = spin.act(tilt.act(n))
                    let shape = layers(q * 1.9, 71)
                    let dry = layers(q * 3.3, 79)
                    let sea = smooth(0.52, 0.535, shape)
                    let water = simd_mix(SIMD3<Float>(0.015, 0.09, 0.27), SIMD3<Float>(0.06, 0.25, 0.46), SIMD3<Float>(repeating: smooth(0.4, 0.53, shape)))
                    var ground = simd_mix(SIMD3<Float>(0.12, 0.27, 0.11), SIMD3<Float>(0.6, 0.47, 0.29), SIMD3<Float>(repeating: smooth(0.42, 0.6, dry)))
                    ground *= 0.7 + layers(q * 9, 83) * 0.6
                    var surface = simd_mix(water, ground, SIMD3<Float>(repeating: sea))
                    let ice: Float = smooth(0.8, 0.9, abs(q.y) + (dry - 0.5) * 0.25)
                    surface = simd_mix(surface, SIMD3<Float>(0.9, 0.93, 0.97), SIMD3<Float>(repeating: ice))
                    // Cloud looked up a little to the side of itself is dragged into swirls, longer east to west than north to south.
                    let drag = SIMD3<Float>(moonValue(q * 3.1, 91), moonValue(q * 3.1, 93), moonValue(q * 3.1, 95)) - SIMD3<Float>(repeating: 0.5)
                    let swirl = (q + drag * 0.75) * SIMD3<Float>(2.6, 5.2, 2.6)
                    let cloud = smooth(0.48, 0.72, layers(swirl, 97))
                    surface = simd_mix(surface, SIMD3<Float>(0.94, 0.95, 0.97), SIMD3<Float>(repeating: cloud))
                    let lit = smooth(-0.1, 0.45, simd_dot(n, sun))
                    color = surface * (0.025 + 0.975 * lit)
                    // The sun's glint on open water.
                    let half = simd_normalize(sun + SIMD3<Float>(0, 0, 1))
                    color += SIMD3<Float>(0.5, 0.45, 0.36) * (pow(max(0, simd_dot(n, half)), 40) * (1 - sea) * (1 - cloud))
                    // More air is seen through near the edge.
                    let haze: Float = pow(1 - n.z, 2.2) * (0.1 + 0.9 * lit)
                    color = simd_mix(color, blue, SIMD3<Float>(repeating: min(0.85, haze)))
                }
                let i = (py * side + px) * 4
                let out: Float = halo * (1 - cover)
                let mixed = color * cover + blue * out
                (bytes[i], bytes[i + 1], bytes[i + 2]) = (byte(mixed.x), byte(mixed.y), byte(mixed.z))
                bytes[i + 3] = byte(cover + out)
            }
        }
        let paint = moonDecal(moonClearPicture(bytes, wide: side, tall: side))
        let plane = SCNPlane(width: CGFloat(radius * 2 / disc), height: CGFloat(radius * 2 / disc))
        plane.materials = [paint]
        let earth = SCNNode(geometry: plane)
        earth.simdPosition = at
        earth.simdEulerAngles.y = -0.085
        return earth
    }

    /// A picture with clear parts; each colour is already multiplied by how much it covers.
    private static func moonClearPicture(_ bytes: [UInt8], wide: Int, tall: Int) -> CGImage? {
        guard let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
        return CGImage(width: wide, height: tall, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: wide * 4, space: CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue), provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    /// Black all round with the faint band of the Milky Way. The horizon is the middle row, with no glow on it.
    private static func moonSky(_ black: SIMD3<Float>) -> CGImage {
        let size = CGSize(width: 1024, height: 512)
        return picture(size) { c in
            let space = CGColorSpaceCreateDeviceRGB()
            func ui(_ v: SIMD3<Float>, _ alpha: CGFloat = 1) -> CGColor { CGColor(srgbRed: CGFloat(v.x), green: CGFloat(v.y), blue: CGFloat(v.z), alpha: alpha) }
            c.setFillColor(ui(black))
            c.fill(CGRect(origin: .zero, size: size))
            var dice = Dice(37)
            // The Milky Way: a slanting wave of very faint soft patches.
            let milk = SIMD3<Float>(0.62, 0.68, 0.85)
            if let puff = CGGradient(colorsSpace: space, colors: [ui(milk, 0.022), ui(milk, 0)] as CFArray, locations: [0, 1]) {
                for _ in 0..<520 {
                    let x = dice.next(0, 1024), off = dice.next(-16, 16)
                    let y: Float = 170 + sin(x / 1024 * 6.283 + 1) * 80 + off
                    let r = CGFloat(dice.next(4, 18)), at = CGPoint(x: CGFloat(x), y: CGFloat(y))
                    c.drawRadialGradient(puff, startCenter: at, startRadius: 0, endCenter: at, endRadius: r, options: [])
                }
            }
        }
    }
}
