import CoreGraphics
import Foundation
import SceneKit
import simd

extension PlaceScenery {
    // MARK: Snowy mountains

    /// A snowfield with a trodden patch and tracks, a frozen pond with a fishing hole, a fence, birches, firs and three
    /// mountain ranges fading into the air.
    static func snow(_ p: Palette) -> Built {
        var dice = Dice(23)
        let root = SCNNode()
        let colors = snowColors(p)

        // One mesh for each surface, so hundreds of things cost only a few draws. Near and far are apart, since only
        // what is near throws shadows.
        var ground = SnowMesh(), snowNear = SnowMesh(), snowFar = SnowMesh()
        var needlesNear = SnowMesh(), needlesFar = SnowMesh(), woodNear = SnowMesh(), woodFar = SnowMesh()
        var rockNear = SnowMesh(), rockFar = SnowMesh(), birch = SnowMesh(), straw = SnowMesh()
        let small = snowBall(0), middling = snowBall(1), fine = snowBall(2)

        snowGround(into: &ground)
        snowTracks(&dice, into: &ground)
        snowLitter(&dice, ball: small, snow: &snowNear, rock: &rockNear, straw: &straw)
        snowRocks(&dice, fine: fine, coarse: middling, snowNear: &snowNear, snowFar: &snowFar, rockNear: &rockNear, rockFar: &rockFar)
        snowForest(&dice, needlesNear: &needlesNear, needlesFar: &needlesFar, snowNear: &snowNear, snowFar: &snowFar,
                   woodNear: &woodNear, woodFar: &woodFar)
        snowBirches(&dice, bark: &birch, snow: &snowNear, ball: small)
        snowFence(&dice, wood: &woodNear, snow: &snowNear, ball: middling)
        snowCabin(at: SIMD3<Float>(-4.6, 0, -40), lit: p.night || p.hour == "dusk", p: p, root: root, snow: &snowFar, wood: &woodFar, rock: &rockFar)
        let hole = snowHole(at: SIMD3<Float>(1.9, -0.035, -15), &dice, ball: middling, snow: &snowNear, wood: &woodNear)

        // Materials.
        let powder = snowPowder(colors.snow)
        let stone = snowStone(colors.stone)
        let timber = snowTimber(colors.wood)
        let leaves = snowNeedles(colors.needle)
        let bark = snowBirchBark(colors.birch)
        let dry = finish(colors.straw, rough: 0.9)
        dry.isDoubleSided = true

        // What is near throws shadows. The ground only takes them.
        var casters: [SCNNode] = []
        func add(_ mesh: SnowMesh, _ material: SCNMaterial, casts: Bool) {
            guard !mesh.points.isEmpty else { return }
            let node = mesh.node(material)
            root.addChildNode(node)
            if casts { casters.append(node) }
        }
        add(ground, powder, casts: false)
        add(snowNear, powder, casts: true)
        add(snowFar, powder, casts: false)
        add(needlesNear, leaves, casts: true)
        add(needlesFar, leaves, casts: false)
        add(woodNear, timber, casts: true)
        add(woodFar, timber, casts: false)
        add(rockNear, stone, casts: true)
        add(rockFar, stone, casts: false)
        add(birch, bark, casts: true)
        add(straw, dry, casts: false)

        root.addChildNode(snowIce(p, snow: colors.snow))
        root.addChildNode(hole)

        // Mountains. Each range stands higher than the one before, and is paler and bluer.
        let ranges: [(Float, Float, Float, Float, Float, UInt64, Float)] = [
            // z, depth, height, spacing of peaks, half width, seed, how much of the far colour
            (-105, 38, 11, 30, 160, 41, 0.08), (-215, 66, 28, 54, 215, 57, 0.3), (-345, 90, 50, 80, 285, 73, 0.52),
        ]
        for (z, depth, high, spacing, half, seed, haze) in ranges {
            let mix = SIMD3<Float>(repeating: haze)
            let bare = simd_mix(colors.stone * Float(0.75), p.far, mix)
            let white = simd_mix(colors.snow, p.far, mix * Float(0.55))
            let mesh = snowRange(z: z, depth: depth, high: high, spacing: spacing, half: half, seed: seed, snow: white, rock: bare)
            let rough = finish(SIMD3<Float>(1, 1, 1), rough: 0.86)
            rough.normal.contents = stone.normal.contents
            rough.normal.intensity = 0.8
            rough.normal.contentsTransform = PlaceScenery.scale(1 / (high * 0.5), 1 / (high * 0.5))
            (rough.normal.wrapS, rough.normal.wrapT) = (.repeat, .repeat)
            rough.normal.mipFilter = .linear
            add(mesh, rough, casts: false)
        }

        settle(root)
        for node in casters { node.castsShadow = true }

        // The palette is linear light, the sky picture and the fog are not. Both get the same colour, so far peaks melt into the sky.
        let air = simd_mix(p.low, p.far, SIMD3<Float>(repeating: 0.3))
        let picture = sky(top: shown(p.top), low: shown(p.low), air: shown(air), night: p.night, clouds: p.night ? 0 : 6)
        return Built(node: root, sky: picture, air: OfficeColor(rgb: air).platformColor, airFrom: 34, airTo: p.night ? 520 : 540)
    }

    // MARK: Colours

    /// Everything here in linear light, and everything leans to the hour's own colours.
    private struct SnowColors {
        let snow, stone, wood, needle, birch, straw: SIMD3<Float>
    }

    private static func snowColors(_ p: Palette) -> SnowColors {
        // Real snow is never pure white. The darker the hour, the more it takes the hour's ground colour.
        let lean: Float = p.night ? 0.55 : p.hour == "dusk" ? 0.3 : p.hour == "dawn" ? 0.18 : 0.08
        func hue(_ own: SIMD3<Float>, _ toward: SIMD3<Float>, _ much: Float) -> SIMD3<Float> {
            simd_mix(own, toward, SIMD3<Float>(repeating: much))
        }
        let dim: Float = p.night ? 0.55 : p.hour == "dusk" ? 0.8 : 1
        return SnowColors(snow: hue(SIMD3<Float>(0.6, 0.65, 0.73), p.ground, lean),
                          stone: hue(SIMD3<Float>(0.095, 0.092, 0.095), p.near, 0.18) * dim,
                          wood: hue(SIMD3<Float>(0.105, 0.065, 0.04), p.near, 0.1) * dim,
                          needle: hue(SIMD3<Float>(0.02, 0.058, 0.04), p.near, 0.1) * dim,
                          birch: hue(SIMD3<Float>(0.5, 0.48, 0.44), p.ground, lean),
                          straw: hue(SIMD3<Float>(0.22, 0.15, 0.06), p.near, 0.1) * dim)
    }

    // MARK: Meshes

    /// Triangles gathered by hand. Counter-clockwise faces the viewer. Every corner has a normal, a place in the
    /// picture measured in metres, and a tint that shades it.
    private struct SnowMesh {
        var points: [SCNVector3] = []
        var normals: [SCNVector3] = []
        var spots: [CGPoint] = []
        var tints: [Float] = []

        mutating func corner(_ at: SIMD3<Float>, _ out: SIMD3<Float>, _ u: Float, _ v: Float, _ tint: SIMD3<Float>) {
            points.append(SCNVector3(at))
            normals.append(SCNVector3(out))
            spots.append(CGPoint(x: CGFloat(u), y: CGFloat(v)))
            tints.append(tint.x)
            tints.append(tint.y)
            tints.append(tint.z)
        }

        /// A triangle with its own normals. The picture is laid on from whichever side the triangle faces most.
        mutating func soft(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>, _ na: SIMD3<Float>, _ nb: SIMD3<Float>, _ nc: SIMD3<Float>,
                           _ ta: SIMD3<Float> = SIMD3<Float>(1, 1, 1), _ tb: SIMD3<Float> = SIMD3<Float>(1, 1, 1), _ tc: SIMD3<Float> = SIMD3<Float>(1, 1, 1)) {
            let facing = simd_abs(simd_cross(b - a, c - a))
            let flatways = facing.y >= facing.x && facing.y >= facing.z, sideways = facing.x >= facing.z
            func spot(_ v: SIMD3<Float>) -> SIMD2<Float> {
                if flatways { return SIMD2<Float>(v.x, v.z) }
                return sideways ? SIMD2<Float>(v.z, -v.y) : SIMD2<Float>(v.x, -v.y)
            }
            let sa = spot(a), sb = spot(b), sc = spot(c)
            corner(a, na, sa.x, sa.y, ta)
            corner(b, nb, sb.x, sb.y, tb)
            corner(c, nc, sc.x, sc.y, tc)
        }

        /// A flat face.
        mutating func face(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>, _ tint: SIMD3<Float> = SIMD3<Float>(1, 1, 1)) {
            let out = simd_normalize(simd_cross(b - a, c - a))
            soft(a, b, c, out, out, out, tint, tint, tint)
        }

        mutating func quad(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>, _ d: SIMD3<Float>, _ tint: SIMD3<Float> = SIMD3<Float>(1, 1, 1)) {
            face(a, b, c, tint)
            face(a, c, d, tint)
        }

        /// A thin leaf or blade, turned so that its front looks up.
        mutating func leaf(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>, _ out: SIMD3<Float>, _ tint: SIMD3<Float> = SIMD3<Float>(1, 1, 1)) {
            if simd_cross(b - a, c - a).y < 0 { soft(a, c, b, out, out, out, tint, tint, tint) } else { soft(a, b, c, out, out, out, tint, tint, tint) }
        }

        /// A round limb from `a` to `b` that narrows from `r0` to `r1`.
        mutating func tube(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ r0: Float, _ r1: Float, sides: Int, _ tint: SIMD3<Float> = SIMD3<Float>(1, 1, 1)) {
            let long = simd_length(b - a)
            guard long > 0.001 else { return }
            let way = (b - a) / long
            let other: SIMD3<Float> = abs(way.y) > 0.9 ? SIMD3<Float>(1, 0, 0) : SIMD3<Float>(0, 1, 0)
            let s = simd_normalize(simd_cross(way, other)), t = simd_cross(way, s)
            for k in 0..<sides {
                let u0 = Float(k) / Float(sides), u1 = Float(k + 1) / Float(sides)
                let n0 = s * cos(u0 * 2 * Float.pi) + t * sin(u0 * 2 * Float.pi)
                let n1 = s * cos(u1 * 2 * Float.pi) + t * sin(u1 * 2 * Float.pi)
                let low0 = a + n0 * r0, low1 = a + n1 * r0, top0 = b + n0 * r1, top1 = b + n1 * r1
                corner(low0, n0, u0, a.y, tint)
                corner(low1, n1, u1, a.y, tint)
                corner(top1, n1, u1, a.y + long, tint)
                corner(low0, n0, u0, a.y, tint)
                corner(top1, n1, u1, a.y + long, tint)
                corner(top0, n0, u0, a.y + long, tint)
            }
        }

        func node(_ material: SCNMaterial) -> SCNNode {
            let shades = tints.withUnsafeBufferPointer { Data(buffer: $0) }
            let sources = [SCNGeometrySource(vertices: points), SCNGeometrySource(normals: normals), SCNGeometrySource(textureCoordinates: spots),
                           SCNGeometrySource(data: shades, semantic: .color, vectorCount: points.count, usesFloatComponents: true,
                                             componentsPerVector: 3, bytesPerComponent: 4, dataOffset: 0, dataStride: 12)]
            let order: [UInt32] = (0..<points.count).map { UInt32($0) }
            let faces = SCNGeometryElement(indices: order, primitiveType: .triangles)
            let shape = SCNGeometry(sources: sources, elements: [faces])
            shape.materials = [material]
            return SCNNode(geometry: shape)
        }
    }

    // MARK: Lumps

    /// A ball of radius one: its points and triangles.
    private struct SnowBall {
        var points: [SIMD3<Float>]
        var faces: [Int]
    }

    /// Twenty triangles, each cut in four as often as asked.
    private static func snowBall(_ cuts: Int) -> SnowBall {
        let t: Float = 1.618034
        var points: [SIMD3<Float>] = [
            SIMD3<Float>(-1, t, 0), SIMD3<Float>(1, t, 0), SIMD3<Float>(-1, -t, 0), SIMD3<Float>(1, -t, 0),
            SIMD3<Float>(0, -1, t), SIMD3<Float>(0, 1, t), SIMD3<Float>(0, -1, -t), SIMD3<Float>(0, 1, -t),
            SIMD3<Float>(t, 0, -1), SIMD3<Float>(t, 0, 1), SIMD3<Float>(-t, 0, -1), SIMD3<Float>(-t, 0, 1)]
        points = points.map { simd_normalize($0) }
        var faces: [Int] = [
            0, 11, 5, 0, 5, 1, 0, 1, 7, 0, 7, 10, 0, 10, 11,
            1, 5, 9, 5, 11, 4, 11, 10, 2, 10, 7, 6, 7, 1, 8,
            3, 9, 4, 3, 4, 2, 3, 2, 6, 3, 6, 8, 3, 8, 9,
            4, 9, 5, 2, 4, 11, 6, 2, 10, 8, 6, 7, 9, 8, 1]
        for _ in 0..<cuts {
            var halves: [Int: Int] = [:]
            var next: [Int] = []
            func half(_ a: Int, _ b: Int) -> Int {
                let key = min(a, b) * 10000 + max(a, b)
                if let found = halves[key] { return found }
                points.append(simd_normalize(points[a] + points[b]))
                halves[key] = points.count - 1
                return points.count - 1
            }
            for i in stride(from: 0, to: faces.count, by: 3) {
                let a = faces[i], b = faces[i + 1], c = faces[i + 2]
                let ab = half(a, b), bc = half(b, c), ca = half(c, a)
                next.append(contentsOf: [a, ab, ca, b, bc, ab])
                next.append(contentsOf: [c, ca, bc, ab, bc, ca])
            }
            faces = next
        }
        return SnowBall(points: points, faces: faces)
    }

    /// A soft heap of snow or a small pebble.
    private static func snowHeap(_ ball: SnowBall, at: SIMD3<Float>, size: SIMD3<Float>, uneven: Float, _ dice: inout Dice,
                                 _ tint: SIMD3<Float> = SIMD3<Float>(1, 1, 1), into mesh: inout SnowMesh) {
        var points: [SIMD3<Float>] = [], outs: [SIMD3<Float>] = []
        for way in ball.points {
            let swell: Float = 1 + dice.next(-uneven, uneven)
            points.append(at + way * size * swell)
            outs.append(simd_normalize(way / size))
        }
        for i in stride(from: 0, to: ball.faces.count, by: 3) {
            let a = ball.faces[i], b = ball.faces[i + 1], c = ball.faces[i + 2]
            mesh.soft(points[a], points[b], points[c], outs[a], outs[b], outs[c], tint, tint, tint)
        }
    }

    /// A broken stone with its own hard faces, and snow lying thick on its upper side.
    private static func snowRock(_ ball: SnowBall, at: SIMD3<Float>, size: SIMD3<Float>, _ dice: inout Dice, rock: inout SnowMesh, snow: inout SnowMesh) {
        let shift = dice.next(0, 40)
        var points: [SIMD3<Float>] = []
        for way in ball.points {
            let big = snowNoise(way.x * 1.6 + shift, way.y * 1.6 + way.z * 1.3, seed: 201) - 0.5
            let little = snowNoise(way.x * 4 + way.y * 2 + shift, way.z * 4, seed: 202) - 0.5
            let swell: Float = 1 + big * 0.7 + little * 0.25
            points.append(at + way * size * swell)
        }
        let thick = size.y * 0.24
        var cap: [SIMD3<Float>] = [], capOut: [SIMD3<Float>] = []
        for (i, way) in ball.points.enumerated() {
            if way.y > 0.3 {
                let heavy = thick * way.y * dice.next(0.8, 1.2)
                cap.append(points[i] + way * 0.03 + SIMD3<Float>(0, heavy, 0))
            } else {
                // The rim of the snow ends inside the stone.
                cap.append(at + (points[i] - at) * Float(0.93))
            }
            capOut.append(simd_normalize(way / size + SIMD3<Float>(0, 0.8, 0)))
        }
        for i in stride(from: 0, to: ball.faces.count, by: 3) {
            let a = ball.faces[i], b = ball.faces[i + 1], c = ball.faces[i + 2]
            let hard = simd_normalize(simd_cross(points[b] - points[a], points[c] - points[a]))
            func lean(_ k: Int) -> SIMD3<Float> { simd_normalize(hard * Float(0.75) + simd_normalize(ball.points[k] / size) * Float(0.25)) }
            // Darker where it goes into the ground.
            func shade(_ k: Int) -> SIMD3<Float> { SIMD3<Float>(repeating: ball.points[k].y < 0.05 ? 0.6 : 1) }
            rock.soft(points[a], points[b], points[c], lean(a), lean(b), lean(c), shade(a), shade(b), shade(c))
            if max(ball.points[a].y, max(ball.points[b].y, ball.points[c].y)) > 0.3 {
                snow.soft(cap[a], cap[b], cap[c], capOut[a], capOut[b], capOut[c])
            }
        }
    }

    // MARK: Ground

    /// Smooth noise at any point, one bump to a unit.
    private static func snowNoise(_ u: Float, _ v: Float, seed: UInt64) -> Float {
        noise(Int((u * 64).rounded()), Int((v * 64).rounded()), side: 65536, cells: 1024, seed: seed)
    }

    private static func snowStep(_ from: Float, _ to: Float, _ v: Float) -> Float {
        let t = min(1, max(0, (v - from) / (to - from)))
        return t * t * (3 - 2 * t)
    }

    /// 0 in the middle of the pond, 1 at its ragged edge.
    private static func snowPond(_ x: Float, _ z: Float) -> Float {
        let dx = (x - 3.8) / 6, dz = (z + 19) / 5.5
        return (dx * dx + dz * dz).squareRoot() + (snowNoise(x * 0.5, z * 0.5, seed: 207) - 0.5) * 0.3
    }

    /// Drifts and hollows. Flat where anyone stands, so no foot floats or sinks.
    private static func snowHeight(_ x: Float, _ z: Float) -> Float {
        let dx = max(0, abs(x) - 3.6)
        let dz = max(0, max(-12 - z, z - 4))
        var room = snowStep(0, 3.2, (dx * dx + dz * dz).squareRoot())
        // Far off the ground is coarse, and lies flat for the feet of the mountains.
        room *= 1 - snowStep(42, 66, -z)
        room *= 1 - snowStep(24, 40, abs(x))
        if z > 2 { room *= 0.5 }
        let broad = (snowNoise(x * 0.23, z * 0.31, seed: 203) - 0.42) * 1.1
        let ridges = (snowNoise(x * 0.55 + z * 0.25, z * 0.95, seed: 204) - 0.5) * 0.28
        let scuff = (snowNoise(x * 1.9, z * 1.9, seed: 205) - 0.82) * 0.022
        let pond = snowPond(x, z)
        let land = (broad + ridges) * room + scuff
        // The pond lies in a shallow bowl with a low lip of blown snow around it.
        let lip = 0.1 * max(0, 1 - abs(pond - 1.34) / 0.2)
        let dry = snowStep(1.04, 1.34, pond)
        return -0.14 + (land * snowStep(1.25, 1.75, pond) + lip + scuff * 0.3 + 0.14) * dry
    }

    private static func snowGround(into mesh: inout SnowMesh) {
        // Fine where the camera looks closely, coarse far away.
        var right: [Float] = []
        let across: [(Float, Float, Float)] = [(0, 4.5, 0.3), (4.5, 9, 0.6), (9, 18, 1.2), (18, 40, 3.6)]
        for (from, to, by) in across {
            var v = from
            while v < to - 0.01 {
                right.append(v)
                v += by
            }
        }
        right += [40, 62, 100, 180, 320]
        let xs: [Float] = right.dropFirst().reversed().map { -$0 } + right
        var zs: [Float] = [34, 18, 11]
        let along: [(Float, Float, Float)] = [(8, -8, 0.32), (-8, -25, 0.62), (-25, -44, 1.5), (-44, -68, 4)]
        for (from, to, by) in along {
            var v = from
            while v > to + 0.01 {
                zs.append(v)
                v -= by
            }
        }
        zs += [-68, -90, -130, -200, -300, -450]

        var points: [SIMD3<Float>] = [], outs: [SIMD3<Float>] = [], shades: [SIMD3<Float>] = []
        for z in zs {
            for x in xs {
                let y = snowHeight(x, z), e: Float = 0.2
                points.append(SIMD3<Float>(x, y, z))
                outs.append(simd_normalize(SIMD3<Float>(snowHeight(x - e, z) - snowHeight(x + e, z), 2 * e, snowHeight(x, z - e) - snowHeight(x, z + e))))
                // Hollows are bluer, crests brighter, and broad patches differ so the picture never shows its repeat.
                let high = snowStep(-0.18, 0.22, y)
                var shade = simd_mix(SIMD3<Float>(0.82, 0.87, 0.97), SIMD3<Float>(1, 1, 1), SIMD3<Float>(repeating: high))
                shade *= 0.92 + snowNoise(x * 0.42, z * 0.42, seed: 206) * 0.08
                // The trodden patch.
                let near = 1 - snowStep(1.1, 2.6, (x * x + z * z).squareRoot() + (snowNoise(x * 1.4, z * 1.4, seed: 208) - 0.5) * 1.4)
                shade *= simd_mix(SIMD3<Float>(1, 1, 1), SIMD3<Float>(0.9, 0.915, 0.95), SIMD3<Float>(repeating: near))
                shades.append(shade)
            }
        }
        let wide = xs.count
        for j in 0..<(zs.count - 1) {
            for i in 0..<(wide - 1) {
                // Rows run from the camera into the distance.
                let a = j * wide + i, b = a + 1, d = a + wide, c = d + 1
                mesh.soft(points[a], points[b], points[c], outs[a], outs[b], outs[c], shades[a], shades[b], shades[c])
                mesh.soft(points[a], points[c], points[d], outs[a], outs[c], outs[d], shades[a], shades[c], shades[d])
            }
        }
    }

    // MARK: Footprints

    /// A pressed print: a bluish floor inside a little pushed-up rim.
    private static func snowPrint(_ x: Float, _ z: Float, long: Float, wide: Float, turn: Float, into mesh: inout SnowMesh) {
        let base = snowHeight(x, z), around = 8
        let ahead = SIMD3<Float>(sin(turn), 0, cos(turn)), side = SIMD3<Float>(cos(turn), 0, -sin(turn))
        let middle = SIMD3<Float>(x, base + 0.006, z), up = SIMD3<Float>(0, 1, 0)
        let deep = SIMD3<Float>(0.76, 0.83, 0.94), wall = SIMD3<Float>(0.86, 0.9, 0.97), white = SIMD3<Float>(1, 1, 1)
        for k in 0..<around {
            let a = Float(k) / Float(around) * 2 * Float.pi, b = Float(k + 1) / Float(around) * 2 * Float.pi
            let wa = ahead * (cos(a) * long) + side * (sin(a) * wide), wb = ahead * (cos(b) * long) + side * (sin(b) * wide)
            let na = simd_normalize(wa), nb = simd_normalize(wb)
            let ia = middle + wa * Float(0.65), ib = middle + wb * Float(0.65)
            let ra = SIMD3<Float>(x, base + 0.013, z) + wa, rb = SIMD3<Float>(x, base + 0.013, z) + wb
            let oa = SIMD3<Float>(x, base - 0.004, z) + wa * Float(1.45), ob = SIMD3<Float>(x, base - 0.004, z) + wb * Float(1.45)
            mesh.soft(middle, ia, ib, up, up, up, deep, deep, deep)
            let ina = simd_normalize(up - na * Float(0.9)), inb = simd_normalize(up - nb * Float(0.9))
            mesh.soft(ia, ra, rb, ina, ina, inb, deep, wall, wall)
            mesh.soft(ia, rb, ib, ina, inb, inb, deep, wall, deep)
            let outa = simd_normalize(up + na * Float(0.55)), outb = simd_normalize(up + nb * Float(0.55))
            mesh.soft(ra, oa, ob, outa, outa, outb, white, white, white)
            mesh.soft(ra, ob, rb, outa, outb, outb, white, white, white)
        }
    }

    /// Where people walked, a hare passed, and everyone stood about.
    private static func snowTracks(_ dice: inout Dice, into mesh: inout SnowMesh) {
        // Trodden about where they stand, but not right under their feet.
        for _ in 0..<34 {
            let a = dice.next(0, 6.28), r = dice.next(0.8, 2.3)
            snowPrint(cos(a) * r, sin(a) * r * 0.8, long: dice.next(0.11, 0.15), wide: dice.next(0.065, 0.085), turn: dice.next(0, 6.28), into: &mesh)
        }
        // A walk from the patch to the fishing hole.
        let path: [SIMD2<Float>] = [SIMD2(-0.5, -1.5), SIMD2(-0.15, -5.5), SIMD2(0.1, -8), SIMD2(1.6, -10.5), SIMD2(1.7, -12.6)]
        var left = true
        for i in 0..<(path.count - 1) {
            let from = path[i], to = path[i + 1], way = to - from
            let steps = max(1, Int(simd_length(way) / 0.42))
            let ahead = simd_normalize(way)
            for s in 0..<steps {
                let at = from + way * (Float(s) / Float(steps))
                let off: Float = left ? 0.11 : -0.11
                snowPrint(at.x - ahead.y * off, at.y + ahead.x * off, long: 0.13, wide: 0.075, turn: atan2(ahead.x, ahead.y), into: &mesh)
                left.toggle()
            }
        }
        // A hare's hops off to one side.
        for i in 0..<9 {
            let f = Float(i)
            let x: Float = -1.9 - f * 0.22, z: Float = 1.3 - f * 0.62
            snowPrint(x - 0.07, z, long: 0.07, wide: 0.035, turn: 3.4, into: &mesh)
            snowPrint(x + 0.07, z - 0.02, long: 0.07, wide: 0.035, turn: 3.4, into: &mesh)
        }
    }

    /// Small things: kicked-up crumbs, pebbles showing through, and tufts of dry grass.
    private static func snowLitter(_ dice: inout Dice, ball: SnowBall, snow: inout SnowMesh, rock: inout SnowMesh, straw: inout SnowMesh) {
        for _ in 0..<46 {
            let a = dice.next(0, 6.28), r = dice.next(0.9, 2.9)
            let x = cos(a) * r, z = sin(a) * r * 0.85, s = dice.next(0.018, 0.05)
            snowHeap(ball, at: SIMD3<Float>(x, snowHeight(x, z), z), size: SIMD3<Float>(s, s * 0.7, s), uneven: 0.35, &dice, into: &snow)
        }
        for _ in 0..<16 {
            let x = dice.next(-3.4, 3.4), z = dice.next(-7, 3)
            if x * x + z * z < 1.6 { continue }
            let s = dice.next(0.03, 0.075)
            snowHeap(ball, at: SIMD3<Float>(x, snowHeight(x, z) + s * 0.15, z), size: SIMD3<Float>(s, s * 0.55, s * 0.8), uneven: 0.3, &dice, into: &rock)
        }
        let tufts: [SIMD2<Float>] = [
            SIMD2(-2.7, 0.9), SIMD2(2.9, 0.4), SIMD2(-3.2, -1.9), SIMD2(3.4, -2.6), SIMD2(-3.7, -5), SIMD2(4, -6.8), SIMD2(-3.6, -8.4),
            SIMD2(3.9, -0.9), SIMD2(-4.4, -2.9), SIMD2(5, -10), SIMD2(-5.4, -10.5), SIMD2(-1.9, -13.4), SIMD2(-2.9, -17.5), SIMD2(-2.5, -21),
            SIMD2(10.4, -16), SIMD2(-6.2, -6), SIMD2(5.9, -3.8), SIMD2(-4.9, -18),
        ]
        for spot in tufts {
            let root = SIMD3<Float>(spot.x, snowHeight(spot.x, spot.y) - 0.02, spot.y)
            for _ in 0..<11 {
                let a = dice.next(0, 6.28), lean = dice.next(0.03, 0.2), tall = dice.next(0.12, 0.34)
                let foot = root + SIMD3<Float>(dice.next(-0.07, 0.07), 0, dice.next(-0.07, 0.07))
                let across = SIMD3<Float>(-sin(a), 0, cos(a)) * Float(0.009)
                let tip = foot + SIMD3<Float>(cos(a) * lean, tall, sin(a) * lean)
                straw.leaf(foot - across, foot + across, tip, SIMD3<Float>(0, 1, 0))
            }
        }
    }

    // MARK: Rocks

    private static func snowRocks(_ dice: inout Dice, fine: SnowBall, coarse: SnowBall, snowNear: inout SnowMesh, snowFar: inout SnowMesh,
                                  rockNear: inout SnowMesh, rockFar: inout SnowMesh) {
        // x, z, width, height.
        let near: [SIMD4<Float>] = [SIMD4(-3.75, -1.1, 0.42, 0.3), SIMD4(4.1, -3.9, 0.55, 0.42), SIMD4(-4.2, -7.2, 0.7, 0.55),
                                    SIMD4(5.2, -8.4, 0.9, 0.7), SIMD4(-3.6, -15.2, 0.65, 0.5), SIMD4(-1.9, -23.4, 1, 0.75),
                                    SIMD4(10.2, -14.8, 1.1, 0.85), SIMD4(4.4, -25.6, 0.9, 0.6)]
        for r in near {
            let y = snowHeight(r.x, r.y) + r.w * 0.2
            snowRock(fine, at: SIMD3<Float>(r.x, y, r.y), size: SIMD3<Float>(r.z, r.w, r.z * 0.8), &dice, rock: &rockNear, snow: &snowNear)
            // A smaller piece that broke off beside it.
            let x = r.x + r.z * 1.1, z = r.y + r.z * 0.5, s = r.z * 0.35
            snowRock(coarse, at: SIMD3<Float>(x, snowHeight(x, z) + s * 0.15, z), size: SIMD3<Float>(s, s * 0.8, s), &dice, rock: &rockNear, snow: &snowNear)
        }
        let far: [SIMD2<Float>] = [SIMD2(-8, -34), SIMD2(6.8, -31), SIMD2(11, -29), SIMD2(-15, -30), SIMD2(2.6, -38), SIMD2(16, -36), SIMD2(-22, -33)]
        for spot in far {
            let wide = dice.next(0.8, 1.8), tall = dice.next(0.6, 1.3)
            let at = SIMD3<Float>(spot.x, snowHeight(spot.x, spot.y) + tall * 0.2, spot.y)
            snowRock(coarse, at: at, size: SIMD3<Float>(wide, tall, wide * 0.8), &dice, rock: &rockFar, snow: &snowFar)
        }
    }

    // MARK: Firs

    /// Big ones framing the sides, then loose clumps, with a gap in the middle to look through to the mountains.
    private static func snowForest(_ dice: inout Dice, needlesNear: inout SnowMesh, needlesFar: inout SnowMesh, snowNear: inout SnowMesh,
                                   snowFar: inout SnowMesh, woodNear: inout SnowMesh, woodFar: inout SnowMesh) {
        // x, z, height.
        let near: [SIMD3<Float>] = [SIMD3(-6.2, -15.5, 4.6), SIMD3(8.4, -12.5, 4.2), SIMD3(-7.6, -6.5, 3.4), SIMD3(7.2, -5.2, 2.9),
                                    SIMD3(-5.8, -23, 5.4), SIMD3(6.4, -27.5, 5.2), SIMD3(-4.6, -31, 3.6), SIMD3(-10.5, -19, 4.4)]
        for f in near {
            let at = SIMD3<Float>(f.x, snowHeight(f.x, f.y) - 0.08, f.y)
            snowFir(at: at, tall: f.z, whorls: 13, boughs: 6, fine: true, &dice, needles: &needlesNear, snow: &snowNear, wood: &woodNear)
        }
        // x, z, how many, how far they spread.
        let middle: [(Float, Float, Int, Float)] = [(-8, -33, 4, 2.4), (8.5, -34, 5, 2.6), (-15, -36, 4, 3.5), (17, -28, 4, 3), (-22, -20, 3, 3), (21, -16, 3, 3)]
        for (x, z, count, spread) in middle {
            for _ in 0..<count {
                let px = x + dice.next(-spread, spread), pz = z + dice.next(-spread, spread) * 0.6
                let at = SIMD3<Float>(px, snowHeight(px, pz) - 0.1, pz)
                snowFir(at: at, tall: dice.next(2.8, 6), whorls: 9, boughs: 5, fine: false, &dice, needles: &needlesFar, snow: &snowFar, wood: &woodFar)
            }
        }
        let far: [(Float, Float, Int, Float)] = [(-2.5, -50, 4, 3), (13, -47, 5, 4), (-24, -46, 5, 5), (26, -52, 5, 5),
                                                 (-13, -60, 6, 6), (7, -65, 7, 6), (-38, -36, 3, 5), (38, -37, 3, 5)]
        for (x, z, count, spread) in far {
            for _ in 0..<count {
                let at = SIMD3<Float>(x + dice.next(-spread, spread), -0.1, z + dice.next(-spread, spread) * 0.6)
                snowFir(at: at, tall: dice.next(2.8, 6.4), whorls: 6, boughs: 5, fine: false, &dice, needles: &needlesFar, snow: &snowFar, wood: &woodFar)
            }
        }
    }

    /// A fir: a trunk, and whorls of drooping boughs with ragged edges, each with snow lying along its top.
    private static func snowFir(at: SIMD3<Float>, tall: Float, whorls: Int, boughs: Int, fine: Bool, _ dice: inout Dice,
                                needles: inout SnowMesh, snow: inout SnowMesh, wood: inout SnowMesh) {
        let leanX = dice.next(-0.04, 0.04), leanZ = dice.next(-0.03, 0.03)
        let wide = tall * dice.next(0.22, 0.29), foot = tall * 0.1
        let up = SIMD3<Float>(0, 1, 0)
        func stem(_ h: Float) -> SIMD3<Float> { at + SIMD3<Float>(leanX * h, h, leanZ * h) }
        wood.tube(stem(0), stem(tall * 0.55), tall * 0.032, tall * 0.014, sides: 6)
        // A dark heart, so no one sees through the middle.
        for k in 0..<7 {
            let a = Float(k) / 7 * 2 * Float.pi, b = Float(k + 1) / 7 * 2 * Float.pi, r = wide * 0.34
            let low = stem(tall * 0.2)
            let shade = SIMD3<Float>(0.45, 0.5, 0.5)
            needles.leaf(low + SIMD3<Float>(cos(a) * r, 0, sin(a) * r), low + SIMD3<Float>(cos(b) * r, 0, sin(b) * r), stem(tall * 0.92),
                         simd_normalize(SIMD3<Float>(cos(a), 0.5, sin(a))), shade)
        }
        let step = (tall - foot) / Float(whorls)
        for tier in 0..<whorls {
            let f = Float(tier) / Float(whorls)
            let height = foot + (tall - foot) * f + step * 0.7
            let reach = wide * (1 - f * 0.88)
            let twist = Float(tier) * 2.4 + dice.next(0, 1)
            // Lower boughs sit in the shade of those above.
            let tone = SIMD3<Float>(repeating: 0.7 + f * 0.45)
            for k in 0..<boughs {
                let a = twist + (Float(k) + dice.next(-0.25, 0.25)) / Float(boughs) * 2 * Float.pi
                let way = SIMD3<Float>(cos(a), 0, sin(a)), side = SIMD3<Float>(-sin(a), 0, cos(a))
                let long = reach * dice.next(0.8, 1.15) + 0.06
                let half = long * (boughs > 5 ? 0.36 : 0.46)
                let droop = dice.next(0.85, 1.15) * (1.25 - f * 0.6)
                let root = stem(height + dice.next(-0.3, 0.3) * step)
                func along(_ s: Float, _ down: Float) -> SIMD3<Float> { root + way * (long * s) - up * (long * down * droop) }
                let one = along(0.42, 0.13), two = along(0.74, 0.28), tip = along(1.03, 0.27)
                let normal = simd_normalize(way * Float(0.55) + up * Float(0.8))
                let lift = up * (long * 0.06 + 0.012)
                for hand: Float in [-1, 1] {
                    let s = side * hand
                    let wing = one + s * half - up * (half * 0.35)
                    if fine {
                        let between: SIMD3<Float> = (one + two) * Float(0.5)
                        let notch: SIMD3<Float> = between + s * (half * Float(0.34)) - up * (half * Float(0.15))
                        let outer: SIMD3<Float> = two + s * (half * Float(0.72)) - up * (half * Float(0.32))
                        needles.leaf(root, one, wing, normal, tone)
                        needles.leaf(one, notch, wing, normal, tone)
                        needles.leaf(one, two, notch, normal, tone)
                        needles.leaf(notch, two, outer, normal, tone)
                        needles.leaf(two, tip, outer, normal, tone)
                        let heap = one + s * (half * 0.6) - up * (half * 0.14) + lift * Float(0.4)
                        let end = (one + two * Float(2)) / 3 + lift
                        snow.leaf(root + lift, one + lift * Float(1.5), heap, simd_normalize(up + s * Float(0.4)))
                        snow.leaf(one + lift * Float(1.5), end, heap, simd_normalize(up + way * Float(0.35) + s * Float(0.3)))
                    } else {
                        needles.leaf(root, two, wing, normal, tone)
                        needles.leaf(two, tip, wing, normal, tone)
                        let heap = one + s * (half * 0.58) + lift * Float(0.7)
                        snow.leaf(root + lift, (one + two) * Float(0.5) + lift * Float(1.4), heap, simd_normalize(up + s * Float(0.35) + way * Float(0.2)))
                    }
                }
            }
        }
        // The leading shoot.
        needles.tube(stem(tall * 0.9), stem(tall * 1.04), tall * 0.018, 0.003, sides: 5)
    }

    // MARK: Birches and fence

    /// Bare birches, whose pale thin trunks give the eye a measure.
    private static func snowBirches(_ dice: inout Dice, bark: inout SnowMesh, snow: inout SnowMesh, ball: SnowBall) {
        // x, z, height.
        let spots: [SIMD3<Float>] = [SIMD3(-4.5, -18.5, 4.2), SIMD3(-3.7, -19.6, 3.4), SIMD3(6.6, -10.6, 3.8), SIMD3(-3.1, -27, 4.6), SIMD3(-6.4, -3.4, 3.2)]
        let up = SIMD3<Float>(0, 1, 0), dark = SIMD3<Float>(0.28, 0.24, 0.22)
        for spot in spots {
            var at = SIMD3<Float>(spot.x, snowHeight(spot.x, spot.y) - 0.05, spot.y)
            let tall = spot.z, thick = tall * 0.022
            snowHeap(ball, at: at + SIMD3<Float>(0, 0.04, 0), size: SIMD3<Float>(0.28, 0.09, 0.28), uneven: 0.2, &dice, into: &snow)
            for i in 0..<6 {
                let next = at + SIMD3<Float>(dice.next(-0.08, 0.08), tall / 6, dice.next(-0.06, 0.06))
                let r = thick * (1 - Float(i) * 0.14), thinner = thick * (1 - Float(i + 1) * 0.14)
                bark.tube(at, next, r, thinner, sides: 7)
                if i > 0 {
                    for _ in 0..<3 {
                        let a = dice.next(0, 6.28), long = tall * dice.next(0.12, 0.26) * (1 - Float(i) * 0.09)
                        let from = at + (next - at) * dice.next(0, 1)
                        let bend = from + SIMD3<Float>(cos(a) * long * 0.55, long * 0.5, sin(a) * long * 0.55)
                        let end = bend + SIMD3<Float>(cos(a) * long * 0.25, long * 0.55, sin(a) * long * 0.25)
                        bark.tube(from, bend, r * 0.38, r * 0.2, sides: 4, dark * Float(2))
                        bark.tube(bend, end, r * 0.2, 0.004, sides: 3, dark)
                        let off = bend + SIMD3<Float>(cos(a + 1.2), 0.7, sin(a + 1.2)) * (long * 0.35)
                        bark.tube(bend, off, r * 0.12, 0.003, sides: 3, dark)
                    }
                }
                at = next
            }
            bark.tube(at, at + up * (tall * 0.12), thick * 0.16, 0.004, sides: 4, dark)
        }
    }

    /// An old fence that runs off into the distance, each post with its cap of snow.
    private static func snowFence(_ dice: inout Dice, wood: inout SnowMesh, snow: inout SnowMesh, ball: SnowBall) {
        let path: [SIMD2<Float>] = [SIMD2(-4.7, 0.2), SIMD2(-5, -2.3), SIMD2(-4.9, -4.8), SIMD2(-4.6, -7.4), SIMD2(-4.8, -10),
                                    SIMD2(-4.9, -12.6), SIMD2(-4.4, -15), SIMD2(-3.6, -17.2), SIMD2(-2.9, -19.6), SIMD2(-2.6, -22.4)]
        var tops: [SIMD3<Float>] = []
        for spot in path {
            let foot = SIMD3<Float>(spot.x, snowHeight(spot.x, spot.y) - 0.1, spot.y)
            let top = foot + SIMD3<Float>(dice.next(-0.07, 0.07), dice.next(0.85, 1.02), dice.next(-0.05, 0.05))
            wood.tube(foot, top, 0.065, 0.055, sides: 7)
            snowHeap(ball, at: top + SIMD3<Float>(0, 0.025, 0), size: SIMD3<Float>(0.082, 0.055, 0.082), uneven: 0.15, &dice, into: &snow)
            // Snow drifted against the foot.
            snowHeap(ball, at: foot + SIMD3<Float>(0, 0.08, 0), size: SIMD3<Float>(0.2, 0.07, 0.24), uneven: 0.2, &dice, into: &snow)
            tops.append(top)
        }
        for i in 0..<(tops.count - 1) {
            for drop: Float in [0.14, 0.46] {
                let from = tops[i] - SIMD3<Float>(0, drop, 0), to = tops[i + 1] - SIMD3<Float>(0, drop, 0)
                let sag = (from + to) * Float(0.5) - SIMD3<Float>(0, dice.next(0.02, 0.09), 0)
                wood.tube(from, sag, 0.028, 0.025, sides: 5)
                wood.tube(sag, to, 0.025, 0.028, sides: 5)
                // A ridge of snow along the upper rail.
                if drop < 0.2 {
                    let lift = SIMD3<Float>(0, 0.032, 0)
                    snow.tube(from + lift, sag + lift, 0.022, 0.03, sides: 5)
                    snow.tube(sag + lift, to + lift, 0.03, 0.022, sides: 5)
                }
            }
        }
    }

    // MARK: Mountains

    /// One range: peaks along a ridge, spurs and gullies running down towards the viewer, bare rock on the steep faces
    /// and snow fields between. `z` is where the ridge stands, `depth` how far its foot comes forward.
    private static func snowRange(z: Float, depth: Float, high: Float, spacing: Float, half: Float, seed: UInt64,
                                  snow: SIMD3<Float>, rock: SIMD3<Float>) -> SnowMesh {
        var dice = Dice(seed)
        var peaks: [SIMD3<Float>] = []
        var x = -half
        while x < half {
            // Where it is, how tall, how wide.
            peaks.append(SIMD3<Float>(x, high * dice.next(0.55, 1), spacing * dice.next(0.7, 1.3)))
            x += spacing * dice.next(0.55, 1.05)
        }

        func ridge(_ x: Float) -> Float {
            var top = high * 0.24
            for peak in peaks {
                let part = max(0, 1 - abs(x - peak.x) / peak.z)
                top = max(top, peak.y * pow(part, 1.2))
            }
            let crags = (snowNoise(x / (spacing * 0.22), 0.5, seed: seed) - 0.5) * high * 0.22
            let teeth = (snowNoise(x / (spacing * 0.07), 7.5, seed: seed) - 0.5) * high * 0.09
            return top + crags + teeth
        }

        let columns = 96, rows = 18
        let step = 2 * half / Float(columns)
        var points: [SIMD3<Float>] = []
        for j in 0...rows {
            let t = Float(j) / Float(rows)
            let flank = sin(t * Float.pi)
            for i in 0...columns {
                let px = -half + Float(i) * step + dice.next(-0.25, 0.25) * step
                let spur = 1 - abs(2 * snowNoise(px / (spacing * 0.22) + t * 1.7, t * 2.2, seed: seed &+ 1) - 1)
                let gully = 1 - abs(2 * snowNoise(px / (spacing * 0.085) - t * 2.4, t * 5, seed: seed &+ 3) - 1)
                var y = ridge(px) * pow(t, 1.3) - 0.8
                y += (spur - 0.6) * high * 0.28 * flank + (gully - 0.5) * high * 0.08 * flank
                if j > 0 { y += dice.next(-0.012, 0.012) * high }
                let pz = z + depth * (1 - t) + (spur - 0.5) * depth * 0.22 * flank
                points.append(SIMD3<Float>(px, y, pz))
            }
        }

        let wide = columns + 1
        var outs = [SIMD3<Float>](repeating: SIMD3<Float>(0, 0, 0), count: points.count)
        var corners: [Int] = []
        for j in 0..<rows {
            for i in 0..<columns {
                let a = j * wide + i
                let b = a + 1, c = a + wide + 1, d = a + wide
                corners += [a, b, c, a, c, d]
            }
        }
        for k in stride(from: 0, to: corners.count, by: 3) {
            let a = corners[k], b = corners[k + 1], c = corners[k + 2]
            let out = simd_cross(points[b] - points[a], points[c] - points[a])
            outs[a] += out
            outs[b] += out
            outs[c] += out
        }
        var shades: [SIMD3<Float>] = []
        for i in 0..<points.count {
            outs[i] = simd_normalize(outs[i])
            let at = points[i], out = outs[i]
            let patch = snowNoise(at.x / (high * 0.2), at.y / (high * 0.09), seed: seed &+ 2) - 0.5
            let streak = snowNoise(at.x / (high * 0.07), at.y / (high * 0.3), seed: seed &+ 4) - 0.5
            // Snow holds where it is not too steep, more of it higher up, and drifts over the foot.
            var white = snowStep(0.42, 0.58, out.y + patch * 0.45 + streak * 0.5 + (at.y / high - 0.5) * 0.25)
            white = max(white, 1 - snowStep(0.07, 0.17, at.y / high + patch * 0.12))
            let band = 0.75 + snowNoise(at.x / (high * 0.6), at.y / (high * 0.05), seed: seed &+ 5) * 0.5
            shades.append(simd_mix(rock * band, snow, SIMD3<Float>(repeating: white)))
        }

        var mesh = SnowMesh()
        for k in stride(from: 0, to: corners.count, by: 3) {
            let a = corners[k], b = corners[k + 1], c = corners[k + 2]
            // Partly the face's own normal, so the crags stay sharp.
            let hard = simd_normalize(simd_cross(points[b] - points[a], points[c] - points[a]))
            func lean(_ i: Int) -> SIMD3<Float> { simd_normalize(hard + outs[i]) }
            mesh.soft(points[a], points[b], points[c], lean(a), lean(b), lean(c), shades[a], shades[b], shades[c])
        }
        return mesh
    }

    // MARK: Cabin and fishing hole

    /// A log hut under a thick roof of snow. Its window is warm when the light fails.
    private static func snowCabin(at: SIMD3<Float>, lit: Bool, p: Palette, root: SCNNode, snow: inout SnowMesh, wood: inout SnowMesh, rock: inout SnowMesh) {
        func spot(_ x: Float, _ y: Float, _ z: Float) -> SIMD3<Float> { at + SIMD3<Float>(x, y, z) }
        // Walls of round logs that cross at the corners.
        for i in 0..<7 {
            let y: Float = 0.11 + Float(i) * 0.22
            let tone = SIMD3<Float>(repeating: i % 2 == 0 ? 1.1 : 0.85)
            for z: Float in [-1, 1] { wood.tube(spot(-1.48, y, z), spot(1.48, y, z), 0.12, 0.12, sides: 8, tone) }
            for x: Float in [-1.3, 1.3] { wood.tube(spot(x, y + 0.08, -1.18), spot(x, y + 0.08, 1.18), 0.12, 0.12, sides: 8, tone) }
        }
        let eave: Float = 1.52, ridge: Float = 2.55, side: Float = 1.7, end: Float = 1.3
        for z: Float in [-0.98, 0.98] {
            wood.face(spot(-1.3, 1.55, z), spot(1.3, 1.55, z), spot(0, ridge - 0.1, z), SIMD3<Float>(repeating: 0.75))
        }
        for hand: Float in [-1, 1] {
            let low = spot(hand * side, eave, end), lowBack = spot(hand * side, eave, -end)
            let top = spot(0, ridge, end), topBack = spot(0, ridge, -end)
            let thick = SIMD3<Float>(0, 0.24, 0)
            if hand > 0 {
                wood.quad(low, lowBack, topBack, top, SIMD3<Float>(repeating: 0.7))
                snow.quad(low + thick, lowBack + thick, topBack + thick, top + thick)
                snow.quad(low, low + thick, top + thick, top)
                snow.quad(low, lowBack, lowBack + thick, low + thick)
            } else {
                wood.quad(lowBack, low, top, topBack, SIMD3<Float>(repeating: 0.7))
                snow.quad(lowBack + thick, low + thick, top + thick, topBack + thick)
                snow.quad(low + thick, low, top, top + thick)
                snow.quad(lowBack, low, low + thick, lowBack + thick)
            }
            // A rounded lip of snow along the eave, and icicles under it.
            snow.tube(low + thick * Float(0.5), lowBack + thick * Float(0.5), 0.14, 0.14, sides: 7)
            for i in 0..<9 {
                let z = end - Float(i) * 0.29 - 0.05
                let from = spot(hand * side, eave, z)
                let long: Float = 0.08 + Float((i * 7) % 5) * 0.045
                snow.tube(from, from - SIMD3<Float>(0, long, 0), 0.025, 0.002, sides: 4, SIMD3<Float>(0.8, 0.9, 1))
            }
        }
        snow.tube(spot(0, ridge + 0.2, end), spot(0, ridge + 0.2, -end), 0.16, 0.16, sides: 8)
        // A stone chimney with its own cap.
        let chimney = spot(-0.75, 2.4, -0.3)
        rock.tube(chimney - SIMD3<Float>(0, 0.4, 0), chimney + SIMD3<Float>(0, 0.55, 0), 0.22, 0.2, sides: 6)
        snow.tube(chimney + SIMD3<Float>(0, 0.55, 0), chimney + SIMD3<Float>(0, 0.66, 0), 0.25, 0.08, sides: 8)
        // The door and the window, in their frames.
        let planks = finish(simd_mix(SIMD3<Float>(0.06, 0.035, 0.022), p.near, SIMD3<Float>(repeating: 0.1)), rough: 0.9)
        root.addChildNode(box(0.6, 1.15, 0.08, planks, at: spot(-0.55, 0.58, 1.11)))
        let pane = finish(simd_mix(SIMD3<Float>(0.03, 0.05, 0.08), p.top, SIMD3<Float>(repeating: 0.15)), rough: 0.12)
        if lit { pane.emission.contents = platformSRGB(1, 0.72, 0.38) }
        root.addChildNode(box(0.56, 0.5, 0.04, pane, at: spot(0.55, 0.9, 1.14)))
        // Width, height, and where across and up.
        let frame: [SIMD4<Float>] = [SIMD4(0.68, 0.07, 0.55, 1.18), SIMD4(0.68, 0.07, 0.55, 0.62), SIMD4(0.07, 0.62, 0.24, 0.9),
                                     SIMD4(0.07, 0.62, 0.86, 0.9), SIMD4(0.04, 0.5, 0.55, 0.9), SIMD4(0.56, 0.04, 0.55, 0.9)]
        for bar in frame {
            root.addChildNode(box(bar.x, bar.y, 0.07, planks, at: spot(bar.z, bar.w, 1.17)))
        }
        snow.tube(spot(0.2, 0.67, 1.2), spot(0.9, 0.67, 1.2), 0.045, 0.045, sides: 6)
    }

    /// A round hole of dark water in the ice with a lip of shovelled snow, and a short rod propped beside it.
    /// Returns the water.
    private static func snowHole(at: SIMD3<Float>, _ dice: inout Dice, ball: SnowBall, snow: inout SnowMesh, wood: inout SnowMesh) -> SCNNode {
        var water = SnowMesh()
        let up = SIMD3<Float>(0, 1, 0), middle = at + SIMD3<Float>(0, 0.012, 0)
        for k in 0..<18 {
            let a = Float(k) / 18 * 2 * Float.pi, b = Float(k + 1) / 18 * 2 * Float.pi
            water.soft(middle, middle + SIMD3<Float>(cos(b), 0, sin(b)) * Float(0.52), middle + SIMD3<Float>(cos(a), 0, sin(a)) * Float(0.52), up, up, up)
        }
        for k in 0..<17 {
            let a = Float(k) / 17 * 2 * Float.pi
            let spot = at + SIMD3<Float>(cos(a), 0, sin(a)) * Float(0.64)
            let size = SIMD3<Float>(dice.next(0.13, 0.24), dice.next(0.05, 0.13), dice.next(0.12, 0.2))
            snowHeap(ball, at: spot, size: size, uneven: 0.25, &dice, into: &snow)
        }
        wood.tube(at + SIMD3<Float>(1, 0.02, 0.1), at + SIMD3<Float>(0.3, 0.8, 0.1), 0.018, 0.008, sides: 5)
        wood.tube(at + SIMD3<Float>(0.76, 0, 0.1), at + SIMD3<Float>(0.76, 0.34, 0.1), 0.025, 0.02, sides: 5)
        return water.node(finish(SIMD3<Float>(0.006, 0.022, 0.038), rough: 0.05))
    }

    // MARK: Surfaces

    /// Wind-packed snow: soft lumps, ripples across the wind, grain, and here and there a crystal that catches the light.
    private static func snowPowder(_ tone: SIMD3<Float>) -> SCNMaterial {
        let side = 256
        let white = shown(tone)
        func height(_ x: Int, _ y: Int) -> Float {
            let broad = noise(x, y, side: side, cells: 4, seed: 5)
            let ripple = noise(x, y * 3, side: side, cells: 6, seed: 9)
            let crumb = noise(x, y, side: side, cells: 24, seed: 11)
            let grain = noise(x, y, side: side, cells: 80, seed: 13)
            return broad * 0.44 + ripple * 0.3 + crumb * 0.17 + grain * 0.09
        }
        func color(_ x: Int, _ y: Int, _ h: Float) -> SIMD3<Float> {
            let speck = noise(x, y, side: side, cells: 128, seed: 33)
            return white * (0.955 + h * 0.055 + (speck - 0.5) * 0.03)
        }
        func rough(_ x: Int, _ y: Int, _ h: Float) -> Float {
            let glint = noise(x, y, side: side, cells: 128, seed: 31)
            return glint > 0.83 ? 0.28 : 0.86 - h * 0.1
        }
        // One picture covers two and a half metres.
        return textured(side: side, across: 0.4, along: 0.4, relief: 3.2, height: height, color: color, rough: rough)
    }

    /// Weathered stone: layers, grain, dark cracks and pale lichen.
    private static func snowStone(_ tone: SIMD3<Float>) -> SCNMaterial {
        let side = 256
        let base = shown(tone)
        func crack(_ x: Int, _ y: Int) -> Float {
            let line = abs(noise(x, y, side: side, cells: 6, seed: 51) + noise(x, y, side: side, cells: 19, seed: 52) * 0.25 - 0.62)
            return line < 0.02 ? 1 : 0
        }
        func height(_ x: Int, _ y: Int) -> Float {
            let layer = noise(x, y * 4, side: side, cells: 5, seed: 53)
            let lump = noise(x, y, side: side, cells: 11, seed: 54)
            let grain = noise(x, y, side: side, cells: 64, seed: 55)
            return layer * 0.4 + lump * 0.42 + grain * 0.18 - crack(x, y) * 0.22
        }
        func color(_ x: Int, _ y: Int, _ h: Float) -> SIMD3<Float> {
            var c = base * (0.62 + h * 0.75)
            let lichen = noise(x, y, side: side, cells: 13, seed: 56) * 0.6 + noise(x, y, side: side, cells: 48, seed: 57) * 0.4
            if lichen > 0.66 { c = simd_mix(c, base * SIMD3<Float>(1.6, 1.65, 1.35), SIMD3<Float>(repeating: 0.6)) }
            return c * (1 - crack(x, y) * 0.45)
        }
        func rough(_ x: Int, _ y: Int, _ h: Float) -> Float { 0.95 - h * 0.2 }
        return textured(side: side, across: 0.7, along: 0.7, relief: 3.5, height: height, color: color, rough: rough)
    }

    /// Old wood and bark: long furrows with the grain running up.
    private static func snowTimber(_ tone: SIMD3<Float>) -> SCNMaterial {
        let side = 128
        let base = shown(tone)
        func height(_ x: Int, _ y: Int) -> Float {
            noise(x * 4, y, side: side, cells: 5, seed: 61) * 0.65 + noise(x * 3, y, side: side, cells: 24, seed: 62) * 0.35
        }
        func color(_ x: Int, _ y: Int, _ h: Float) -> SIMD3<Float> {
            let weather = noise(x, y, side: side, cells: 3, seed: 63)
            return simd_mix(base * (0.55 + h * 0.85), SIMD3<Float>(repeating: base.y * 1.25), SIMD3<Float>(repeating: weather * 0.3))
        }
        func rough(_ x: Int, _ y: Int, _ h: Float) -> Float { 0.93 - h * 0.12 }
        return textured(side: side, across: 1, along: 0.9, relief: 2.4, height: height, color: color, rough: rough)
    }

    /// Needles seen close: fine slanting strokes, some lighter, some in shadow.
    private static func snowNeedles(_ tone: SIMD3<Float>) -> SCNMaterial {
        let side = 128
        let base = shown(tone)
        func height(_ x: Int, _ y: Int) -> Float {
            let strokes = noise((x + y) * 5, x - y + side, side: side, cells: 7, seed: 71)
            let clumps = noise(x, y, side: side, cells: 11, seed: 72)
            return strokes * 0.6 + clumps * 0.4
        }
        func color(_ x: Int, _ y: Int, _ h: Float) -> SIMD3<Float> { base * (0.45 + h * 1.15) }
        func rough(_ x: Int, _ y: Int, _ h: Float) -> Float { 0.94 - h * 0.14 }
        let material = textured(side: side, across: 2.6, along: 2.6, relief: 2.2, height: height, color: color, rough: rough)
        material.isDoubleSided = true
        return material
    }

    /// Pale birch bark with short dark dashes round it, and dark scars.
    private static func snowBirchBark(_ tone: SIMD3<Float>) -> SCNMaterial {
        let side = 128
        let pale = shown(tone)
        func dark(_ x: Int, _ y: Int) -> Float {
            let dash = noise(x, y * 5, side: side, cells: 9, seed: 81)
            let scar = noise(x, y * 2, side: side, cells: 4, seed: 82)
            return dash > 0.68 || scar > 0.76 ? 1 : 0
        }
        func height(_ x: Int, _ y: Int) -> Float { noise(x, y * 6, side: side, cells: 8, seed: 83) * 0.4 + 0.5 - dark(x, y) * 0.3 }
        func color(_ x: Int, _ y: Int, _ h: Float) -> SIMD3<Float> {
            let warm = pale * (0.82 + h * 0.25)
            return simd_mix(warm, pale * Float(0.24), SIMD3<Float>(repeating: dark(x, y)))
        }
        func rough(_ x: Int, _ y: Int, _ h: Float) -> Float { 0.7 + dark(x, y) * 0.2 }
        return textured(side: side, across: 1, along: 1.4, relief: 1.6, height: height, color: color, rough: rough)
    }

    /// The frozen pond: dark clear ice with thin pale cracks and patches of blown snow. The bank hides its edge.
    private static func snowIce(_ p: Palette, snow: SIMD3<Float>) -> SCNNode {
        let side = 256
        let deep = shown(simd_mix(SIMD3<Float>(0.06, 0.13, 0.19), p.low, SIMD3<Float>(repeating: 0.12)))
        let pale = shown(simd_mix(SIMD3<Float>(0.2, 0.33, 0.42), p.low, SIMD3<Float>(repeating: 0.25)))
        let white = shown(snow)
        func frost(_ x: Int, _ y: Int) -> Float {
            let drift = noise(x, y * 2, side: side, cells: 4, seed: 91) * 0.7 + noise(x, y, side: side, cells: 22, seed: 92) * 0.3
            return snowStep(0.56, 0.74, drift)
        }
        func height(_ x: Int, _ y: Int) -> Float { frost(x, y) * 0.35 + noise(x, y, side: side, cells: 7, seed: 93) * 0.1 }
        func color(_ x: Int, _ y: Int, _ h: Float) -> SIMD3<Float> {
            var ice = simd_mix(deep, pale, SIMD3<Float>(repeating: noise(x, y, side: side, cells: 5, seed: 94)))
            let line = noise(x, y, side: side, cells: 6, seed: 95) + noise(x, y, side: side, cells: 23, seed: 96) * 0.15
            if abs(line - 0.56) < 0.007 { ice = simd_mix(ice, white, SIMD3<Float>(repeating: 0.6)) }
            return simd_mix(ice, white, SIMD3<Float>(repeating: frost(x, y)))
        }
        func rough(_ x: Int, _ y: Int, _ h: Float) -> Float { 0.09 + frost(x, y) * 0.7 }
        let material = textured(side: side, across: 1.0 / 6, along: 1.0 / 6, relief: 1.2, height: height, color: color, rough: rough)

        var mesh = SnowMesh()
        let middle = SIMD3<Float>(3.8, -0.035, -19), up = SIMD3<Float>(0, 1, 0), around = 40
        for k in 0..<around {
            let a = Float(k) / Float(around) * 2 * Float.pi, b = Float(k + 1) / Float(around) * 2 * Float.pi
            let one = middle + SIMD3<Float>(cos(a) * 8.4, 0, sin(a) * 7.7), two = middle + SIMD3<Float>(cos(b) * 8.4, 0, sin(b) * 7.7)
            mesh.soft(middle, two, one, up, up, up)
        }
        return mesh.node(material)
    }
}
