#if os(iOS)
import HeronAvatar
import HeronPlaces
import SceneKit
import UIKit

extension LakeScenery {
    // MARK: Blossom garden

    /// A still pond with mossy banks, cherry trees in bloom, a red bridge over an inlet, a stone lantern, and hills far off.
    static func garden(_ p: Palette) -> Built {
        var dice = Dice(41)
        let root = SCNNode()

        // Dulled towards grey-green, so the pink mirrored in it reads clearly.
        let mixed = simd_mix(p.colors[5], p.colors[6], SIMD3<Float>(repeating: 0.7))
        let pond = simd_mix(mixed, SIMD3<Float>(0.08, 0.13, 0.09), SIMD3<Float>(repeating: 0.5)) * 0.55
        root.addChildNode(water(pond, mirror: 0.4))

        // One mesh to a surface, so the whole garden costs only a few draws.
        var grass = GardenMesh(), stone = GardenMesh(), bark = GardenMesh(), red = GardenMesh()
        var bloom = GardenMesh(), leaf = GardenMesh(), distant = GardenMesh()
        let round = gardenBall(fine: true), pebble = gardenBall(fine: false)

        gardenBanks(&grass)
        gardenEdges(&dice, ball: pebble, into: &stone)
        gardenTrees(&dice, ball: round, bark: &bark, bloom: &bloom)
        gardenShrubs(&dice, ball: round, leaf: &leaf, bloom: &bloom)
        gardenPines(&dice, ball: round, bark: &bark, leaf: &leaf)
        gardenHedge(&leaf)
        gardenBridge(&red)
        gardenPetals(&dice, into: &bloom)
        gardenFar(&distant)

        // The lantern. Its window is the only thing that glows, and only when the light fails.
        let lit = p.hour == "dusk" || p.night
        let lamp = SIMD3<Float>(-3.1, 0, gardenShore(-3.1) - 0.9)
        let foot = SIMD3<Float>(lamp.x, gardenGround(lamp.x, lamp.z) - 0.05, lamp.z)
        gardenLantern(at: foot, into: &stone)

        let mossy = finish(SIMD3<Float>(0.24, 0.25, 0.21), rough: 0.88)
        let wood = finish(SIMD3<Float>(0.06, 0.035, 0.028), rough: 0.9)
        let lacquer = finish(SIMD3<Float>(0.48, 0.045, 0.025), rough: 0.42)
        let green = finish(SIMD3<Float>(0.035, 0.095, 0.035), rough: 0.85)
        root.addChildNode(grass.node(gardenGrass()))
        root.addChildNode(stone.node(mossy))
        root.addChildNode(bark.node(wood))
        root.addChildNode(red.node(lacquer))
        root.addChildNode(bloom.node(gardenBlossom()))
        root.addChildNode(leaf.node(green))
        root.addChildNode(distant.node(gardenDistant(p)))

        var pane = wood
        if lit {
            pane = finish(SIMD3<Float>(0.3, 0.2, 0.1), rough: 0.6)
            pane.emission.contents = UIColor(red: 1, green: 0.72, blue: 0.38, alpha: 1)
        }
        root.addChildNode(box(0.34, 0.3, 0.34, pane, at: foot + SIMD3<Float>(0, 1.08, 0)))

        settle(root)
        let air = simd_mix(p.low, p.far, SIMD3<Float>(repeating: 0.4))
        let picture = sky(top: shown(p.top), low: shown(p.low), air: shown(air), night: p.night, clouds: p.night ? 0 : 5)
        return Built(node: root, sky: picture, air: OfficeColor(rgb: air).platformColor, airFrom: 30, airTo: p.night ? 520 : 420)
    }

    // MARK: Garden meshes

    /// A ball of triangles about one metre in radius, copied wherever something round stands.
    private struct GardenBall {
        var ways: [SIMD3<Float>]
        var faces: [Int]
    }

    /// Triangles gathered by hand. Counter-clockwise faces the viewer.
    private struct GardenMesh {
        var points: [SCNVector3] = []
        var normals: [SCNVector3] = []
        var spots: [CGPoint] = []
        var indices: [UInt32] = []

        mutating func corner(_ at: SIMD3<Float>, _ out: SIMD3<Float>, _ spot: SIMD2<Float>) {
            points.append(SCNVector3(at.x, at.y, at.z))
            normals.append(SCNVector3(out.x, out.y, out.z))
            spots.append(CGPoint(x: CGFloat(spot.x), y: CGFloat(spot.y)))
        }

        /// A flat triangle.
        mutating func face(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>, spot: SIMD2<Float> = SIMD2<Float>(0, 0)) {
            let first = UInt32(points.count)
            let out = simd_normalize(simd_cross(b - a, c - a))
            corner(a, out, spot)
            corner(b, out, spot + SIMD2<Float>(0.12, 0))
            corner(c, out, spot + SIMD2<Float>(0.06, 0.1))
            indices.append(contentsOf: [first, first + 1, first + 2])
        }

        mutating func quad(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>, _ d: SIMD3<Float>, spot: SIMD2<Float> = SIMD2<Float>(0, 0)) {
            face(a, b, c, spot: spot)
            face(a, c, d, spot: spot)
        }

        /// A smooth sheet of `cols` by `rows` cells. It faces the way "along columns" crossed with "along rows" points.
        mutating func sheet(_ cols: Int, _ rows: Int, point: (Int, Int) -> SIMD3<Float>, spot: (SIMD3<Float>) -> SIMD2<Float>) {
            let wide = cols + 1
            var places: [SIMD3<Float>] = []
            for j in 0...rows {
                for i in 0...cols { places.append(point(i, j)) }
            }
            var order: [Int] = []
            for j in 0..<rows {
                for i in 0..<cols {
                    let a = j * wide + i
                    let b = a + 1, c = a + wide, d = a + wide + 1
                    order.append(contentsOf: [a, b, c, b, d, c])
                }
            }
            var sums = [SIMD3<Float>](repeating: SIMD3<Float>(0, 0, 0), count: places.count)
            for k in stride(from: 0, to: order.count, by: 3) {
                let a = order[k], b = order[k + 1], c = order[k + 2]
                let out = simd_cross(places[b] - places[a], places[c] - places[a])
                sums[a] += out
                sums[b] += out
                sums[c] += out
            }
            let first = points.count
            for k in 0..<places.count {
                let length = simd_length(sums[k])
                let out = length > 0 ? sums[k] / length : SIMD3<Float>(0, 1, 0)
                corner(places[k], out, spot(places[k]))
            }
            for k in order { indices.append(UInt32(first + k)) }
        }

        /// A lump: the ball stretched to `size` and pushed in and out a little.
        mutating func blob(_ ball: GardenBall, at: SIMD3<Float>, size: SIMD3<Float>, uneven: Float, _ dice: inout Dice) {
            let first = points.count
            let shift = SIMD2<Float>(dice.next(0, 1), dice.next(0, 1))
            for way in ball.ways {
                let swell: Float = 1 + dice.next(-uneven, uneven)
                let spot = shift + SIMD2<Float>(way.x + way.z * 0.5, way.y + way.z * 0.3) * 0.4
                corner(at + way * size * swell, simd_normalize(way / size), spot)
            }
            for k in ball.faces { indices.append(UInt32(first + k)) }
        }

        /// Small loose triangles round a lump, so its outline is ragged like leaves or petals.
        mutating func flecks(_ count: Int, at: SIMD3<Float>, size: SIMD3<Float>, wide: Float, _ dice: inout Dice) {
            for _ in 0..<count {
                let x = dice.next(-1, 1), y = dice.next(-0.6, 1), z = dice.next(-0.4, 1)
                let way = simd_normalize(SIMD3<Float>(x, y, z) + SIMD3<Float>(0, 0, 0.01))
                let middle = at + way * size * dice.next(1.04, 1.22)
                let helper = abs(way.y) > 0.9 ? SIMD3<Float>(1, 0, 0) : SIMD3<Float>(0, 1, 0)
                let one = simd_normalize(simd_cross(way, helper))
                let two = simd_cross(way, one)
                let turn = dice.next(0, 6.28), reach = wide * dice.next(0.7, 1.3)
                let u = (one * cos(turn) + two * sin(turn)) * reach
                let v = (two * cos(turn) - one * sin(turn)) * reach
                let b = middle - u * 0.5 + v * 0.75
                let c = middle - u * 0.5 - v * 0.75
                face(middle + u, b, c, spot: SIMD2<Float>(dice.next(0, 1), dice.next(0, 1)))
            }
        }

        /// A round limb that thins from one end to the other.
        mutating func limb(_ from: SIMD3<Float>, _ to: SIMD3<Float>, _ thick: Float, _ thin: Float, sides: Int = 6) {
            let along = simd_normalize(to - from)
            let helper = abs(along.y) > 0.9 ? SIMD3<Float>(1, 0, 0) : SIMD3<Float>(0, 1, 0)
            let one = simd_normalize(simd_cross(along, helper))
            let two = simd_cross(along, one)
            let first = points.count
            for k in 0...sides {
                let a = Float(k) / Float(sides) * 2 * Float.pi
                let out = one * cos(a) + two * sin(a)
                let u = Float(k) / Float(sides)
                corner(from + out * thick, out, SIMD2<Float>(u, 0))
                corner(to + out * thin, out, SIMD2<Float>(u, 1))
            }
            for k in 0..<sides {
                let a = UInt32(first + k * 2)
                indices.append(contentsOf: [a, a + 2, a + 3, a, a + 3, a + 1])
            }
        }

        /// A squared timber from one point to another.
        mutating func beam(_ a: SIMD3<Float>, _ b: SIMD3<Float>, wide: Float, thick: Float) {
            let along = simd_normalize(b - a)
            let helper = abs(along.y) > 0.9 ? SIMD3<Float>(1, 0, 0) : SIMD3<Float>(0, 1, 0)
            let side = simd_normalize(simd_cross(along, helper))
            let up = simd_cross(side, along)
            let s = side * (wide / 2), u = up * (thick / 2)
            let a0 = a - s - u, a1 = a + s - u, a2 = a + s + u, a3 = a - s + u
            let b0 = b - s - u, b1 = b + s - u, b2 = b + s + u, b3 = b - s + u
            quad(a1, b1, b2, a2)
            quad(a0, a3, b3, b0)
            quad(a3, a2, b2, b3)
            quad(a0, b0, b1, a1)
            quad(a0, a1, a2, a3)
            quad(b1, b0, b3, b2)
        }

        func node(_ material: SCNMaterial) -> SCNNode {
            let sources = [SCNGeometrySource(vertices: points), SCNGeometrySource(normals: normals), SCNGeometrySource(textureCoordinates: spots)]
            let faces = SCNGeometryElement(indices: indices, primitiveType: .triangles)
            let shape = SCNGeometry(sources: sources, elements: [faces])
            shape.materials = [material]
            return SCNNode(geometry: shape)
        }
    }

    /// Twenty faces, or eighty when `fine`.
    private static func gardenBall(fine: Bool) -> GardenBall {
        let t: Float = 1.618034
        let raw: [SIMD3<Float>] = [
            SIMD3<Float>(-1, t, 0), SIMD3<Float>(1, t, 0), SIMD3<Float>(-1, -t, 0), SIMD3<Float>(1, -t, 0),
            SIMD3<Float>(0, -1, t), SIMD3<Float>(0, 1, t), SIMD3<Float>(0, -1, -t), SIMD3<Float>(0, 1, -t),
            SIMD3<Float>(t, 0, -1), SIMD3<Float>(t, 0, 1), SIMD3<Float>(-t, 0, -1), SIMD3<Float>(-t, 0, 1)]
        var ways: [SIMD3<Float>] = raw.map { simd_normalize($0) }
        let faces: [Int] = [
            0, 11, 5, 0, 5, 1, 0, 1, 7, 0, 7, 10, 0, 10, 11,
            1, 5, 9, 5, 11, 4, 11, 10, 2, 10, 7, 6, 7, 1, 8,
            3, 9, 4, 3, 4, 2, 3, 2, 6, 3, 6, 8, 3, 8, 9,
            4, 9, 5, 2, 4, 11, 6, 2, 10, 8, 6, 7, 9, 8, 1]
        if !fine { return GardenBall(ways: ways, faces: faces) }
        var halves: [Int: Int] = [:]
        func half(_ a: Int, _ b: Int) -> Int {
            let key = min(a, b) * 100 + max(a, b)
            if let known = halves[key] { return known }
            ways.append(simd_normalize(ways[a] + ways[b]))
            halves[key] = ways.count - 1
            return ways.count - 1
        }
        var small: [Int] = []
        for k in stride(from: 0, to: faces.count, by: 3) {
            let a = faces[k], b = faces[k + 1], c = faces[k + 2]
            let ab = half(a, b), bc = half(b, c), ca = half(c, a)
            small.append(contentsOf: [a, ab, ca, b, bc, ab])
            small.append(contentsOf: [c, ca, bc, ab, bc, ca])
        }
        return GardenBall(ways: ways, faces: small)
    }

    // MARK: Garden ground

    /// Where the far bank meets the water. An inlet cuts back into it right of the middle, for the bridge to cross.
    private static func gardenShore(_ x: Float) -> Float {
        let wobble: Float = 0.7 * sin(x * 0.45) + 0.35 * sin(x * 1.3 + 1)
        let off: Float = (x - 4.2) / 3
        let inlet: Float = max(0, 1 - off * off)
        return -23.6 + wobble - 12 * inlet
    }

    /// Where a side bank meets the water, as a distance from the middle.
    private static func gardenSide(_ z: Float) -> Float {
        10.6 + 0.8 * sin(z * 0.38) + 0.35 * sin(z * 1.1 + 2)
    }

    /// How far inland each row of a bank lies, and how high it is there.
    private static let gardenSteps: [SIMD2<Float>] = [
        SIMD2<Float>(0, 0.02), SIMD2<Float>(0.3, 0.42), SIMD2<Float>(1.8, 0.6), SIMD2<Float>(5, 0.95),
        SIMD2<Float>(12, 1.5), SIMD2<Float>(28, 2.1), SIMD2<Float>(100, 1.2)]

    private static func gardenRise(_ inland: Float) -> Float {
        let steps = gardenSteps
        for k in 1..<steps.count where inland <= steps[k].x {
            let a = steps[k - 1], b = steps[k]
            let t = max(0, (inland - a.x) / (b.x - a.x))
            return a.y + (b.y - a.y) * t
        }
        return steps[steps.count - 1].y
    }

    private static func gardenBumps(_ x: Float, _ z: Float, _ inland: Float) -> Float {
        let lumps: Float = sin(x * 0.9 + z * 0.3) * sin(z * 0.7 - x * 0.2)
        return 0.14 * lumps * min(1, inland / 2)
    }

    /// Height of the land at a spot, or of the pond's surface where there is none.
    private static func gardenGround(_ x: Float, _ z: Float) -> Float {
        var high = LakeWorld.water
        let back = gardenShore(x) - z
        if back > 0 { high = max(high, gardenRise(back) + gardenBumps(x, z, back)) }
        let out = abs(x) - gardenSide(z)
        if out > 0 && z >= -30 { high = max(high, gardenRise(out) + gardenBumps(x, z, out)) }
        return high
    }

    private static func gardenBanks(_ grass: inout GardenMesh) {
        let flat: (SIMD3<Float>) -> SIMD2<Float> = { at in SIMD2<Float>(at.x / 4, at.z / 4) }
        grass.sheet(130, 6, point: { i, j in
            let x = -65 + Float(i)
            let inland = gardenSteps[j].x
            let z = gardenShore(x) - inland
            return SIMD3<Float>(x, gardenSteps[j].y + gardenBumps(x, z, inland), z)
        }, spot: flat)
        // Each side runs the other way along z, so both face up.
        for side in [Float(-1), Float(1)] {
            grass.sheet(46, 5, point: { i, j in
                let z = side > 0 ? -30 + Float(i) : 16 - Float(i)
                let out = gardenSteps[j].x
                let x = side * (gardenSide(z) + out)
                return SIMD3<Float>(x, gardenSteps[j].y + gardenBumps(x, z, out), z)
            }, spot: flat)
        }
    }

    /// Rounded stones along the water's edge, and flat ones to step across the far left corner.
    private static func gardenEdges(_ dice: inout Dice, ball: GardenBall, into mesh: inout GardenMesh) {
        var x: Float = -20
        while x < 20 {
            let wide = dice.next(0.2, 0.52)
            let at = SIMD3<Float>(x, 0.22, gardenShore(x) - dice.next(-0.05, 0.22))
            let size = SIMD3<Float>(wide, wide * dice.next(0.45, 0.75), wide * dice.next(0.7, 1))
            mesh.blob(ball, at: at, size: size, uneven: 0.18, &dice)
            x += wide * dice.next(1.2, 2)
        }
        for side in [Float(-1), Float(1)] {
            var z: Float = -24
            while z < 8 {
                let wide = dice.next(0.22, 0.55)
                let at = SIMD3<Float>(side * (gardenSide(z) + dice.next(-0.05, 0.22)), 0.22, z)
                let size = SIMD3<Float>(wide * 0.8, wide * dice.next(0.45, 0.75), wide)
                mesh.blob(ball, at: at, size: size, uneven: 0.18, &dice)
                z += wide * dice.next(1.3, 2.2)
            }
        }
        for i in 0..<10 {
            let t = Float(i) / 9
            let stepX: Float = -10.4 + 6.8 * t + dice.next(-0.15, 0.15)
            let stepZ: Float = -11 - 12.6 * t + 1.2 * sin(t * Float.pi)
            let size = SIMD3<Float>(dice.next(0.42, 0.58), 0.13, dice.next(0.36, 0.5))
            mesh.blob(ball, at: SIMD3<Float>(stepX, 0.18, stepZ), size: size, uneven: 0.1, &dice)
        }
    }

    // MARK: Garden planting

    private static func gardenTrees(_ dice: inout Dice, ball: GardenBall, bark: inout GardenMesh, bloom: inout GardenMesh) {
        // x, z, height, lumps of blossom. The gap left of the middle keeps the mountain in view.
        let trees: [SIMD4<Float>] = [
            SIMD4<Float>(-5.4, -26.5, 5.4, 19), SIMD4<Float>(-9.2, -28, 6.2, 17), SIMD4<Float>(9.2, -27, 5.8, 18),
            SIMD4<Float>(-13.5, -25, 5.2, 13), SIMD4<Float>(13.5, -26, 5.4, 13), SIMD4<Float>(-7, -37, 5.6, 14),
            SIMD4<Float>(5.4, -40, 5, 15), SIMD4<Float>(-2.6, -45, 3.8, 10), SIMD4<Float>(1.6, -46, 4.4, 11),
            SIMD4<Float>(11, -38, 6.4, 12), SIMD4<Float>(-14, -40, 6.6, 10), SIMD4<Float>(17, -36, 6, 9),
            SIMD4<Float>(-20, -31, 5.6, 8), SIMD4<Float>(22, -44, 6.4, 8), SIMD4<Float>(-13.6, -16, 5.4, 11),
            SIMD4<Float>(14, -15, 5, 11), SIMD4<Float>(-14, -4, 5.2, 8), SIMD4<Float>(14.5, -2, 5.6, 8)]
        for tree in trees {
            let high = tree.z
            let base = SIMD3<Float>(tree.x, gardenGround(tree.x, tree.y) - 0.15, tree.y)
            let bend = SIMD3<Float>(dice.next(-0.35, 0.35), high * 0.24, dice.next(-0.25, 0.25))
            let knee = base + bend
            let fork = knee + SIMD3<Float>(-bend.x * 0.6, high * 0.2, -bend.z * 0.6)
            let thick = high * 0.052
            bark.limb(base, knee, thick * 1.25, thick * 0.85, sides: 7)
            bark.limb(knee, fork, thick * 0.85, thick * 0.7, sides: 7)
            let boughs = 3 + Int(dice.next(0, 2.99))
            let turn = dice.next(0, 6.28)
            var ends: [SIMD3<Float>] = []
            for k in 0..<boughs {
                let a = turn + Float(k) / Float(boughs) * 2 * Float.pi + dice.next(-0.3, 0.3)
                let reach = high * dice.next(0.3, 0.48)
                let way = SIMD3<Float>(cos(a) * reach, high * dice.next(0.18, 0.38), sin(a) * reach * 0.75)
                let end = fork + way
                let elbow = fork + way * 0.5 + SIMD3<Float>(dice.next(-0.3, 0.3), high * 0.09, dice.next(-0.3, 0.3))
                bark.limb(fork, elbow, thick * 0.55, thick * 0.34, sides: 5)
                bark.limb(elbow, end, thick * 0.34, thick * 0.1, sides: 5)
                ends.append(end)
            }
            let lumps = Int(tree.w)
            for i in 0..<lumps {
                let end = ends[i % ends.count]
                let dx = dice.next(-0.17, 0.17), dy = dice.next(-0.07, 0.13), dz = dice.next(-0.15, 0.15)
                let at = end + SIMD3<Float>(dx, dy, dz) * high
                let wide = high * dice.next(0.09, 0.15)
                let size = SIMD3<Float>(wide, wide * dice.next(0.55, 0.75), wide * 0.9)
                bloom.blob(ball, at: at, size: size, uneven: 0.28, &dice)
                bloom.flecks(9, at: at, size: size, wide: 0.13, &dice)
            }
        }
    }

    /// Clipped azaleas along the banks, some of them in flower.
    private static func gardenShrubs(_ dice: inout Dice, ball: GardenBall, leaf: inout GardenMesh, bloom: inout GardenMesh) {
        let spots: [SIMD2<Float>] = [
            SIMD2<Float>(-7.6, -24.8), SIMD2<Float>(-6.6, -25.3), SIMD2<Float>(-1.2, -25), SIMD2<Float>(-0.2, -25.6),
            SIMD2<Float>(8.6, -25.2), SIMD2<Float>(9.9, -24.9), SIMD2<Float>(-11.4, -26), SIMD2<Float>(-4.6, -30),
            SIMD2<Float>(0.4, -31), SIMD2<Float>(8.4, -33), SIMD2<Float>(-10, -33), SIMD2<Float>(12.4, -30),
            SIMD2<Float>(-12.4, -19), SIMD2<Float>(12.6, -20), SIMD2<Float>(-12, -9), SIMD2<Float>(12.2, -8),
            SIMD2<Float>(-12.8, 1), SIMD2<Float>(13, 2)]
        for (i, spot) in spots.enumerated() {
            let wide = dice.next(0.55, 0.95)
            let size = SIMD3<Float>(wide, wide * dice.next(0.6, 0.75), wide * 0.9)
            let at = SIMD3<Float>(spot.x, gardenGround(spot.x, spot.y) + size.y * 0.5, spot.y)
            leaf.blob(ball, at: at, size: size, uneven: 0.05, &dice)
            if i % 3 == 0 { bloom.flecks(28, at: at, size: size * 0.94, wide: 0.07, &dice) }
        }
    }

    /// Pines trained into flat pads of needles on a leaning trunk.
    private static func gardenPines(_ dice: inout Dice, ball: GardenBall, bark: inout GardenMesh, leaf: inout GardenMesh) {
        // x, z, height, lean.
        let pines: [SIMD4<Float>] = [
            SIMD4<Float>(-1.4, -28.5, 2.7, 0.8), SIMD4<Float>(10.8, -31, 4.4, -0.9),
            SIMD4<Float>(-11.8, -23.5, 3.6, 0.9), SIMD4<Float>(12.8, -11, 3.2, -0.8)]
        for pine in pines {
            let high = pine.z
            let base = SIMD3<Float>(pine.x, gardenGround(pine.x, pine.y) - 0.1, pine.y)
            let middle = base + SIMD3<Float>(pine.w * 0.9, high * 0.5, 0)
            let top = base + SIMD3<Float>(pine.w * 0.5, high * 0.96, 0)
            bark.limb(base, middle, high * 0.055, high * 0.035)
            bark.limb(middle, top, high * 0.035, high * 0.012)
            for k in 0..<5 {
                let t = 0.36 + Float(k) * 0.15
                let trunk: SIMD3<Float> = t < 0.5 ? base + (middle - base) * (t * 2) : middle + (top - middle) * (t * 2 - 1)
                let side: Float = k % 2 == 0 ? 1 : -1
                let out: Float = k == 4 ? 0 : side * high * 0.22 * (1.2 - t)
                let at = trunk + SIMD3<Float>(out, 0, dice.next(-0.2, 0.2))
                let wide = high * (0.34 - Float(k) * 0.035)
                let size = SIMD3<Float>(wide, wide * 0.27, wide * 0.75)
                bark.limb(trunk, at, high * 0.018, high * 0.008, sides: 4)
                leaf.blob(ball, at: at, size: size, uneven: 0.2, &dice)
                leaf.flecks(16, at: at, size: size, wide: 0.11, &dice)
            }
        }
    }

    /// A clipped hedge that closes the garden behind the trees.
    private static func gardenHedge(_ leaf: inout GardenMesh) {
        // How far forward and how high each row of its outline lies.
        let outline: [SIMD2<Float>] = [SIMD2<Float>(0.7, -0.3), SIMD2<Float>(0.62, 1.05), SIMD2<Float>(0.15, 1.5), SIMD2<Float>(-0.8, 1.3)]
        leaf.sheet(90, 3, point: { i, j in
            let x = -45 + Float(i)
            let z: Float = -51 + 1.4 * sin(x * 0.11)
            let swell: Float = 1 + 0.08 * sin(x * 1.7) + 0.06 * sin(x * 0.53)
            let row = outline[j]
            return SIMD3<Float>(x, gardenGround(x, z) + row.y * swell, z + row.x * swell)
        }, spot: { at in SIMD2<Float>(at.x, at.y) })
    }

    // MARK: Garden things

    /// An arched red bridge over the inlet, with posts and a rail to each side.
    private static func gardenBridge(_ red: inout GardenMesh) {
        let from: Float = 0.9, to: Float = 7.6, z: Float = -26.4
        func deck(_ t: Float, _ lift: Float, _ across: Float) -> SIMD3<Float> {
            SIMD3<Float>(from + (to - from) * t, 0.46 + 1.15 * sin(t * Float.pi) + lift, z + across)
        }
        let planks = 18
        for i in 0..<planks {
            let a = Float(i) / Float(planks), b = Float(i + 1) / Float(planks)
            red.beam(deck(a, 0, 0), deck(b, 0, 0), wide: 1.5, thick: 0.14)
            for across in [Float(-0.72), Float(0.72)] {
                red.beam(deck(a, 0.72, across), deck(b, 0.72, across), wide: 0.11, thick: 0.1)
                red.beam(deck(a, 0.36, across), deck(b, 0.36, across), wide: 0.06, thick: 0.06)
            }
        }
        for i in 0...6 {
            let t = Float(i) / 6
            for across in [Float(-0.72), Float(0.72)] {
                // The end posts stand taller.
                let tall: Float = i == 0 || i == 6 ? 1.02 : 0.78
                red.beam(deck(t, -0.05, across), deck(t, tall, across), wide: 0.13, thick: 0.13)
            }
        }
    }

    /// A stone lantern about 1.7 metres tall. The window inside is added on its own.
    private static func gardenLantern(at: SIMD3<Float>, into stone: inout GardenMesh) {
        func up(_ y: Float) -> SIMD3<Float> { at + SIMD3<Float>(0, y, 0) }
        // From the ground: base, shaft, shelf. Each is a six-sided drum.
        gardenDrum(up(0), up(0.22), 0.38, 0.32, into: &stone)
        gardenDrum(up(0.22), up(0.78), 0.15, 0.13, into: &stone)
        gardenDrum(up(0.78), up(0.92), 0.2, 0.35, into: &stone)
        for x in [Float(-0.17), Float(0.17)] {
            for z in [Float(-0.17), Float(0.17)] {
                stone.beam(at + SIMD3<Float>(x, 0.92, z), at + SIMD3<Float>(x, 1.25, z), wide: 0.07, thick: 0.07)
            }
        }
        gardenDrum(up(1.24), up(1.32), 0.48, 0.52, into: &stone)
        gardenDrum(up(1.32), up(1.55), 0.52, 0.1, into: &stone)
        gardenDrum(up(1.55), up(1.72), 0.1, 0.03, into: &stone)
    }

    /// A six-sided piece of stone, closed at both ends.
    private static func gardenDrum(_ from: SIMD3<Float>, _ to: SIMD3<Float>, _ wide: Float, _ narrow: Float, into mesh: inout GardenMesh) {
        var low: [SIMD3<Float>] = [], high: [SIMD3<Float>] = []
        for k in 0..<6 {
            let a = Float(k) / 6 * 2 * Float.pi
            let way = SIMD3<Float>(cos(a), 0, -sin(a))
            low.append(from + way * wide)
            high.append(to + way * narrow)
        }
        for k in 0..<6 {
            let n = (k + 1) % 6
            mesh.quad(low[k], low[n], high[n], high[k])
            mesh.face(to, high[k], high[n])
            mesh.face(from, low[n], low[k])
        }
    }

    /// Fallen petals: on the grass under the trees and afloat near the banks.
    private static func gardenPetals(_ dice: inout Dice, into mesh: inout GardenMesh) {
        func petal(_ at: SIMD3<Float>, _ dice: inout Dice) {
            let turn = dice.next(0, 6.28), long = dice.next(0.05, 0.09)
            let a = SIMD3<Float>(cos(turn), 0, sin(turn)) * long
            let b = SIMD3<Float>(sin(turn), 0, -cos(turn)) * (long * 0.65)
            let spot = SIMD2<Float>(dice.next(0, 1), dice.next(0, 1))
            mesh.quad(at + a, at + b, at - a, at - b, spot: spot)
        }
        let piles: [SIMD2<Float>] = [
            SIMD2<Float>(-5.4, -25.6), SIMD2<Float>(-9.2, -26.5), SIMD2<Float>(9.2, -26), SIMD2<Float>(-13, -17), SIMD2<Float>(13, -16)]
        for pile in piles {
            for _ in 0..<50 {
                let x = pile.x + dice.next(-2.4, 2.4), z = pile.y + dice.next(-2, 2)
                petal(SIMD3<Float>(x, gardenGround(x, z) + 0.04, z), &dice)
            }
        }
        // Drifts on the water hug the far bank, thickest near its foot.
        for _ in 0..<300 {
            let x = dice.next(-11, 11), out = dice.next(0, 1)
            let z = gardenShore(x) + 0.25 + out * out * 4
            petal(SIMD3<Float>(x, LakeWorld.water + 0.008, z), &dice)
        }
        for i in 0..<120 {
            let side: Float = i % 2 == 0 ? -1 : 1
            let z = dice.next(-20, 2), out = dice.next(0, 1)
            let x = side * (gardenSide(z) - 0.3 - out * out * 2.5)
            petal(SIMD3<Float>(x, LakeWorld.water + 0.008, z), &dice)
        }
    }

    // MARK: Garden distance

    /// A low wooded hill, and behind it one broad mountain with a pale top.
    private static func gardenFar(_ mesh: inout GardenMesh) {
        // Which of the four colours of the distant picture a point takes.
        func swatch(_ n: Int) -> SIMD2<Float> { SIMD2<Float>((Float(n) + 0.5) / 4, 0.5) }
        mesh.sheet(110, 6, point: { i, j in
            let x = -165 + Float(i) * 3
            let t = Float(j) / 6
            let roll: Float = 8.5 + 2.6 * sin(x * 0.045 + 2) + 1.3 * sin(x * 0.13)
            // Rounded tree tops along the crest.
            let crowns: Float = 0.9 * abs(sin(x * 0.55)) + 0.5 * abs(sin(x * 0.31 + 1))
            let y = (roll + crowns) * sin(t * Float.pi / 2) - 0.6
            return SIMD3<Float>(x, y, -130 + 28 * (1 - t))
        }, spot: { at in swatch(sin(at.x * 0.21) + sin(at.y * 0.8 + at.x * 0.07) > 0.3 ? 1 : 0) })
        mesh.sheet(120, 14, point: { i, j in
            let x = -240 + Float(i) * 4
            let t = Float(j) / 14
            let off: Float = abs(x + 14) / 135
            let cone: Float = 34 * pow(max(0, 1 - off), 1.7)
            let foothill: Float = 7 + 2.5 * sin(x * 0.031) + 1.2 * sin(x * 0.11)
            let jag: Float = 0.5 * sin(x * 0.37) + 0.3 * sin(x * 0.83)
            let crest = min(35, cone + foothill) + jag
            let gully: Float = 5 * sin(x * 0.16 + t * 3) * sin(t * Float.pi)
            return SIMD3<Float>(x, crest * t - 1, -310 + 60 * (1 - t) + gully)
        }, spot: { at in
            let line: Float = 27 + 2.4 * sin(at.x * 0.42) + 1.4 * sin(at.x * 0.97)
            return swatch(at.y > line ? 3 : 2)
        })
    }

    // MARK: Garden surfaces

    /// Four flat colours side by side: dark and light woods, mountain, and its pale top.
    private static func gardenDistant(_ p: Palette) -> SCNMaterial {
        let dark = simd_mix(SIMD3<Float>(0.06, 0.12, 0.08), p.far, SIMD3<Float>(repeating: 0.35))
        let light = simd_mix(SIMD3<Float>(0.12, 0.2, 0.1), p.far, SIMD3<Float>(repeating: 0.4))
        let slope = simd_mix(SIMD3<Float>(0.14, 0.2, 0.3), p.far, SIMD3<Float>(repeating: 0.5))
        let cap = simd_mix(SIMD3<Float>(0.82, 0.83, 0.86), p.low, SIMD3<Float>(repeating: 0.2))
        let colors: [SIMD3<Float>] = [shown(dark), shown(light), shown(slope), shown(cap)]
        var bytes = [UInt8](repeating: 255, count: 4 * 4 * 4)
        for y in 0..<4 {
            for x in 0..<4 {
                let i = (y * 4 + x) * 4, c = colors[x]
                (bytes[i], bytes[i + 1], bytes[i + 2]) = (byte(c.x), byte(c.y), byte(c.z))
            }
        }
        let material = SCNMaterial()
        material.lightingModel = .physicallyBased
        material.metalness.contents = NSNumber(value: 0)
        material.roughness.contents = NSNumber(value: 0.95)
        material.diffuse.contents = image(bytes, 4)
        material.diffuse.magnificationFilter = .nearest
        material.diffuse.minificationFilter = .nearest
        material.diffuse.mipFilter = .none
        return material
    }

    /// Clipped grass with cushions of darker moss.
    private static func gardenGrass() -> SCNMaterial {
        let side = 256
        let moss = shown(SIMD3<Float>(0.055, 0.125, 0.028)), lawn = shown(SIMD3<Float>(0.17, 0.27, 0.065))
        return textured(side: side, across: 1, along: 1, relief: 1.4, height: { x, y in
            let cushion: Float = noise(x, y, side: side, cells: 7, seed: 61)
            let blades: Float = noise(x, y, side: side, cells: 90, seed: 62)
            return cushion * 0.7 + blades * 0.3
        }, color: { x, y, h in
            let patch: Float = noise(x, y, side: side, cells: 5, seed: 63)
            let mix: Float = min(1, max(0, (patch - 0.4) * 3))
            let tone = simd_mix(moss, lawn, SIMD3<Float>(repeating: mix))
            let shade: Float = 0.78 + 0.44 * h
            return tone * shade
        }, rough: { _, _, h in 0.95 - 0.08 * h })
    }

    /// A mass of small flowers: pale pink, here deeper, there nearly white.
    private static func gardenBlossom() -> SCNMaterial {
        let side = 256
        let pale = shown(SIMD3<Float>(0.82, 0.55, 0.62))
        let deep = shown(SIMD3<Float>(0.7, 0.3, 0.42))
        let white = shown(SIMD3<Float>(0.85, 0.78, 0.78))
        return textured(side: side, across: 1, along: 1, relief: 1.5, height: { x, y in
            let cluster: Float = noise(x, y, side: side, cells: 12, seed: 71)
            let flower: Float = noise(x, y, side: side, cells: 40, seed: 72)
            return cluster * 0.55 + flower * 0.45
        }, color: { x, y, h in
            let patch: Float = noise(x, y, side: side, cells: 6, seed: 73)
            let light: Float = min(1, max(0, (patch - 0.45) * 3))
            var tone = simd_mix(pale, white, SIMD3<Float>(repeating: light))
            if noise(x, y, side: side, cells: 30, seed: 74) > 0.66 { tone = deep }
            let shade: Float = 0.86 + 0.2 * h
            return tone * shade
        }, rough: { _, _, _ in 0.8 })
    }
}
#endif
