import CoreGraphics
import Foundation
import SceneKit
import simd

extension PlaceScenery {
    // MARK: Blossom garden

    /// A still pond with a stone rim, a mown lawn, a flagstone path to a gate in an old brick wall, flower beds, cherry trees
    /// in bloom, a red footbridge and a stone lantern, with taller trees and hills beyond the wall.
    static func garden(_ p: Palette) -> Built {
        var dice = Dice(41)
        let root = SCNNode()

        // Dulled towards grey-green, so the pink mirrored in it reads clearly.
        let mixed = simd_mix(p.colors[5], p.colors[6], SIMD3<Float>(repeating: 0.7))
        let pond = simd_mix(mixed, SIMD3<Float>(0.08, 0.13, 0.09), SIMD3<Float>(repeating: 0.5)) * 0.55
        root.addChildNode(water(pond, mirror: 0.4))

        // Every surface colour is dimmed and tinted by the sky of the hour, so nothing stays bright at night.
        let bright = simd_dot(p.low, SIMD3<Float>(0.21, 0.72, 0.07))
        let value: Float = min(1, 0.36 + bright * 0.8)
        let hue = p.low / max(0.001, max(p.low.x, max(p.low.y, p.low.z)))
        let light = simd_mix(SIMD3<Float>(1, 1, 1), hue, SIMD3<Float>(repeating: 0.22)) * value

        var kit = GardenKit(light: light)

        gardenLawn(p, &dice, &kit)
        gardenShoreStones(&dice, &kit)
        gardenPaths(&dice, &kit)
        gardenBeds(&dice, &kit)
        gardenHedges(&dice, &kit)
        gardenWall(&dice, &kit)
        gardenFence(&dice, &kit)
        gardenClimbers(&dice, &kit)
        gardenFurniture(&dice, &kit)
        gardenBridge(&kit)
        gardenCherries(&dice, &kit)
        gardenPondLife(&dice, &kit)
        gardenWoods(p, &dice, &kit)
        gardenFar(p, &kit)

        // The lantern. Its window is the only thing that glows, and only when the light fails.
        let lampX: Float = -3.4
        let lampZ: Float = gardenShore(lampX) - 0.9
        let foot = SIMD3<Float>(lampX, gardenGround(lampX, lampZ) - 0.05, lampZ)
        gardenLantern(at: foot, &kit)

        // Near things throw shadows, which is what seats them in the ground. Small and far things do not.
        var solid: [SCNNode] = []
        func put(_ mesh: GardenMesh, _ material: SCNMaterial, shadow: Bool) {
            guard let node = mesh.node(material) else { return }
            root.addChildNode(node)
            if shadow { solid.append(node) }
        }
        let stone = gardenStoneSurface(), leaves = gardenLeafSurface(), wood = gardenWoodSurface()
        put(kit.lawn, gardenLawnSurface(), shadow: false)
        put(kit.soil, gardenSoilSurface(), shadow: false)
        put(kit.flat, stone, shadow: false)
        put(kit.stone, stone, shadow: true)
        put(kit.brick, gardenBrickSurface(), shadow: true)
        put(kit.wood, wood, shadow: true)
        put(kit.bark, gardenBarkSurface(), shadow: true)
        put(kit.leaf, leaves, shadow: true)
        put(kit.small, leaves, shadow: false)
        put(kit.red, finish(SIMD3<Float>(1, 1, 1), rough: 0.42), shadow: true)
        put(kit.woods, leaves, shadow: false)
        put(kit.hills, finish(SIMD3<Float>(1, 1, 1), rough: 0.95), shadow: false)

        var pane = finish(SIMD3<Float>(0.05, 0.035, 0.028) * light, rough: 0.7)
        if p.hour == "dusk" || p.night {
            pane = finish(SIMD3<Float>(0.3, 0.2, 0.1), rough: 0.6)
            pane.emission.contents = platformSRGB(1, 0.72, 0.38)
        }
        root.addChildNode(box(0.32, 0.3, 0.32, pane, at: foot + SIMD3<Float>(0, 1.08, 0)))

        settle(root)
        for node in solid { node.castsShadow = true }
        let air = simd_mix(p.low, p.far, SIMD3<Float>(repeating: 0.4))
        let picture = sky(top: shown(p.top), low: shown(p.low), air: shown(air), night: p.night, clouds: p.night ? 0 : 6)
        return Built(node: root, sky: picture, air: OfficeColor(rgb: air).platformColor, airFrom: 22, airTo: p.night ? 520 : 390)
    }

    // MARK: Garden meshes

    /// One mesh to a surface, so the whole garden costs only a few draws.
    @MainActor private struct GardenKit {
        var lawn: GardenMesh, soil: GardenMesh, flat: GardenMesh, stone: GardenMesh, brick: GardenMesh, wood: GardenMesh
        var bark: GardenMesh, leaf: GardenMesh, small: GardenMesh, red: GardenMesh, woods: GardenMesh, hills: GardenMesh
        /// Rounded shapes that are copied for stones: eighty faces and twenty.
        let round: GardenBall, pebble: GardenBall

        init(light: SIMD3<Float>) {
            round = gardenBall(fine: true)
            pebble = gardenBall(fine: false)
            lawn = GardenMesh(light: light, tile: SIMD2<Float>(1.6, 1.6))
            soil = GardenMesh(light: light, tile: SIMD2<Float>(1.1, 1.1))
            flat = GardenMesh(light: light, tile: SIMD2<Float>(1, 1))
            stone = GardenMesh(light: light, tile: SIMD2<Float>(1, 1))
            brick = GardenMesh(light: light, tile: SIMD2<Float>(1.6, 1.6))
            wood = GardenMesh(light: light, tile: SIMD2<Float>(0.9, 0.9))
            bark = GardenMesh(light: light, tile: SIMD2<Float>(0.7, 1.4))
            leaf = GardenMesh(light: light, tile: SIMD2<Float>(0.3, 0.3))
            small = GardenMesh(light: light, tile: SIMD2<Float>(0.3, 0.3))
            red = GardenMesh(light: light, tile: SIMD2<Float>(1, 1))
            woods = GardenMesh(light: light, tile: SIMD2<Float>(1, 1))
            hills = GardenMesh(light: light, tile: SIMD2<Float>(1, 1))
        }
    }

    /// A ball of triangles about one metre in radius.
    private struct GardenBall {
        var ways: [SIMD3<Float>]
        var faces: [Int]
    }

    /// Triangles gathered by hand, each corner with its own colour. Counter-clockwise faces the viewer.
    private struct GardenMesh {
        /// What the hour does to every colour.
        let light: SIMD3<Float>
        /// How many metres one copy of the surface picture covers.
        let tile: SIMD2<Float>
        /// The colour of what is added next, in linear light.
        var color = SIMD3<Float>(1, 1, 1)
        private var points: [SCNVector3] = []
        private var normals: [SCNVector3] = []
        private var spots: [CGPoint] = []
        private var paints: [SIMD4<Float>] = []
        private var indices: [UInt32] = []

        init(light: SIMD3<Float>, tile: SIMD2<Float>) {
            self.light = light
            self.tile = tile
        }

        private var count: Int { points.count }

        private mutating func corner(_ at: SIMD3<Float>, _ out: SIMD3<Float>, _ spot: SIMD2<Float>) {
            points.append(SCNVector3(at))
            normals.append(SCNVector3(out))
            spots.append(CGPoint(x: CGFloat(spot.x), y: CGFloat(spot.y)))
            let seen = color * light
            paints.append(SIMD4<Float>(seen.x, seen.y, seen.z, 1))
        }

        /// Where a point falls on the surface picture, laid on from whichever side the face looks to.
        private func lay(_ at: SIMD3<Float>, _ out: SIMD3<Float>) -> SIMD2<Float> {
            if abs(out.y) > 0.7 { return SIMD2<Float>(at.x, at.z) / tile }
            if abs(out.x) > abs(out.z) { return SIMD2<Float>(at.z, -at.y) / tile }
            return SIMD2<Float>(at.x, -at.y) / tile
        }

        /// A flat triangle.
        mutating func face(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>) {
            let cross = simd_cross(b - a, c - a)
            let long = simd_length(cross)
            if long < 0.000001 { return }
            let out = cross / long
            let first = UInt32(count)
            corner(a, out, lay(a, out))
            corner(b, out, lay(b, out))
            corner(c, out, lay(c, out))
            indices.append(contentsOf: [first, first + 1, first + 2])
        }

        mutating func quad(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>, _ d: SIMD3<Float>) {
            face(a, b, c)
            face(a, c, d)
        }

        /// A leaf, petal or blade: one triangle, wound to face where the camera and the sun are, and lit as `out` says,
        /// so a crown of thousands shades like one soft shape.
        mutating func card(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>, _ out: SIMD3<Float>) {
            let front = simd_dot(simd_cross(b - a, c - a), SIMD3<Float>(0.25, 0.45, 1)) >= 0
            let first = UInt32(count)
            corner(a, out, SIMD2<Float>(0, 0))
            corner(front ? b : c, out, SIMD2<Float>(1, 0.2))
            corner(front ? c : b, out, SIMD2<Float>(0.3, 1))
            indices.append(contentsOf: [first, first + 1, first + 2])
        }

        /// A smooth sheet of `cols` by `rows` cells. It faces the way "along columns" crossed with "along rows" points.
        mutating func sheet(_ cols: Int, _ rows: Int, point: (Int, Int) -> SIMD3<Float>, paint: (Int, Int, SIMD3<Float>) -> SIMD3<Float>) {
            let wide = cols + 1
            var places: [SIMD3<Float>] = []
            var tones: [SIMD3<Float>] = []
            for j in 0...rows {
                for i in 0...cols {
                    let at = point(i, j)
                    places.append(at)
                    tones.append(paint(i, j, at))
                }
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
            let first = count
            let kept = color
            for k in 0..<places.count {
                let length = simd_length(sums[k])
                let out = length > 0 ? sums[k] / length : SIMD3<Float>(0, 1, 0)
                color = tones[k]
                corner(places[k], out, lay(places[k], out))
            }
            color = kept
            for k in order { indices.append(UInt32(first + k)) }
        }

        /// A lump: the ball stretched to `size` and pushed in and out a little.
        mutating func blob(_ ball: GardenBall, at: SIMD3<Float>, size: SIMD3<Float>, uneven: Float, _ dice: inout Dice) {
            let first = count
            let shift = SIMD2<Float>(dice.next(0, 1), dice.next(0, 1))
            for way in ball.ways {
                let swell: Float = 1 + dice.next(-uneven, uneven)
                let spot = shift + SIMD2<Float>(way.x * size.x + way.z * size.z * 0.5, way.y * size.y + way.z * size.z * 0.3)
                corner(at + way * size * swell, simd_normalize(way / size), spot / tile)
            }
            for k in ball.faces { indices.append(UInt32(first + k)) }
        }

        /// A round limb that thins from one end to the other.
        mutating func limb(_ from: SIMD3<Float>, _ to: SIMD3<Float>, _ thick: Float, _ thin: Float, sides: Int = 6) {
            let along = simd_normalize(to - from)
            let helper = abs(along.y) > 0.9 ? SIMD3<Float>(1, 0, 0) : SIMD3<Float>(0, 1, 0)
            let one = simd_normalize(simd_cross(along, helper))
            let two = simd_cross(along, one)
            let first = count
            let long = simd_distance(from, to) / tile.y
            let around = max(1, (thick * 6.28 / tile.x).rounded())
            for k in 0...sides {
                let a = Float(k) / Float(sides) * 2 * Float.pi
                let out = one * cos(a) + two * sin(a)
                let u = Float(k) / Float(sides) * around
                corner(from + out * thick, out, SIMD2<Float>(u, 0))
                corner(to + out * thin, out, SIMD2<Float>(u, long))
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

        /// A stone or block with a bevelled top. `ring` is its outline on the ground, going round the way a drum does.
        mutating func slab(_ ring: [SIMD2<Float>], at: SIMD3<Float>, height: Float, bevel: Float) {
            var low: [SIMD3<Float>] = [], mid: [SIMD3<Float>] = [], top: [SIMD3<Float>] = []
            for p in ring {
                let pull: Float = max(0.5, 1 - bevel / max(0.01, simd_length(p)))
                low.append(at + SIMD3<Float>(p.x, 0, p.y))
                mid.append(at + SIMD3<Float>(p.x, height - bevel, p.y))
                top.append(at + SIMD3<Float>(p.x * pull, height, p.y * pull))
            }
            let middle = at + SIMD3<Float>(0, height, 0)
            for k in 0..<ring.count {
                let n = (k + 1) % ring.count
                quad(low[k], low[n], mid[n], mid[k])
                quad(mid[k], mid[n], top[n], top[k])
                face(middle, top[k], top[n])
            }
        }

        /// A shape turned on a wheel. `profile` is radius and height from the foot up; where it turns back down it faces inward.
        mutating func lathe(_ profile: [SIMD2<Float>], at: SIMD3<Float>, sides: Int) {
            for j in 1..<profile.count {
                let a = profile[j - 1], b = profile[j]
                for k in 0..<sides {
                    let one = Float(k) / Float(sides) * 2 * Float.pi, two = Float(k + 1) / Float(sides) * 2 * Float.pi
                    let w = SIMD3<Float>(cos(one), 0, -sin(one)), v = SIMD3<Float>(cos(two), 0, -sin(two))
                    let low0 = at + w * a.x + SIMD3<Float>(0, a.y, 0), low1 = at + v * a.x + SIMD3<Float>(0, a.y, 0)
                    let high0 = at + w * b.x + SIMD3<Float>(0, b.y, 0), high1 = at + v * b.x + SIMD3<Float>(0, b.y, 0)
                    quad(low0, low1, high1, high0)
                }
            }
        }

        func node(_ material: SCNMaterial) -> SCNNode? {
            if indices.isEmpty { return nil }
            let stride = MemoryLayout<SIMD4<Float>>.stride
            let data = paints.withUnsafeBufferPointer { Data(buffer: $0) }
            let painted = SCNGeometrySource(data: data, semantic: .color, vectorCount: paints.count, usesFloatComponents: true,
                                            componentsPerVector: 4, bytesPerComponent: MemoryLayout<Float>.size, dataOffset: 0, dataStride: stride)
            let sources = [SCNGeometrySource(vertices: points), SCNGeometrySource(normals: normals), SCNGeometrySource(textureCoordinates: spots), painted]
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

    /// An outline of `count` uneven corners, going round the way a drum does.
    private static func gardenRing(_ count: Int, _ rx: Float, _ rz: Float, _ dice: inout Dice) -> [SIMD2<Float>] {
        let turn = dice.next(0, 6.28)
        var ring: [SIMD2<Float>] = []
        for k in 0..<count {
            let a = turn + Float(k) / Float(count) * 2 * Float.pi
            let reach = dice.next(0.82, 1.12)
            ring.append(SIMD2<Float>(cos(a) * rx * reach, -sin(a) * rz * reach))
        }
        return ring
    }

    /// A rectangle for `slab`, `w` by `d` metres.
    private static func gardenSquare(_ w: Float, _ d: Float) -> [SIMD2<Float>] {
        [SIMD2<Float>(w / 2, d / 2), SIMD2<Float>(w / 2, -d / 2), SIMD2<Float>(-w / 2, -d / 2), SIMD2<Float>(-w / 2, d / 2)]
    }

    /// A direction anywhere on the ball.
    private static func gardenWay(_ dice: inout Dice) -> SIMD3<Float> {
        let x = dice.next(-1, 1), y = dice.next(-1, 1), z = dice.next(-1, 1)
        return simd_normalize(SIMD3<Float>(x, y, z) + SIMD3<Float>(0.001, 0.002, 0.001))
    }

    /// Loose leaves or petals filling an oval space. `core` is how far in the innermost sit; those are darker, which gives depth.
    private static func gardenCluster(_ mesh: inout GardenMesh, at: SIMD3<Float>, size: SIMD3<Float>, count: Int, leaf: Float,
                                      tone: SIMD3<Float>, core: Float, _ dice: inout Dice) {
        for _ in 0..<count {
            let way = gardenWay(&dice)
            let deep = dice.next(core, 1.08)
            let middle = at + way * size * deep
            let other = gardenWay(&dice)
            let long: Float = leaf * dice.next(0.7, 1.3)
            let broad: Float = leaf * dice.next(0.5, 0.9)
            let across: SIMD3<Float> = simd_cross(way, other) + SIMD3<Float>(0.001, 0, 0)
            let u: SIMD3<Float> = simd_normalize(across) * long
            let along: SIMD3<Float> = simd_cross(way, u) + SIMD3<Float>(0, 0.001, 0)
            let v: SIMD3<Float> = simd_normalize(along) * broad
            let shade: Float = (0.5 + 0.5 * deep) * (0.9 + 0.22 * way.y) * dice.next(0.9, 1.1)
            mesh.color = tone * shade
            let out = simd_normalize(way + SIMD3<Float>(0, 0.55, 0.2))
            mesh.card(middle + u, middle - u * 0.5 + v, middle - u * 0.5 - v, out)
        }
    }

    // MARK: Garden ground

    /// Where the far bank meets the water. An inlet cuts back into it right of the middle, for the bridge to cross.
    private static func gardenShore(_ x: Float) -> Float {
        let wobble: Float = 0.45 * sin(x * 0.5) + 0.25 * sin(x * 1.4 + 1)
        let off: Float = (x - 4.4) / 2
        let inlet: Float = max(0, 1 - off * off)
        return -14.4 + wobble - 4.4 * inlet
    }

    /// Where a side bank meets the water, as a distance from the middle.
    private static func gardenSide(_ z: Float) -> Float {
        6.4 + 0.5 * sin(z * 0.38) + 0.25 * sin(z * 1.1 + 2)
    }

    /// Height of the land at a spot, or of the pond's surface where there is none.
    private static func gardenGround(_ x: Float, _ z: Float) -> Float {
        var high = PlaceScenery.waterLevel
        let lumps: Float = 0.06 * sin(x * 1.1 + z * 0.4) * sin(z * 0.9 - x * 0.3) + 0.025 * sin(x * 2.7) * sin(z * 2.3)
        let back = gardenShore(x) - z
        if back > 0 { high = max(high, 0.32 + min(back * 0.03, 0.45) + lumps * min(1, back / 1.5)) }
        let out = abs(x) - gardenSide(z)
        if out > 0 && z >= -14.4 { high = max(high, 0.32 + min(out * 0.04, 0.5) + lumps * min(1, out / 1.5)) }
        return high
    }

    /// A spot on the land, `lift` above it.
    private static func gardenSpot(_ x: Float, _ z: Float, _ lift: Float = 0) -> SIMD3<Float> {
        SIMD3<Float>(x, gardenGround(x, z) + lift, z)
    }

    /// The middle of the path at `t`, from the pond's edge to the gate.
    private static func gardenWalk(_ t: Float) -> SIMD2<Float> {
        let from: Float = -0.7, to: Float = 0.7
        let x: Float = from + (to - from) * t + 0.9 * sin(t * Float.pi * 1.6) * (1 - t)
        let start: Float = gardenShore(from) - 0.25
        return SIMD2<Float>(x, start + (-25.1 - start) * t)
    }

    /// A tuft of real grass blades.
    private static func gardenTuft(_ mesh: inout GardenMesh, at: SIMD3<Float>, high: Float, tone: SIMD3<Float>, blades: Int, _ dice: inout Dice) {
        for _ in 0..<blades {
            let foot = at + SIMD3<Float>(dice.next(-0.07, 0.07), -0.015, dice.next(-0.07, 0.07))
            let tall = high * dice.next(0.6, 1.35)
            let tip = foot + SIMD3<Float>(dice.next(-0.6, 0.6) * tall, tall, dice.next(-0.5, 0.5) * tall)
            let half = SIMD3<Float>(0.014 + high * 0.04, 0, 0)
            mesh.color = tone * dice.next(0.75, 1.3)
            mesh.card(foot - half, foot + half, tip, simd_normalize(SIMD3<Float>(dice.next(-0.3, 0.3), 1, 0.35)))
        }
    }

    private static func gardenLawnColor(_ p: Palette) -> SIMD3<Float> {
        simd_mix(SIMD3<Float>(0.13, 0.24, 0.05), p.near, SIMD3<Float>(repeating: 0.12))
    }

    /// The lawn, mown in stripes, worn and darker towards the water, with tufts where the mower cannot reach.
    private static func gardenLawn(_ p: Palette, _ dice: inout Dice, _ kit: inout GardenKit) {
        let grass = gardenLawnColor(p)
        let wet = SIMD3<Float>(0.035, 0.035, 0.018)
        func tone(_ x: Float, _ z: Float, _ inland: Float) -> SIMD3<Float> {
            // Alternate passes of the mower lie towards and away from the light.
            let stripe: Float = sin((x + 0.12 * z) * Float.pi / 0.95) > 0 ? 1.18 : 0.86
            let patch: Float = 1 + 0.12 * sin(x * 0.61 + z * 0.23) * sin(z * 0.47 - x * 0.31) + 0.07 * sin(x * 2.1 + z * 1.7)
            let dry: Float = max(0, sin(x * 0.29 + 1) * sin(z * 0.33))
            let lush = simd_mix(grass, SIMD3<Float>(0.24, 0.25, 0.08), SIMD3<Float>(repeating: dry * 0.35))
            let near: Float = min(1, max(0, inland / 0.4))
            return simd_mix(wet, lush * (stripe * patch), SIMD3<Float>(repeating: near))
        }
        // How far inland each row lies.
        let rows: [Float] = [0, 0.1, 0.4, 1.1, 2.2, 3.6, 5.4, 7.5, 10, 13.5, 20, 40]
        kit.lawn.sheet(104, rows.count - 1, point: { i, j in
            let x = -26 + Float(i) * 0.5
            let z = gardenShore(x) - rows[j]
            if j == 0 { return SIMD3<Float>(x, PlaceScenery.waterLevel - 0.08, z) }
            return gardenSpot(x, z)
        }, paint: { i, j, at in tone(at.x, at.z, rows[j]) })
        // Each side runs the other way along z, so both face up.
        let outs: [Float] = [0, 0.12, 0.5, 1.6, 4, 14]
        for side in [Float(-1), Float(1)] {
            kit.lawn.sheet(40, outs.count - 1, point: { i, j in
                let z: Float = side > 0 ? -14.4 + Float(i) * 0.76 : 16 - Float(i) * 0.76
                let x = side * (gardenSide(z) + outs[j])
                if j == 0 { return SIMD3<Float>(x, PlaceScenery.waterLevel - 0.08, z) }
                return gardenSpot(x, z)
            }, paint: { i, j, at in tone(at.x, at.z, outs[j]) })
        }

        // Long grass behind the rim stones.
        for i in 0..<230 {
            let x: Float = -8 + 16 * Float(i) / 229 + dice.next(-0.08, 0.08)
            let z = gardenShore(x) - dice.next(0.18, 0.55)
            gardenTuft(&kit.small, at: gardenSpot(x, z), high: dice.next(0.09, 0.2), tone: grass * 1.1, blades: 7, &dice)
        }
        for i in 0..<130 {
            let side: Float = i % 2 == 0 ? -1 : 1
            let z = dice.next(-14, 5)
            let x = side * (gardenSide(z) + dice.next(0.15, 0.6))
            gardenTuft(&kit.small, at: gardenSpot(x, z), high: dice.next(0.12, 0.26), tone: grass * 1.1, blades: 6, &dice)
        }
        // Short tufts scattered over the near lawn, so it is not a painted sheet.
        for _ in 0..<420 {
            let x = dice.next(-8, 8), back = dice.next(0.6, 9)
            let z = gardenShore(x) - back
            gardenTuft(&kit.small, at: gardenSpot(x, z), high: dice.next(0.05, 0.1), tone: tone(x, z, back), blades: 4, &dice)
        }
        // Daisies in the grass, and petals fallen under the trees.
        for i in 0..<160 {
            let x = dice.next(-7, 7), z = gardenShore(x) - dice.next(0.5, 8)
            kit.small.color = i % 4 == 0 ? SIMD3<Float>(0.75, 0.55, 0.08) : SIMD3<Float>(0.75, 0.74, 0.68)
            let at = gardenSpot(x, z, 0.06)
            kit.small.card(at + SIMD3<Float>(-0.04, 0, 0.02), at + SIMD3<Float>(0.04, 0, 0.02), at + SIMD3<Float>(0, 0.01, -0.045), SIMD3<Float>(0, 1, 0))
        }
        let piles: [SIMD2<Float>] = [SIMD2<Float>(-4.8, -19), SIMD2<Float>(5.6, -22), SIMD2<Float>(-3, -23.5), SIMD2<Float>(-8, -17), SIMD2<Float>(8, -18)]
        for pile in piles {
            for _ in 0..<80 {
                let x = pile.x + dice.next(-1.8, 1.8), z = pile.y + dice.next(-1.4, 1.4)
                if z > gardenShore(x) - 0.3 { continue }
                gardenPetal(&kit.small, at: gardenSpot(x, z, 0.035), &dice)
            }
        }
    }

    /// One fallen petal lying nearly flat.
    private static func gardenPetal(_ mesh: inout GardenMesh, at: SIMD3<Float>, _ dice: inout Dice) {
        let turn = dice.next(0, 6.28), long = dice.next(0.045, 0.075)
        let a = SIMD3<Float>(cos(turn), 0, sin(turn)) * long
        let b = SIMD3<Float>(-sin(turn), 0, cos(turn)) * (long * 0.7)
        mesh.color = SIMD3<Float>(0.78, 0.46, 0.53) * dice.next(0.85, 1.12)
        mesh.card(at + a, at - a * 0.6 + b, at - a * 0.6 - b, SIMD3<Float>(0, 1, 0))
    }

    /// A rim of rounded stones holds the banks, dark and wet at the foot, with moss on top of some.
    private static func gardenShoreStones(_ dice: inout Dice, _ kit: inout GardenKit) {
        let grey = SIMD3<Float>(0.27, 0.26, 0.23), moss = SIMD3<Float>(0.11, 0.17, 0.05)
        var x: Float = -9
        var wide = dice.next(0.2, 0.4)
        var last = SIMD2<Float>(x, gardenShore(x))
        while x < 9 {
            x += 0.04
            let here = SIMD2<Float>(x, gardenShore(x))
            // Measured along the shore, so the steep sides of the inlet get their stones too.
            if simd_distance(here, last) < wide * 1.5 { continue }
            last = here
            wide = dice.next(0.2, 0.44)
            let mossy: Float = dice.next(0, 1)
            kit.stone.color = simd_mix(grey, moss, SIMD3<Float>(repeating: mossy * mossy)) * dice.next(0.75, 1.2)
            let size = SIMD3<Float>(wide, wide * dice.next(0.45, 0.7), wide * dice.next(0.7, 1))
            kit.stone.blob(kit.round, at: SIMD3<Float>(x, 0.24, here.y - dice.next(-0.04, 0.14)), size: size, uneven: 0.16, &dice)
        }
        for side in [Float(-1), Float(1)] {
            var z: Float = -14
            while z < 8 {
                let across = dice.next(0.22, 0.5)
                kit.stone.color = simd_mix(grey, moss, SIMD3<Float>(repeating: dice.next(0, 0.6))) * dice.next(0.75, 1.2)
                let size = SIMD3<Float>(across * 0.8, across * dice.next(0.45, 0.7), across)
                kit.stone.blob(kit.pebble, at: SIMD3<Float>(side * (gardenSide(z) + dice.next(-0.05, 0.15)), 0.23, z), size: size, uneven: 0.18, &dice)
                z += across * dice.next(1.4, 2)
            }
        }
    }

    /// Flagstones from the water to the gate, with moss in the joints and pebbles along the edges, and stepping stones in the pond.
    private static func gardenPaths(_ dice: inout Dice, _ kit: inout GardenKit) {
        let warm = SIMD3<Float>(0.4, 0.36, 0.3)
        // The bed the stones lie in: mossy grit that shows in the joints.
        kit.soil.sheet(28, 2, point: { i, j in
            let t = Float(i) / 28
            let mid = gardenWalk(t)
            let across = Float(1 - j) * 0.72
            return gardenSpot(mid.x + across, mid.y, j == 1 ? 0.03 : 0.012)
        }, paint: { i, j, at in
            let green: Float = max(0, sin(at.x * 5.3) * sin(at.z * 3.9))
            return simd_mix(SIMD3<Float>(0.2, 0.17, 0.12), SIMD3<Float>(0.08, 0.14, 0.03), SIMD3<Float>(repeating: green))
        })
        var row = 0
        var t: Float = 0.015
        while t < 0.99 {
            let mid = gardenWalk(t)
            // Two stones, then one broad one, as paths are laid.
            let shifts: [Float] = row % 3 == 2 ? [0] : [-0.3, 0.3]
            for shift in shifts {
                let broad: Float = row % 3 == 2 ? 0.55 : 0.28
                let ring = gardenRing(7, broad, 0.28, &dice)
                let at = gardenSpot(mid.x + shift + dice.next(-0.03, 0.03), mid.y + dice.next(-0.05, 0.05), -0.015)
                kit.flat.color = warm * dice.next(0.75, 1.2)
                kit.flat.slab(ring, at: at, height: dice.next(0.065, 0.09), bevel: 0.025)
            }
            row += 1
            t += 0.054
        }
        for i in 0..<110 {
            let t = dice.next(0, 1)
            let mid = gardenWalk(t)
            let side: Float = i % 2 == 0 ? -1 : 1
            let wide = dice.next(0.03, 0.085)
            kit.flat.color = warm * dice.next(0.5, 1.25)
            let at = gardenSpot(mid.x + side * dice.next(0.6, 0.86), mid.y + dice.next(-0.2, 0.2), wide * 0.25)
            kit.flat.blob(kit.pebble, at: at, size: SIMD3<Float>(wide, wide * 0.6, wide * 0.85), uneven: 0.2, &dice)
            if i % 3 == 0 {
                let beside = gardenSpot(at.x + side * 0.12, at.z)
                gardenTuft(&kit.small, at: beside, high: 0.11, tone: SIMD3<Float>(0.14, 0.25, 0.05), blades: 6, &dice)
            }
        }
        // Stepping stones from the left, across the shallows to where the path begins.
        for i in 0..<9 {
            let t = Float(i) / 8
            let x: Float = -6 + 5.1 * t + dice.next(-0.12, 0.12)
            let z: Float = -10.6 - 3.7 * t - 0.8 * sin(t * Float.pi)
            kit.stone.color = SIMD3<Float>(0.3, 0.29, 0.25) * dice.next(0.8, 1.15)
            let ring = gardenRing(9, dice.next(0.36, 0.48), dice.next(0.3, 0.4), &dice)
            kit.stone.slab(ring, at: SIMD3<Float>(x, 0.08, z), height: 0.18, bevel: 0.05)
        }
    }

    // MARK: Garden planting

    /// A flower on its stem: leaves, five petals and a middle, the head tipped towards the light.
    private static func gardenFlower(_ mesh: inout GardenMesh, at: SIMD3<Float>, tall: Float, wide: Float, tone: SIMD3<Float>, _ dice: inout Dice) {
        let head = at + SIMD3<Float>(dice.next(-0.05, 0.05), tall, dice.next(-0.04, 0.04))
        let up = SIMD3<Float>(0, 1, 0)
        mesh.color = SIMD3<Float>(0.09, 0.19, 0.04)
        mesh.card(at - SIMD3<Float>(0.012, 0, 0), at + SIMD3<Float>(0.012, 0, 0), head, SIMD3<Float>(0, 0.6, 0.8))
        for _ in 0..<2 {
            let turn = dice.next(0, 6.28)
            let from = at + (head - at) * dice.next(0.1, 0.45)
            let out = SIMD3<Float>(cos(turn), 0.5, sin(turn)) * (tall * 0.38)
            let side = SIMD3<Float>(-sin(turn), 0, cos(turn)) * (tall * 0.12)
            mesh.color = SIMD3<Float>(0.08, 0.2, 0.045) * dice.next(0.8, 1.3)
            mesh.card(from, from + out * 0.55 + side, from + out, up)
        }
        let face = simd_normalize(SIMD3<Float>(dice.next(-0.35, 0.35), 0.8, 0.6))
        let one = simd_normalize(simd_cross(face, SIMD3<Float>(0, 0, 1)))
        let two = simd_cross(face, one)
        let turn = dice.next(0, 6.28)
        let shade = dice.next(0.85, 1.12)
        for k in 0..<5 {
            let a = turn + Float(k) * 2 * Float.pi / 5
            let b = a + 1.25
            let middle: SIMD3<Float> = head + face * (wide * 0.25)
            let toTip: SIMD3<Float> = one * cos(a) + two * sin(a)
            let toNext: SIMD3<Float> = one * cos(b) + two * sin(b)
            let tip: SIMD3<Float> = middle + toTip * wide
            let next: SIMD3<Float> = middle + toNext * wide
            mesh.color = tone * (shade * (k % 2 == 0 ? 1 : 0.86))
            mesh.card(head, tip, next, face)
        }
        let dot = head + face * (wide * 0.2)
        mesh.color = SIMD3<Float>(0.7, 0.42, 0.04)
        mesh.card(dot + one * (wide * 0.35), dot + two * (wide * 0.35), dot - (one + two) * (wide * 0.25), face)
    }

    private static let gardenBlooms: [SIMD3<Float>] = [
        SIMD3<Float>(0.72, 0.16, 0.3), SIMD3<Float>(0.8, 0.45, 0.55), SIMD3<Float>(0.78, 0.76, 0.7),
        SIMD3<Float>(0.3, 0.17, 0.55), SIMD3<Float>(0.8, 0.5, 0.07), SIMD3<Float>(0.65, 0.07, 0.06)]

    /// A raised bed of dark soil with mulch, small flowers in drifts of one colour, and a few stones round it.
    private static func gardenBed(at mid: SIMD2<Float>, rx: Float, rz: Float, flowers: Int, first: Int, _ dice: inout Dice, _ kit: inout GardenKit) {
        let soil = SIMD3<Float>(0.07, 0.042, 0.025)
        kit.soil.sheet(20, 3, point: { i, j in
            let a = Float(i) / 20 * 2 * Float.pi
            let r = Float(j) / 3
            let wavy: Float = 1 + 0.08 * sin(a * 5 + mid.x)
            let x = mid.x + cos(a) * rx * r * wavy, z = mid.y + sin(a) * rz * r * wavy
            return gardenSpot(x, z, 0.012 + 0.11 * (1 - r * r))
        }, paint: { _, j, _ in soil * (j == 3 ? 0.65 : 1) })
        for _ in 0..<Int(rx * rz * 45) {
            let a = dice.next(0, 6.28), r = dice.next(0, 1).squareRoot() * 0.95
            let at = gardenSpot(mid.x + cos(a) * rx * r, mid.y + sin(a) * rz * r, 0.13 - 0.1 * r * r)
            let turn = dice.next(0, 6.28), long = dice.next(0.04, 0.09)
            let u = SIMD3<Float>(cos(turn), 0.15, sin(turn)) * long
            let v = SIMD3<Float>(-sin(turn), 0.05, cos(turn)) * (long * 0.45)
            kit.small.color = SIMD3<Float>(0.17, 0.09, 0.045) * dice.next(0.5, 1.5)
            kit.small.card(at + u, at - u + v, at - u - v, SIMD3<Float>(0, 1, 0))
        }
        for i in 0..<flowers {
            let a = dice.next(0, 6.28), r = dice.next(0, 1).squareRoot() * 0.86
            let x = mid.x + cos(a) * rx * r, z = mid.y + sin(a) * rz * r
            // Drifts: which colour goes by where in the bed the flower stands.
            let drift = Int((x * 1.4 + z * 0.7 + 60).rounded(.down))
            let tone = gardenBlooms[(drift + first) % gardenBlooms.count]
            let tall = dice.next(0.16, 0.34) * (1.15 - r * 0.4)
            gardenFlower(&kit.leaf, at: gardenSpot(x, z, 0.1 - 0.08 * r * r), tall: tall, wide: dice.next(0.055, 0.085), tone: tone, &dice)
            if i % 4 == 0 {
                gardenTuft(&kit.small, at: gardenSpot(x + 0.08, z + 0.05, 0.08), high: 0.13, tone: SIMD3<Float>(0.07, 0.17, 0.05), blades: 5, &dice)
            }
        }
        for k in 0..<12 {
            let a = Float(k) / 12 * 2 * Float.pi
            let wide = dice.next(0.07, 0.13)
            kit.flat.color = SIMD3<Float>(0.3, 0.28, 0.24) * dice.next(0.7, 1.2)
            let at = gardenSpot(mid.x + cos(a) * rx * 1.08, mid.y + sin(a) * rz * 1.08, wide * 0.2)
            kit.flat.blob(kit.pebble, at: at, size: SIMD3<Float>(wide, wide * 0.65, wide), uneven: 0.2, &dice)
        }
    }

    private static func gardenBeds(_ dice: inout Dice, _ kit: inout GardenKit) {
        gardenBed(at: SIMD2<Float>(-2.8, -17.2), rx: 1.5, rz: 1.1, flowers: 130, first: 0, &dice, &kit)
        gardenBed(at: SIMD2<Float>(2.1, -20.6), rx: 1.15, rz: 1, flowers: 90, first: 2, &dice, &kit)
        gardenBed(at: SIMD2<Float>(-7.4, -18.5), rx: 1.6, rz: 1.1, flowers: 70, first: 3, &dice, &kit)
        gardenBed(at: SIMD2<Float>(8.2, -18), rx: 1.6, rz: 1.1, flowers: 70, first: 1, &dice, &kit)
        // The border at the foot of the wall.
        gardenBed(at: SIMD2<Float>(-3.6, -24.6), rx: 2.6, rz: 0.65, flowers: 100, first: 4, &dice, &kit)
        gardenBed(at: SIMD2<Float>(4.6, -24.6), rx: 2.6, rz: 0.65, flowers: 90, first: 0, &dice, &kit)
    }

    /// A clipped hedge: a dark rounded body, and small leaves all over it for texture and depth.
    private static func gardenHedge(from: SIMD2<Float>, to: SIMD2<Float>, tall: Float, deep: Float, leaves: Int, _ dice: inout Dice, _ kit: inout GardenKit) {
        let green = SIMD3<Float>(0.045, 0.12, 0.028)
        // How far forward and how high each row of its outline lies, as parts of the depth and height.
        let outline: [SIMD2<Float>] = [SIMD2<Float>(0.5, -0.05), SIMD2<Float>(0.5, 0.75), SIMD2<Float>(0.32, 0.98),
                                       SIMD2<Float>(-0.32, 0.98), SIMD2<Float>(-0.5, 0.7)]
        let long = simd_distance(from, to)
        let cols = max(2, Int(long * 2))
        func at(_ t: Float, _ row: SIMD2<Float>) -> SIMD3<Float> {
            let mid = from + (to - from) * t
            let swell: Float = 1 + 0.05 * sin(t * long * 4.1) + 0.04 * sin(t * long * 1.7)
            return gardenSpot(mid.x, mid.y, row.y * tall * swell) + SIMD3<Float>(0, 0, row.x * deep * swell)
        }
        kit.leaf.sheet(cols, 4, point: { i, j in at(Float(i) / Float(cols), outline[j]) },
                       paint: { _, j, _ in green * (j == 0 ? 0.45 : 0.8) })
        // The two ends, closed.
        for (t, turned) in [(Float(0), false), (Float(1), true)] {
            let middle = at(t, SIMD2<Float>(0, 0.4))
            for k in 1..<outline.count {
                kit.leaf.color = green * 0.6
                let a = at(t, outline[k - 1]), b = at(t, outline[k])
                if turned { kit.leaf.face(middle, b, a) } else { kit.leaf.face(middle, a, b) }
            }
        }
        for _ in 0..<leaves {
            let t = dice.next(0, 1)
            // Mostly the front and the top, which are what is seen.
            let row = 1 + Int(dice.next(0, 2.99))
            let mix = dice.next(0, 1)
            let part = outline[row - 1] + (outline[row] - outline[row - 1]) * mix
            let mid = at(t, part) + SIMD3<Float>(0, 0, 0.025)
            let out = simd_normalize(SIMD3<Float>(0, part.y - 0.4, part.x + 0.1))
            let u = gardenWay(&dice) * dice.next(0.05, 0.085)
            let v = simd_normalize(simd_cross(u, out) + SIMD3<Float>(0.001, 0, 0)) * 0.04
            kit.small.color = green * dice.next(0.7, 2.1)
            kit.small.card(mid + u, mid + v, mid - v, out)
        }
    }

    private static func gardenHedges(_ dice: inout Dice, _ kit: inout GardenKit) {
        // Low box edging behind the near bed, taller hedges towards the corners.
        gardenHedge(from: SIMD2<Float>(-4.6, -18.9), to: SIMD2<Float>(-1.7, -18.9), tall: 0.42, deep: 0.45, leaves: 450, &dice, &kit)
        gardenHedge(from: SIMD2<Float>(-10.5, -22), to: SIMD2<Float>(-5.6, -23.8), tall: 0.9, deep: 0.8, leaves: 550, &dice, &kit)
        gardenHedge(from: SIMD2<Float>(6.6, -23.4), to: SIMD2<Float>(11, -22), tall: 0.9, deep: 0.8, leaves: 500, &dice, &kit)
        // A few round clipped shrubs, clear of the path.
        let balls: [SIMD3<Float>] = [SIMD3<Float>(-5.2, -16.4, 0.55), SIMD3<Float>(-1.5, -22.9, 0.38), SIMD3<Float>(2.9, -22.4, 0.5),
                                     SIMD3<Float>(6.9, -15.8, 0.6)]
        for ball in balls {
            let size = SIMD3<Float>(ball.z, ball.z * 0.8, ball.z)
            let at = gardenSpot(ball.x, ball.y, size.y * 0.7)
            kit.leaf.color = SIMD3<Float>(0.03, 0.08, 0.022)
            kit.leaf.blob(kit.round, at: at, size: size * 0.86, uneven: 0.05, &dice)
            gardenCluster(&kit.small, at: at, size: size, count: 260, leaf: 0.06, tone: SIMD3<Float>(0.07, 0.17, 0.04), core: 0.88, &dice)
        }
    }

    // MARK: Garden wall

    /// An old brick wall with stone coping and piers, and a plank gate under a rose arch where the path ends.
    private static func gardenWall(_ dice: inout Dice, _ kit: inout GardenKit) {
        let z: Float = -25.7
        let brick = SIMD3<Float>(0.5, 0.22, 0.13)
        let coping = SIMD3<Float>(0.34, 0.31, 0.26)
        let runs: [SIMD2<Float>] = [SIMD2<Float>(-20, -0.25), SIMD2<Float>(1.65, 20)]
        for run in runs {
            var x = run.x
            while x < run.y - 0.05 {
                let wide = min(1.4, run.y - x)
                let base = gardenGround(x + wide / 2, z) - 0.15
                // Damp and dirt darken the foot; old repairs make whole stretches paler or redder.
                let tone = brick * (0.9 + 0.15 * sin(x * 0.9) * sin(x * 0.23 + 1))
                kit.brick.color = tone * 0.62
                kit.brick.slab(gardenSquare(wide, 0.4), at: SIMD3<Float>(x + wide / 2, base, z), height: 0.5, bevel: 0.002)
                kit.brick.color = tone
                kit.brick.slab(gardenSquare(wide, 0.38), at: SIMD3<Float>(x + wide / 2, base + 0.5, z), height: 1.5, bevel: 0.002)
                x += wide
            }
            var cap = run.x
            while cap < run.y - 0.05 {
                let wide = min(dice.next(0.6, 0.85), run.y - cap)
                let base = gardenGround(cap + wide / 2, z) + 1.84
                kit.stone.color = coping * dice.next(0.75, 1.15)
                kit.stone.slab(gardenSquare(wide - 0.025, 0.54), at: SIMD3<Float>(cap + wide / 2, base + dice.next(-0.015, 0.015), z), height: 0.13, bevel: 0.04)
                cap += wide
            }
        }
        let piers: [Float] = [-12.4, -8.2, -4.2, -0.45, 1.85, 5.6, 9.8, 14]
        for x in piers {
            let base = gardenGround(x, z) - 0.15
            kit.brick.color = brick * 0.92
            kit.brick.slab(gardenSquare(0.52, 0.56), at: SIMD3<Float>(x, base, z + 0.04), height: 2.38, bevel: 0.01)
            kit.stone.color = coping
            kit.stone.slab(gardenSquare(0.7, 0.72), at: SIMD3<Float>(x, base + 2.38, z + 0.04), height: 0.14, bevel: 0.05)
            let top = SIMD3<Float>(x, base + 2.52, z + 0.04)
            kit.stone.lathe([SIMD2<Float>(0.1, 0), SIMD2<Float>(0.07, 0.07), SIMD2<Float>(0.17, 0.18), SIMD2<Float>(0.13, 0.32), SIMD2<Float>(0, 0.38)], at: top, sides: 8)
        }
        // The gate: planks with gaps, two braces and iron-dark hinges, in a wall gap from -0.2 to 1.6.
        let floor = gardenGround(0.7, z)
        for k in 0..<9 {
            let x: Float = -0.1 + Float(k) * 0.2
            let off: Float = (x - 0.7) / 0.85
            let tall: Float = 1.5 + 0.35 * max(0, 1 - off * off)
            kit.wood.color = SIMD3<Float>(0.2, 0.17, 0.12) * dice.next(0.75, 1.2)
            kit.wood.slab(gardenSquare(0.175, 0.07), at: SIMD3<Float>(x, floor + 0.05, z), height: tall, bevel: 0.015)
        }
        for y in [Float(0.35), Float(1.25)] {
            kit.wood.color = SIMD3<Float>(0.13, 0.1, 0.07)
            kit.wood.beam(SIMD3<Float>(-0.18, floor + y, z + 0.07), SIMD3<Float>(1.58, floor + y, z + 0.07), wide: 0.06, thick: 0.13)
        }
        // The arch over it, standing a little forward of the wall.
        let front: Float = z + 0.6
        kit.wood.color = SIMD3<Float>(0.24, 0.2, 0.14)
        for back in [Float(0), Float(0.35)] {
            var last = SIMD3<Float>(-0.35, floor - 0.05, front - back)
            let tops: [SIMD2<Float>] = (0...8).map { k in
                let a = Float.pi * (1 - Float(k) / 8)
                return SIMD2<Float>(0.7 + cos(a) * 1.05, 1.9 + sin(a) * 0.75)
            }
            for point in tops + [SIMD2<Float>(1.75, -0.05)] {
                let next = SIMD3<Float>(point.x, floor + point.y, front - back)
                kit.wood.beam(last, next, wide: 0.08, thick: 0.08)
                last = next
            }
        }
        for k in 0...8 {
            let a = Float.pi * Float(k) / 8
            let x: Float = 0.7 + cos(a) * 1.05, y: Float = floor + 1.9 + sin(a) * 0.75
            kit.wood.beam(SIMD3<Float>(x, y, front), SIMD3<Float>(x, y, front - 0.35), wide: 0.05, thick: 0.05)
            gardenCluster(&kit.small, at: SIMD3<Float>(x, y + 0.04, front - 0.1), size: SIMD3<Float>(0.28, 0.22, 0.26), count: 80,
                          leaf: 0.07, tone: SIMD3<Float>(0.07, 0.18, 0.045), core: 0.3, &dice)
            for _ in 0..<4 {
                let at = SIMD3<Float>(x + dice.next(-0.2, 0.2), y + dice.next(-0.12, 0.2), front + 0.12)
                gardenCluster(&kit.small, at: at, size: SIMD3<Float>(0.07, 0.065, 0.05), count: 12, leaf: 0.045,
                              tone: SIMD3<Float>(0.75, 0.22, 0.33), core: 0.4, &dice)
            }
        }
    }

    /// Weathered picket fences down both sides, which a wide window sees.
    private static func gardenFence(_ dice: inout Dice, _ kit: inout GardenKit) {
        for side in [Float(-1), Float(1)] {
            let x = side * 12.5
            var z: Float = -24.6
            var n = 0
            while z < 6 {
                let y = gardenGround(x, z)
                kit.wood.color = SIMD3<Float>(0.3, 0.27, 0.21) * dice.next(0.7, 1.15)
                kit.wood.slab(gardenSquare(0.07, 0.2), at: SIMD3<Float>(x, y + 0.04, z), height: dice.next(0.98, 1.08), bevel: 0.03)
                if n % 7 == 0 {
                    let rail = z + 2.52
                    for lift in [Float(0.3), Float(0.8)] {
                        kit.wood.color = SIMD3<Float>(0.18, 0.15, 0.11)
                        kit.wood.beam(SIMD3<Float>(x + side * 0.06, y + lift, z), SIMD3<Float>(x + side * 0.06, gardenGround(x, rail) + lift, rail), wide: 0.05, thick: 0.09)
                    }
                    kit.wood.slab(gardenSquare(0.14, 0.14), at: SIMD3<Float>(x + side * 0.1, y - 0.1, z), height: 1.3, bevel: 0.03)
                }
                n += 1
                z += 0.36
            }
        }
    }

    /// Roses and ivy that climb the wall: woody stems that wander upward, thick with leaves, some in flower.
    private static func gardenClimbers(_ dice: inout Dice, _ kit: inout GardenKit) {
        // Where each starts, how high it reaches, and whether it flowers.
        let spots: [SIMD3<Float>] = [SIMD3<Float>(-6.2, 2.1, 0), SIMD3<Float>(-2.2, 2.3, 1), SIMD3<Float>(3.4, 2.2, 1),
                                     SIMD3<Float>(7.4, 1.9, 0), SIMD3<Float>(-10.6, 2.2, 1), SIMD3<Float>(11.6, 2.1, 0)]
        let face: Float = -25.45
        for spot in spots {
            let foot = SIMD3<Float>(spot.x, gardenGround(spot.x, face), face)
            for _ in 0..<3 {
                var last = foot
                let lean = dice.next(-0.45, 0.45)
                for step in 1...4 {
                    let t = Float(step) / 4
                    let next = foot + SIMD3<Float>(lean * Float(step) + dice.next(-0.2, 0.2), spot.y * t, dice.next(-0.02, 0.03))
                    kit.bark.color = SIMD3<Float>(0.13, 0.09, 0.055)
                    kit.bark.limb(last, next, 0.04 * (1.2 - t), 0.04 * (1.2 - t - 0.25) + 0.005, sides: 4)
                    gardenCluster(&kit.small, at: next + SIMD3<Float>(0, 0, 0.08), size: SIMD3<Float>(0.5, 0.34, 0.13), count: 55,
                                  leaf: 0.085, tone: SIMD3<Float>(0.055, 0.15, 0.035), core: 0.2, &dice)
                    if spot.z > 0.5 && step > 1 {
                        for _ in 0..<2 {
                            let at = next + SIMD3<Float>(dice.next(-0.35, 0.35), dice.next(-0.2, 0.22), 0.22)
                            gardenCluster(&kit.small, at: at, size: SIMD3<Float>(0.07, 0.065, 0.04), count: 10, leaf: 0.045,
                                          tone: SIMD3<Float>(0.78, 0.5, 0.56), core: 0.4, &dice)
                        }
                    }
                    last = next
                }
            }
        }
    }

    // MARK: Garden things

    /// A terracotta pot with a lip, dark soil inside and flowers growing out of it.
    private static func gardenPot(at: SIMD3<Float>, wide: Float, first: Int, _ dice: inout Dice, _ kit: inout GardenKit) {
        let clay = SIMD3<Float>(0.52, 0.19, 0.075) * dice.next(0.85, 1.15)
        let profile: [SIMD2<Float>] = [SIMD2<Float>(0.62, 0), SIMD2<Float>(0.72, 0.18), SIMD2<Float>(0.94, 1.3), SIMD2<Float>(1.1, 1.34),
                                       SIMD2<Float>(1.1, 1.6), SIMD2<Float>(0.9, 1.6), SIMD2<Float>(0.86, 1.42)]
        kit.stone.color = clay
        kit.stone.lathe(profile.map { $0 * wide }, at: at, sides: 14)
        kit.stone.color = SIMD3<Float>(0.06, 0.038, 0.022)
        kit.stone.lathe([SIMD2<Float>(0.88 * wide, 1.44 * wide), SIMD2<Float>(0, 1.52 * wide)], at: at, sides: 14)
        let top = at + SIMD3<Float>(0, 1.48 * wide, 0)
        gardenCluster(&kit.small, at: top + SIMD3<Float>(0, wide * 0.35, 0), size: SIMD3<Float>(1.1, 0.65, 1.1) * wide, count: 90,
                      leaf: 0.065, tone: SIMD3<Float>(0.07, 0.18, 0.04), core: 0.2, &dice)
        for _ in 0..<12 {
            let a = dice.next(0, 6.28), r = dice.next(0, 0.9) * wide
            let foot = top + SIMD3<Float>(cos(a) * r, 0, sin(a) * r)
            gardenFlower(&kit.leaf, at: foot, tall: wide * dice.next(0.6, 1.4), wide: 0.065, tone: gardenBlooms[first % gardenBlooms.count], &dice)
        }
    }

    /// A slatted garden bench against the border, and pots by the gate, the bench and the water.
    private static func gardenFurniture(_ dice: inout Dice, _ kit: inout GardenKit) {
        let x: Float = -2.7, z: Float = -22.2
        let floor = gardenGround(x, z)
        func up(_ dx: Float, _ dy: Float, _ dz: Float) -> SIMD3<Float> { SIMD3<Float>(x + dx, floor + dy, z + dz) }
        let teak = SIMD3<Float>(0.4, 0.22, 0.1)
        for k in 0..<4 {
            kit.wood.color = teak * dice.next(0.8, 1.15)
            let back = -0.21 + Float(k) * 0.14
            kit.wood.beam(up(-0.95, 0.5, back), up(0.95, 0.5, back), wide: 0.115, thick: 0.045)
        }
        for k in 0..<3 {
            kit.wood.color = teak * dice.next(0.8, 1.15)
            let y = 0.68 + Float(k) * 0.16
            let lean = -0.29 - Float(k) * 0.045
            kit.wood.beam(up(-0.95, y, lean), up(0.95, y, lean), wide: 0.04, thick: 0.12)
        }
        for side in [Float(-0.9), Float(0.9)] {
            kit.wood.color = teak * 0.75
            kit.wood.beam(up(side, -0.04, 0.2), up(side, 0.72, 0.2), wide: 0.085, thick: 0.085)
            kit.wood.beam(up(side, -0.04, -0.25), up(side, 1.08, -0.4), wide: 0.085, thick: 0.085)
            kit.wood.beam(up(side, 0.72, 0.28), up(side, 0.72, -0.34), wide: 0.1, thick: 0.045)
            kit.wood.beam(up(side, 0.44, 0.22), up(side, 0.44, -0.28), wide: 0.05, thick: 0.08)
        }
        // x, z, size.
        let pots: [SIMD3<Float>] = [
            SIMD3<Float>(-0.65, -24.3, 0.26), SIMD3<Float>(2.1, -24.4, 0.3), SIMD3<Float>(-4.15, -22, 0.3), SIMD3<Float>(-4.6, -22.5, 0.2),
            SIMD3<Float>(-1.9, -15.4, 0.22), SIMD3<Float>(-2.35, -15.35, 0.16), SIMD3<Float>(0.75, -15.5, 0.2), SIMD3<Float>(7.2, -20, 0.28)]
        for (i, pot) in pots.enumerated() {
            gardenPot(at: gardenSpot(pot.x, pot.y, -0.02), wide: pot.z, first: i, &dice, &kit)
        }
    }

    /// An arched red footbridge over the inlet, with posts and a rail to each side.
    private static func gardenBridge(_ kit: inout GardenKit) {
        let from: Float = 2.3, to: Float = 6.5, z: Float = -16.4
        func deck(_ t: Float, _ lift: Float, _ across: Float) -> SIMD3<Float> {
            SIMD3<Float>(from + (to - from) * t, 0.36 + 0.75 * sin(t * Float.pi) + lift, z + across)
        }
        let lacquer = SIMD3<Float>(0.48, 0.045, 0.025)
        let planks = 18
        for i in 0..<planks {
            let a = Float(i) / Float(planks), b = Float(i + 1) / Float(planks)
            kit.wood.color = SIMD3<Float>(0.26, 0.13, 0.07) * (i % 2 == 0 ? 1 : 0.78)
            kit.wood.beam(deck(a + 0.004, 0, 0), deck(b - 0.004, 0, 0), wide: 1.2, thick: 0.09)
            for across in [Float(-0.6), Float(0.6)] {
                kit.red.color = lacquer
                kit.red.beam(deck(a, -0.06, across), deck(b, -0.06, across), wide: 0.1, thick: 0.13)
                kit.red.beam(deck(a, 0.64, across), deck(b, 0.64, across), wide: 0.09, thick: 0.08)
                kit.red.beam(deck(a, 0.34, across), deck(b, 0.34, across), wide: 0.05, thick: 0.05)
            }
        }
        for i in 0...4 {
            let t = Float(i) / 4
            for across in [Float(-0.6), Float(0.6)] {
                // The end posts stand taller.
                let tall: Float = i == 0 || i == 4 ? 0.9 : 0.68
                kit.red.color = lacquer
                kit.red.beam(deck(t, -0.25, across), deck(t, tall, across), wide: 0.11, thick: 0.11)
                kit.stone.color = SIMD3<Float>(0.05, 0.045, 0.04)
                kit.stone.lathe([SIMD2<Float>(0.08, 0), SIMD2<Float>(0.085, 0.05), SIMD2<Float>(0, 0.13)], at: deck(t, tall, across), sides: 6)
            }
        }
    }

    /// A stone lantern about 1.7 metres tall. The window inside is added on its own.
    private static func gardenLantern(at: SIMD3<Float>, _ kit: inout GardenKit) {
        let granite = SIMD3<Float>(0.3, 0.29, 0.25)
        kit.stone.color = granite * 0.75
        kit.stone.lathe([SIMD2<Float>(0.42, 0), SIMD2<Float>(0.38, 0.18), SIMD2<Float>(0.2, 0.24)], at: at, sides: 6)
        kit.stone.color = granite
        kit.stone.lathe([SIMD2<Float>(0.15, 0.22), SIMD2<Float>(0.12, 0.5), SIMD2<Float>(0.14, 0.76), SIMD2<Float>(0.32, 0.86),
                         SIMD2<Float>(0.34, 0.93), SIMD2<Float>(0, 0.94)], at: at, sides: 6)
        for x in [Float(-0.16), Float(0.16)] {
            for z in [Float(-0.16), Float(0.16)] {
                kit.stone.beam(at + SIMD3<Float>(x, 0.92, z), at + SIMD3<Float>(x, 1.25, z), wide: 0.07, thick: 0.07)
            }
        }
        // The roof, with a deep overhang.
        kit.stone.color = granite * 0.9
        kit.stone.lathe([SIMD2<Float>(0, 1.24), SIMD2<Float>(0.5, 1.25), SIMD2<Float>(0.56, 1.33), SIMD2<Float>(0.28, 1.44),
                         SIMD2<Float>(0.1, 1.56), SIMD2<Float>(0.06, 1.6), SIMD2<Float>(0.11, 1.68), SIMD2<Float>(0, 1.76)], at: at, sides: 6)
        var dice = Dice(7)
        for _ in 0..<14 {
            let a = dice.next(0, 6.28), r = dice.next(0.18, 0.46)
            kit.stone.color = SIMD3<Float>(0.09, 0.16, 0.035) * dice.next(0.8, 1.3)
            let on = at + SIMD3<Float>(cos(a) * r, 1.52 - r * 0.38, sin(a) * r)
            kit.stone.blob(kit.pebble, at: on, size: SIMD3<Float>(0.09, 0.03, 0.08), uneven: 0.3, &dice)
        }
    }

    // MARK: Garden trees

    /// A cherry in bloom: a flared and leaning trunk, boughs that fork twice, and clouds of blossom in layers.
    private static func gardenCherry(_ tree: SIMD4<Float>, petals: Int, _ dice: inout Dice, _ kit: inout GardenKit) {
        let high = tree.z
        let bark = SIMD3<Float>(0.13, 0.078, 0.062)
        let base = gardenSpot(tree.x, tree.y, -0.12)
        let bend = SIMD3<Float>(dice.next(-0.35, 0.35), high * 0.22, dice.next(-0.2, 0.2))
        let knee = base + bend
        let fork = knee + SIMD3<Float>(-bend.x * 0.6, high * 0.18, -bend.z * 0.6)
        let thick = high * 0.05
        kit.bark.color = bark
        kit.bark.limb(base, base + bend * 0.18, thick * 1.75, thick * 1.15, sides: 8)
        kit.bark.limb(base + bend * 0.18, knee, thick * 1.15, thick * 0.9, sides: 8)
        kit.bark.limb(knee, fork, thick * 0.9, thick * 0.75, sides: 8)
        // Roots that grip the ground.
        for k in 0..<5 {
            let a = Float(k) * 1.26 + dice.next(-0.3, 0.3)
            let out = base + SIMD3<Float>(cos(a) * thick * 3.6, 0.1, sin(a) * thick * 3.6)
            kit.bark.limb(base + SIMD3<Float>(0, thick * 1.6, 0), out, thick * 0.6, thick * 0.12, sides: 5)
        }
        let boughs = 4
        let turn = dice.next(0, 6.28)
        var ends: [SIMD3<Float>] = []
        for k in 0..<boughs {
            let a = turn + Float(k) / Float(boughs) * 2 * Float.pi + dice.next(-0.3, 0.3)
            let reach = high * dice.next(0.3, 0.46)
            let way = SIMD3<Float>(cos(a) * reach, high * dice.next(0.16, 0.38), sin(a) * reach * 0.75)
            let end = fork + way
            let elbow = fork + way * 0.5 + SIMD3<Float>(dice.next(-0.25, 0.25), high * 0.09, dice.next(-0.25, 0.25))
            kit.bark.color = bark
            kit.bark.limb(fork, elbow, thick * 0.55, thick * 0.34, sides: 6)
            kit.bark.limb(elbow, end, thick * 0.34, thick * 0.1, sides: 5)
            let twig = elbow + SIMD3<Float>(dice.next(-0.2, 0.2), dice.next(0.1, 0.24), dice.next(-0.15, 0.15)) * high
            kit.bark.limb(elbow, twig, thick * 0.22, thick * 0.06, sides: 4)
            ends.append(end)
            ends.append(twig)
            ends.append(elbow + SIMD3<Float>(0, high * 0.1, 0))
        }
        ends.append(fork + SIMD3<Float>(0, high * 0.42, 0))
        let pale = SIMD3<Float>(0.86, 0.56, 0.64), white = SIMD3<Float>(0.88, 0.76, 0.76), deep = SIMD3<Float>(0.72, 0.28, 0.42)
        for i in 0..<(ends.count * 3) {
            let end = ends[i % ends.count]
            let dx = dice.next(-0.14, 0.14), dy = dice.next(-0.04, 0.09), dz = dice.next(-0.11, 0.11)
            let at = end + SIMD3<Float>(dx, dy, dz) * high
            let wide = high * dice.next(0.065, 0.11)
            let tone = i % 7 == 0 ? deep : i % 3 == 0 ? white : pale
            gardenCluster(&kit.leaf, at: at, size: SIMD3<Float>(wide, wide * 0.6, wide * 0.9), count: petals, leaf: high * 0.027,
                          tone: tone, core: 0.15, &dice)
        }
    }

    private static func gardenCherries(_ dice: inout Dice, _ kit: inout GardenKit) {
        // x, z, height, petals to a cluster. The first stand inside the wall, the rest behind it.
        let trees: [SIMD4<Float>] = [
            SIMD4<Float>(-5.6, -21.4, 4.8, 30), SIMD4<Float>(6.4, -23, 4.6, 28), SIMD4<Float>(-9.8, -16.5, 4.4, 20),
            SIMD4<Float>(10, -16, 4.2, 20), SIMD4<Float>(-3.4, -31, 5.6, 22), SIMD4<Float>(6, -33, 5.4, 18),
            SIMD4<Float>(-10.5, -30, 6, 14), SIMD4<Float>(12, -29, 5.8, 14)]
        for tree in trees { gardenCherry(tree, petals: Int(tree.w), &dice, &kit) }
    }

    // MARK: Garden pond

    /// Lily pads and lotus out of everyone's way, reeds by the banks, and petals afloat.
    private static func gardenPondLife(_ dice: inout Dice, _ kit: inout GardenKit) {
        let groups: [SIMD2<Float>] = [
            SIMD2<Float>(-3.9, -5.5), SIMD2<Float>(4.2, -7), SIMD2<Float>(-4.8, -1), SIMD2<Float>(4.9, 0.5),
            SIMD2<Float>(1.4, -13.2), SIMD2<Float>(-4.4, -13), SIMD2<Float>(5.1, -12.6)]
        for (g, group) in groups.enumerated() {
            for k in 0..<5 {
                let x = group.x + dice.next(-0.75, 0.75), z = group.y + dice.next(-0.6, 0.6)
                let wide = dice.next(0.16, 0.32), turn = dice.next(0, 6.28)
                let y: Float = PlaceScenery.waterLevel + 0.008 + Float(k) * 0.0015
                let mid = SIMD3<Float>(x, y, z)
                func rim(_ i: Int) -> SIMD3<Float> {
                    // A notch is left out, as lily leaves have.
                    let a = turn + Float(i) / 12 * 5.75
                    return mid + SIMD3<Float>(cos(a) * wide, 0.006, -sin(a) * wide)
                }
                kit.flat.color = SIMD3<Float>(0.06, 0.17, 0.05) * dice.next(0.8, 1.3)
                for i in 0..<12 { kit.flat.face(mid, rim(i), rim(i + 1)) }
                if k == 0 && g % 2 == 0 {
                    for ring in 0..<2 {
                        let reach: Float = ring == 0 ? 0.15 : 0.09
                        for i in 0..<8 {
                            let a = Float(i) / 8 * 6.28 + Float(ring) * 0.4
                            let tip = mid + SIMD3<Float>(cos(a) * reach, 0.05 + Float(ring) * 0.07, sin(a) * reach)
                            let side = SIMD3<Float>(-sin(a), 0, cos(a)) * 0.045
                            kit.small.color = ring == 0 ? SIMD3<Float>(0.8, 0.4, 0.52) : SIMD3<Float>(0.86, 0.68, 0.7)
                            kit.small.card(mid + SIMD3<Float>(0, 0.02, 0) + side, mid + SIMD3<Float>(0, 0.02, 0) - side, tip,
                                           simd_normalize(SIMD3<Float>(cos(a), 1.2, sin(a))))
                        }
                    }
                }
            }
        }
        // Reeds and iris leaves standing in the shallows.
        let reeds: [SIMD2<Float>] = [SIMD2<Float>(-5, -13.8), SIMD2<Float>(-5.9, -6), SIMD2<Float>(6, -3.5), SIMD2<Float>(6.3, -14), SIMD2<Float>(-6, 2)]
        for reed in reeds {
            for _ in 0..<45 {
                let foot = SIMD3<Float>(reed.x + dice.next(-0.4, 0.4), 0.14, reed.y + dice.next(-0.3, 0.3))
                let tip = foot + SIMD3<Float>(dice.next(-0.25, 0.25), dice.next(0.35, 0.85), dice.next(-0.2, 0.2))
                kit.small.color = SIMD3<Float>(0.11, 0.22, 0.05) * dice.next(0.7, 1.35)
                kit.small.card(foot - SIMD3<Float>(0.022, 0, 0), foot + SIMD3<Float>(0.022, 0, 0), tip, SIMD3<Float>(0, 0.6, 0.8))
            }
            for k in 0..<3 {
                let head = SIMD3<Float>(reed.x + dice.next(-0.3, 0.3), dice.next(0.65, 0.9), reed.y + 0.1)
                gardenCluster(&kit.small, at: head, size: SIMD3<Float>(0.06, 0.05, 0.05), count: 9, leaf: 0.05,
                              tone: gardenBlooms[k == 0 ? 2 : 3], core: 0.3, &dice)
            }
        }
        // Petals drift along the far bank and a few float close by.
        for _ in 0..<260 {
            let x = dice.next(-7, 7), out = dice.next(0, 1)
            let z = gardenShore(x) + 0.35 + out * out * 3.5
            gardenPetal(&kit.small, at: SIMD3<Float>(x, PlaceScenery.waterLevel + 0.007, z), &dice)
        }
        for _ in 0..<110 {
            let x = dice.next(-4, 4), z = dice.next(-6, 3.5)
            gardenPetal(&kit.small, at: SIMD3<Float>(x, PlaceScenery.waterLevel + 0.007, z), &dice)
        }
    }

    // MARK: Garden distance

    /// Taller trees beyond the wall, paler and bluer the farther they stand.
    private static func gardenWoods(_ p: Palette, _ dice: inout Dice, _ kit: inout GardenKit) {
        // x, z, height, kind: 0 round and green, 1 dark and pointed, 2 in blossom.
        let trees: [SIMD4<Float>] = [
            SIMD4<Float>(-7.5, -38, 8, 0), SIMD4<Float>(-1.5, -46, 7, 2), SIMD4<Float>(3, -40, 9, 1), SIMD4<Float>(9, -44, 9.5, 0),
            SIMD4<Float>(-13, -46, 10, 1), SIMD4<Float>(-5, -58, 9, 0), SIMD4<Float>(6.5, -57, 8, 2), SIMD4<Float>(13, -52, 11, 1),
            SIMD4<Float>(-18, -36, 9, 0), SIMD4<Float>(17, -37, 9, 0), SIMD4<Float>(-22, -55, 12, 1), SIMD4<Float>(23, -58, 11, 0),
            SIMD4<Float>(1, -68, 9, 1), SIMD4<Float>(-12, -70, 10, 0), SIMD4<Float>(14, -72, 11, 2)]
        for tree in trees {
            let haze: Float = min(0.65, max(0, (-tree.y - 28) / 75))
            func pale(_ c: SIMD3<Float>) -> SIMD3<Float> { simd_mix(c, p.far, SIMD3<Float>(repeating: haze)) }
            let base = SIMD3<Float>(tree.x, 0.4, tree.y)
            let high = tree.z
            kit.woods.color = pale(SIMD3<Float>(0.09, 0.06, 0.045))
            kit.woods.limb(base, base + SIMD3<Float>(0, high * 0.55, 0), high * 0.035, high * 0.015, sides: 5)
            if tree.w > 0.5 && tree.w < 1.5 {
                for k in 0..<7 {
                    let t = Float(k) / 6
                    let at = base + SIMD3<Float>(0, high * (0.28 + 0.68 * t), 0)
                    let wide: Float = high * (0.22 - 0.17 * t)
                    gardenCluster(&kit.woods, at: at, size: SIMD3<Float>(wide, high * 0.07, wide), count: 55, leaf: high * 0.04,
                                  tone: pale(SIMD3<Float>(0.03, 0.09, 0.045)), core: 0.2, &dice)
                }
            } else {
                let tone = tree.w > 1.5 ? SIMD3<Float>(0.8, 0.55, 0.62) : SIMD3<Float>(0.08, 0.17, 0.045)
                for k in 0..<7 {
                    let dx = k == 0 ? 0 : dice.next(-0.24, 0.24), dz = dice.next(-0.15, 0.15)
                    let dy = k == 0 ? 0.82 : dice.next(0.42, 0.74)
                    let at = base + SIMD3<Float>(dx, dy, dz) * high
                    let wide = high * dice.next(0.14, 0.2)
                    gardenCluster(&kit.woods, at: at, size: SIMD3<Float>(wide, wide * 0.75, wide), count: 55, leaf: high * 0.042,
                                  tone: pale(tone), core: 0.45, &dice)
                }
            }
        }
    }

    /// A wooded hill, and behind it one broad mountain with a pale top.
    private static func gardenFar(_ p: Palette, _ kit: inout GardenKit) {
        let dark = simd_mix(SIMD3<Float>(0.05, 0.11, 0.07), p.far, SIMD3<Float>(repeating: 0.4))
        let pale = simd_mix(SIMD3<Float>(0.13, 0.2, 0.09), p.far, SIMD3<Float>(repeating: 0.45))
        let slope = simd_mix(SIMD3<Float>(0.14, 0.2, 0.3), p.far, SIMD3<Float>(repeating: 0.55))
        let cap = simd_mix(SIMD3<Float>(0.8, 0.82, 0.86), p.low, SIMD3<Float>(repeating: 0.25))
        kit.hills.sheet(100, 7, point: { i, j in
            let x = -175 + Float(i) * 3.5
            let t = Float(j) / 7
            let roll: Float = 8.5 + 2.6 * sin(x * 0.045 + 2) + 1.3 * sin(x * 0.13)
            // Rounded tree tops along the crest and in folds down the slope.
            let crowns: Float = 0.8 * abs(sin(x * 0.55 + t * 9)) + 0.5 * abs(sin(x * 0.31 + 1 + t * 5))
            let y = (roll + crowns) * sin(t * Float.pi / 2) - 0.6
            let fold: Float = 2.5 * sin(x * 0.19 + t * 7)
            return SIMD3<Float>(x, y, -130 + 28 * (1 - t) + fold)
        }, paint: { _, _, at in
            let mix: Float = min(1, max(0, 0.5 + sin(at.x * 0.21 + at.y * 0.5) + 0.5 * sin(at.y * 1.3 - at.x * 0.47)))
            return simd_mix(dark, pale, SIMD3<Float>(repeating: mix))
        })
        kit.hills.sheet(96, 10, point: { i, j in
            let x = -240 + Float(i) * 5
            let t = Float(j) / 10
            let off: Float = abs(x + 14) / 135
            let cone: Float = 34 * pow(max(0, 1 - off), 1.7)
            let foothill: Float = 7 + 2.5 * sin(x * 0.031) + 1.2 * sin(x * 0.11)
            let jag: Float = 0.5 * sin(x * 0.37) + 0.3 * sin(x * 0.83)
            let crest = min(35, cone + foothill) + jag
            let gully: Float = 5 * sin(x * 0.16 + t * 3) * sin(t * Float.pi)
            return SIMD3<Float>(x, crest * t - 1, -310 + 60 * (1 - t) + gully)
        }, paint: { _, _, at in
            let line: Float = 26 + 2.4 * sin(at.x * 0.42) + 1.4 * sin(at.x * 0.97)
            let snow: Float = min(1, max(0, (at.y - line) / 2.5))
            return simd_mix(slope, cap, SIMD3<Float>(repeating: snow))
        })
    }

    // MARK: Garden surfaces

    // The pictures are near white: the colour of each thing is painted on its corners, so one picture serves many things.

    /// Short blades lying every way, with small gaps between the clumps.
    private static func gardenLawnSurface() -> SCNMaterial {
        let side = 256
        return textured(side: side, across: 1, along: 1, relief: 2.2, height: { x, y in
            let clump: Float = noise(x, y, side: side, cells: 11, seed: 61)
            let along: Float = noise(x, y * 4, side: side, cells: 40, seed: 62)
            let across: Float = noise(x * 4, y, side: side, cells: 40, seed: 64)
            return clump * 0.4 + max(along, across) * 0.6
        }, color: { x, y, h in
            let patch: Float = noise(x, y, side: side, cells: 4, seed: 63)
            let shade: Float = 0.62 + 0.5 * h
            return SIMD3<Float>(0.92 + 0.14 * patch, 1, 0.86) * shade
        }, rough: { _, _, h in 0.97 - 0.12 * h })
    }

    /// Crumbs of earth and bits of bark.
    private static func gardenSoilSurface() -> SCNMaterial {
        let side = 256
        return textured(side: side, across: 1, along: 1, relief: 3, height: { x, y in
            let crumb: Float = noise(x, y, side: side, cells: 34, seed: 81)
            let grit: Float = noise(x, y, side: side, cells: 90, seed: 82)
            return crumb * 0.65 + grit * 0.35
        }, color: { x, y, h in
            let bit: Float = noise(x, y, side: side, cells: 55, seed: 83) > 0.72 ? 0.25 : 0
            let shade: Float = 0.55 + 0.55 * h + bit
            return SIMD3<Float>(1, 0.97, 0.94) * shade
        }, rough: { _, _, h in 0.98 - 0.1 * h })
    }

    /// Weathered stone: broad stains, fine grain, pits and a few cracks.
    private static func gardenStoneSurface() -> SCNMaterial {
        let side = 256
        return textured(side: side, across: 1, along: 1, relief: 2, height: { x, y in
            let lumps: Float = noise(x, y, side: side, cells: 8, seed: 91)
            let grain: Float = noise(x, y, side: side, cells: 64, seed: 92)
            let vein: Float = abs(noise(x, y, side: side, cells: 5, seed: 93) - 0.5)
            let crack: Float = vein < 0.012 ? 0.3 : 0
            return lumps * 0.55 + grain * 0.35 - crack + 0.1
        }, color: { x, y, h in
            let stain: Float = noise(x, y, side: side, cells: 4, seed: 94)
            let speck: Float = noise(x, y, side: side, cells: 110, seed: 95) > 0.74 ? 0.14 : 0
            let shade: Float = 0.62 + 0.28 * h + 0.2 * stain + speck
            return SIMD3<Float>(1, 0.99, 0.96) * shade
        }, rough: { _, _, h in 0.92 - 0.14 * h })
    }

    /// Old brickwork in metres: twenty courses and seven bricks to the picture, each brick its own shade, pale sunken mortar.
    private static func gardenBrickSurface() -> SCNMaterial {
        let side = 256
        // Which brick a point is in, and whether it is on the mortar round it.
        func brick(_ x: Int, _ y: Int) -> (course: Int, along: Int, joint: Bool) {
            let course = y * 20 / side
            let shifted = (x * 7 + (course % 2) * side / 2) % (side * 7)
            let along = (shifted / side) % 7
            let inRow = (y * 20) % side
            let inBrick = shifted % side
            return (course, along, inRow < 40 || inBrick < 22)
        }
        return textured(side: side, across: 1, along: 1, relief: 2.4, height: { x, y in
            let grain: Float = noise(x, y, side: side, cells: 60, seed: 101)
            let worn: Float = noise(x, y, side: side, cells: 14, seed: 102)
            return brick(x, y).joint ? 0.2 + grain * 0.15 : 0.55 + worn * 0.3 + grain * 0.15
        }, color: { x, y, h in
            let one = brick(x, y)
            let stain: Float = noise(x, y, side: side, cells: 5, seed: 103)
            if one.joint { return SIMD3<Float>(1, 1.5, 1.85) * (0.52 + 0.2 * stain) }
            let own = Float((one.course * 37 + one.along * 61) % 17) / 16
            let shade: Float = 0.6 + 0.38 * own + 0.18 * h
            // Moss creeps in here and there.
            let moss: Float = max(0, noise(x, y, side: side, cells: 7, seed: 104) - 0.66) * 2.5
            return simd_mix(SIMD3<Float>(1, 0.95, 0.92) * shade, SIMD3<Float>(0.6, 0.95, 0.5), SIMD3<Float>(repeating: min(1, moss)))
        }, rough: { x, y, h in brick(x, y).joint ? 0.98 : 0.9 - 0.12 * h })
    }

    /// Sawn and weathered timber: long streaks of grain.
    private static func gardenWoodSurface() -> SCNMaterial {
        let side = 256
        return textured(side: side, across: 1, along: 1, relief: 1.4, height: { x, y in
            let streak: Float = noise(x, y * 9, side: side, cells: 7, seed: 111)
            let fine: Float = noise(x, y * 12, side: side, cells: 11, seed: 112)
            return streak * 0.65 + fine * 0.35
        }, color: { x, y, h in
            let patch: Float = noise(x, y, side: side, cells: 4, seed: 113)
            let shade: Float = 0.6 + 0.42 * h + 0.16 * patch
            return SIMD3<Float>(1, 0.96, 0.91) * shade
        }, rough: { _, _, h in 0.86 - 0.18 * h })
    }

    /// Cherry bark: ridges up the trunk, crossed by the short pale bands cherries have.
    private static func gardenBarkSurface() -> SCNMaterial {
        let side = 256
        return textured(side: side, across: 1, along: 1, relief: 3, height: { x, y in
            let ridge: Float = noise(x * 5, y, side: side, cells: 5, seed: 121)
            let rough: Float = noise(x, y, side: side, cells: 40, seed: 122)
            return ridge * 0.65 + rough * 0.35
        }, color: { x, y, h in
            let band: Float = noise(x, y * 7, side: side, cells: 7, seed: 123) > 0.7 ? 0.35 : 0
            let moss: Float = max(0, noise(x, y, side: side, cells: 5, seed: 124) - 0.62) * 1.6
            let tone = simd_mix(SIMD3<Float>(1, 0.96, 0.94), SIMD3<Float>(0.75, 1.1, 0.6), SIMD3<Float>(repeating: min(1, moss)))
            let shade: Float = 0.45 + 0.6 * h + band
            return tone * shade
        }, rough: { _, _, h in 0.97 - 0.1 * h })
    }

    /// A soft mottle for leaves and petals, so no two look stamped out.
    private static func gardenLeafSurface() -> SCNMaterial {
        let side = 128
        return textured(side: side, across: 1, along: 1, relief: 0.6, height: { x, y in
            noise(x, y, side: side, cells: 9, seed: 131)
        }, color: { x, y, h in
            let speck: Float = noise(x, y, side: side, cells: 23, seed: 132)
            let shade: Float = 0.86 + 0.16 * h + 0.08 * speck
            return SIMD3<Float>(1, 1, 1) * shade
        }, rough: { _, _, h in 0.82 - 0.12 * h })
    }
}
