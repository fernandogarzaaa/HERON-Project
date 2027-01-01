#if os(iOS)
import HeronAvatar
import HeronPlaces
import SceneKit
import UIKit

extension LakeScenery {
    // MARK: City rooftop

    /// A high roof terrace behind a glass balustrade. The town lies below and far off, so there is sky and air above it.
    static func city(_ p: Palette) -> Built {
        var dice = Dice(7)
        var kit = CityKit()
        cityDeck(&kit)
        cityRail(&kit)
        cityTerrace(&kit, &dice)
        cityTown(&kit, &dice)
        // The streets, far under the roofs. The plane stops short of what the camera can see.
        kit.flat(CityKit.swatch, from: SIMD2<Float>(-340, -424), to: SIMD2<Float>(340, -30), y: -60, map: CityMap(spot: cityStreet))

        var lit: Float = 0
        var glow: CGFloat = 0
        switch p.hour {
        case "night": (lit, glow) = (0.4, 0.85)
        case "dusk": (lit, glow) = (0.25, 0.7)
        case "dawn": (lit, glow) = (0.08, 0.45)
        default: break
        }
        var materials: [SCNMaterial] = (0..<5).map { cityFacade($0, lit: lit, glow: glow) }
        materials.append(finish(SIMD3<Float>(0.48, 0.47, 0.45), rough: 0.85))
        materials.append(finish(SIMD3<Float>(0.6, 0.61, 0.63), rough: 0.36, metal: 1))
        materials.append(citySwatches())
        materials.append(cityLamps(on: p.hour == "dusk" || p.night))
        materials.append(cityPavers())
        // Nearly clear: a stronger tint read as a painted wall in front of the town.
        let glass = finish(SIMD3<Float>(0.62, 0.74, 0.72), rough: 0.04)
        glass.transparency = 0.1
        glass.writesToDepthBuffer = false
        materials.append(glass)

        let root = SCNNode()
        for (i, mesh) in kit.meshes.enumerated() where !mesh.order.isEmpty {
            let node = SCNNode(geometry: mesh.geometry(materials[i]))
            if i == CityKit.pavers { node.renderingOrder = -1 }
            if i == CityKit.glass { node.renderingOrder = 1 }
            root.addChildNode(node)
        }
        settle(root)

        let air = simd_mix(p.low, p.far, SIMD3<Float>(repeating: 0.35))
        let picture = sky(top: shown(p.top), low: shown(p.low), air: shown(air), night: p.night, clouds: p.night ? 0 : 6)
        return Built(node: root, sky: picture, air: OfficeColor(rgb: air).platformColor, airFrom: 60, airTo: p.night ? 540 : 520)
    }

    // MARK: City meshes

    /// How a picture lies on a block: `tile` is the metres one picture covers, or `spot` is one point of it for every corner.
    private struct CityMap {
        var tile = SIMD2<Float>(1, 1)
        var shift = SIMD2<Float>(0, 0)
        var bay: Float = 0
        var spot: CGPoint? = nil
    }

    private struct CityMesh {
        var points: [SCNVector3] = []
        var normals: [SCNVector3] = []
        var uvs: [CGPoint] = []
        var order: [UInt32] = []

        mutating func point(_ at: SIMD3<Float>, _ out: SIMD3<Float>, _ uv: CGPoint) -> UInt32 {
            points.append(SCNVector3(at.x, at.y, at.z))
            normals.append(SCNVector3(out.x, out.y, out.z))
            uvs.append(uv)
            return UInt32(points.count - 1)
        }

        func geometry(_ material: SCNMaterial) -> SCNGeometry {
            let sources = [SCNGeometrySource(vertices: points), SCNGeometrySource(normals: normals), SCNGeometrySource(textureCoordinates: uvs)]
            let shape = SCNGeometry(sources: sources, elements: [SCNGeometryElement(indices: order, primitiveType: .triangles)])
            shape.materials = [material]
            return shape
        }
    }

    /// One mesh for each material, so the whole town costs only a few draws. 0 to 4 are the fronts of houses.
    private struct CityKit {
        static let concrete = 5, steel = 6, swatch = 7, lamp = 8, pavers = 9, glass = 10
        var meshes = [CityMesh](repeating: CityMesh(), count: 11)

        /// Corners go round counter-clockwise as the viewer sees them.
        mutating func quad(_ m: Int, _ corners: [SIMD3<Float>], _ out: SIMD3<Float>, _ uvs: [CGPoint]) {
            let a = meshes[m].point(corners[0], out, uvs[0])
            let b = meshes[m].point(corners[1], out, uvs[1])
            let c = meshes[m].point(corners[2], out, uvs[2])
            let d = meshes[m].point(corners[3], out, uvs[3])
            meshes[m].order.append(contentsOf: [a, b, c, a, c, d])
        }

        /// A level sheet seen from above. `from` and `to` are x and z.
        mutating func flat(_ m: Int, from: SIMD2<Float>, to: SIMD2<Float>, y: Float, map: CityMap) {
            let corners: [SIMD3<Float>] = [SIMD3<Float>(from.x, y, to.y), SIMD3<Float>(to.x, y, to.y), SIMD3<Float>(to.x, y, from.y), SIMD3<Float>(from.x, y, from.y)]
            var uvs: [CGPoint] = [CGPoint(x: 0, y: 1), CGPoint(x: 1, y: 1), CGPoint(x: 1, y: 0), CGPoint(x: 0, y: 0)]
            if let spot = map.spot { uvs = [spot, spot, spot, spot] }
            quad(m, corners, SIMD3<Float>(0, 1, 0), uvs)
        }

        /// Four walls and, where `top` names a mesh, a roof. `at` is the middle of its foot.
        mutating func block(_ m: Int, at: SIMD3<Float>, size: SIMD3<Float>, yaw: Float = 0, map: CityMap = CityMap(), top: Int? = nil) {
            let c: Float = cos(yaw), s: Float = sin(yaw)
            let ax = SIMD3<Float>(c, 0, -s) * (size.x / 2)
            let az = SIMD3<Float>(s, 0, c) * (size.z / 2)
            let up = SIMD3<Float>(0, size.y, 0)
            let sides: [(SIMD3<Float>, SIMD3<Float>, Float)] = [(az, ax, size.x), (ax, -az, size.z), (-az, -ax, size.x), (-ax, az, size.z)]
            for (out, right, wide) in sides {
                let a = at + out - right, b = at + out + right
                let uvs: [CGPoint]
                if let spot = map.spot {
                    uvs = [spot, spot, spot, spot]
                } else {
                    // Whole bays only, so no window is cut in half at a corner.
                    var across: Float = wide / map.tile.x
                    if map.bay > 0 { across = max(2, (wide / map.bay).rounded()) / 12 }
                    let u0 = CGFloat(map.shift.x), u1 = CGFloat(map.shift.x + across)
                    let v0 = CGFloat(map.shift.y), v1 = CGFloat(map.shift.y + size.y / map.tile.y)
                    uvs = [CGPoint(x: u0, y: v1), CGPoint(x: u1, y: v1), CGPoint(x: u1, y: v0), CGPoint(x: u0, y: v0)]
                }
                quad(m, [a, b, b + up, a + up], simd_normalize(out), uvs)
            }
            if let top {
                let mid = at + up
                let corners: [SIMD3<Float>] = [mid - ax + az, mid + ax + az, mid + ax - az, mid - ax - az]
                let spot = top == m ? (map.spot ?? .zero) : .zero
                quad(top, corners, SIMD3<Float>(0, 1, 0), [spot, spot, spot, spot])
            }
        }

        /// An upright round thing with a pointed or flat lid.
        mutating func drum(_ m: Int, at: SIMD3<Float>, radius: Float, height: Float, lid: Float, sides: Int, map: CityMap = CityMap()) {
            let uv = map.spot ?? .zero
            let up = SIMD3<Float>(0, height, 0)
            let peak = at + SIMD3<Float>(0, height + lid, 0)
            for i in 0..<sides {
                let a: Float = Float(i) / Float(sides) * 2 * Float.pi
                let b: Float = Float(i + 1) / Float(sides) * 2 * Float.pi
                // Angles run from +z towards +x, which is counter-clockwise seen from above.
                let da = SIMD3<Float>(sin(a), 0, cos(a)), db = SIMD3<Float>(sin(b), 0, cos(b))
                let p0 = at + da * radius, p1 = at + db * radius
                let i0 = meshes[m].point(p0, da, uv), i1 = meshes[m].point(p1, db, uv)
                let i2 = meshes[m].point(p1 + up, db, uv), i3 = meshes[m].point(p0 + up, da, uv)
                meshes[m].order.append(contentsOf: [i0, i1, i2, i0, i2, i3])
                let slope = simd_normalize(simd_cross(p1 + up - peak, p0 + up - peak))
                let out = slope.y < 0 ? -slope : slope
                let t0 = meshes[m].point(p0 + up, out, uv), t1 = meshes[m].point(p1 + up, out, uv), t2 = meshes[m].point(peak, out, uv)
                meshes[m].order.append(contentsOf: [t0, t1, t2])
            }
        }

        /// A lumpy ball, for shrubs and bulbs.
        mutating func ball(_ m: Int, at: SIMD3<Float>, radius: Float, lumps: Float, cols: Int, rows: Int, map: CityMap) {
            let uv = map.spot ?? .zero
            let start = UInt32(meshes[m].points.count)
            for j in 0...rows {
                for i in 0...cols {
                    let turn: Float = Float(i % cols) / Float(cols) * 2 * Float.pi
                    let tip: Float = Float(j) / Float(rows) * Float.pi
                    let d = SIMD3<Float>(sin(turn) * sin(tip), -cos(tip), cos(turn) * sin(tip))
                    let wave: Float = sin(d.x * 7 + at.x) * sin(d.y * 6 + at.z) + 0.6 * sin(d.z * 11 + d.x * 5)
                    let r: Float = radius * (1 + lumps * wave)
                    _ = meshes[m].point(at + d * r, d, uv)
                }
            }
            let wide = UInt32(cols + 1)
            for j in 0..<rows {
                for i in 0..<cols {
                    let a = start + UInt32(j) * wide + UInt32(i)
                    let b = a + 1, c = a + wide, d = a + wide + 1
                    meshes[m].order.append(contentsOf: [a, b, c, b, d, c])
                }
            }
        }
    }

    // MARK: City terrace

    private static let cityLeaf = CGPoint(x: 0.25, y: 0.25)
    private static let cityWood = CGPoint(x: 0.75, y: 0.25)
    private static let cityDark = CGPoint(x: 0.25, y: 0.75)
    private static let cityStreet = CGPoint(x: 0.75, y: 0.75)
    private static let cityRed = CGPoint(x: 0.25, y: 0.25)
    private static let cityWarm = CGPoint(x: 0.75, y: 0.25)

    private static func cityDeck(_ kit: inout CityKit) {
        kit.flat(CityKit.pavers, from: SIMD2<Float>(-22, -13), to: SIMD2<Float>(22, 17), y: 0, map: CityMap())
    }

    /// A low upstand, frameless glass on it, and a slim steel rail: at the far edge and along both sides.
    private static func cityRail(_ kit: inout CityKit) {
        kit.block(CityKit.concrete, at: SIMD3<Float>(0, 0, -13.11), size: SIMD3<Float>(44.22, 0.25, 0.22), top: CityKit.concrete)
        kit.block(CityKit.steel, at: SIMD3<Float>(0, 1.1, -13.11), size: SIMD3<Float>(44.1, 0.045, 0.07), top: CityKit.steel)
        for i in 0..<22 {
            let x: Float = -21 + Float(i) * 2
            kit.block(CityKit.glass, at: SIMD3<Float>(x, 0.27, -13.11), size: SIMD3<Float>(1.97, 0.83, 0.015))
            for off in [Float(-0.65), Float(0.65)] {
                kit.block(CityKit.steel, at: SIMD3<Float>(x + off, 0.23, -13.11), size: SIMD3<Float>(0.09, 0.11, 0.06), top: CityKit.steel)
            }
        }
        for side in [Float(-1), Float(1)] {
            let x: Float = side * 22
            kit.block(CityKit.concrete, at: SIMD3<Float>(x, 0, 2), size: SIMD3<Float>(0.22, 0.25, 30), top: CityKit.concrete)
            kit.block(CityKit.steel, at: SIMD3<Float>(x, 1.1, 2), size: SIMD3<Float>(0.07, 0.045, 30), top: CityKit.steel)
            for i in 0..<15 {
                let z: Float = -12 + Float(i) * 2
                kit.block(CityKit.glass, at: SIMD3<Float>(x, 0.27, z), size: SIMD3<Float>(0.015, 0.83, 1.97))
                kit.block(CityKit.steel, at: SIMD3<Float>(x, 0.23, z), size: SIMD3<Float>(0.06, 0.11, 0.09), top: CityKit.steel)
            }
        }
    }

    /// Things at the sides of the roof, clear of where the characters stand.
    private static func cityTerrace(_ kit: inout CityKit, _ dice: inout Dice) {
        let wood = CityMap(spot: cityWood), dark = CityMap(spot: cityDark), leaf = CityMap(spot: cityLeaf)

        // Planter benches clad in slats, with shrubs.
        for at in [SIMD3<Float>(-9.2, 0, -10.8), SIMD3<Float>(16, 0, -11.4)] {
            kit.block(CityKit.swatch, at: at, size: SIMD3<Float>(3, 0.52, 0.8), map: dark, top: CityKit.swatch)
            for row in 0..<4 {
                let y: Float = 0.04 + Float(row) * 0.125
                kit.block(CityKit.swatch, at: at + SIMD3<Float>(0, y, 0), size: SIMD3<Float>(3.05, 0.1, 0.85), map: wood, top: CityKit.swatch)
            }
            kit.block(CityKit.swatch, at: at + SIMD3<Float>(0, 0.4, 0.68), size: SIMD3<Float>(3, 0.07, 0.46), map: wood, top: CityKit.swatch)
            for i in 0..<7 {
                let x: Float = -1.25 + Float(i) * 0.42
                let r: Float = dice.next(0.2, 0.36)
                kit.ball(CityKit.swatch, at: at + SIMD3<Float>(x, 0.55 + r * 0.6, dice.next(-0.12, 0.08)), radius: r, lumps: 0.16, cols: 10, rows: 7, map: leaf)
            }
        }

        // The stair bulkhead with its door.
        kit.block(CityKit.concrete, at: SIMD3<Float>(11.4, 0, -9), size: SIMD3<Float>(3.2, 2.8, 3), top: CityKit.concrete)
        kit.block(CityKit.steel, at: SIMD3<Float>(11.4, 2.8, -9), size: SIMD3<Float>(3.4, 0.12, 3.2), top: CityKit.steel)
        kit.block(CityKit.swatch, at: SIMD3<Float>(10.6, 0, -7.49), size: SIMD3<Float>(1, 2.15, 0.06), map: dark, top: CityKit.swatch)
        kit.block(CityKit.steel, at: SIMD3<Float>(10.95, 1.02, -7.43), size: SIMD3<Float>(0.05, 0.16, 0.05), top: CityKit.steel)

        // A pair of cooling units on rails.
        for z in [Float(-7.2), Float(-5.4)] {
            kit.block(CityKit.swatch, at: SIMD3<Float>(-12, 0, z), size: SIMD3<Float>(1.9, 0.12, 0.9), map: dark, top: CityKit.swatch)
            kit.block(CityKit.steel, at: SIMD3<Float>(-12, 0.12, z), size: SIMD3<Float>(1.8, 0.85, 1.1), top: CityKit.steel)
            for x in [Float(-12.42), Float(-11.58)] {
                kit.drum(CityKit.swatch, at: SIMD3<Float>(x, 0.97, z), radius: 0.36, height: 0.05, lid: 0.02, sides: 14, map: dark)
            }
        }

        // Festoon bulbs that sag between two posts.
        let from = SIMD3<Float>(7.6, 2.5, -12.4), to = SIMD3<Float>(13.5, 2.5, -3.5)
        for top in [from, to] {
            kit.drum(CityKit.steel, at: SIMD3<Float>(top.x, 0, top.z), radius: 0.035, height: top.y, lid: 0.02, sides: 8)
        }
        var last = from
        for i in 1...16 {
            let t: Float = Float(i) / 16
            var next = from + (to - from) * t
            next.y -= 1.4 * t * (1 - t)
            // The wire, as a short flat strip from bulb to bulb.
            let drop = SIMD3<Float>(0, 0.012, 0)
            let out = simd_normalize(SIMD3<Float>(-(next.z - last.z), 0, next.x - last.x))
            let uv = cityDark
            kit.quad(CityKit.swatch, [last - drop, next - drop, next + drop, last + drop], out, [uv, uv, uv, uv])
            kit.quad(CityKit.swatch, [next - drop, last - drop, last + drop, next + drop], -out, [uv, uv, uv, uv])
            if i < 16 {
                kit.ball(CityKit.lamp, at: next - SIMD3<Float>(0, 0.07, 0), radius: 0.05, lumps: 0, cols: 6, rows: 4, map: CityMap(spot: cityWarm))
            }
            last = next
        }
    }

    // MARK: City town

    /// The top of a house seen at `angle` degrees over (or under) the eye, which is about 3 m above the deck and 10 m out.
    private static func cityTop(_ z: Float, _ angle: Float) -> Float {
        3 + (10 - z) * tan(angle * Float.pi / 180)
    }

    private static func cityTown(_ kit: inout CityKit, _ dice: inout Dice) {
        // Rows from near to far: where, and the lowest and highest angle their roofs are seen at.
        let rows: [SIMD3<Float>] = [
            SIMD3<Float>(-80, -6, -2.2), SIMD3<Float>(-114, -5, -1.4), SIMD3<Float>(-158, -4.2, -0.8), SIMD3<Float>(-198, -3.6, -0.4),
            SIMD3<Float>(-240, -3.2, 0.2), SIMD3<Float>(-282, -2.8, 0.4), SIMD3<Float>(-322, -2.4, 0.8), SIMD3<Float>(-355, -2, 1),
            SIMD3<Float>(-383, -1.8, 1.2), SIMD3<Float>(-408, -1.5, 1.4)]
        for (row, line) in rows.enumerated() {
            let z = line.x, away: Float = 10 - z
            let reach: Float = away * 0.45 + 45
            // The avenue: nothing stands in the middle, so the eye travels on.
            let avenue: Float = 4 + away * 0.014
            for side in [Float(-1), Float(1)] {
                var edge: Float = avenue + dice.next(0, 5)
                while edge < reach {
                    let kind = Int(dice.next(0, 3.999))
                    var wide: Float = dice.next(14, 20), deep: Float = dice.next(13, 19)
                    var angle: Float = dice.next(line.y, line.z)
                    var tiers = 1
                    switch kind {
                    case 0:
                        tiers = 2 + Int(dice.next(0, 2.999))
                        wide = dice.next(18, 26)
                    case 1:
                        wide = dice.next(28, 42)
                        deep = dice.next(11, 15)
                    case 2:
                        wide = dice.next(26, 40)
                        deep = dice.next(16, 22)
                        angle = line.y - dice.next(0, 1.2)
                    default:
                        wide = dice.next(11, 16)
                        angle += dice.next(0, 0.9)
                    }
                    if row >= 6 { tiers = min(tiers, 2) }
                    let x: Float = side * (edge + wide / 2)
                    let at = SIMD3<Float>(x, cityTop(z, angle), z + dice.next(-4, 4))
                    cityTower(&kit, &dice, at: at, size: SIMD2<Float>(wide, deep), tiers: tiers, near: row < 4, furnished: row < 2)
                    edge += wide + dice.next(3, 11)
                }
            }
        }
        // Landmarks: one at the end of the avenue, two off to the sides.
        cityLandmark(&kit, at: SIMD3<Float>(3, cityTop(-396, 3.4), -396), wide: 22, front: 0)
        cityLandmark(&kit, at: SIMD3<Float>(-40, cityTop(-340, 2.6), -340), wide: 17, front: 3)
        cityLandmark(&kit, at: SIMD3<Float>(48, cityTop(-268, 2.2), -268), wide: 15, front: 4)
    }

    /// The picture a front is drawn with, moved by whole bays and floors so neighbours don't match.
    private static func cityFront(_ front: Int, _ bays: Int, _ floors: Int) -> CityMap {
        let bay = cityBays[front]
        let shift = SIMD2<Float>(Float(bays) / 12, Float(floors) / 16)
        return CityMap(tile: SIMD2<Float>(bay * 12, 56), shift: shift, bay: bay)
    }

    /// `at` is the middle of the roof. Upper tiers step back from the one below.
    private static func cityTower(_ kit: inout CityKit, _ dice: inout Dice, at: SIMD3<Float>, size: SIMD2<Float>, tiers: Int, near: Bool, furnished: Bool) {
        let front = Int(dice.next(0, 4.999))
        let map = cityFront(front, Int(dice.next(0, 11.999)), Int(dice.next(0, 15.999)))
        let yaw: Float = dice.next(-0.09, 0.09)
        var steps: [Float] = []
        for _ in 1..<max(tiers, 1) { steps.append(dice.next(5, 11)) }
        var foot: Float = -60
        var high: Float = at.y - steps.reduce(0, +)
        var now = size
        var middle = SIMD2<Float>(at.x, at.z)
        for tier in 0..<tiers {
            let tall: Float = high - foot
            let base = SIMD3<Float>(middle.x, foot, middle.y)
            kit.block(front, at: base, size: SIMD3<Float>(now.x, tall, now.y), yaw: yaw, map: map, top: CityKit.concrete)
            if near { cityParapet(&kit, SIMD3<Float>(middle.x, high, middle.y), now, yaw) }
            if tier < tiers - 1 {
                foot = high
                high += steps[tier]
                let shrink: Float = dice.next(0.68, 0.86)
                middle.x += now.x * (1 - shrink) * dice.next(-0.35, 0.35)
                now *= shrink
            }
        }
        let roof = SIMD3<Float>(middle.x, high, middle.y)
        // A plain plant floor, set back, on most of them.
        let crown = dice.next(0, 1) < 0.65
        var lid: Float = 0
        if crown {
            lid = dice.next(2.5, 4.5)
            let wide: Float = now.x * dice.next(0.35, 0.65)
            let setBack = roof + SIMD3<Float>(now.x * dice.next(-0.12, 0.12), 0, -now.y * 0.12)
            kit.block(CityKit.concrete, at: setBack, size: SIMD3<Float>(wide, lid, now.y * 0.5), yaw: yaw, top: CityKit.concrete)
        }
        if furnished { cityRoof(&kit, &dice, roof, now) }
        if dice.next(0, 1) < 0.16 {
            let tall: Float = dice.next(5, 10)
            let foot = roof + SIMD3<Float>(now.x * 0.08, lid, -now.y * 0.15)
            cityMast(&kit, foot, tall, thick: near ? 0.22 : 0.5)
        }
    }

    private static func cityParapet(_ kit: inout CityKit, _ roof: SIMD3<Float>, _ size: SIMD2<Float>, _ yaw: Float) {
        let c: Float = cos(yaw), s: Float = sin(yaw)
        let ax = SIMD3<Float>(c, 0, -s) * (size.x / 2 - 0.15)
        let az = SIMD3<Float>(s, 0, c) * (size.y / 2 - 0.15)
        for one in [az, -az] {
            kit.block(CityKit.concrete, at: roof + one, size: SIMD3<Float>(size.x, 0.9, 0.3), yaw: yaw, top: CityKit.concrete)
        }
        for one in [ax, -ax] {
            kit.block(CityKit.concrete, at: roof + one, size: SIMD3<Float>(0.3, 0.9, size.y - 0.6), yaw: yaw, top: CityKit.concrete)
        }
    }

    /// Water tank on legs, cooling units and a stair hut, each somewhere along the front half of the roof.
    private static func cityRoof(_ kit: inout CityKit, _ dice: inout Dice, _ roof: SIMD3<Float>, _ size: SIMD2<Float>) {
        let dark = CityMap(spot: cityDark)
        if dice.next(0, 1) < 0.6 {
            let at = roof + SIMD3<Float>(size.x * dice.next(-0.32, -0.15), 0, size.y * dice.next(0.05, 0.25))
            for dx in [Float(-1.1), Float(1.1)] {
                for dz in [Float(-1.1), Float(1.1)] {
                    kit.block(CityKit.swatch, at: at + SIMD3<Float>(dx, 0, dz), size: SIMD3<Float>(0.22, 2.2, 0.22), map: dark)
                }
            }
            kit.drum(CityKit.swatch, at: at + SIMD3<Float>(0, 2.2, 0), radius: 1.7, height: 2.8, lid: 1, sides: 12, map: CityMap(spot: cityWood))
        }
        let units = 1 + Int(dice.next(0, 2.999))
        for i in 0..<units {
            let x: Float = size.x * 0.04 + Float(i) * 2.3
            if x > size.x / 2 - 1.5 { break }
            let at = roof + SIMD3<Float>(x, 0, size.y * 0.24)
            kit.block(CityKit.steel, at: at, size: SIMD3<Float>(1.8, 1.2, 1.6), top: CityKit.steel)
            kit.drum(CityKit.swatch, at: at + SIMD3<Float>(0, 1.2, 0), radius: 0.6, height: 0.15, lid: 0.02, sides: 10, map: dark)
        }
        if dice.next(0, 1) < 0.5 {
            let at = roof + SIMD3<Float>(size.x * dice.next(0.2, 0.34), 0, -size.y * 0.22)
            kit.block(CityKit.concrete, at: at, size: SIMD3<Float>(3.2, 2.8, 3.4), top: CityKit.concrete)
            kit.block(CityKit.swatch, at: at + SIMD3<Float>(0, 0, 1.72), size: SIMD3<Float>(1, 2.1, 0.08), map: dark)
        }
    }

    /// A thin mast with a red light, which only shows itself when it gets dark.
    private static func cityMast(_ kit: inout CityKit, _ foot: SIMD3<Float>, _ tall: Float, thick: Float) {
        kit.drum(CityKit.steel, at: foot, radius: thick / 2, height: tall, lid: 0.1, sides: 6)
        let top = foot + SIMD3<Float>(0, tall + thick, 0)
        kit.ball(CityKit.lamp, at: top, radius: thick * 1.3, lumps: 0, cols: 6, rows: 4, map: CityMap(spot: cityRed))
    }

    private static func cityLandmark(_ kit: inout CityKit, at: SIMD3<Float>, wide: Float, front: Int) {
        let map = cityFront(front, 3, 5)
        let shares: [Float] = [1, 0.74, 0.5]
        let highs: [Float] = [at.y - 24, at.y - 10, at.y]
        var foot: Float = -60
        for i in 0..<3 {
            let w: Float = wide * shares[i]
            kit.block(front, at: SIMD3<Float>(at.x, foot, at.z), size: SIMD3<Float>(w, highs[i] - foot, w * 0.8), map: map, top: CityKit.concrete)
            kit.block(CityKit.steel, at: SIMD3<Float>(at.x, highs[i], at.z), size: SIMD3<Float>(w + 0.6, 0.7, w * 0.8 + 0.6), top: CityKit.steel)
            foot = highs[i]
        }
        kit.drum(CityKit.concrete, at: SIMD3<Float>(at.x, at.y + 0.7, at.z), radius: wide * 0.16, height: 2.5, lid: 3.5, sides: 8)
        cityMast(&kit, SIMD3<Float>(at.x, at.y + 5, at.z), 8, thick: 0.6)
    }

    // MARK: City surfaces

    /// Metres to one window bay, for each of the five fronts.
    private static let cityBays: [Float] = [1.6, 2.6, 2.4, 3, 1.8]

    /// One point of a front: its colour on screen, how far it stands out, and how it takes light.
    private struct CitySpot {
        var color: SIMD3<Float>
        var height: Float
        var rough: Float
        var metal: Float = 0
        var glass = false
    }

    private static func cityGlass(_ color: SIMD3<Float>, metal: Float, rough: Float) -> CitySpot {
        CitySpot(color: color, height: 0.25, rough: rough, metal: metal, glass: true)
    }

    /// `x` runs across a bay and `y` down a storey, both 0 to 1. `px` and `py` count the picture's own points.
    private static func cityPoint(_ kind: Int, _ x: Float, _ y: Float, px: Int, py: Int) -> CitySpot {
        switch kind {
        case 0:
            // Glass curtain wall: pale mullions and a band at each floor.
            if x < 0.05 || y < 0.05 { return CitySpot(color: SIMD3<Float>(0.66, 0.7, 0.72), height: 1, rough: 0.4, metal: 0.6) }
            if y > 0.73 { return CitySpot(color: SIMD3<Float>(0.22, 0.32, 0.36), height: 0.45, rough: 0.3, metal: 0.5) }
            return cityGlass(SIMD3<Float>(0.32, 0.46, 0.51), metal: 0.75, rough: 0.14)
        case 1:
            // Pale stone with tall windows set deep.
            let inside = x > 0.28 && x < 0.72 && y > 0.16 && y < 0.8
            if inside {
                let bar = x < 0.31 || x > 0.69 || y < 0.2 || abs(x - 0.5) < 0.015
                if bar { return CitySpot(color: SIMD3<Float>(0.4, 0.4, 0.39), height: 0.4, rough: 0.5) }
                return cityGlass(SIMD3<Float>(0.24, 0.29, 0.34), metal: 0.35, rough: 0.14)
            }
            if x > 0.25 && x < 0.75 && y >= 0.8 && y < 0.87 { return CitySpot(color: SIMD3<Float>(0.84, 0.82, 0.77), height: 1, rough: 0.8) }
            let seam = y < 0.03
            return CitySpot(color: SIMD3<Float>(0.76, 0.73, 0.67) * (seam ? 0.9 : 1), height: seam ? 0.7 : 0.85, rough: 0.85)
        case 2:
            // Brick with windows in pairs under stone lintels.
            let left = x > 0.13 && x < 0.43, right = x > 0.57 && x < 0.87
            if (left || right) && y > 0.22 && y < 0.76 {
                let from: Float = left ? 0.13 : 0.57
                let bar = x - from < 0.035 || from + 0.3 - x < 0.035 || y < 0.26 || y > 0.72 || abs(y - 0.48) < 0.02
                if bar { return CitySpot(color: SIMD3<Float>(0.78, 0.76, 0.72), height: 0.45, rough: 0.55) }
                return cityGlass(SIMD3<Float>(0.22, 0.26, 0.3), metal: 0.3, rough: 0.16)
            }
            if x > 0.1 && x < 0.9 && y > 0.12 && y <= 0.22 { return CitySpot(color: SIMD3<Float>(0.7, 0.64, 0.56), height: 1, rough: 0.8) }
            let course = py % 4
            let joint = course == 0 || (px + (py / 4 % 2) * 4) % 8 == 0
            if joint { return CitySpot(color: SIMD3<Float>(0.62, 0.48, 0.42), height: 0.76, rough: 0.95) }
            let shade: Float = Float(((px + (py / 4 % 2) * 4) / 8 * 7 + py / 4 * 13) % 5) * 0.022
            return CitySpot(color: SIMD3<Float>(0.54 + shade, 0.29 + shade * 0.6, 0.22 + shade * 0.4), height: 0.85, rough: 0.9)
        case 3:
            // Long ribbon windows between bands of concrete.
            if y > 0.56 || y < 0.05 {
                let lip = y > 0.56 && y < 0.62
                return CitySpot(color: SIMD3<Float>(0.72, 0.71, 0.68), height: lip ? 1 : 0.8, rough: 0.82)
            }
            if x < 0.035 || abs(x - 0.5) < 0.016 { return CitySpot(color: SIMD3<Float>(0.3, 0.31, 0.32), height: 0.5, rough: 0.45, metal: 0.6) }
            return cityGlass(SIMD3<Float>(0.27, 0.35, 0.39), metal: 0.55, rough: 0.13)
        default:
            // Warm glass behind upright fins.
            if x < 0.13 { return CitySpot(color: SIMD3<Float>(0.72, 0.63, 0.5), height: 1, rough: 0.34, metal: 0.8) }
            if y < 0.09 { return CitySpot(color: SIMD3<Float>(0.34, 0.27, 0.21), height: 0.4, rough: 0.45, metal: 0.4) }
            return cityGlass(SIMD3<Float>(0.52, 0.41, 0.3), metal: 0.75, rough: 0.18)
        }
    }

    /// Sixteen storeys by twelve bays. By day no window glows; later some rooms are lit, a few side by side on a floor.
    private static func cityFacade(_ kind: Int, lit: Float, glow: CGFloat) -> SCNMaterial {
        let side = 512
        var dice = Dice(UInt64(kind) + 101)
        // Each pane's own small difference, and a few with pale blinds.
        var tone = [Float](repeating: 0, count: 192)
        for i in 0..<192 {
            tone[i] = dice.next(-0.035, 0.035)
            if dice.next(0, 1) < 0.08 { tone[i] += 0.1 }
        }
        let whites: [SIMD3<Float>] = [SIMD3<Float>(1, 0.84, 0.66), SIMD3<Float>(0.98, 0.91, 0.8), SIMD3<Float>(0.84, 0.9, 0.98), SIMD3<Float>(1, 0.78, 0.58)]
        var lamps = [SIMD3<Float>](repeating: SIMD3<Float>(0, 0, 0), count: 192)
        for floor in 0..<16 {
            let busy: Float = dice.next(0.1, 1.9)
            var bay = 0
            while bay < 12 {
                let run = 1 + Int(dice.next(0, 3.999))
                let on = dice.next(0, 1) < lit * busy
                let white = whites[Int(dice.next(0, 3.999))]
                let power: Float = dice.next(0.55, 0.95)
                for i in bay..<min(12, bay + run) where on {
                    lamps[floor * 12 + i] = white * (power * dice.next(0.85, 1.05))
                }
                bay += run
            }
        }

        var color = [UInt8](repeating: 255, count: side * side * 4)
        var shine = [UInt8](repeating: 255, count: side * side * 4)
        var coarse = [UInt8](repeating: 255, count: side * side * 4)
        var metal = [UInt8](repeating: 255, count: side * side * 4)
        var bump = [UInt8](repeating: 255, count: side * side * 4)
        var high = [Float](repeating: 0, count: side * side)
        for py in 0..<side {
            let floor = py / 32
            let y: Float = Float(py % 32) / 32
            for px in 0..<side {
                let across: Float = Float(px) * 12 / Float(side)
                let bay = min(11, Int(across))
                let spot = cityPoint(kind, across - Float(bay), y, px: px, py: py)
                let i = (py * side + px) * 4
                let pane = floor * 12 + bay
                let grain: Float = Float((px &* 73 &+ py &* 151) % 17) / 17 - 0.5
                let change: Float = spot.glass ? tone[pane] : grain * 0.03
                let c = spot.color + SIMD3<Float>(repeating: change)
                (color[i], color[i + 1], color[i + 2]) = (byte(c.x), byte(c.y), byte(c.z))
                var light = SIMD3<Float>(0, 0, 0)
                // Brighter towards the ceiling, as a lit room looks from outside.
                if spot.glass { light = lamps[pane] * Float(1.1 - 0.4 * y) }
                (shine[i], shine[i + 1], shine[i + 2]) = (byte(light.x), byte(light.y), byte(light.z))
                let r = byte(spot.rough)
                (coarse[i], coarse[i + 1], coarse[i + 2]) = (r, r, r)
                let m = byte(spot.metal)
                (metal[i], metal[i + 1], metal[i + 2]) = (m, m, m)
                high[py * side + px] = spot.height
            }
        }
        for py in 0..<side {
            let row = py * side
            let above = ((py + side - 1) % side) * side
            let below = ((py + 1) % side) * side
            for px in 0..<side {
                let dx: Float = high[row + (px + side - 1) % side] - high[row + (px + 1) % side]
                let dy: Float = high[above + px] - high[below + px]
                let n: SIMD3<Float> = simd_normalize(SIMD3<Float>(dx, dy, 0.9)) * 0.5 + SIMD3<Float>(repeating: 0.5)
                let i = (row + px) * 4
                (bump[i], bump[i + 1], bump[i + 2]) = (byte(n.x), byte(n.y), byte(n.z))
            }
        }

        let material = SCNMaterial()
        material.lightingModel = .physicallyBased
        material.diffuse.contents = image(color, side)
        material.normal.contents = image(bump, side)
        material.roughness.contents = image(coarse, side)
        material.metalness.contents = image(metal, side)
        var slots = [material.diffuse, material.normal, material.roughness, material.metalness]
        if lit > 0 {
            material.emission.contents = image(shine, side)
            material.emission.intensity = glow
            slots.append(material.emission)
        }
        for slot in slots {
            (slot.wrapS, slot.wrapT) = (.repeat, .repeat)
            slot.mipFilter = .linear
            slot.maxAnisotropy = 4
        }
        return material
    }

    /// Four flat colours in one picture, so leaves, timber, dark metal and the street share a material.
    private static func citySwatches() -> SCNMaterial {
        let colors: [SIMD3<Float>] = [SIMD3<Float>(0.24, 0.36, 0.17), SIMD3<Float>(0.55, 0.39, 0.25), SIMD3<Float>(0.2, 0.21, 0.23), SIMD3<Float>(0.33, 0.34, 0.36)]
        let material = SCNMaterial()
        material.lightingModel = .physicallyBased
        material.diffuse.contents = cityFour(colors)
        material.roughness.contents = NSNumber(value: Float(0.82))
        material.metalness.contents = NSNumber(value: Float(0))
        cityHard(material.diffuse)
        return material
    }

    /// Beacons and bulbs. Dull glass by day, their own light after.
    private static func cityLamps(on: Bool) -> SCNMaterial {
        let red: SIMD3<Float> = on ? SIMD3<Float>(1, 0.22, 0.16) : SIMD3<Float>(0.5, 0.24, 0.22)
        let warm: SIMD3<Float> = on ? SIMD3<Float>(1, 0.84, 0.56) : SIMD3<Float>(0.82, 0.81, 0.76)
        let material = SCNMaterial()
        material.lightingModel = .constant
        material.diffuse.contents = cityFour([red, warm, red, warm])
        cityHard(material.diffuse)
        return material
    }

    private static func cityFour(_ colors: [SIMD3<Float>]) -> CGImage? {
        var bytes = [UInt8](repeating: 255, count: 16)
        for (i, c) in colors.enumerated() {
            (bytes[i * 4], bytes[i * 4 + 1], bytes[i * 4 + 2]) = (byte(c.x), byte(c.y), byte(c.z))
        }
        return image(bytes, 2)
    }

    /// No blending from one swatch into the next.
    private static func cityHard(_ slot: SCNMaterialProperty) {
        slot.magnificationFilter = .nearest
        slot.minificationFilter = .nearest
        slot.mipFilter = .none
    }

    /// Pale concrete pavers of 60 cm, four by four to a picture, with narrow joints. A second picture over the whole
    /// deck mottles and stains it, so the small one does not show as tiles.
    private static func cityPavers() -> SCNMaterial {
        let side = 512, slab = 128
        var dice = Dice(3)
        let tones: [Float] = (0..<16).map { _ in dice.next(-0.022, 0.022) }
        let material = textured(side: side, across: 44 / 2.4, along: 30 / 2.4, relief: 0.45, height: { x, y in
            let a = x % slab, b = y % slab
            let edge = min(a, slab - 1 - a, b, slab - 1 - b)
            // Two points of joint and a small rounded arris.
            if edge < 1 { return 0.2 }
            if edge < 3 { return 0.65 }
            let grain: Float = noise(x, y, side: side, cells: 180, seed: 51)
            let pit: Float = noise(x, y, side: side, cells: 64, seed: 52)
            return 0.82 + 0.1 * grain + 0.06 * pit
        }, color: { x, y, h in
            if h < 0.3 { return SIMD3<Float>(0.55, 0.55, 0.545) }
            let cloud: Float = (noise(x, y, side: side, cells: 11, seed: 53) - 0.5) * 0.05
            let speck: Float = (noise(x, y, side: side, cells: 210, seed: 54) - 0.5) * 0.07
            let tone: Float = tones[(y / slab) * 4 + x / slab] + cloud + speck
            return SIMD3<Float>(0.69, 0.69, 0.685) + SIMD3<Float>(repeating: tone)
        }, rough: { x, y, _ in
            0.55 + 0.25 * noise(x, y, side: side, cells: 9, seed: 55)
        })

        let wide = 256
        // Stains: x and z as shares of the deck, then the radius in metres.
        var stains: [SIMD3<Float>] = []
        for _ in 0..<26 { stains.append(SIMD3<Float>(dice.next(0, 1), dice.next(0, 1), dice.next(0.12, 0.7))) }
        var bytes = [UInt8](repeating: 255, count: wide * wide * 4)
        for y in 0..<wide {
            for x in 0..<wide {
                var v: Float = 0.94 + 0.08 * noise(x, y, side: wide, cells: 14, seed: 56)
                let u: Float = Float(x) / Float(wide), w: Float = Float(y) / Float(wide)
                for stain in stains {
                    let dx: Float = (u - stain.x) * 44, dz: Float = (w - stain.y) * 30
                    let far: Float = (dx * dx + dz * dz).squareRoot() / stain.z
                    if far < 1 { v -= 0.07 * (1 - far * far) }
                }
                let i = (y * wide + x) * 4
                let b = byte(v)
                (bytes[i], bytes[i + 1], bytes[i + 2]) = (b, b, b)
            }
        }
        material.multiply.contents = image(bytes, wide)
        material.multiply.mipFilter = .linear
        material.normal.intensity = 0.8
        return material
    }
}
#endif
