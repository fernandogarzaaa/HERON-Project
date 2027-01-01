import CoreGraphics
import Foundation
import SceneKit
import simd

extension PlaceScenery {
    // MARK: City rooftop

    /// A high roof terrace: pavers, a parapet with clear glass, the things a real roof carries, neighbours close enough
    /// to show their windows, and the town fading into haze behind them.
    static func city(_ p: Palette) -> Built {
        var dice = Dice(7)

        // How bright the hour is, read from the palette's own ground against the day's. Everything lit goes with it,
        // so the roof is dark at night and nothing keeps a daytime colour.
        let share: SIMD3<Float> = p.ground / SIMD3<Float>(0.565, 0.53, 0.49)
        let mood = SIMD3<Float>(cityMood(share.x), cityMood(share.y), cityMood(share.z))

        var lit: Float = 0
        var glow: CGFloat = 0
        switch p.hour {
        case "night": (lit, glow) = (0.38, 1.15)
        case "dusk": (lit, glow) = (0.24, 0.85)
        case "dawn": (lit, glow) = (0.08, 0.5)
        default: break
        }
        let lampsOn = p.hour == "dusk" || p.night

        // `near` throws shadows, `still` only takes them or is too far to matter.
        var near = CityKit(mood: mood)
        var still = CityKit(mood: mood)
        cityDeck(&still, &dice)
        cityParapetRail(&near, &still, &dice)
        cityPlant(&near, &still, &dice)
        cityPlanters(&near, &still, &dice)
        cityStrings(&near, &still, lampsOn: lampsOn)
        cityNeighbours(&still, &dice, p: p, lit: lit)
        cityTown(&still, &dice, p: p)

        let materials = cityMaterials(p, lit: lit, glow: glow, lampsOn: lampsOn)
        let root = SCNNode()
        for (kit, throwsShadow) in [(near, true), (still, false)] {
            for (i, mesh) in kit.all.enumerated() where !mesh.order.isEmpty {
                let node = SCNNode(geometry: mesh.geometry(materials[i]))
                // Stains and contact shade first, then light on the floor, then the glass, which shows all of them.
                if i >= CityKit.firstClear { node.renderingOrder = 1 + i - CityKit.firstClear }
                node.name = throwsShadow ? "city-near" : "city-still"
                root.addChildNode(node)
            }
        }
        settle(root)
        // Only the solid things close by throw the sun's shadow.
        root.enumerateChildNodes { node, _ in
            guard node.name == "city-near", let material = node.geometry?.firstMaterial else { return }
            node.castsShadow = material.writesToDepthBuffer
        }

        let air = simd_mix(p.low, p.far, SIMD3<Float>(repeating: 0.35))
        let picture = sky(top: shown(p.top), low: shown(p.low), air: shown(air), night: p.night, clouds: p.night ? 0 : 7)
        return Built(node: root, sky: picture, air: OfficeColor(rgb: air).platformColor, airFrom: 40, airTo: p.night ? 540 : 500)
    }

    private static func cityMood(_ share: Float) -> Float { pow(max(0, min(1.05, share)), 0.7) }

    // MARK: City meshes

    /// Triangles gathered by hand, each corner with its own colour, so one material can carry many tones.
    private struct CityMesh {
        /// Metres that one picture covers, across and up.
        var tile = SIMD2<Float>(1, 1)
        /// What every colour is multiplied by: the light of the hour.
        var mood = SIMD3<Float>(1, 1, 1)
        var points: [SCNVector3] = []
        var normals: [SCNVector3] = []
        var uvs: [CGPoint] = []
        var colors: [SIMD4<Float>] = []
        var order: [UInt32] = []

        mutating func corner(_ at: SIMD3<Float>, _ out: SIMD3<Float>, _ uv: SIMD2<Float>, _ color: SIMD3<Float>) -> UInt32 {
            points.append(SCNVector3(at))
            normals.append(SCNVector3(out))
            uvs.append(CGPoint(x: CGFloat(uv.x), y: CGFloat(uv.y)))
            let c = color * mood
            colors.append(SIMD4<Float>(c.x, c.y, c.z, 1))
            return UInt32(points.count - 1)
        }

        /// The picture laid flat on whichever way the face looks most.
        private func planar(_ at: SIMD3<Float>, _ out: SIMD3<Float>) -> SIMD2<Float> {
            let a = simd_abs(out)
            if a.y >= a.x && a.y >= a.z { return SIMD2<Float>(at.x, at.z) / tile }
            if a.x >= a.z { return SIMD2<Float>(at.z, -at.y) / tile }
            return SIMD2<Float>(at.x, -at.y) / tile
        }

        /// Corners go round counter-clockwise as the viewer sees them.
        mutating func face(_ ring: [SIMD3<Float>], _ color: SIMD3<Float>, uv: [SIMD2<Float>]? = nil, shift: SIMD2<Float> = SIMD2<Float>(0, 0)) {
            let cross = simd_cross(ring[1] - ring[0], ring[2] - ring[0])
            let length = simd_length(cross)
            let out: SIMD3<Float> = length > 0 ? cross / length : SIMD3<Float>(0, 1, 0)
            var ids: [UInt32] = []
            for (i, at) in ring.enumerated() {
                let spot: SIMD2<Float> = uv?[i] ?? (planar(at, out) + shift)
                ids.append(corner(at, out, spot, color))
            }
            for i in 1..<(ids.count - 1) { order.append(contentsOf: [ids[0], ids[i], ids[i + 1]]) }
        }

        mutating func quad(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>, _ d: SIMD3<Float>, _ color: SIMD3<Float>) {
            face([a, b, c, d], color)
        }

        /// A face of a solid whose inside holds `middle`, turned to look away from it.
        private mutating func outward(_ ring: [SIMD3<Float>], _ middle: SIMD3<Float>, _ color: SIMD3<Float>) {
            var sum = SIMD3<Float>(0, 0, 0)
            for at in ring { sum += at }
            sum /= Float(ring.count)
            let cross = simd_cross(ring[1] - ring[0], ring[2] - ring[0])
            face(simd_dot(cross, sum - middle) < 0 ? Array(ring.reversed()) : ring, color)
        }

        /// A box standing on `foot`. With a `bevel`, its edges are cut so they catch the light as real edges do.
        mutating func box(_ foot: SIMD3<Float>, _ size: SIMD3<Float>, _ color: SIMD3<Float>, yaw: Float = 0, bevel: Float = 0) {
            let half = size / 2
            let middle = foot + SIMD3<Float>(0, half.y, 0)
            let c: Float = cos(yaw), s: Float = sin(yaw)
            let cut: Float = min(bevel, min(half.x, min(half.y, half.z)) * 0.8)
            // The three points at a corner: one on each of the faces that meet there.
            func at(_ axis: Int, _ sx: Float, _ sy: Float, _ sz: Float) -> SIMD3<Float> {
                let x: Float = sx * (half.x - (axis == 0 ? 0 : cut))
                let y: Float = sy * (half.y - (axis == 1 ? 0 : cut))
                let z: Float = sz * (half.z - (axis == 2 ? 0 : cut))
                return middle + SIMD3<Float>(c * x + s * z, y, -s * x + c * z)
            }
            for s1 in [Float(-1), Float(1)] {
                outward([at(0, s1, -1, -1), at(0, s1, 1, -1), at(0, s1, 1, 1), at(0, s1, -1, 1)], middle, color)
                outward([at(2, -1, -1, s1), at(2, 1, -1, s1), at(2, 1, 1, s1), at(2, -1, 1, s1)], middle, color)
                // Nobody sees the underside of what stands on the floor.
                if s1 > 0 || foot.y > 0.05 {
                    outward([at(1, -1, s1, -1), at(1, 1, s1, -1), at(1, 1, s1, 1), at(1, -1, s1, 1)], middle, color)
                }
            }
            guard cut > 0 else { return }
            for a in [Float(-1), Float(1)] {
                for b in [Float(-1), Float(1)] {
                    outward([at(0, a, b, -1), at(0, a, b, 1), at(1, a, b, 1), at(1, a, b, -1)], middle, color)
                    outward([at(1, -1, a, b), at(1, 1, a, b), at(2, 1, a, b), at(2, -1, a, b)], middle, color)
                    outward([at(0, a, -1, b), at(0, a, 1, b), at(2, a, 1, b), at(2, a, -1, b)], middle, color)
                    for d in [Float(-1), Float(1)] {
                        outward([at(0, a, b, d), at(1, a, b, d), at(2, a, b, d)], middle, color)
                    }
                }
            }
        }

        /// A turned shape. `profile` is radius and height pairs from the bottom up.
        mutating func lathe(_ at: SIMD3<Float>, _ profile: [SIMD2<Float>], sides: Int, _ color: SIMD3<Float>) {
            for k in 0..<(profile.count - 1) {
                let low = profile[k], high = profile[k + 1]
                let rise: Float = high.y - low.y, grow: Float = high.x - low.x
                let length: Float = max(0.0001, (rise * rise + grow * grow).squareRoot())
                var ids: [UInt32] = []
                for i in 0...sides {
                    let a: Float = Float(i) / Float(sides) * 2 * Float.pi
                    let d = SIMD3<Float>(sin(a), 0, cos(a))
                    let out: SIMD3<Float> = d * (rise / length) + SIMD3<Float>(0, -grow / length, 0)
                    let round: Float = a * max(low.x, high.x) / tile.x
                    ids.append(corner(at + d * low.x + SIMD3<Float>(0, low.y, 0), out, SIMD2<Float>(round, -low.y / tile.y), color))
                    ids.append(corner(at + d * high.x + SIMD3<Float>(0, high.y, 0), out, SIMD2<Float>(round, -high.y / tile.y), color))
                }
                for i in 0..<sides {
                    let a = ids[i * 2], d = ids[i * 2 + 1], b = ids[i * 2 + 2], c = ids[i * 2 + 3]
                    order.append(contentsOf: [a, b, c, a, c, d])
                }
            }
        }

        /// A round bar, pipe or cable along `path`.
        mutating func tube(_ path: [SIMD3<Float>], radius: Float, sides: Int, _ color: SIMD3<Float>) {
            guard path.count > 1 else { return }
            var ids: [UInt32] = []
            var long: Float = 0
            for i in 0..<path.count {
                let along = simd_normalize(path[min(path.count - 1, i + 1)] - path[max(0, i - 1)])
                let lead: SIMD3<Float> = abs(along.y) > 0.95 ? SIMD3<Float>(1, 0, 0) : SIMD3<Float>(0, 1, 0)
                let side = simd_normalize(simd_cross(along, lead))
                let up = simd_cross(side, along)
                if i > 0 { long += simd_distance(path[i], path[i - 1]) }
                for j in 0...sides {
                    let a: Float = Float(j) / Float(sides) * 2 * Float.pi
                    let out: SIMD3<Float> = side * cos(a) + up * sin(a)
                    let spot = SIMD2<Float>(a * radius / tile.x, long / tile.y)
                    ids.append(corner(path[i] + out * radius, out, spot, color))
                }
            }
            let wide = sides + 1
            for i in 0..<(path.count - 1) {
                for j in 0..<sides {
                    let a = ids[i * wide + j], b = ids[(i + 1) * wide + j]
                    let c = ids[(i + 1) * wide + j + 1], d = ids[i * wide + j + 1]
                    order.append(contentsOf: [a, b, c, a, c, d])
                }
            }
        }

        /// A soft patch lying on the floor, turned by `yaw`.
        mutating func patch(_ at: SIMD3<Float>, _ wide: Float, _ deep: Float, yaw: Float = 0) {
            let right = SIMD3<Float>(cos(yaw), 0, -sin(yaw)) * (wide / 2)
            let front = SIMD3<Float>(sin(yaw), 0, cos(yaw)) * (deep / 2)
            face([at - right + front, at + right + front, at + right - front, at - right - front], SIMD3<Float>(1, 1, 1),
                 uv: [SIMD2<Float>(0, 1), SIMD2<Float>(1, 1), SIMD2<Float>(1, 0), SIMD2<Float>(0, 0)])
        }

        /// An upright patch that looks towards the camera: the glow round a bulb.
        mutating func halo(_ at: SIMD3<Float>, _ size: Float) {
            let x = SIMD3<Float>(size / 2, 0, 0), y = SIMD3<Float>(0, size / 2, 0)
            face([at - x - y, at + x - y, at + x + y, at - x + y], SIMD3<Float>(1, 1, 1),
                 uv: [SIMD2<Float>(0, 1), SIMD2<Float>(1, 1), SIMD2<Float>(1, 0), SIMD2<Float>(0, 0)])
        }

        func geometry(_ material: SCNMaterial) -> SCNGeometry {
            let stride = MemoryLayout<SIMD4<Float>>.stride
            let paint = colors.withUnsafeBufferPointer { Data(buffer: $0) }
            let painted = SCNGeometrySource(data: paint, semantic: .color, vectorCount: colors.count, usesFloatComponents: true,
                                            componentsPerVector: 4, bytesPerComponent: MemoryLayout<Float>.size, dataOffset: 0, dataStride: stride)
            let sources = [SCNGeometrySource(vertices: points), SCNGeometrySource(normals: normals), SCNGeometrySource(textureCoordinates: uvs), painted]
            let shape = SCNGeometry(sources: sources, elements: [SCNGeometryElement(indices: order, primitiveType: .triangles)])
            shape.materials = [material]
            return shape
        }
    }

    /// One mesh for each material, so the whole place costs only a few draws. The see-through ones come last.
    private struct CityKit {
        var concrete = CityMesh(), brick = CityMesh(), metal = CityMesh(), wood = CityMesh(), matte = CityMesh()
        var leaf = CityMesh(), pane = CityMesh(), room = CityMesh(), lamp = CityMesh()
        var masonry = CityMesh(), curtain = CityMesh()
        var shade = CityMesh(), pool = CityMesh(), halo = CityMesh(), rail = CityMesh()

        static let firstClear = 11

        /// In the order of `cityMaterials`.
        var all: [CityMesh] { [concrete, brick, metal, wood, matte, leaf, pane, room, lamp, masonry, curtain, shade, pool, halo, rail] }

        init(mood: SIMD3<Float>) {
            concrete.tile = SIMD2<Float>(2, 2)
            brick.tile = SIMD2<Float>(1.8, 1.2)
            metal.tile = SIMD2<Float>(0.9, 0.9)
            wood.tile = SIMD2<Float>(0.96, 0.96)
            concrete.mood = mood
            brick.mood = mood
            metal.mood = mood
            wood.mood = mood
            matte.mood = mood
            leaf.mood = mood
            masonry.mood = mood
            curtain.mood = mood
        }
    }

    // MARK: City deck

    /// Concrete pavers laid in running bond, each a little off level and its own tone, with open joints, drains, stains
    /// and the litter that gathers against a parapet.
    private static func cityDeck(_ kit: inout CityKit, _ dice: inout Dice) {
        // What shows down the joints.
        kit.concrete.quad(SIMD3<Float>(-15.2, -0.03, 16), SIMD3<Float>(15.2, -0.03, 16), SIMD3<Float>(15.2, -0.03, -12.9), SIMD3<Float>(-15.2, -0.03, -12.9),
                          SIMD3<Float>(0.07, 0.065, 0.055))
        let size: Float = 0.6, gap: Float = 0.007, arris: Float = 0.012
        for row in 0..<48 {
            let z: Float = -12.6 + Float(row) * size
            let stagger: Float = row % 2 == 0 ? 0 : size / 2
            for col in 0..<51 {
                let x: Float = -15.3 + Float(col) * size + stagger
                if x < -15 || x + size > 15.1 { continue }
                let close = abs(x) < 7.2 && z < 7.8
                let cloud: Float = 0.07 * sin(x * 0.53 + z * 0.31) + 0.05 * sin(x * 1.37 - z * 0.91 + 2)
                var tone: Float = 1 + cloud + dice.next(-0.08, 0.08)
                // Rain leaves its dirt where the floor meets the wall.
                if z < -11.4 { tone *= 0.8 }
                let warm: Float = dice.next(-0.012, 0.012)
                let color = SIMD3<Float>((0.45 + warm) * tone, 0.432 * tone, (0.405 - warm) * tone)
                let lift: Float = dice.next(-0.004, 0.002)
                let shift = SIMD2<Float>(dice.next(0, 1), dice.next(0, 1))
                let x0 = x + gap, x1 = x + size - gap, z0 = z + gap, z1 = z + size - gap
                if close {
                    let a = SIMD3<Float>(x0 + arris, lift + dice.next(-0.002, 0.002), z1 - arris)
                    let b = SIMD3<Float>(x1 - arris, lift + dice.next(-0.002, 0.002), z1 - arris)
                    let c = SIMD3<Float>(x1 - arris, lift + dice.next(-0.002, 0.002), z0 + arris)
                    let d = SIMD3<Float>(x0 + arris, lift + dice.next(-0.002, 0.002), z0 + arris)
                    kit.concrete.face([a, b, c, d], color, shift: shift)
                    let low: Float = lift - arris
                    let al = SIMD3<Float>(x0, low, z1), bl = SIMD3<Float>(x1, low, z1)
                    let cl = SIMD3<Float>(x1, low, z0), dl = SIMD3<Float>(x0, low, z0)
                    let edge: SIMD3<Float> = color * 0.86
                    kit.concrete.face([al, bl, b, a], edge, shift: shift)
                    kit.concrete.face([bl, cl, c, b], edge, shift: shift)
                    kit.concrete.face([cl, dl, d, c], edge, shift: shift)
                    kit.concrete.face([dl, al, a, d], edge, shift: shift)
                } else {
                    kit.concrete.face([SIMD3<Float>(x0, lift, z1), SIMD3<Float>(x1, lift, z1), SIMD3<Float>(x1, lift, z0), SIMD3<Float>(x0, lift, z0)], color, shift: shift)
                }
            }
        }
        // Old puddle marks and spills.
        for _ in 0..<34 {
            let at = SIMD3<Float>(dice.next(-7.5, 7.5), 0.005, dice.next(-12, 6))
            let wide: Float = dice.next(0.25, 1.3)
            kit.shade.patch(at, wide, wide * dice.next(0.4, 0.9), yaw: dice.next(0, 3.1))
        }
        // The slot drain in front of the parapet.
        kit.matte.quad(SIMD3<Float>(-15, 0.006, -12.5), SIMD3<Float>(15, 0.006, -12.5), SIMD3<Float>(15, 0.006, -12.66), SIMD3<Float>(-15, 0.006, -12.66),
                       SIMD3<Float>(0.02, 0.02, 0.022))
        for i in 0..<160 {
            let x: Float = -8 + Float(i) * 0.1
            kit.metal.box(SIMD3<Float>(x, 0.004, -12.58), SIMD3<Float>(0.022, 0.008, 0.16), SIMD3<Float>(0.3, 0.3, 0.3))
        }
        // Two square gullies with their gratings.
        for at in [SIMD3<Float>(-3.7, 0, 0.9), SIMD3<Float>(3.9, 0, -6.1)] {
            kit.matte.quad(at + SIMD3<Float>(-0.16, 0.006, 0.16), at + SIMD3<Float>(0.16, 0.006, 0.16),
                           at + SIMD3<Float>(0.16, 0.006, -0.16), at + SIMD3<Float>(-0.16, 0.006, -0.16), SIMD3<Float>(0.012, 0.012, 0.012))
            let frame = SIMD3<Float>(0.2, 0.19, 0.18)
            for side in [Float(-0.17), Float(0.17)] {
                kit.metal.box(at + SIMD3<Float>(side, 0, 0), SIMD3<Float>(0.035, 0.014, 0.37), frame)
                kit.metal.box(at + SIMD3<Float>(0, 0, side), SIMD3<Float>(0.31, 0.014, 0.035), frame)
            }
            for i in 0..<6 {
                let x: Float = -0.125 + Float(i) * 0.05
                kit.metal.box(at + SIMD3<Float>(x, 0, 0), SIMD3<Float>(0.018, 0.012, 0.31), frame)
            }
            kit.shade.patch(at + SIMD3<Float>(0, 0.007, 0), 0.9, 0.8)
        }
        // Gravel that the wind has pushed into the drain and the corners.
        for i in 0..<420 {
            let tight = i % 5 != 0
            let x: Float = dice.next(-8, 8)
            let z: Float = tight ? dice.next(-12.85, -12.35) : dice.next(-12.35, -11.6)
            let r: Float = dice.next(0.012, 0.038)
            let grey: Float = dice.next(0.12, 0.42)
            cityPebble(&kit.matte, SIMD3<Float>(x, r * 0.35, z), r, dice.next(0, 3), SIMD3<Float>(grey * 1.08, grey, grey * 0.9))
        }
        // A few dry leaves.
        for _ in 0..<60 {
            let side: Float = dice.next(0, 1) < 0.5 ? -1 : 1
            let x: Float = side * dice.next(2.6, 6.8)
            let z: Float = dice.next(-12, 3)
            let tone: Float = dice.next(0.6, 1.3)
            cityLeafCard(&kit.leaf, SIMD3<Float>(x, 0.014, z), yaw: dice.next(0, 6.28), tip: dice.next(-0.15, 0.25),
                         long: dice.next(0.06, 0.11), SIMD3<Float>(0.24, 0.13, 0.035) * tone)
        }
    }

    private static func cityPebble(_ mesh: inout CityMesh, _ at: SIMD3<Float>, _ r: Float, _ turn: Float, _ color: SIMD3<Float>) {
        let x = SIMD3<Float>(cos(turn), 0, -sin(turn)) * r, z = SIMD3<Float>(sin(turn), 0, cos(turn)) * (r * 0.7)
        let top = at + SIMD3<Float>(0, r * 0.6, 0)
        let ring: [SIMD3<Float>] = [at + x, at - z, at - x, at + z]
        for i in 0..<4 { mesh.face([ring[i], ring[(i + 1) % 4], top], color) }
    }

    /// One leaf, pointed at both ends.
    private static func cityLeafCard(_ mesh: inout CityMesh, _ at: SIMD3<Float>, yaw: Float, tip: Float, long: Float, _ color: SIMD3<Float>) {
        let way = SIMD3<Float>(cos(yaw) * cos(tip), sin(tip), -sin(yaw) * cos(tip)) * long
        let side = SIMD3<Float>(sin(yaw), 0.15, cos(yaw)) * (long * 0.42)
        mesh.face([at - way, at + side, at + way, at - side], color)
    }

    // MARK: City parapet

    /// A concrete upstand with a metal flashing and stone coping, clear glass in a steel shoe, and a thin rail on posts.
    private static func cityParapetRail(_ near: inout CityKit, _ still: inout CityKit, _ dice: inout Dice) {
        // Each run: where it starts, which way it goes, how many lengths, and the way into the roof.
        let runs: [(SIMD3<Float>, SIMD3<Float>, Int, SIMD3<Float>)] = [
            (SIMD3<Float>(-15.2, 0, -13.05), SIMD3<Float>(1, 0, 0), 19, SIMD3<Float>(0, 0, 1)),
            (SIMD3<Float>(-15.2, 0, -12.9), SIMD3<Float>(0, 0, 1), 18, SIMD3<Float>(1, 0, 0)),
            (SIMD3<Float>(15.2, 0, -12.9), SIMD3<Float>(0, 0, 1), 18, SIMD3<Float>(-1, 0, 0))]
        let long: Float = 1.6
        let steel = SIMD3<Float>(0.55, 0.56, 0.58)
        for (start, way, count, inward) in runs {
            let flat = simd_abs(way)
            let across: SIMD3<Float> = simd_abs(inward)
            for i in 0..<count {
                let mid: SIMD3<Float> = start + way * ((Float(i) + 0.5) * long)
                let tone: Float = dice.next(0.9, 1.06)
                let wall: SIMD3<Float> = flat * long + across * 0.26 + SIMD3<Float>(0, 0.4, 0)
                near.concrete.box(mid, wall, SIMD3<Float>(0.4, 0.385, 0.36) * tone)
                // Coping stones with a narrow joint between them, hanging over both faces.
                let cap: SIMD3<Float> = flat * (long - 0.012) + across * 0.36 + SIMD3<Float>(0, 0.08, 0)
                near.concrete.box(mid + SIMD3<Float>(0, 0.4, 0), cap, SIMD3<Float>(0.58, 0.555, 0.51) * tone, bevel: 0.016)
                let flash: SIMD3<Float> = flat * (long - 0.004) + across * 0.012 + SIMD3<Float>(0, 0.09, 0)
                still.metal.box(mid + inward * 0.137 + SIMD3<Float>(0, 0.27, 0), flash, SIMD3<Float>(0.32, 0.33, 0.34) * tone)
                // The shoe that holds the pane, the pane, its polished ends, and the post between panes.
                let shoe: SIMD3<Float> = flat * long + across * 0.06 + SIMD3<Float>(0, 0.055, 0)
                near.metal.box(mid + SIMD3<Float>(0, 0.48, 0), shoe, steel * 0.7)
                let half: SIMD3<Float> = way * (long / 2 - 0.035)
                let low = SIMD3<Float>(0, 0.535, 0), high = SIMD3<Float>(0, 1.1, 0)
                // Turned so the pane looks into the roof.
                let turn: Float = simd_dot(simd_cross(way, SIMD3<Float>(0, 1, 0)), inward) > 0 ? 1 : -1
                let left = mid - half * turn, right = mid + half * turn
                still.rail.face([left + low, right + low, right + high, left + high], SIMD3<Float>(1, 1, 1),
                                uv: [SIMD2<Float>(0, 1), SIMD2<Float>(1, 1), SIMD2<Float>(1, 0), SIMD2<Float>(0, 0)])
                let post: SIMD3<Float> = mid + way * (long / 2)
                near.metal.box(post + SIMD3<Float>(0, 0.48, 0), SIMD3<Float>(0.032, 0.65, 0.032), steel, bevel: 0.006)
            }
            let end: SIMD3<Float> = start + way * (Float(count) * long)
            let rise = SIMD3<Float>(0, 1.14, 0)
            near.metal.tube([start + rise, simd_mix(start, end, SIMD3<Float>(repeating: 0.5)) + rise, end + rise], radius: 0.026, sides: 8, steel)
        }
        // Rain streaks down the inside of the upstand, and the dark line where it meets the floor.
        for _ in 0..<26 {
            let x: Float = dice.next(-9, 9)
            let tall: Float = dice.next(0.12, 0.26), wide: Float = dice.next(0.06, 0.22)
            let z: Float = -12.912
            still.shade.face([SIMD3<Float>(x - wide, 0.4 - tall * 2, z), SIMD3<Float>(x + wide, 0.4 - tall * 2, z),
                              SIMD3<Float>(x + wide, 0.4 + tall * 0.2, z), SIMD3<Float>(x - wide, 0.4 + tall * 0.2, z)], SIMD3<Float>(1, 1, 1),
                             uv: [SIMD2<Float>(0, 1), SIMD2<Float>(1, 1), SIMD2<Float>(1, 0), SIMD2<Float>(0, 0)])
        }
        for i in 0..<12 {
            let x: Float = -13.2 + Float(i) * 2.4
            still.shade.patch(SIMD3<Float>(x, 0.009, -12.86), 3.4, 0.5)
        }
        // The building below our own roof.
        still.brick.quad(SIMD3<Float>(-15.4, -24, -13.2), SIMD3<Float>(15.4, -24, -13.2), SIMD3<Float>(15.4, 0, -13.2), SIMD3<Float>(-15.4, 0, -13.2),
                         SIMD3<Float>(1, 1, 1))
    }

    // MARK: City rooftop kit

    /// Cooling units, pipes and cables, ducts, vents, a timber water tank and the stair head. All at the sides.
    private static func cityPlant(_ near: inout CityKit, _ still: inout CityKit, _ dice: inout Dice) {
        let zinc = SIMD3<Float>(0.46, 0.47, 0.47), iron = SIMD3<Float>(0.07, 0.068, 0.065), black = SIMD3<Float>(0.018, 0.018, 0.02)

        // Two condensers on rails, louvred towards the camera, a fan on top.
        for z in [Float(-7.9), Float(-5.9)] {
            let at = SIMD3<Float>(-5.5, 0, z)
            for x in [Float(-0.45), Float(0.45)] {
                near.metal.box(at + SIMD3<Float>(x, 0, 0), SIMD3<Float>(0.1, 0.12, 1.15), iron, bevel: 0.012)
            }
            near.metal.box(at + SIMD3<Float>(0, 0.12, 0), SIMD3<Float>(1.3, 0.82, 0.9), zinc * dice.next(0.9, 1.08), bevel: 0.035)
            near.matte.box(at + SIMD3<Float>(0, 0.22, 0.446), SIMD3<Float>(1.1, 0.62, 0.014), black)
            for i in 0..<9 {
                let y: Float = 0.25 + Float(i) * 0.065
                near.metal.box(at + SIMD3<Float>(0, y, 0.462), SIMD3<Float>(1.1, 0.022, 0.028), zinc * 0.85)
            }
            let top = at + SIMD3<Float>(0, 0.94, 0)
            near.matte.lathe(top, [SIMD2<Float>(0.35, 0.002), SIMD2<Float>(0, 0.002)], sides: 18, black)
            near.metal.lathe(top, [SIMD2<Float>(0.39, 0), SIMD2<Float>(0.38, 0.07), SIMD2<Float>(0.35, 0.07), SIMD2<Float>(0.35, 0)], sides: 18, zinc)
            for i in 0..<5 {
                let a: Float = Float(i) * Float.pi / 5
                let arm = SIMD3<Float>(cos(a) * 0.36, 0.065, sin(a) * 0.36)
                near.metal.tube([top + SIMD3<Float>(-arm.x, arm.y, -arm.z), top + arm], radius: 0.007, sides: 4, iron)
            }
            still.shade.patch(at + SIMD3<Float>(0, 0.01, 0), 2.1, 1.7)
        }
        // Lagged pipes from the units to the wall, and a cable that wanders to the light post.
        for (k, off) in [Float(0), Float(0.14)].enumerated() {
            let x: Float = -6.3 - off
            let path: [SIMD3<Float>] = [SIMD3<Float>(-6.15, 0.5 - off, -5.9), SIMD3<Float>(x, 0.44 - off, -5.95), SIMD3<Float>(x, 0.09, -6.2),
                                        SIMD3<Float>(x, 0.08, -7.9), SIMD3<Float>(x - 0.05, 0.08, -11), SIMD3<Float>(x, 0.1, -12.6), SIMD3<Float>(x, 0.55, -12.86)]
            near.matte.tube(path, radius: k == 0 ? 0.055 : 0.038, sides: 8, k == 0 ? black * 2.5 : SIMD3<Float>(0.3, 0.16, 0.07))
        }
        for i in 0..<6 {
            let z: Float = -6.6 - Float(i) * 1.1
            near.concrete.box(SIMD3<Float>(-6.38, 0, z), SIMD3<Float>(0.4, 0.035, 0.12), SIMD3<Float>(0.14, 0.14, 0.14), bevel: 0.008)
        }
        var cable: [SIMD3<Float>] = []
        for i in 0...36 {
            let t: Float = Float(i) / 36
            let wander: Float = 0.22 * sin(t * 11) + 0.08 * sin(t * 29)
            cable.append(SIMD3<Float>(-4.88 - 0.5 * t + wander * sin(t * Float.pi), 0.017, -6.0 - 4.2 * t))
        }
        near.matte.tube(cable, radius: 0.016, sides: 5, black)

        // A rectangular duct on the right: up out of the roof, over, and along on two stands.
        let duct = SIMD3<Float>(0.38, 0.39, 0.4)
        near.concrete.box(SIMD3<Float>(6.2, 0, -8.4), SIMD3<Float>(0.9, 0.18, 0.9), SIMD3<Float>(0.3, 0.29, 0.27), bevel: 0.02)
        near.metal.box(SIMD3<Float>(6.2, 0.18, -8.4), SIMD3<Float>(0.6, 0.72, 0.6), duct, bevel: 0.02)
        near.metal.box(SIMD3<Float>(6.2, 0.9, -8.4), SIMD3<Float>(0.62, 0.55, 0.62), duct * 1.05, bevel: 0.14)
        near.metal.box(SIMD3<Float>(6.2, 0.93, -6.2), SIMD3<Float>(0.55, 0.48, 3.8), duct, bevel: 0.015)
        for i in 0..<5 {
            let z: Float = -8.0 + Float(i) * 0.95
            near.metal.box(SIMD3<Float>(6.2, 0.9, z), SIMD3<Float>(0.62, 0.54, 0.035), duct * 0.75, bevel: 0.006)
        }
        for z in [Float(-7.0), Float(-4.7)] {
            for x in [Float(5.98), Float(6.42)] {
                near.metal.box(SIMD3<Float>(x, 0, z), SIMD3<Float>(0.05, 0.93, 0.05), iron)
                still.shade.patch(SIMD3<Float>(x, 0.01, z), 0.4, 0.4)
            }
        }
        near.matte.box(SIMD3<Float>(6.2, 0.98, -4.292), SIMD3<Float>(0.45, 0.38, 0.012), black)
        // Mushroom vents and a turbine cowl.
        for (at, r) in [(SIMD3<Float>(4.9, 0, -8.9), Float(0.17)), (SIMD3<Float>(5.3, 0, -9.6), Float(0.12)), (SIMD3<Float>(-4.6, 0, -9.3), Float(0.14))] {
            near.metal.lathe(at, [SIMD2<Float>(r * 1.7, 0), SIMD2<Float>(r * 0.75, 0.08), SIMD2<Float>(r * 0.65, 0.5), SIMD2<Float>(r * 0.65, 0.56),
                                  SIMD2<Float>(r * 1.45, 0.55), SIMD2<Float>(r * 1.35, 0.6), SIMD2<Float>(r * 0.7, 0.68), SIMD2<Float>(0, 0.72)], sides: 14, zinc)
            still.shade.patch(at + SIMD3<Float>(0, 0.01, 0), r * 6, r * 6)
        }

        // The water tank: wooden staves, iron hoops, a pointed lid, on a braced steel stand.
        let tank = SIMD3<Float>(-8.3, 0, -10.6)
        for dx in [Float(-0.75), Float(0.75)] {
            for dz in [Float(-0.75), Float(0.75)] {
                near.metal.box(tank + SIMD3<Float>(dx, 0, dz), SIMD3<Float>(0.11, 1.25, 0.11), iron, bevel: 0.012)
                still.shade.patch(tank + SIMD3<Float>(dx, 0.01, dz), 0.6, 0.6)
            }
            near.metal.tube([tank + SIMD3<Float>(dx, 0.1, -0.75), tank + SIMD3<Float>(dx, 1.15, 0.75)], radius: 0.022, sides: 5, iron)
        }
        near.metal.tube([tank + SIMD3<Float>(-0.75, 0.1, 0.75), tank + SIMD3<Float>(0.75, 1.15, 0.75)], radius: 0.022, sides: 5, iron)
        near.metal.box(tank + SIMD3<Float>(0, 1.25, 0), SIMD3<Float>(1.9, 0.12, 1.9), iron, bevel: 0.015)
        let timber = SIMD3<Float>(0.85, 0.82, 0.8)
        near.wood.lathe(tank + SIMD3<Float>(0, 1.37, 0), [SIMD2<Float>(0, 0), SIMD2<Float>(1.06, 0), SIMD2<Float>(0.98, 1.65), SIMD2<Float>(0, 1.65)], sides: 22, timber)
        near.wood.lathe(tank + SIMD3<Float>(0, 3.02, 0), [SIMD2<Float>(1.12, 0), SIMD2<Float>(0.06, 0.55), SIMD2<Float>(0, 0.62)], sides: 22, timber * 0.6)
        for (y, r) in [(Float(1.55), Float(1.06)), (Float(2.0), Float(1.038)), (Float(2.55), Float(1.01)), (Float(2.95), Float(0.992))] {
            near.metal.lathe(tank + SIMD3<Float>(0, y, 0), [SIMD2<Float>(r, 0), SIMD2<Float>(r + 0.012, 0.02), SIMD2<Float>(r, 0.04)], sides: 22, iron)
        }

        // The stair head in brick, its door set back under a canopy, with a lamp.
        let hut = SIMD3<Float>(9.6, 0, -9.4)
        near.brick.box(hut, SIMD3<Float>(2.8, 2.7, 2.6), SIMD3<Float>(1, 1, 1))
        near.concrete.box(hut + SIMD3<Float>(0, 2.7, 0), SIMD3<Float>(3.05, 0.14, 2.85), SIMD3<Float>(0.5, 0.48, 0.45), bevel: 0.025)
        near.matte.box(hut + SIMD3<Float>(-0.35, 0, 1.302), SIMD3<Float>(1.04, 2.2, 0.012), black)
        near.metal.box(hut + SIMD3<Float>(-0.35, 0.02, 1.312), SIMD3<Float>(0.9, 2.08, 0.02), SIMD3<Float>(0.07, 0.13, 0.14))
        for x in [Float(-0.85), Float(0.15)] {
            near.metal.box(hut + SIMD3<Float>(x, 0, 1.34), SIMD3<Float>(0.08, 2.22, 0.09), zinc * 0.7, bevel: 0.01)
        }
        near.metal.box(hut + SIMD3<Float>(-0.35, 2.2, 1.34), SIMD3<Float>(1.08, 0.08, 0.09), zinc * 0.7, bevel: 0.01)
        near.metal.box(hut + SIMD3<Float>(-0.02, 1.0, 1.35), SIMD3<Float>(0.14, 0.035, 0.05), zinc, bevel: 0.008)
        near.concrete.box(hut + SIMD3<Float>(-0.35, 2.36, 1.5), SIMD3<Float>(1.4, 0.07, 0.42), SIMD3<Float>(0.45, 0.43, 0.4), bevel: 0.015)
        still.shade.patch(hut + SIMD3<Float>(0, 0.011, 0), 4.4, 4.2)
    }

    // MARK: City planters

    /// Weathered timber troughs and clay pots with dark soil, shrubs of single leaves and tufts of grass.
    private static func cityPlanters(_ near: inout CityKit, _ still: inout CityKit, _ dice: inout Dice) {
        // Middle of the foot, then length.
        let troughs: [SIMD4<Float>] = [SIMD4<Float>(-4.9, 0, -12.15, 2.3), SIMD4<Float>(5.2, 0, -12.15, 2.4), SIMD4<Float>(-0.4, 0, -12.2, 2.0),
                                       SIMD4<Float>(-11.2, 0, -11.9, 3), SIMD4<Float>(12.4, 0, -11.9, 3)]
        let soil = SIMD3<Float>(0.055, 0.036, 0.022)
        for (n, one) in troughs.enumerated() {
            let at = SIMD3<Float>(one.x, 0, one.z)
            let long: Float = one.w, tall: Float = n == 2 ? 0.34 : 0.48, deep: Float = 0.6
            let wood = SIMD3<Float>(0.8, 0.74, 0.68)
            for side in [Float(-1), Float(1)] {
                // Boards with shadow gaps between them.
                let boards = n == 2 ? 2 : 3
                for i in 0..<boards {
                    let y: Float = 0.035 + Float(i) * 0.145
                    near.wood.box(at + SIMD3<Float>(0, y, side * (deep / 2 - 0.03)), SIMD3<Float>(long, 0.135, 0.06), wood * dice.next(0.82, 1.12), bevel: 0.008)
                }
                near.wood.box(at + SIMD3<Float>(side * (long / 2 - 0.03), 0.02, 0), SIMD3<Float>(0.065, tall - 0.04, deep - 0.06), wood * 0.8, bevel: 0.008)
                // The rim on top of the walls.
                near.wood.box(at + SIMD3<Float>(0, tall, side * (deep / 2 - 0.035)), SIMD3<Float>(long + 0.06, 0.045, 0.1), wood * 1.1, bevel: 0.01)
                near.wood.box(at + SIMD3<Float>(side * (long / 2 - 0.03), tall, 0), SIMD3<Float>(0.09, 0.045, deep - 0.17), wood * 1.1, bevel: 0.01)
            }
            let y: Float = tall - 0.05
            near.concrete.quad(at + SIMD3<Float>(-long / 2, y, deep / 2 - 0.05), at + SIMD3<Float>(long / 2, y, deep / 2 - 0.05),
                               at + SIMD3<Float>(long / 2, y, -deep / 2 + 0.05), at + SIMD3<Float>(-long / 2, y, -deep / 2 + 0.05), soil)
            for _ in 0..<Int(long * 22) {
                let spot = at + SIMD3<Float>(dice.next(-0.45, 0.45) * long, y + 0.005, dice.next(-0.22, 0.22))
                cityPebble(&near.matte, spot, dice.next(0.015, 0.04), dice.next(0, 3), soil * dice.next(0.7, 1.8))
            }
            let plants = Int(long / 0.55)
            for i in 0..<plants {
                let x: Float = -long / 2 + (Float(i) + 0.5) * long / Float(plants) + dice.next(-0.08, 0.08)
                let spot = at + SIMD3<Float>(x, y, dice.next(-0.08, 0.06))
                if (i + n) % 2 == 0 {
                    let radius: Float = dice.next(0.22, 0.34)
                    cityShrub(&near.leaf, &dice, spot, radius: radius, leaves: 95)
                } else {
                    let high: Float = dice.next(0.38, 0.65)
                    cityTuft(&near.leaf, &dice, spot, tall: high, blades: 26, SIMD3<Float>(0.2, 0.22, 0.07))
                }
            }
            still.shade.patch(at + SIMD3<Float>(0, 0.01, 0.02), long + 0.7, deep + 0.65)
        }
        // Clay pots nearer by.
        for (at, size) in [(SIMD3<Float>(-4.4, 0, -2.5), Float(1)), (SIMD3<Float>(-4.85, 0, -1.8), Float(0.62)), (SIMD3<Float>(4.6, 0, -3.6), Float(0.9))] {
            let clay = SIMD3<Float>(0.34, 0.12, 0.06)
            near.concrete.lathe(at, [SIMD2<Float>(0, 0.004), SIMD2<Float>(0.19, 0.004) * size, SIMD2<Float>(0.27, 0.4) * size, SIMD2<Float>(0.31, 0.41) * size,
                                     SIMD2<Float>(0.31, 0.48) * size, SIMD2<Float>(0.25, 0.48) * size, SIMD2<Float>(0.24, 0.42) * size], sides: 18, clay)
            near.concrete.lathe(at, [SIMD2<Float>(0.245 * size, 0.43 * size), SIMD2<Float>(0, 0.45 * size)], sides: 18, soil)
            cityShrub(&near.leaf, &dice, at + SIMD3<Float>(0, 0.46 * size, 0), radius: 0.3 * size, leaves: 110)
            still.shade.patch(at + SIMD3<Float>(0, 0.01, 0), 1.0 * size, 1.0 * size)
        }
        // Weeds that found a joint along the wall.
        for _ in 0..<16 {
            let spot = SIMD3<Float>(dice.next(-8, 8), 0, dice.next(-12.8, -12.4))
            let high: Float = dice.next(0.06, 0.13)
            cityTuft(&near.leaf, &dice, spot, tall: high, blades: 7, SIMD3<Float>(0.09, 0.15, 0.035))
        }
    }

    private static func cityShrub(_ mesh: inout CityMesh, _ dice: inout Dice, _ foot: SIMD3<Float>, radius: Float, leaves: Int) {
        let middle = foot + SIMD3<Float>(0, radius * 0.75, 0)
        for i in 0..<leaves {
            let turn: Float = dice.next(0, 6.2832)
            let up: Float = dice.next(-0.75, 1)
            let flat: Float = (1 - up * up).squareRoot()
            let far: Float = radius * dice.next(0.55, 1.12)
            let at = middle + SIMD3<Float>(cos(turn) * flat, up * 0.85, -sin(turn) * flat) * far
            // Darker low down and inside, where less light gets.
            let light: Float = 0.55 + 0.45 * max(0, up) + dice.next(-0.15, 0.2)
            let green = i % 7 == 0 ? SIMD3<Float>(0.17, 0.24, 0.05) : SIMD3<Float>(0.055, 0.135, 0.038)
            cityLeafCard(&mesh, at, yaw: turn + dice.next(-1, 1), tip: dice.next(-0.5, 0.7), long: radius * dice.next(0.18, 0.28), green * light)
        }
    }

    private static func cityTuft(_ mesh: inout CityMesh, _ dice: inout Dice, _ foot: SIMD3<Float>, tall: Float, blades: Int, _ color: SIMD3<Float>) {
        for _ in 0..<blades {
            let turn: Float = dice.next(0, 6.2832)
            let lean = SIMD3<Float>(cos(turn), 0, -sin(turn))
            let side = SIMD3<Float>(sin(turn), 0, cos(turn)) * max(0.004, tall * 0.014)
            let root = foot + lean * dice.next(0, tall * 0.18)
            let high: Float = tall * dice.next(0.55, 1)
            let bend: Float = tall * dice.next(0.15, 0.6)
            let mid = root + lean * (bend * 0.35) + SIMD3<Float>(0, high * 0.65, 0)
            let tip = root + lean * bend + SIMD3<Float>(0, high, 0)
            let shade: Float = dice.next(0.7, 1.35)
            mesh.face([root - side, root + side, mid + side * 0.7, mid - side * 0.7], color * (shade * 0.75))
            mesh.face([mid - side * 0.7, mid + side * 0.7, tip], color * shade)
        }
    }

    // MARK: City string lights

    /// Bulbs on sagging wire between thin posts. From dusk they glow and warm the floor under them.
    private static func cityStrings(_ near: inout CityKit, _ still: inout CityKit, lampsOn: Bool) {
        let posts: [SIMD3<Float>] = [SIMD3<Float>(-5.6, 2.8, -10.4), SIMD3<Float>(1.9, 3.05, -12.75), SIMD3<Float>(5.4, 2.8, -10), SIMD3<Float>(7.2, 2.75, -1)]
        let iron = SIMD3<Float>(0.045, 0.045, 0.048)
        for top in posts {
            let foot = SIMD3<Float>(top.x, 0, top.z)
            near.metal.box(foot, SIMD3<Float>(0.3, 0.05, 0.3), iron, bevel: 0.012)
            near.metal.tube([foot, SIMD3<Float>(top.x, top.y + 0.06, top.z)], radius: 0.032, sides: 8, iron)
            still.shade.patch(foot + SIMD3<Float>(0, 0.012, 0), 0.75, 0.75)
        }
        let glass: SIMD3<Float> = lampsOn ? SIMD3<Float>(1, 0.72, 0.38) : SIMD3<Float>(0.5, 0.47, 0.4)
        for i in 0..<(posts.count - 1) {
            let from = posts[i], to = posts[i + 1]
            let bulbs = Int(simd_distance(from, to) / 0.48)
            let steps = bulbs * 2
            var wire: [SIMD3<Float>] = []
            for j in 0...steps {
                let t: Float = Float(j) / Float(steps)
                var at = from + (to - from) * t
                at.y -= 1.5 * t * (1 - t)
                wire.append(at)
                // A bulb at every other point of the wire.
                if j % 2 == 1 {
                    let hang = at - SIMD3<Float>(0, 0.11, 0)
                    near.matte.box(hang + SIMD3<Float>(0, 0.055, 0), SIMD3<Float>(0.034, 0.055, 0.034), iron)
                    still.lamp.lathe(hang, [SIMD2<Float>(0, -0.022), SIMD2<Float>(0.034, 0), SIMD2<Float>(0.038, 0.027), SIMD2<Float>(0.015, 0.058)], sides: 7, glass)
                    if lampsOn { still.halo.halo(hang + SIMD3<Float>(0, 0.012, 0.04), 0.36) }
                }
            }
            near.matte.tube(wire, radius: 0.007, sides: 4, iron)
            if lampsOn {
                for k in 0..<3 {
                    let t: Float = (Float(k) + 0.5) / 3
                    let at = from + (to - from) * t
                    still.pool.patch(SIMD3<Float>(at.x, 0.013, at.z), 3.2, 3.2)
                }
            }
        }
        if lampsOn {
            let door = SIMD3<Float>(9.25, 2.3, -7.9)
            still.lamp.lathe(door, [SIMD2<Float>(0, -0.04), SIMD2<Float>(0.07, 0), SIMD2<Float>(0.05, 0.05)], sides: 8, glass)
            still.halo.halo(door + SIMD3<Float>(0, 0, 0.09), 0.8)
            still.pool.patch(SIMD3<Float>(9.25, 0.014, -7.4), 2.4, 2.4)
        }
    }

    // MARK: City neighbours

    /// The houses just across the gap, with true openings: reveals, frames, sills, ledges and cornices.
    private static func cityNeighbours(_ kit: inout CityKit, _ dice: inout Dice, p: Palette, lit: Float) {
        // x, front z, width, depth.
        let lots: [(SIMD4<Float>, Float, Int)] = [
            (SIMD4<Float>(-10.2, -28, 9.4, 8), 2.9, 0), (SIMD4<Float>(-19.8, -33, 8.4, 9), 5.6, 1), (SIMD4<Float>(-9.4, -47, 8, 9), 4.6, 2),
            (SIMD4<Float>(-29.5, -41, 9.5, 10), 2.6, 1), (SIMD4<Float>(10.6, -30, 9.4, 9), 3.9, 1), (SIMD4<Float>(20.6, -27, 8.2, 8), 1.7, 0),
            (SIMD4<Float>(12.4, -49, 10, 10), 7.6, 2), (SIMD4<Float>(30.5, -44, 10, 10), 5.4, 0), (SIMD4<Float>(0.4, -39, 9.2, 9), -0.9, 0)]
        for (lot, top, style) in lots {
            let x = lot.x, front = lot.y, wide = lot.z, deep = lot.w
            let left: Float = x - wide / 2, right: Float = x + wide / 2, back: Float = front - deep
            let tint: SIMD3<Float>
            let skin: WritableKeyPath<CityKit, CityMesh>
            switch style {
            case 0: (skin, tint) = (\CityKit.brick, SIMD3<Float>(1, 1, 1) * dice.next(0.85, 1.15))
            case 1: (skin, tint) = (\CityKit.concrete, x < 0 ? SIMD3<Float>(0.6, 0.52, 0.41) : SIMD3<Float>(0.42, 0.43, 0.43))
            default: (skin, tint) = (\CityKit.metal, SIMD3<Float>(0.2, 0.24, 0.27))
            }
            let floorTall: Float = 2.5
            let floors = max(1, min(5, Int(((top + 5) / floorTall).rounded(.up))))
            let base: Float = top - 0.35 - Float(floors) * floorTall
            // The face towards the camera, and the side that looks into the gap.
            var faces: [(SIMD3<Float>, SIMD3<Float>, Float)] = [(SIMD3<Float>(left, base, front), SIMD3<Float>(1, 0, 0), wide)]
            if x < -2 { faces.append((SIMD3<Float>(right, base, front), SIMD3<Float>(0, 0, -1), deep)) }
            if x > 2 { faces.append((SIMD3<Float>(left, base, back), SIMD3<Float>(0, 0, 1), deep)) }
            for (origin, along, width) in faces {
                if style == 2 {
                    cityCurtain(&kit, &dice, origin, along: along, width: width, floors: floors, tall: floorTall, p: p, lit: lit)
                } else {
                    cityWindows(&kit, &dice, origin, along: along, width: width, floors: floors, tall: floorTall, skin: skin, tint: tint,
                                brick: style == 0, p: p, lit: lit)
                }
            }
            let a = SIMD3<Float>(left, 0, front), b = SIMD3<Float>(right, 0, front), c = SIMD3<Float>(right, 0, back), d = SIMD3<Float>(left, 0, back)
            let up = SIMD3<Float>(0, top, 0), down = SIMD3<Float>(0, -24, 0), under = SIMD3<Float>(0, base, 0)
            let roof = SIMD3<Float>(0.17, 0.165, 0.16)
            // Below the lowest floor anyone can see, plain wall. Above the top floor, a plain band. The back and far side too.
            kit[keyPath: skin].quad(a + down, b + down, b + under, a + under, tint * 0.8)
            let band = SIMD3<Float>(0, top - 0.35, 0)
            kit[keyPath: skin].quad(a + band, b + band, b + up, a + up, tint)
            // A side with windows only needs closing above and below them. A side turned away is left open.
            if x < -2 {
                kit[keyPath: skin].quad(b + down, c + down, c + under, b + under, tint * 0.8)
                kit[keyPath: skin].quad(b + band, c + band, c + up, b + up, tint)
            } else if x <= 2 {
                kit[keyPath: skin].quad(b + down, c + down, c + up, b + up, tint * 0.9)
            }
            if x > 2 {
                kit[keyPath: skin].quad(d + down, a + down, a + under, d + under, tint * 0.8)
                kit[keyPath: skin].quad(d + band, a + band, a + up, d + up, tint)
            } else if x >= -2 {
                kit[keyPath: skin].quad(d + down, a + down, a + up, d + up, tint * 0.9)
            }
            kit.concrete.quad(a + up, b + up, c + up, d + up, roof)
            // Cornice, then a low parapet round the roof.
            let stone: SIMD3<Float> = style == 2 ? SIMD3<Float>(0.3, 0.32, 0.34) : SIMD3<Float>(0.55, 0.5, 0.43)
            kit.concrete.box(SIMD3<Float>(x, top - 0.12, front + 0.05), SIMD3<Float>(wide + 0.4, 0.18, 0.3), stone)
            kit.concrete.box(SIMD3<Float>(x, top - 0.28, front + 0.02), SIMD3<Float>(wide + 0.2, 0.16, 0.16), stone * 0.8)
            for z in [front - 0.12, back + 0.12] {
                kit.concrete.box(SIMD3<Float>(x, top, z), SIMD3<Float>(wide, 0.5, 0.24), stone * 0.85)
            }
            for side in [left + 0.12, right - 0.12] {
                kit.concrete.box(SIMD3<Float>(side, top, front - deep / 2), SIMD3<Float>(0.24, 0.5, deep - 0.48), stone * 0.85)
            }
            cityClutter(&kit, &dice, SIMD3<Float>(x, top, front - deep / 2), SIMD2<Float>(wide - 1.4, deep - 1.4), tank: style == 0)
        }
    }

    /// A pane of glass: dark and mirroring the sky, or a lit room behind it.
    private static func cityPane(_ kit: inout CityKit, _ dice: inout Dice, _ ring: [SIMD3<Float>], p: Palette, lit: Float) {
        if dice.next(0, 1) < lit {
            let q = Int(dice.next(0, 3.999))
            let from = SIMD2<Float>(Float(q % 2) * 0.5 + 0.005, Float(q / 2) * 0.5 + 0.005)
            let uv: [SIMD2<Float>] = [from + SIMD2<Float>(0, 0.49), from + SIMD2<Float>(0.49, 0.49), from + SIMD2<Float>(0.49, 0), from]
            kit.room.face(ring, SIMD3<Float>(1, 1, 1) * dice.next(0.7, 1), uv: uv)
        } else {
            let seen = simd_mix(p.top, p.low, SIMD3<Float>(repeating: dice.next(0, 0.8)))
            // No two panes sit quite flat, so each mirrors its own bit of sky.
            let lean = simd_normalize(simd_cross(ring[1] - ring[0], ring[3] - ring[0]))
            let tip = SIMD3<Float>(dice.next(-0.06, 0.06), dice.next(-0.04, 0.1), dice.next(-0.06, 0.06))
            let out = simd_normalize(lean + tip)
            let color: SIMD3<Float> = seen * dice.next(0.35, 0.75)
            let first = kit.pane.corner(ring[0], out, SIMD2<Float>(0, 1), color)
            let second = kit.pane.corner(ring[1], out, SIMD2<Float>(1, 1), color)
            let third = kit.pane.corner(ring[2], out, SIMD2<Float>(1, 0), color * 1.25)
            let fourth = kit.pane.corner(ring[3], out, SIMD2<Float>(0, 0), color * 1.25)
            kit.pane.order.append(contentsOf: [first, second, third, first, third, fourth])
        }
    }

    /// A wall of brick or render with real openings. `origin` is its lower left corner as seen from outside.
    private static func cityWindows(_ kit: inout CityKit, _ dice: inout Dice, _ origin: SIMD3<Float>, along: SIMD3<Float>, width: Float, floors: Int,
                                    tall: Float, skin: WritableKeyPath<CityKit, CityMesh>, tint: SIMD3<Float>, brick: Bool, p: Palette, lit: Float) {
        let out = simd_cross(along, SIMD3<Float>(0, 1, 0))
        let bays = max(2, Int((width / 2.25).rounded()))
        let bay: Float = width / Float(bays)
        let deep: Float = 0.26
        func at(_ u: Float, _ v: Float, _ d: Float) -> SIMD3<Float> { origin + along * u + SIMD3<Float>(0, v, 0) + out * d }
        func sheet(_ u0: Float, _ u1: Float, _ v0: Float, _ v1: Float, _ d: Float) -> [SIMD3<Float>] {
            [at(u0, v0, d), at(u1, v0, d), at(u1, v1, d), at(u0, v1, d)]
        }
        let trim: SIMD3<Float> = brick ? SIMD3<Float>(0.6, 0.55, 0.46) : tint * 1.18
        let joinery: SIMD3<Float> = brick ? SIMD3<Float>(0.62, 0.6, 0.55) : SIMD3<Float>(0.07, 0.08, 0.085)
        for floor in 0..<floors {
            let v0: Float = Float(floor) * tall, v1: Float = v0 + tall
            let sill: Float = v0 + 0.6, head: Float = v0 + 2.05
            for i in 0..<bays {
                let u0: Float = Float(i) * bay, u1: Float = u0 + bay
                let hole: Float = brick ? 0.5 : 0.62
                let a: Float = u0 + bay / 2 - hole, b: Float = u0 + bay / 2 + hole
                kit[keyPath: skin].face(sheet(u0, u1, v0, sill, 0), tint)
                kit[keyPath: skin].face(sheet(u0, u1, head, v1, 0), tint)
                kit[keyPath: skin].face(sheet(u0, a, sill, head, 0), tint)
                kit[keyPath: skin].face(sheet(b, u1, sill, head, 0), tint)
                // The four sides of the opening, darker for the shade they stand in.
                kit[keyPath: skin].quad(at(a, sill, 0), at(a, sill, -deep), at(a, head, -deep), at(a, head, 0), tint * 0.6)
                kit[keyPath: skin].quad(at(b, sill, -deep), at(b, sill, 0), at(b, head, 0), at(b, head, -deep), tint * 0.8)
                kit[keyPath: skin].quad(at(a, head, -deep), at(b, head, -deep), at(b, head, 0), at(a, head, 0), tint * 0.45)
                kit.concrete.quad(at(a, sill, 0), at(b, sill, 0), at(b, sill, -deep), at(a, sill, -deep), trim)
                cityPane(&kit, &dice, sheet(a, b, sill, head, -deep), p: p, lit: lit)
                let f: Float = -deep + 0.02, w: Float = 0.06
                kit.matte.face(sheet(a, a + w, sill, head, f), joinery)
                kit.matte.face(sheet(b - w, b, sill, head, f), joinery)
                kit.matte.face(sheet(a + w, b - w, head - w, head, f), joinery)
                kit.matte.face(sheet(a + w, b - w, sill, sill + w, f), joinery)
                let m: Float = (a + b) / 2
                kit.matte.face(sheet(m - w / 2, m + w / 2, sill + w, head - w, f), joinery)
                // A blind drawn part of the way.
                if dice.next(0, 1) < 0.3 {
                    let drop: Float = dice.next(0.25, 0.8)
                    kit.matte.face(sheet(a + w, b - w, head - w - drop, head - w, -deep + 0.01), SIMD3<Float>(0.5, 0.45, 0.37))
                }
                // The sill stands out, the lintel just shows.
                kit.concrete.face(sheet(a - 0.08, b + 0.08, sill - 0.11, sill, 0.11), trim)
                kit.concrete.quad(at(a - 0.08, sill, 0.11), at(b + 0.08, sill, 0.11), at(b + 0.08, sill, 0), at(a - 0.08, sill, 0), trim * 1.1)
                kit.concrete.quad(at(a - 0.08, sill - 0.11, 0), at(b + 0.08, sill - 0.11, 0), at(b + 0.08, sill - 0.11, 0.11), at(a - 0.08, sill - 0.11, 0.11), trim * 0.5)
                kit.concrete.face(sheet(a - 0.06, b + 0.06, head, head + 0.17, 0.025), trim * 0.9)
                kit.concrete.quad(at(a - 0.06, head, 0), at(b + 0.06, head, 0), at(b + 0.06, head, 0.025), at(a - 0.06, head, 0.025), trim * 0.5)
            }
            // A ledge at every other floor.
            if floor % 2 == 1 {
                kit.concrete.face(sheet(0, width, v1 - 0.1, v1, 0.1), trim)
                kit.concrete.quad(at(0, v1, 0.1), at(width, v1, 0.1), at(width, v1, 0), at(0, v1, 0), trim)
                kit.concrete.quad(at(0, v1 - 0.1, 0), at(width, v1 - 0.1, 0), at(width, v1 - 0.1, 0.1), at(0, v1 - 0.1, 0.1), trim * 0.45)
            }
        }
    }

    /// A glass curtain wall: panes between standing mullions, with a band at each floor.
    private static func cityCurtain(_ kit: inout CityKit, _ dice: inout Dice, _ origin: SIMD3<Float>, along: SIMD3<Float>, width: Float, floors: Int,
                                    tall: Float, p: Palette, lit: Float) {
        let out = simd_cross(along, SIMD3<Float>(0, 1, 0))
        let bays = max(3, Int((width / 1.35).rounded()))
        let bay: Float = width / Float(bays)
        func at(_ u: Float, _ v: Float, _ d: Float) -> SIMD3<Float> { origin + along * u + SIMD3<Float>(0, v, 0) + out * d }
        let frame = SIMD3<Float>(0.5, 0.53, 0.56)
        for floor in 0..<floors {
            let v0: Float = Float(floor) * tall, v1: Float = v0 + tall
            for i in 0..<bays {
                let u0: Float = Float(i) * bay, u1: Float = u0 + bay
                cityPane(&kit, &dice, [at(u0, v0 + 0.5, 0), at(u1, v0 + 0.5, 0), at(u1, v1, 0), at(u0, v1, 0)], p: p, lit: lit * 0.9)
            }
            kit.metal.quad(at(0, v0, 0.01), at(width, v0, 0.01), at(width, v0 + 0.5, 0.01), at(0, v0 + 0.5, 0.01), SIMD3<Float>(0.09, 0.13, 0.16))
            kit.metal.quad(at(0, v0 + 0.5, 0.09), at(width, v0 + 0.5, 0.09), at(width, v0 + 0.5, 0.01), at(0, v0 + 0.5, 0.01), frame)
            kit.metal.quad(at(0, v0 + 0.44, 0.09), at(width, v0 + 0.44, 0.09), at(width, v0 + 0.5, 0.09), at(0, v0 + 0.5, 0.09), frame)
        }
        let high: Float = Float(floors) * tall
        for i in 0...bays {
            let u: Float = Float(i) * bay
            kit.metal.quad(at(u - 0.03, 0, 0.12), at(u + 0.03, 0, 0.12), at(u + 0.03, high, 0.12), at(u - 0.03, high, 0.12), frame)
            kit.metal.quad(at(u + 0.03, 0, 0.12), at(u + 0.03, 0, 0), at(u + 0.03, high, 0), at(u + 0.03, high, 0.12), frame * 0.7)
            kit.metal.quad(at(u - 0.03, 0, 0), at(u - 0.03, 0, 0.12), at(u - 0.03, high, 0.12), at(u - 0.03, high, 0), frame * 0.7)
        }
    }

    /// Cooling boxes, pipes, a stair hut and now and then a tank on a neighbour's roof.
    private static func cityClutter(_ kit: inout CityKit, _ dice: inout Dice, _ middle: SIMD3<Float>, _ size: SIMD2<Float>, tank: Bool) {
        for _ in 0..<3 {
            let at = middle + SIMD3<Float>(size.x * dice.next(-0.45, 0.45), 0, size.y * dice.next(-0.3, 0.45))
            let tall: Float = dice.next(0.5, 1.1)
            kit.metal.box(at, SIMD3<Float>(dice.next(0.8, 1.7), tall, dice.next(0.7, 1.2)), SIMD3<Float>(0.36, 0.37, 0.37))
            kit.matte.lathe(at + SIMD3<Float>(0, tall, 0), [SIMD2<Float>(0.3, 0), SIMD2<Float>(0.3, 0.07), SIMD2<Float>(0, 0.07)], sides: 8, SIMD3<Float>(0.03, 0.03, 0.035))
        }
        for _ in 0..<4 {
            let at = middle + SIMD3<Float>(size.x * dice.next(-0.5, 0.5), 0, size.y * dice.next(-0.4, 0.4))
            kit.metal.lathe(at, [SIMD2<Float>(0.09, 0), SIMD2<Float>(0.09, 0.8), SIMD2<Float>(0.18, 0.82), SIMD2<Float>(0, 0.98)], sides: 6, SIMD3<Float>(0.3, 0.3, 0.31))
        }
        let hut = middle + SIMD3<Float>(size.x * dice.next(-0.3, 0.3), 0, -size.y * 0.35)
        kit.concrete.box(hut, SIMD3<Float>(2.2, 1.9, 1.9), SIMD3<Float>(0.4, 0.37, 0.33))
        kit.concrete.box(hut + SIMD3<Float>(0, 1.9, 0), SIMD3<Float>(2.4, 0.12, 2.1), SIMD3<Float>(0.25, 0.24, 0.23))
        guard tank else { return }
        let foot = middle + SIMD3<Float>(-size.x * 0.28, 0, size.y * 0.05)
        for dx in [Float(-0.7), Float(0.7)] {
            for dz in [Float(-0.7), Float(0.7)] {
                kit.metal.box(foot + SIMD3<Float>(dx, 0, dz), SIMD3<Float>(0.14, 1.3, 0.14), SIMD3<Float>(0.06, 0.06, 0.06))
            }
        }
        kit.wood.lathe(foot + SIMD3<Float>(0, 1.3, 0), [SIMD2<Float>(0, 0), SIMD2<Float>(1.1, 0), SIMD2<Float>(1.03, 1.9), SIMD2<Float>(0, 1.9)], sides: 14, SIMD3<Float>(0.9, 0.85, 0.8))
        kit.wood.lathe(foot + SIMD3<Float>(0, 3.2, 0), [SIMD2<Float>(1.16, 0), SIMD2<Float>(0, 0.7)], sides: 14, SIMD3<Float>(0.5, 0.47, 0.45))
    }

    // MARK: City town

    /// The top of a house seen at `angle` degrees over (or under) the eye, which is about 3 m above the deck and 10 m out.
    private static func cityTop(_ z: Float, _ angle: Float) -> Float {
        3 + (10 - z) * tan(angle * Float.pi / 180)
    }

    private static func cityTown(_ kit: inout CityKit, _ dice: inout Dice, p: Palette) {
        // Rows from near to far: where, and the lowest and highest angle their roofs are seen at.
        let rows: [SIMD3<Float>] = [
            SIMD3<Float>(-76, -6, -1.8), SIMD3<Float>(-112, -5, -1.0), SIMD3<Float>(-158, -4.2, -0.4), SIMD3<Float>(-200, -3.6, 0),
            SIMD3<Float>(-244, -3.2, 0.5), SIMD3<Float>(-290, -2.6, 0.9), SIMD3<Float>(-340, -2.2, 1.2), SIMD3<Float>(-400, -1.6, 1.6)]
        for (row, line) in rows.enumerated() {
            let z = line.x, away: Float = 10 - z
            let reach: Float = away * 0.45 + 45
            // The avenue: nothing stands in the middle, so the eye travels on.
            let avenue: Float = 3 + away * 0.014
            for side in [Float(-1), Float(1)] {
                var edge: Float = avenue + dice.next(0, 5)
                while edge < reach {
                    let wide: Float = dice.next(11, 30), deep: Float = dice.next(10, 18)
                    let angle: Float = dice.next(line.y, line.z)
                    let x: Float = side * (edge + wide / 2)
                    let at = SIMD3<Float>(x, cityTop(z, angle), z + dice.next(-6, 6))
                    let tiers = 1 + Int(dice.next(0, row < 6 ? 2.999 : 1.999))
                    cityTower(&kit, &dice, at, SIMD2<Float>(wide, deep), tiers: tiers, near: row < 3, p: p)
                    edge += wide + dice.next(2.5, 10)
                }
            }
        }
        // Landmarks: one at the end of the avenue, two off to the sides.
        cityLandmark(&kit, SIMD3<Float>(3, cityTop(-410, 3.8), -410), wide: 22, p: p)
        cityLandmark(&kit, SIMD3<Float>(-42, cityTop(-330, 3), -330), wide: 17, p: p)
        cityLandmark(&kit, SIMD3<Float>(50, cityTop(-262, 2.6), -262), wide: 15, p: p)
        // The streets, far under the roofs. The plane stops short of what the camera can see.
        kit.concrete.quad(SIMD3<Float>(-340, -60, -24), SIMD3<Float>(340, -60, -24), SIMD3<Float>(340, -60, -440), SIMD3<Float>(-340, -60, -440),
                          SIMD3<Float>(0.09, 0.09, 0.1))
    }

    /// Paler and bluer the farther off, on top of what the air already does.
    private static func cityHaze(_ color: SIMD3<Float>, _ z: Float, _ p: Palette) -> SIMD3<Float> {
        let much: Float = max(0, min(0.5, (-z - 90) / 600))
        // The mesh dims every colour with the hour, and the far ridge colour already belongs to it, so keep it bright here.
        let blue: SIMD3<Float> = p.night ? color * SIMD3<Float>(0.7, 0.85, 1.2) : p.far * 1.2
        return simd_mix(color, blue, SIMD3<Float>(repeating: much))
    }

    /// Four walls with windows painted at their right size, and a plain roof. `foot` is the middle of the foot.
    private static func cityBlock(_ kit: inout CityKit, _ foot: SIMD3<Float>, _ size: SIMD3<Float>, yaw: Float, glass: Bool, shift: SIMD2<Float>,
                                  color: SIMD3<Float>, roof: SIMD3<Float>) {
        let c: Float = cos(yaw), s: Float = sin(yaw)
        let ax = SIMD3<Float>(c, 0, -s) * (size.x / 2)
        let az = SIMD3<Float>(s, 0, c) * (size.z / 2)
        let up = SIMD3<Float>(0, size.y, 0)
        let sides: [(SIMD3<Float>, SIMD3<Float>, Float)] = [(az, ax, size.x), (ax, -az, size.z), (-ax, az, size.z)]
        // A picture holds 16 bays of 2.4 m and 16 floors of 3.2 m.
        for (out, right, wide) in sides {
            let a = foot + out - right, b = foot + out + right
            let across: Float = max(1, (wide / 2.4).rounded()) / 16
            let high: Float = size.y / 51.2
            let uv: [SIMD2<Float>] = [shift + SIMD2<Float>(0, high), shift + SIMD2<Float>(across, high), shift + SIMD2<Float>(across, 0), shift]
            if glass {
                kit.curtain.face([a, b, b + up, a + up], color, uv: uv)
            } else {
                kit.masonry.face([a, b, b + up, a + up], color, uv: uv)
            }
        }
        let mid = foot + up
        kit.concrete.quad(mid - ax + az, mid + ax + az, mid + ax - az, mid - ax - az, roof)
    }

    private static func citySkin(_ dice: inout Dice) -> (Bool, SIMD3<Float>) {
        let tints: [SIMD3<Float>] = [SIMD3<Float>(0.42, 0.17, 0.11), SIMD3<Float>(0.62, 0.54, 0.41), SIMD3<Float>(0.44, 0.45, 0.46),
                                     SIMD3<Float>(0.52, 0.3, 0.19), SIMD3<Float>(0.7, 0.68, 0.63)]
        if dice.next(0, 1) < 0.32 { return (true, SIMD3<Float>(0.5, 0.63, 0.74) * dice.next(0.7, 1.15)) }
        return (false, tints[Int(dice.next(0, 4.999))] * dice.next(0.85, 1.12))
    }

    /// `at` is the middle of the top. Upper tiers step back from the one below.
    private static func cityTower(_ kit: inout CityKit, _ dice: inout Dice, _ at: SIMD3<Float>, _ size: SIMD2<Float>, tiers: Int, near: Bool, p: Palette) {
        let (glass, plain) = citySkin(&dice)
        let color = cityHaze(plain, at.z, p)
        let stone = cityHaze(SIMD3<Float>(0.46, 0.44, 0.41), at.z, p)
        let roofing = cityHaze(SIMD3<Float>(0.2, 0.19, 0.19), at.z, p)
        let shift = SIMD2<Float>(Float(Int(dice.next(0, 15.999))) / 16, Float(Int(dice.next(0, 15.999))) / 16)
        let yaw: Float = dice.next(-0.08, 0.08)
        var steps: [Float] = []
        for _ in 1..<max(tiers, 1) { steps.append(dice.next(4, 10)) }
        var foot: Float = -60
        var high: Float = at.y - steps.reduce(0, +)
        var now = size
        var middle = SIMD2<Float>(at.x, at.z)
        for tier in 0..<tiers {
            cityBlock(&kit, SIMD3<Float>(middle.x, foot, middle.y), SIMD3<Float>(now.x, high - foot, now.y), yaw: yaw, glass: glass, shift: shift,
                      color: color, roof: roofing)
            // A cornice where each tier ends.
            kit.concrete.box(SIMD3<Float>(middle.x, high - 0.3, middle.y), SIMD3<Float>(now.x + 0.7, 0.7, now.y + 0.7), stone, yaw: yaw)
            if tier < tiers - 1 {
                foot = high
                high += steps[tier]
                let shrink: Float = dice.next(0.62, 0.84)
                middle.x += now.x * (1 - shrink) * dice.next(-0.35, 0.35)
                now *= shrink
            }
        }
        let roof = SIMD3<Float>(middle.x, high + 0.4, middle.y)
        // A plant floor, set back.
        let lid: Float = dice.next(1.5, 4)
        let wide: Float = now.x * dice.next(0.3, 0.6)
        let setBack = roof + SIMD3<Float>(now.x * dice.next(-0.18, 0.18), 0, -now.y * 0.12)
        kit.concrete.box(setBack, SIMD3<Float>(wide, lid, now.y * 0.45), stone * 0.8, yaw: yaw)
        if near {
            let spot = roof + SIMD3<Float>(now.x * dice.next(-0.35, -0.15), 0, now.y * 0.15)
            kit.wood.lathe(spot + SIMD3<Float>(0, 1.6, 0), [SIMD2<Float>(0, 0), SIMD2<Float>(1.6, 0), SIMD2<Float>(1.5, 2.6), SIMD2<Float>(0, 3.6)], sides: 10,
                           SIMD3<Float>(0.8, 0.75, 0.72))
            kit.matte.box(spot, SIMD3<Float>(2.2, 1.6, 2.2), SIMD3<Float>(0.04, 0.04, 0.045))
            for i in 0..<2 {
                let unit = roof + SIMD3<Float>(now.x * 0.1 + Float(i) * 2.4, 0, now.y * 0.28)
                if unit.x < middle.x + now.x / 2 - 1 { kit.metal.box(unit, SIMD3<Float>(1.8, 1.1, 1.5), cityHaze(SIMD3<Float>(0.4, 0.41, 0.42), at.z, p)) }
            }
        }
        if dice.next(0, 1) < 0.18 {
            cityMast(&kit, setBack + SIMD3<Float>(0, lid, 0), dice.next(5, 10), thick: near ? 0.24 : 0.55)
        }
    }

    /// A thin mast with a red light, which only shows itself when it gets dark.
    private static func cityMast(_ kit: inout CityKit, _ foot: SIMD3<Float>, _ tall: Float, thick: Float) {
        kit.metal.lathe(foot, [SIMD2<Float>(thick / 2, 0), SIMD2<Float>(thick / 5, tall)], sides: 5, SIMD3<Float>(0.35, 0.36, 0.37))
        let top = foot + SIMD3<Float>(0, tall, 0)
        kit.lamp.lathe(top, [SIMD2<Float>(0, -thick), SIMD2<Float>(thick, 0), SIMD2<Float>(0, thick)], sides: 5, SIMD3<Float>(0.75, 0.07, 0.04))
    }

    private static func cityLandmark(_ kit: inout CityKit, _ at: SIMD3<Float>, wide: Float, p: Palette) {
        let shares: [Float] = [1, 0.74, 0.5]
        let highs: [Float] = [at.y - 24, at.y - 10, at.y]
        let color = cityHaze(SIMD3<Float>(0.52, 0.6, 0.7), at.z, p)
        let stone = cityHaze(SIMD3<Float>(0.6, 0.58, 0.54), at.z, p)
        var foot: Float = -60
        for i in 0..<3 {
            let w: Float = wide * shares[i]
            cityBlock(&kit, SIMD3<Float>(at.x, foot, at.z), SIMD3<Float>(w, highs[i] - foot, w * 0.8), yaw: 0, glass: true,
                      shift: SIMD2<Float>(0.1875, 0.3125), color: color, roof: stone * 0.5)
            kit.concrete.box(SIMD3<Float>(at.x, highs[i], at.z), SIMD3<Float>(w + 0.8, 0.8, w * 0.8 + 0.8), stone)
            // Stone piers up the front.
            for k in [Float(-0.5), Float(0), Float(0.5)] {
                kit.concrete.box(SIMD3<Float>(at.x + w * k, highs[i] - 14, at.z + w * 0.4), SIMD3<Float>(0.8, 14, 0.8), stone)
            }
            foot = highs[i]
        }
        kit.concrete.lathe(SIMD3<Float>(at.x, at.y + 0.8, at.z), [SIMD2<Float>(wide * 0.17, 0), SIMD2<Float>(wide * 0.15, 3), SIMD2<Float>(0, 7)], sides: 8, stone)
        cityMast(&kit, SIMD3<Float>(at.x, at.y + 7, at.z), 9, thick: 0.6)
    }

    // MARK: City surfaces

    /// In the order of `CityKit.all`.
    private static func cityMaterials(_ p: Palette, lit: Float, glow: CGFloat, lampsOn: Bool) -> [SCNMaterial] {
        let concrete = cityConcrete()
        let brick = cityBrick()
        let metal = cityMetal()
        let wood = cityWood()

        let white = SIMD3<Float>(1, 1, 1)
        let matte = finish(white, rough: 0.82)
        let leaf = finish(white, rough: 0.62)
        leaf.isDoubleSided = true
        let pane = finish(white, rough: 0.1, metal: 0.85)

        let room = finish(SIMD3<Float>(0.02, 0.02, 0.022), rough: 0.2)
        if lit > 0 {
            room.emission.contents = cityRooms()
            room.emission.intensity = glow
            cityRepeat(room.emission)
        }

        let lamp = finish(white, rough: 0.15)
        if lampsOn {
            // Lit glass is its own light, so no lamp of the scene shades it.
            lamp.lightingModel = .constant
        }

        let masonry = cityFar(glass: false, lit: lit, glow: glow)
        let curtain = cityFar(glass: true, lit: lit, glow: glow)

        let shade = citySprite(cityDot(SIMD3<Float>(0.06, 0.045, 0.035)), strength: 0.5)
        let pool = citySprite(cityDot(SIMD3<Float>(1, 0.62, 0.28)), strength: p.night ? 0.22 : 0.12)
        pool.blendMode = .add
        let halo = citySprite(cityDot(SIMD3<Float>(1, 0.7, 0.34)), strength: p.night ? 0.75 : 0.45)
        halo.blendMode = .add

        let rail = citySprite(cityClearGlass(p), strength: 1)
        rail.isDoubleSided = true

        return [concrete, brick, metal, wood, matte, leaf, pane, room, lamp, masonry, curtain, shade, pool, halo, rail]
    }

    private static func cityRepeat(_ slot: SCNMaterialProperty) {
        (slot.wrapS, slot.wrapT) = (.repeat, .repeat)
        slot.mipFilter = .linear
        slot.maxAnisotropy = 4
    }

    /// A see-through picture that takes no light and hides nothing behind it.
    private static func citySprite(_ image: CGImage, strength: CGFloat) -> SCNMaterial {
        let material = SCNMaterial()
        material.lightingModel = .constant
        material.diffuse.contents = image
        material.diffuse.mipFilter = .linear
        material.transparency = strength
        material.writesToDepthBuffer = false
        return material
    }

    /// A round patch of one colour that fades to nothing at its edge.
    private static func cityDot(_ color: SIMD3<Float>) -> CGImage {
        picture(CGSize(width: 64, height: 64)) { c in
            let space = CGColorSpaceCreateDeviceRGB()
            let alphas: [CGFloat] = [1, 0.5, 0]
            let stops: [CGColor] = alphas.map { CGColor(srgbRed: CGFloat(color.x), green: CGFloat(color.y), blue: CGFloat(color.z), alpha: $0) }
            guard let fade = CGGradient(colorsSpace: space, colors: stops as CFArray, locations: [0, 0.5, 1]) else { return }
            let middle = CGPoint(x: 32, y: 32)
            c.drawRadialGradient(fade, startCenter: middle, startRadius: 0, endCenter: middle, endRadius: 32, options: [])
        }
    }

    /// One pane of the rail: almost nothing, two slanting gleams of sky, and a bright top edge.
    private static func cityClearGlass(_ p: Palette) -> CGImage {
        let sky = shown(simd_mix(p.low, p.top, SIMD3<Float>(repeating: 0.25)))
        return picture(CGSize(width: 128, height: 64)) { c in
            func tint(_ alpha: CGFloat) -> CGColor { CGColor(srgbRed: CGFloat(sky.x), green: CGFloat(sky.y), blue: CGFloat(sky.z), alpha: alpha) }
            c.setFillColor(tint(0.035))
            c.fill(CGRect(x: 0, y: 0, width: 128, height: 64))
            c.setFillColor(tint(0.07))
            for (x, wide) in [(CGFloat(22), CGFloat(14)), (CGFloat(43), CGFloat(5))] {
                c.beginPath()
                c.move(to: CGPoint(x: x, y: 64))
                c.addLine(to: CGPoint(x: x + wide, y: 64))
                c.addLine(to: CGPoint(x: x + wide + 30, y: 0))
                c.addLine(to: CGPoint(x: x + 30, y: 0))
                c.closePath()
                c.fillPath()
            }
            c.setFillColor(tint(0.6))
            c.fill(CGRect(x: 0, y: 0, width: 128, height: 1.5))
            c.setFillColor(tint(0.3))
            c.fill(CGRect(x: 0, y: 0, width: 1, height: 64))
            c.fill(CGRect(x: 127, y: 0, width: 1, height: 64))
        }
    }

    /// Cast concrete, two metres to a picture: sand grain, air holes, darker stones, blotches and a few hair cracks.
    private static func cityConcrete() -> SCNMaterial {
        let side = 512
        let material = textured(side: side, across: 1, along: 1, relief: 1.1, height: { x, y in
            let grain: Float = noise(x, y, side: side, cells: 210, seed: 51)
            let lump: Float = noise(x, y, side: side, cells: 48, seed: 52)
            let hole: Float = noise(x, y, side: side, cells: 90, seed: 57)
            var h: Float = 0.6 + 0.22 * grain + 0.16 * lump
            if hole > 0.8 { h -= (hole - 0.8) * 2.4 }
            let line: Float = abs(noise(x, y, side: side, cells: 5, seed: 58) - 0.5)
            if line < 0.006 && noise(x, y, side: side, cells: 3, seed: 59) > 0.6 { h -= 0.3 }
            return h
        }, color: { x, y, h in
            let blot: Float = (noise(x, y, side: side, cells: 5, seed: 53) - 0.5) * 0.12
            let cloud: Float = (noise(x, y, side: side, cells: 19, seed: 60) - 0.5) * 0.08
            let speck: Float = noise(x, y, side: side, cells: 170, seed: 54)
            var v: Float = 0.87 + blot + cloud + (speck - 0.5) * 0.1
            if speck > 0.78 { v -= 0.12 }
            if h < 0.6 { v -= (0.6 - h) * 0.7 }
            return SIMD3<Float>(v, v * 0.992, v * 0.975)
        }, rough: { x, y, _ in
            0.55 + 0.38 * noise(x, y, side: side, cells: 7, seed: 55)
        })
        return material
    }

    /// Brick in courses of 75 mm, eight to a row, with pale recessed mortar and soot.
    private static func cityBrick() -> SCNMaterial {
        let side = 256
        func joint(_ x: Int, _ y: Int) -> Bool { y % 16 < 2 || (x + (y / 16 % 2) * 16) % 32 < 2 }
        return textured(side: side, across: 1, along: 1, relief: 1.6, height: { x, y in
            let grain: Float = noise(x, y, side: side, cells: 90, seed: 61)
            return joint(x, y) ? 0.25 + 0.15 * grain : 0.75 + 0.2 * grain
        }, color: { x, y, _ in
            let soot: Float = (noise(x, y, side: side, cells: 6, seed: 62) - 0.5) * 0.14
            if joint(x, y) { return SIMD3<Float>(0.7, 0.66, 0.6) + SIMD3<Float>(repeating: soot) }
            let row = y / 16
            let which = ((x + (row % 2) * 16) % side) / 32
            let shade: Float = Float((which * 7 + row * 13 + which * row) % 7) * 0.028 - 0.07
            let fleck: Float = (noise(x, y, side: side, cells: 120, seed: 63) - 0.5) * 0.1
            let v: Float = shade + fleck + soot
            return SIMD3<Float>(0.6 + v, 0.33 + v * 0.7, 0.25 + v * 0.55)
        }, rough: { x, y, _ in
            joint(x, y) ? 0.95 : 0.72 + 0.2 * noise(x, y, side: side, cells: 30, seed: 64)
        })
    }

    /// Weathered galvanised steel: brushed along, clouded, with a few rust blooms.
    private static func cityMetal() -> SCNMaterial {
        let side = 256
        func rust(_ x: Int, _ y: Int) -> Float {
            let patch: Float = noise(x, y, side: side, cells: 7, seed: 71) * 0.7 + noise(x, y, side: side, cells: 31, seed: 72) * 0.3
            return max(0, min(1, (patch - 0.68) * 7))
        }
        let material = textured(side: side, across: 1, along: 1, relief: 0.4, height: { x, y in
            0.5 + 0.2 * noise(x, (y * 9) % side, side: side, cells: 24, seed: 73) + 0.15 * rust(x, y)
        }, color: { x, y, _ in
            let cloud: Float = (noise(x, y, side: side, cells: 11, seed: 74) - 0.5) * 0.16
            let streak: Float = (noise((x * 5) % side, y, side: side, cells: 12, seed: 75) - 0.5) * 0.1
            let v: Float = 0.86 + cloud + streak
            return simd_mix(SIMD3<Float>(v, v, v), SIMD3<Float>(0.62, 0.36, 0.2), SIMD3<Float>(repeating: rust(x, y)))
        }, rough: { x, y, _ in
            0.34 + 0.25 * noise(x, y, side: side, cells: 13, seed: 76) + 0.35 * rust(x, y)
        })
        material.metalness.contents = NSNumber(value: Float(0.65))
        return material
    }

    /// Silvered upright timber, eight boards to a picture, with grain and gaps.
    private static func cityWood() -> SCNMaterial {
        let side = 256
        return textured(side: side, across: 1, along: 1, relief: 0.9, height: { x, y in
            if x % 32 < 2 { return 0.2 }
            return 0.65 + 0.3 * noise((x * 7) % side, y, side: side, cells: 22, seed: 81)
        }, color: { x, y, h in
            if h < 0.3 { return SIMD3<Float>(0.16, 0.11, 0.08) }
            let board = x / 32
            let tone: Float = Float((board * 5 + 3) % 8) * 0.018 - 0.06
            let grain: Float = (noise((x * 7) % side, y, side: side, cells: 22, seed: 81) - 0.5) * 0.2
            let weather: Float = noise(x, y, side: side, cells: 5, seed: 82)
            let warm = SIMD3<Float>(0.52, 0.37, 0.24), grey = SIMD3<Float>(0.47, 0.43, 0.38)
            return simd_mix(warm, grey, SIMD3<Float>(repeating: weather)) + SIMD3<Float>(repeating: tone + grain)
        }, rough: { x, y, _ in
            0.65 + 0.25 * noise(x, y, side: side, cells: 12, seed: 83)
        })
    }

    /// Four rooms as seen at night: light from above, curtains, and dark shapes of what stands inside.
    private static func cityRooms() -> CGImage? {
        let side = 256, half = 128
        let lights: [SIMD3<Float>] = [SIMD3<Float>(1, 0.74, 0.44), SIMD3<Float>(0.96, 0.86, 0.66), SIMD3<Float>(0.7, 0.8, 0.95), SIMD3<Float>(0.92, 0.6, 0.34)]
        var bytes = [UInt8](repeating: 255, count: side * side * 4)
        for y in 0..<side {
            for x in 0..<side {
                let q = (y / half) * 2 + x / half
                let u: Float = Float(x % half) / Float(half), v: Float = Float(y % half) / Float(half)
                var light: Float = 0.9 - 0.45 * v
                let dx: Float = u - 0.3 - 0.13 * Float(q), dy: Float = v - 0.22
                light += 0.35 * max(0, 1 - (dx * dx + dy * dy).squareRoot() * 4)
                // Curtains at one or both sides, in folds.
                let drawn: Float = 0.12 + 0.07 * Float(q)
                if u < drawn || (q % 2 == 1 && u > 1 - drawn * 0.7) { light *= 0.45 + 0.2 * sin(u * 90) }
                // Furniture along the bottom, and shelves.
                let tall: Float = 0.68 + 0.14 * noise(x, 0, side: side, cells: 22, seed: 91)
                if v > tall { light *= 0.35 }
                if q == 2 && u > 0.62 && y % 22 < 3 { light *= 0.5 }
                let c: SIMD3<Float> = lights[q] * max(0, min(1, light))
                let i = (y * side + x) * 4
                (bytes[i], bytes[i + 1], bytes[i + 2]) = (byte(c.x), byte(c.y), byte(c.z))
            }
        }
        return image(bytes, side)
    }

    /// The fronts of far houses: 16 bays by 16 floors to a picture. At night some rooms are lit, a few side by side.
    private static func cityFar(glass: Bool, lit: Float, glow: CGFloat) -> SCNMaterial {
        let side = 256, cell = 16
        var dice = Dice(glass ? 131 : 113)
        var tone = [Float](repeating: 0, count: 256)
        var lamps = [SIMD3<Float>](repeating: SIMD3<Float>(0, 0, 0), count: 256)
        let whites: [SIMD3<Float>] = [SIMD3<Float>(1, 0.8, 0.54), SIMD3<Float>(0.98, 0.9, 0.74), SIMD3<Float>(0.76, 0.85, 0.98), SIMD3<Float>(1, 0.7, 0.44)]
        for i in 0..<256 { tone[i] = dice.next(-0.07, 0.07) }
        for floor in 0..<16 {
            let busy: Float = dice.next(0.1, 1.9)
            var bay = 0
            while bay < 16 {
                let run = 1 + Int(dice.next(0, 2.999))
                let on = dice.next(0, 1) < lit * busy
                let white = whites[Int(dice.next(0, 3.999))]
                let power: Float = dice.next(0.45, 1)
                for i in bay..<min(16, bay + run) where on { lamps[floor * 16 + i] = white * (power * dice.next(0.75, 1.05)) }
                bay += run
            }
        }
        var color = [UInt8](repeating: 255, count: side * side * 4)
        var shine = [UInt8](repeating: 255, count: side * side * 4)
        for y in 0..<side {
            for x in 0..<side {
                let n = (y / cell) * 16 + x / cell
                let a = x % cell, b = y % cell
                let pane = glass ? (a > 0 && b > 0 && b < 12) : (a >= 4 && a < 12 && b >= 3 && b < 12)
                var c: SIMD3<Float>
                if glass {
                    if pane {
                        c = SIMD3<Float>(0.62, 0.74, 0.84) + SIMD3<Float>(repeating: tone[n] + 0.12 * (1 - Float(b) / 12))
                    } else {
                        c = (a == 0 || b == 0) ? SIMD3<Float>(0.9, 0.92, 0.94) : SIMD3<Float>(0.34, 0.42, 0.5)
                    }
                } else if pane {
                    // The upper edge of an opening lies in the shade of the wall above it.
                    let deep: Float = b == 3 ? -0.14 : 0
                    c = SIMD3<Float>(0.3, 0.36, 0.45) + SIMD3<Float>(repeating: tone[n] + deep)
                    if a == 7 { c = SIMD3<Float>(0.72, 0.72, 0.7) }
                } else {
                    let speck: Float = (noise(x, y, side: side, cells: 96, seed: 95) - 0.5) * 0.1
                    var v: Float = 0.9 + speck
                    if a >= 3 && a < 13 && b == 12 { v = 1 }
                    if a >= 3 && a < 13 && b == 13 { v = 0.62 }
                    if b == 0 { v = 0.74 }
                    c = SIMD3<Float>(v, v, v)
                }
                let i = (y * side + x) * 4
                (color[i], color[i + 1], color[i + 2]) = (byte(c.x), byte(c.y), byte(c.z))
                let l: SIMD3<Float> = pane ? lamps[n] * Float(1.1 - 0.03 * Float(b)) : SIMD3<Float>(0, 0, 0)
                (shine[i], shine[i + 1], shine[i + 2]) = (byte(l.x), byte(l.y), byte(l.z))
            }
        }
        let material = finish(SIMD3<Float>(1, 1, 1), rough: glass ? 0.16 : 0.75, metal: glass ? 0.6 : 0)
        material.diffuse.contents = image(color, side)
        cityRepeat(material.diffuse)
        if lit > 0 {
            material.emission.contents = image(shine, side)
            material.emission.intensity = glow
            cityRepeat(material.emission)
        }
        return material
    }
}
