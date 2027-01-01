#if os(iOS)
import HeronAvatar
import HeronPlaces
import SceneKit
import UIKit

extension LakeScenery {
    /// An oasis in the dunes: rippled sand underfoot, a pool with reeds and date palms behind, sandstone, and long dunes far off.
    static func desert(_ p: Palette) -> Built {
        var dice = Dice(23)
        let root = SCNNode()
        // The palette is in linear light, so a little of it keeps the sand warm without turning it orange.
        let sandTone = simd_mix(SIMD3<Float>(0.54, 0.4, 0.24), p.ground, SIMD3<Float>(repeating: 0.25))

        // The ground. It takes the characters' shadows.
        let plain = SCNPlane(width: 700, height: 440)
        plain.materials = [desertSand(desertEncoded(sandTone))]
        let floor = SCNNode(geometry: plain)
        floor.simdEulerAngles = SIMD3<Float>(-Float.pi / 2, 0, 0)
        floor.simdPosition = SIMD3<Float>(0, 0, -203)
        floor.renderingOrder = -1
        root.addChildNode(floor)

        // The pool, and the dark wet sand round it.
        let centre = SIMD3<Float>(-5.5, 0, -21)
        let wet = finish(sandTone * 0.48, rough: 0.38)
        root.addChildNode(desertDisc(centre, from: 0.98, to: 1.24, height: 0.008, wet))
        root.addChildNode(desertDisc(centre, from: 0, to: 1, height: 0.016, desertWater()))

        // Small things go in one group that is merged at the end, so they cost few draw calls.
        let clutter = SCNNode()
        let stone = desertStone(desertEncoded(simd_mix(SIMD3<Float>(0.42, 0.25, 0.14), p.near, SIMD3<Float>(repeating: 0.2))))

        // Boulders: x, z, size. None stands where it could hide a character.
        let shapes: [SCNGeometry] = [desertRock(1.3, 16, 10, stone), desertRock(4.1, 16, 10, stone), desertRock(7.7, 16, 10, stone)]
        let boulders: [SIMD3<Float>] = [
            SIMD3<Float>(-10, -14.5, 1.3), SIMD3<Float>(-11.6, -15.4, 0.7), SIMD3<Float>(8.4, -15, 1.7), SIMD3<Float>(10.2, -13.8, 0.8),
            SIMD3<Float>(7.2, -16.6, 0.5), SIMD3<Float>(-15, -27, 2.3), SIMD3<Float>(13, -31, 2.8), SIMD3<Float>(4.2, -28, 0.9),
            SIMD3<Float>(-8.6, -6, 0.5), SIMD3<Float>(9.4, -3, 0.7), SIMD3<Float>(-9.5, 3, 0.4), SIMD3<Float>(15, -22, 1.5),
            SIMD3<Float>(3.4, -19.5, 0.45)]
        for (i, one) in boulders.enumerated() {
            let node = SCNNode(geometry: shapes[i % shapes.count])
            node.simdScale = SIMD3<Float>(one.z * dice.next(0.9, 1.25), one.z * dice.next(0.65, 0.9), one.z * dice.next(0.8, 1.05))
            node.simdPosition = SIMD3<Float>(one.x, one.z * 0.22, one.y)
            node.simdEulerAngles = SIMD3<Float>(0, dice.next(0, 6.28), dice.next(-0.12, 0.12))
            clutter.addChildNode(node)
        }

        // Pebbles, low enough to lie under anyone's feet.
        let pebble = desertRock(2.6, 6, 4, stone)
        for _ in 0..<200 {
            let size = dice.next(0.012, 0.034)
            let node = SCNNode(geometry: pebble)
            node.simdScale = SIMD3<Float>(size * dice.next(0.9, 1.5), size * 0.7, size)
            node.simdPosition = SIMD3<Float>(dice.next(-8, 8), size * 0.15, dice.next(-15, 8))
            node.simdEulerAngles = SIMD3<Float>(0, dice.next(0, 6.28), 0)
            clutter.addChildNode(node)
        }

        // Reeds round the water, short on the near side so the pool still shows.
        let green = finish(SIMD3<Float>(0.09, 0.17, 0.045), rough: 0.7)
        green.isDoubleSided = true
        let straw = finish(SIMD3<Float>(0.4, 0.29, 0.11), rough: 0.85)
        straw.isDoubleSided = true
        let reeds = desertTuft(seed: 31, blades: 16, tall: 0.95, material: green)
        let dry = desertTuft(seed: 47, blades: 14, tall: 0.42, material: straw)
        for i in 0..<70 {
            let angle = (Float(i) + dice.next(-0.4, 0.4)) / 70 * 2 * Float.pi
            let out = desertShore(angle) * dice.next(1.04, 1.2)
            let front: Float = sin(angle) > 0.25 ? 0.38 : 1
            let size = dice.next(0.6, 1.25) * front
            let node = SCNNode(geometry: i % 5 == 0 ? dry : reeds)
            node.simdScale = SIMD3<Float>(repeating: size)
            node.simdPosition = centre + SIMD3<Float>(cos(angle) * out * 7, 0, sin(angle) * out * 3.6)
            node.simdEulerAngles = SIMD3<Float>(0, dice.next(0, 6.28), 0)
            clutter.addChildNode(node)
        }
        // Dry tufts further out, on both sides.
        for i in 0..<44 {
            let side: Float = i % 2 == 0 ? -1 : 1
            let node = SCNNode(geometry: dry)
            node.simdScale = SIMD3<Float>(repeating: dice.next(0.5, 1.2))
            node.simdPosition = SIMD3<Float>(side * dice.next(6.8, 24), 0, dice.next(-40, 2))
            node.simdEulerAngles = SIMD3<Float>(0, dice.next(0, 6.28), 0)
            clutter.addChildNode(node)
        }

        // Date palms: x, z, height.
        let bark = desertBark()
        let rings: [SCNGeometry] = (0..<9).map { i -> SCNGeometry in
            let r = CGFloat(0.2 - Float(i) * 0.009)
            let ring = SCNCone(topRadius: r * 1.2, bottomRadius: r * 0.94, height: 1)
            ring.radialSegmentCount = 10
            ring.materials = [bark]
            return ring
        }
        let frond = desertFrond(green)
        let oldFrond = desertFrond(straw)
        let palms: [SIMD3<Float>] = [
            SIMD3<Float>(-12.6, -18.6, 5.6), SIMD3<Float>(-9.6, -26, 6.6), SIMD3<Float>(-3.2, -27.5, 5), SIMD3<Float>(2.4, -25, 6),
            SIMD3<Float>(-14.5, -23, 4.4), SIMD3<Float>(8.8, -21, 6.2), SIMD3<Float>(11.5, -27, 5.2), SIMD3<Float>(-7, -30, 4.2)]
        for one in palms {
            let base = SIMD3<Float>(one.x, 0, one.y), tall = one.z
            let lean = SIMD3<Float>(dice.next(-1.2, 1.2), 0, dice.next(-0.6, 0.6))
            var from = base
            for i in 0..<9 {
                let t = Float(i + 1) / 9
                let to = base + lean * (t * t) + SIMD3<Float>(0, tall * t, 0)
                let run = to - from
                let node = SCNNode(geometry: rings[i])
                node.simdScale = SIMD3<Float>(1, simd_length(run) * 1.06, 1)
                node.simdPosition = (from + to) * 0.5
                let upright = simd_quatf(from: SIMD3<Float>(0, 1, 0), to: simd_normalize(run))
                node.simdOrientation = upright * simd_quatf(angle: Float(i) * 0.7, axis: SIMD3<Float>(0, 1, 0))
                clutter.addChildNode(node)
                from = to
            }
            let count = 9 + Int(dice.next(0, 3.99))
            // One or two of the lowest leaves have dried out.
            for i in 0..<(count + 2) {
                let hanging = i >= count
                let turn = Float(i) / Float(count) * 2 * Float.pi + dice.next(-0.25, 0.25)
                let tilt: Float = hanging ? dice.next(-0.9, -0.6) : (i % 3 == 0 ? dice.next(0.55, 0.85) : dice.next(-0.15, 0.35))
                let node = SCNNode(geometry: hanging ? oldFrond : frond)
                node.simdScale = SIMD3<Float>(repeating: dice.next(0.85, 1.1))
                node.simdPosition = from
                node.simdOrientation = simd_quatf(angle: turn, axis: SIMD3<Float>(0, 1, 0)) * simd_quatf(angle: tilt, axis: SIMD3<Float>(0, 0, 1))
                clutter.addChildNode(node)
            }
        }
        root.addChildNode(clutter.flattenedClone())

        // Four ranges of dunes: how far, how high, how far apart, how far to each side. All take the same wind.
        let duneSand = finish(simd_mix(sandTone, p.near, SIMD3<Float>(repeating: 0.18)), rough: 0.95)
        let ranges: [SIMD4<Float>] = [SIMD4<Float>(-54, 3.2, 21, 74), SIMD4<Float>(-100, 7, 38, 150), SIMD4<Float>(-180, 12.5, 62, 250), SIMD4<Float>(-300, 23, 92, 320)]
        for range in ranges {
            var x = -range.w
            while x <= range.w {
                let high = range.y * dice.next(0.65, 1.15)
                let dune = desertDune(high: high, long: high * dice.next(7, 9), bend: high * dice.next(1.2, 2.4), duneSand)
                dune.simdPosition = SIMD3<Float>(x + dice.next(-0.25, 0.25) * range.z, -0.02, range.x + dice.next(-0.12, 0.12) * range.z)
                // The steep side faces left, away from the light, so each crest splits light from shade.
                dune.simdEulerAngles = SIMD3<Float>(0, dice.next(1.65, 2.05), 0)
                root.addChildNode(dune)
                x += range.z * dice.next(0.8, 1.15)
            }
        }

        settle(root)
        let air = simd_mix(p.low, p.far, SIMD3<Float>(repeating: 0.35))
        // The sky picture takes screen colours, so the linear palette is encoded first. That way it meets the haze without a seam.
        return Built(node: root, sky: sky(top: desertEncoded(p.top), low: desertEncoded(p.low), air: desertEncoded(air), night: p.night, clouds: 0),
                     air: OfficeColor(rgb: air).platformColor, airFrom: 32, airTo: p.night ? 560 : 480)
    }

    // MARK: Desert shapes

    /// Points and triangles of a shape, gathered before it becomes geometry. Counter-clockwise faces the viewer.
    private struct DesertMesh {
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

        func geometry(_ material: SCNMaterial) -> SCNGeometry {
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
                let unit = length > 0 ? n / length : SIMD3<Float>(0, 1, 0)
                return SCNVector3(unit.x, unit.y, unit.z)
            }
            let shape = SCNGeometry(sources: [SCNGeometrySource(vertices: vertices), SCNGeometrySource(normals: upright), SCNGeometrySource(textureCoordinates: uvs)],
                                    elements: [SCNGeometryElement(indices: indices, primitiveType: .triangles)])
            shape.materials = [material]
            return shape
        }
    }

    /// How far out the water's edge lies in one direction, so the pool is not a perfect oval.
    private static func desertShore(_ angle: Float) -> Float {
        1 + 0.08 * sin(angle * 3 + 1) + 0.045 * sin(angle * 5)
    }

    /// A flat ring of the pool's outline, from one share of its radius to another.
    private static func desertDisc(_ centre: SIMD3<Float>, from: Float, to: Float, height: Float, _ material: SCNMaterial) -> SCNNode {
        var mesh = DesertMesh()
        mesh.sheet(64, 1, flat: 0.4) { u, v in
            let angle = u * 2 * Float.pi
            let out = desertShore(angle) * (from + (to - from) * v)
            return centre + SIMD3<Float>(cos(angle) * out * 7, height, sin(angle) * out * 3.6)
        }
        return SCNNode(geometry: mesh.geometry(material))
    }

    /// A lumpy stone about one metre in radius.
    private static func desertRock(_ seed: Float, _ cols: Int, _ rows: Int, _ material: SCNMaterial) -> SCNGeometry {
        var mesh = DesertMesh()
        mesh.sheet(cols, rows, closed: true) { u, v in
            let turn = -u * 2 * Float.pi, up = v * Float.pi
            let d = SIMD3<Float>(cos(turn) * sin(up), -cos(up), sin(-turn) * sin(up))
            // Waves over the direction, not over the sheet, so the two ends meet.
            let broad: Float = 0.24 * sin(d.x * 3.1 + seed) * sin(d.y * 2.7 + seed * 2)
            let fine: Float = 0.13 * sin(d.z * 5.3 + d.x * 4.1 + seed)
            let edge: Float = 0.06 * sin(d.y * 11 + d.z * 3 + seed)
            return d * (1 + broad + fine + edge)
        }
        return mesh.geometry(material)
    }

    /// A clump of thin blades that lean out from one root.
    private static func desertTuft(seed: UInt64, blades: Int, tall: Float, material: SCNMaterial) -> SCNGeometry {
        var dice = Dice(seed)
        var mesh = DesertMesh()
        for _ in 0..<blades {
            let turn = dice.next(0, 6.28), lean = dice.next(0.1, 0.55), high = tall * dice.next(0.55, 1.1)
            let out = SIMD3<Float>(cos(turn), 0, sin(turn))
            let across = SIMD3<Float>(-out.z, 0, out.x) * 0.018
            let root = out * dice.next(0, 0.14)
            let middle = root + out * (lean * high * 0.35) + SIMD3<Float>(0, high * 0.68, 0)
            let tip = root + out * (lean * high) + SIMD3<Float>(0, high, 0)
            mesh.triangle(root - across, root + across, middle + across * 0.6)
            mesh.triangle(root - across, middle + across * 0.6, middle - across * 0.6)
            mesh.triangle(middle - across * 0.6, middle + across * 0.6, tip)
        }
        return mesh.geometry(material)
    }

    /// Where the rib of a palm leaf is, from its stem (0) to its tip (1). It rises, then hangs.
    private static func desertRib(_ t: Float) -> SIMD3<Float> {
        SIMD3<Float>(2.7 * t, 1.25 * t - 1.75 * t * t, 0)
    }

    /// One palm leaf along +x: a rib and narrow leaflets to both sides, all real geometry.
    private static func desertFrond(_ material: SCNMaterial) -> SCNGeometry {
        var mesh = DesertMesh()
        mesh.sheet(8, 1) { u, v in
            desertRib(u) + SIMD3<Float>(0, 0, (0.5 - v) * 0.07 * (1.1 - u))
        }
        for i in 1...18 {
            let t = Float(i) / 19
            let long: Float = 0.75 * sin(t * 2.7 + 0.25)
            for side in [Float(-1), Float(1)] {
                let a = desertRib(t - 0.028), b = desertRib(t + 0.028)
                let tip = desertRib(t) + SIMD3<Float>(0.5 * long, -0.38 * long, side * 0.7 * long)
                mesh.triangle(a, b, tip)
            }
        }
        return mesh.geometry(material)
    }

    /// A crescent dune: a long gentle slope to +z, a sharp crest along x, a steep face to -z. The horns run out to nothing.
    private static func desertDune(high: Float, long: Float, bend: Float, _ material: SCNMaterial) -> SCNNode {
        func crest(_ u: Float) -> SIMD3<Float> {
            let side = u * 2 - 1
            let rise = pow(max(0, 1 - side * side), 0.9)
            let wave = 1 + 0.1 * sin(u * 11 + long)
            return SIMD3<Float>((u - 0.5) * long, high * rise * wave, bend * (0.5 - side * side))
        }
        var mesh = DesertMesh()
        // Each face is a sheet of its own, so the light does not round the crest off.
        mesh.sheet(24, 6) { u, v in
            let top = crest(u)
            let back = (1 - v) * top.y * 3.8
            let lift = top.y * (0.65 * v + 0.35 * v * v * (3 - 2 * v))
            return SIMD3<Float>(top.x, lift, top.z + back)
        }
        mesh.sheet(24, 3) { u, v in
            // v runs from the foot of the steep face up to the crest's far side, seen from -z.
            let top = crest(1 - u)
            let down = (1 - v) * top.y * 1.5
            let lift = top.y * (0.85 * v + 0.15 * v * v)
            return SIMD3<Float>(top.x, lift, top.z - down)
        }
        return SCNNode(geometry: mesh.geometry(material))
    }

    // MARK: Desert surfaces

    /// Screen colour from linear light.
    private static func desertEncoded(_ v: SIMD3<Float>) -> SIMD3<Float> {
        func one(_ c: Float) -> Float { c <= 0.0031308 ? c * 12.92 : 1.055 * pow(c, 1 / 2.4) - 0.055 }
        return SIMD3<Float>(one(v.x), one(v.y), one(v.z))
    }

    /// Firm sand, two metres to a picture: wind ripples some eight centimetres apart, grain, and broad patches on top.
    private static func desertSand(_ tone: SIMD3<Float>) -> SCNMaterial {
        let side = 512
        let material = textured(side: side, across: 350, along: 220, relief: 1.3, height: { x, y in
            let bend: Float = noise(x, y, side: side, cells: 5, seed: 3) * 1.7 + noise(x, y, side: side, cells: 17, seed: 4) * 0.4
            let phase: Float = Float(y) / Float(side) * 24 + bend
            let part = phase - phase.rounded(.down)
            // A long rise and a short drop, as the wind leaves them.
            let wave: Float = part < 0.7 ? part / 0.7 : (1 - part) / 0.3
            let strength: Float = 0.35 + 0.65 * noise(x, y, side: side, cells: 4, seed: 8)
            let grain: Float = noise(x, y, side: side, cells: 170, seed: 5)
            return 0.15 + 0.6 * wave * strength + 0.12 * grain
        }, color: { x, y, h in
            let speck: Float = (noise(x, y, side: side, cells: 240, seed: 6) - 0.5) * 0.09
            let patch: Float = (noise(x, y, side: side, cells: 7, seed: 7) - 0.5) * 0.05
            let shade: Float = 0.93 + 0.1 * h + speck + patch
            return tone * shade
        }, rough: { _, _, h in 0.96 - 0.08 * h })
        // A second, much wider picture darkens it here and there, so the small one does not show as tiles.
        let wide = 128
        var bytes = [UInt8](repeating: 255, count: wide * wide * 4)
        for y in 0..<wide {
            for x in 0..<wide {
                let i = (y * wide + x) * 4
                let v = byte(0.86 + 0.18 * noise(x, y, side: wide, cells: 6, seed: 12))
                (bytes[i], bytes[i + 1], bytes[i + 2]) = (v, v, v)
            }
        }
        material.multiply.contents = image(bytes, wide)
        material.multiply.contentsTransform = SCNMatrix4MakeScale(17, 11, 1)
        (material.multiply.wrapS, material.multiply.wrapT) = (.repeat, .repeat)
        material.multiply.mipFilter = .linear
        return material
    }

    /// Still, dark teal water with a faint stir on it.
    private static func desertWater() -> SCNMaterial {
        let side = 128
        return textured(side: side, across: 1, along: 1, relief: 0.35, height: { x, y in
            noise(x, y, side: side, cells: 9, seed: 21) * 0.7 + noise(x, y, side: side, cells: 23, seed: 22) * 0.3
        }, color: { _, _, _ in SIMD3<Float>(0.05, 0.25, 0.26) }, rough: { _, _, _ in 0.08 })
    }

    /// Sandstone: beds of slightly different colour, pitted all over.
    private static func desertStone(_ tone: SIMD3<Float>) -> SCNMaterial {
        let side = 256
        return textured(side: side, across: 3, along: 2, relief: 1.6, height: { x, y in
            let bed: Float = noise(x, y, side: side, cells: 11, seed: 31)
            let pit: Float = noise(x, y, side: side, cells: 48, seed: 32)
            return 0.6 * bed + 0.4 * pit
        }, color: { x, y, h in
            let sway: Float = noise(x, y, side: side, cells: 4, seed: 33) * 3
            let bed: Float = sin(Float(y) / Float(side) * 2 * Float.pi * 9 + sway) * 0.07
            let shade: Float = 0.82 + 0.32 * h + bed
            return tone * shade
        }, rough: { _, _, h in 0.95 - 0.12 * h })
    }

    /// Palm bark: rows of old leaf stubs.
    private static func desertBark() -> SCNMaterial {
        let side = 128
        return textured(side: side, across: 2, along: 1, relief: 1.8, height: { x, y in
            let row = y * 4 / side
            let shifted = x + (row % 2) * 8
            let across = Float(shifted % 16) / 16, down = Float(y % 32) / 32
            let stub: Float = (1 - abs(across - 0.5) * 1.4) * down
            return 0.8 * stub + 0.2 * noise(x, y, side: side, cells: 32, seed: 41)
        }, color: { _, _, h in SIMD3<Float>(0.28, 0.2, 0.13) + SIMD3<Float>(0.24, 0.19, 0.12) * h }, rough: { _, _, _ in 0.92 })
    }
}
#endif
