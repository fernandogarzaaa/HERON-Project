#if os(iOS)
import HeronAvatar
import HeronPlaces
import SceneKit
import UIKit

extension LakeScenery {
    // MARK: Snowy mountains

    /// A frozen lake under packed snow with a fishing hole, a shore of snowy firs, and three mountain ranges fading into the air.
    static func snow(_ p: Palette) -> Built {
        var dice = Dice(23)
        let root = SCNNode()

        // The lake. It takes the characters' shadows.
        let lake = SCNPlane(width: 600, height: 450)
        lake.materials = [snowDrifts(across: 600 / 8, along: 450 / 8)]
        let floor = SCNNode(geometry: lake)
        floor.simdEulerAngles = SIMD3<Float>(-Float.pi / 2, 0, 0)
        floor.simdPosition = SIMD3<Float>(0, 0, -208)
        floor.renderingOrder = -2
        root.addChildNode(floor)

        // One mesh for each surface, so hundreds of things cost only a few draws. Colours are linear light.
        var snowy = SnowMesh(), needles = SnowMesh(), wood = SnowMesh(), rock = SnowMesh()

        snowShore(&dice, snow: &snowy, rock: &rock)
        snowForest(&dice, needles: &needles, snow: &snowy, wood: &wood)

        // Mountains. Each range stands higher than the one before, so all three show.
        snowRange(z: -105, depth: 34, high: 12, spacing: 34, half: 150, line: 0.3, seed: 41, snow: &snowy, rock: &rock)
        snowRange(z: -215, depth: 62, high: 30, spacing: 58, half: 200, line: 0.36, seed: 57, snow: &snowy, rock: &rock)
        snowRange(z: -345, depth: 85, high: 54, spacing: 82, half: 265, line: 0.42, seed: 73, snow: &snowy, rock: &rock)

        let white = finish(SIMD3<Float>(0.82, 0.85, 0.9), rough: 0.78)
        let bark = finish(SIMD3<Float>(0.09, 0.055, 0.035), rough: 0.9)
        snowCabin(at: SIMD3<Float>(-4.6, 0, -40), lit: p.night || p.hour == "dusk", root: root, snow: &snowy, wood: &wood, bark: bark)
        snowHole(at: SIMD3<Float>(1.9, 0, -15), &dice, root: root, snow: &snowy, bark: bark)

        // A touch of the place's own far and near colours, so stone and firs belong to the hour.
        let stone = simd_mix(SIMD3<Float>(0.09, 0.09, 0.1), p.near, SIMD3<Float>(repeating: 0.18))
        let green = simd_mix(SIMD3<Float>(0.022, 0.07, 0.045), p.near, SIMD3<Float>(repeating: 0.08))
        let leaves = finish(green, rough: 0.9)
        leaves.isDoubleSided = true
        root.addChildNode(snowy.node(white))
        root.addChildNode(needles.node(leaves))
        root.addChildNode(wood.node(bark))
        root.addChildNode(rock.node(finish(stone, rough: 0.86)))

        let ice = snowIce(&dice)
        ice.renderingOrder = -1
        root.addChildNode(ice)

        settle(root)
        // The palette is linear light, the sky picture and the fog are not. Both get the same colour, so far peaks melt into the sky.
        let air = simd_mix(p.low, p.far, SIMD3<Float>(repeating: 0.3))
        let picture = sky(top: snowShown(p.top), low: snowShown(p.low), air: snowShown(air), night: p.night, clouds: p.night ? 0 : 6)
        return Built(node: root, sky: picture, air: OfficeColor(rgb: air).platformColor, airFrom: 38, airTo: p.night ? 520 : 570)
    }

    // MARK: Meshes

    /// Triangles gathered by hand. Counter-clockwise faces the viewer.
    private struct SnowMesh {
        var points: [SCNVector3] = []
        var normals: [SCNVector3] = []
        var spots: [CGPoint] = []

        mutating func corner(_ at: SIMD3<Float>, _ out: SIMD3<Float>) {
            points.append(SCNVector3(at.x, at.y, at.z))
            normals.append(SCNVector3(out.x, out.y, out.z))
        }

        /// A flat face, for stone and wood.
        mutating func face(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>) {
            let out = simd_normalize(simd_cross(b - a, c - a))
            corner(a, out)
            corner(b, out)
            corner(c, out)
        }

        mutating func quad(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>, _ d: SIMD3<Float>) {
            face(a, b, c)
            face(a, c, d)
        }

        func node(_ material: SCNMaterial) -> SCNNode {
            var sources = [SCNGeometrySource(vertices: points), SCNGeometrySource(normals: normals)]
            if !spots.isEmpty { sources.append(SCNGeometrySource(textureCoordinates: spots)) }
            let order: [UInt32] = (0..<points.count).map { UInt32($0) }
            let faces = SCNGeometryElement(indices: order, primitiveType: .triangles)
            let shape = SCNGeometry(sources: sources, elements: [faces])
            shape.materials = [material]
            return SCNNode(geometry: shape)
        }
    }

    /// A low rounded lump: a snow bank when smooth, a rock when flat-faced and rough.
    private static func snowLump(at: SIMD3<Float>, size: SIMD3<Float>, uneven: Float, smooth: Bool, _ dice: inout Dice, into mesh: inout SnowMesh) {
        let around = 11, up = 4
        var points: [SIMD3<Float>] = [], outs: [SIMD3<Float>] = []
        for j in 0...up {
            let lat = Float(j) / Float(up) * Float.pi / 2
            for k in 0..<around {
                let lon = Float(k) / Float(around) * 2 * Float.pi
                let way = SIMD3<Float>(cos(lat) * cos(lon), sin(lat), cos(lat) * sin(lon))
                // The top is one point, so it takes no unevenness.
                let swell: Float = j == up ? 1 : 1 + dice.next(-uneven, uneven)
                var point = at + way * size * swell
                // The foot sits a little under the ground, so no gap shows.
                if j == 0 { point.y -= 0.06 }
                points.append(point)
                outs.append(simd_normalize(way / size))
            }
        }
        for j in 0..<up {
            for k in 0..<around {
                let a = j * around + k, b = j * around + (k + 1) % around
                let c = a + around, d = b + around
                let corners: [Int] = j == up - 1 ? [b, a, c] : [b, a, c, b, c, d]
                if smooth {
                    for i in corners { mesh.corner(points[i], outs[i]) }
                } else {
                    for i in stride(from: 0, to: corners.count, by: 3) { mesh.face(points[corners[i]], points[corners[i + 1]], points[corners[i + 2]]) }
                }
            }
        }
    }

    // MARK: Shore

    /// Banks along the far edge of the lake and rocks with snow on them. All stand well behind the characters.
    private static func snowShore(_ dice: inout Dice, snow: inout SnowMesh, rock: inout SnowMesh) {
        for i in 0..<30 {
            let x = -42 + Float(i) * 2.9 + dice.next(-1.2, 1.2)
            let at = SIMD3<Float>(x, 0, -31 + dice.next(-4, 3))
            let size = SIMD3<Float>(dice.next(1.6, 3.6), dice.next(0.25, 0.8), dice.next(1, 2.2))
            snowLump(at: at, size: size, uneven: 0.12, smooth: true, &dice, into: &snow)
        }
        for _ in 0..<14 {
            let at = SIMD3<Float>(dice.next(-45, 45), 0, dice.next(-66, -41))
            let size = SIMD3<Float>(dice.next(3, 7), dice.next(0.6, 1.8), dice.next(2, 4))
            snowLump(at: at, size: size, uneven: 0.12, smooth: true, &dice, into: &snow)
        }
        // A few drifts to each side, for the middle distance.
        let drifts: [SIMD2<Float>] = [SIMD2(-9.5, -15), SIMD2(10.5, -18), SIMD2(-12, -23), SIMD2(13, -12), SIMD2(-11, -8)]
        for spot in drifts {
            let size = SIMD3<Float>(dice.next(1.4, 2.6), dice.next(0.18, 0.38), dice.next(0.8, 1.4))
            snowLump(at: SIMD3<Float>(spot.x, 0, spot.y), size: size, uneven: 0.1, smooth: true, &dice, into: &snow)
        }
        let rocks: [SIMD2<Float>] = [SIMD2(-7.5, -26), SIMD2(-6.4, -27), SIMD2(6.8, -29), SIMD2(10, -27), SIMD2(-15, -30), SIMD2(2.6, -36), SIMD2(16, -34), SIMD2(-22, -33), SIMD2(-8.4, -16.5)]
        for spot in rocks {
            let wide = dice.next(0.5, 1.3), tall = dice.next(0.35, 0.9)
            let at = SIMD3<Float>(spot.x, 0, spot.y)
            snowLump(at: at, size: SIMD3<Float>(wide, tall, wide * 0.8), uneven: 0.28, smooth: false, &dice, into: &rock)
            let cap = at + SIMD3<Float>(0, tall * 0.62, 0)
            snowLump(at: cap, size: SIMD3<Float>(wide * 0.74, tall * 0.48, wide * 0.6), uneven: 0.12, smooth: true, &dice, into: &snow)
        }
    }

    // MARK: Firs

    /// Loose clumps, bigger further back, with a gap in the middle to look through to the mountains.
    private static func snowForest(_ dice: inout Dice, needles: inout SnowMesh, snow: inout SnowMesh, wood: inout SnowMesh) {
        // x, z, how many, how far they spread.
        let clumps: [(Float, Float, Int, Float)] = [
            (-8, -29, 4, 2.4), (8, -33, 5, 2.6), (-15, -36, 5, 3.5), (17, -28, 4, 3), (-2.5, -47, 5, 3), (13, -45, 6, 4),
            (-24, -44, 7, 5), (26, -50, 7, 5), (-12, -58, 8, 6), (6, -63, 9, 6), (-38, -36, 4, 5), (38, -37, 4, 5),
        ]
        for (x, z, count, spread) in clumps {
            for _ in 0..<count {
                let at = SIMD3<Float>(x + dice.next(-spread, spread), 0, z + dice.next(-spread, spread) * 0.6)
                snowFir(at: at, tall: dice.next(2.6, 6.2), &dice, needles: &needles, snow: &snow, wood: &wood)
            }
        }
    }

    /// A fir: a trunk, three to five skirts of boughs with ragged edges, and snow lying on the upper part of each.
    private static func snowFir(at: SIMD3<Float>, tall: Float, _ dice: inout Dice, needles: inout SnowMesh, snow: inout SnowMesh, wood: inout SnowMesh) {
        let leanX = dice.next(-0.05, 0.05), leanZ = dice.next(-0.04, 0.04), turn = dice.next(0, 6.28)
        let tiers = Int(dice.next(3, 5.999)), trunk = tall * 0.14, wide = tall * dice.next(0.2, 0.27)
        func place(_ v: SIMD3<Float>) -> SIMD3<Float> { at + SIMD3<Float>(v.x + leanX * v.y, v.y, v.z + leanZ * v.y) }

        let stem = tall * 0.035, neck = trunk + tall * 0.15
        for k in 0..<5 {
            let a = Float(k) / 5 * 2 * Float.pi, b = Float(k + 1) / 5 * 2 * Float.pi
            let low = SIMD3<Float>(cos(a) * stem, 0, sin(a) * stem), next = SIMD3<Float>(cos(b) * stem, 0, sin(b) * stem)
            let rise = SIMD3<Float>(0, neck, 0)
            wood.quad(place(next), place(low), place(low + rise), place(next + rise))
        }

        let points = 12
        for tier in 0..<tiers {
            let f = Float(tier) / Float(tiers)
            let base = trunk + (tall - trunk) * f * 0.82
            let high = (tall - trunk) * 1.7 / Float(tiers)
            let top = min(tall, base + high)
            let radius = wide * (1 - f * 0.66)
            var ring: [SIMD3<Float>] = [], outs: [SIMD3<Float>] = []
            for k in 0..<points {
                let a = turn + Float(tier) * 0.7 + Float(k) / Float(points) * 2 * Float.pi
                let tip = k % 2 == 0
                let r = radius * (tip ? 1 : 0.7) * dice.next(0.9, 1.1)
                let y = tip ? base : base + high * 0.13
                ring.append(SIMD3<Float>(cos(a) * r, y, sin(a) * r))
                outs.append(simd_normalize(SIMD3<Float>(cos(a) * (top - base), radius, sin(a) * (top - base))))
            }
            let apex = SIMD3<Float>(0, top, 0), under = SIMD3<Float>(0, base + high * 0.28, 0)
            for k in 0..<points {
                let n = (k + 1) % points
                let middle = simd_normalize(outs[k] + outs[n])
                needles.corner(place(apex), middle)
                needles.corner(place(ring[n]), outs[n])
                needles.corner(place(ring[k]), outs[k])
                needles.face(place(under), place(ring[k]), place(ring[n]))

                // The snow lies on the same slope, a hair outside it, and ends in a ragged edge.
                let lift = radius * 0.05
                let far: Float = k % 2 == 0 ? 0.68 : 0.46, farNext: Float = n % 2 == 0 ? 0.68 : 0.46
                let here = apex + (ring[k] - apex) * far + outs[k] * lift
                let there = apex + (ring[n] - apex) * farNext + outs[n] * lift
                snow.corner(place(apex + middle * lift), middle)
                snow.corner(place(there), outs[n])
                snow.corner(place(here), outs[k])
            }
        }
    }

    // MARK: Mountains

    /// Smooth noise at any point, one bump to a unit.
    private static func snowNoise(_ u: Float, _ v: Float, seed: UInt64) -> Float {
        noise(Int((u * 64).rounded()), Int((v * 64).rounded()), side: 65536, cells: 1024, seed: seed)
    }

    /// One range: peaks along a ridge, spurs and gullies running down towards the viewer, rock low and on the steeps, snow above.
    /// `z` is where the ridge stands, `depth` how far its foot comes forward, `line` how high up bare stone gives way to snow.
    private static func snowRange(z: Float, depth: Float, high: Float, spacing: Float, half: Float, line: Float, seed: UInt64, snow: inout SnowMesh, rock: inout SnowMesh) {
        var dice = Dice(seed)
        var peaks: [SIMD3<Float>] = []
        var x = -half
        while x < half {
            // Where it is, how tall, how wide.
            peaks.append(SIMD3<Float>(x, high * dice.next(0.5, 1), spacing * dice.next(0.7, 1.3)))
            x += spacing * dice.next(0.55, 1.05)
        }

        func ridge(_ x: Float) -> Float {
            var top = high * 0.24
            for peak in peaks {
                let part = max(0, 1 - abs(x - peak.x) / peak.z)
                top = max(top, peak.y * pow(part, 1.15))
            }
            let crags = (snowNoise(x / (spacing * 0.22), 0.5, seed: seed) - 0.5) * high * 0.24
            let teeth = (snowNoise(x / (spacing * 0.07), 7.5, seed: seed) - 0.5) * high * 0.09
            return top + crags + teeth
        }

        let columns = 110, rows = 14
        let step = 2 * half / Float(columns)
        var points: [SIMD3<Float>] = []
        for j in 0...rows {
            let t = Float(j) / Float(rows)
            let flank = sin(t * Float.pi)
            for i in 0...columns {
                let px = -half + Float(i) * step + dice.next(-0.3, 0.3) * step
                let spur = 1 - abs(2 * snowNoise(px / (spacing * 0.2) + t * 1.7, t * 2.6, seed: seed &+ 1) - 1)
                var y = ridge(px) * pow(t, 1.25) - 0.6
                y += (spur - 0.6) * high * 0.26 * flank
                if j > 0 { y += dice.next(-0.018, 0.018) * high }
                let pz = z + depth * (1 - t) + (spur - 0.5) * depth * 0.18 * flank
                points.append(SIMD3<Float>(px, y, pz))
            }
        }

        func lay(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>) {
            let middle = (a + b + c) / 3
            let out = simd_normalize(simd_cross(b - a, c - a))
            let patch = snowNoise(middle.x / (high * 0.22), middle.y / (high * 0.1), seed: seed &+ 2) - 0.5
            let above = middle.y + patch * high * 0.6 > line * high
            let holds = out.y > 0.5 + patch * 0.4
            // The foot of each range is drifted over.
            if middle.y < high * 0.07 || (above && holds) {
                snow.face(a, b, c)
            } else {
                rock.face(a, b, c)
            }
        }

        let wide = columns + 1
        for j in 0..<rows {
            for i in 0..<columns {
                let a = j * wide + i
                let b = a + 1, c = a + wide + 1, d = a + wide
                lay(points[a], points[b], points[c])
                lay(points[a], points[c], points[d])
            }
        }
    }

    // MARK: Cabin and fishing hole

    /// A far-off hut under a thick roof of snow. Its window is warm when the light fails.
    private static func snowCabin(at: SIMD3<Float>, lit: Bool, root: SCNNode, snow: inout SnowMesh, wood: inout SnowMesh, bark: SCNMaterial) {
        root.addChildNode(box(2.6, 1.5, 2, bark, at: at + SIMD3<Float>(0, 0.75, 0)))
        let eave: Float = 1.42, ridge: Float = 2.5, side: Float = 1.6, end: Float = 1.25
        let leftFront = at + SIMD3<Float>(-side, eave, end), leftBack = at + SIMD3<Float>(-side, eave, -end)
        let rightFront = at + SIMD3<Float>(side, eave, end), rightBack = at + SIMD3<Float>(side, eave, -end)
        let topFront = at + SIMD3<Float>(0, ridge, end), topBack = at + SIMD3<Float>(0, ridge, -end)
        snow.quad(rightFront, rightBack, topBack, topFront)
        snow.quad(leftBack, leftFront, topFront, topBack)
        wood.face(at + SIMD3<Float>(-1.3, 1.5, 1), at + SIMD3<Float>(1.3, 1.5, 1), at + SIMD3<Float>(0, ridge - 0.1, 1))

        let pane = finish(SIMD3<Float>(0.05, 0.07, 0.1), rough: 0.15)
        if lit {
            pane.emission.contents = UIColor(red: 1, green: 0.72, blue: 0.38, alpha: 1)
        }
        root.addChildNode(box(0.5, 0.46, 0.04, pane, at: at + SIMD3<Float>(0.5, 0.85, 1.01)))
    }

    /// A round hole of dark water with a lip of shovelled snow, and a short rod propped beside it.
    private static func snowHole(at: SIMD3<Float>, _ dice: inout Dice, root: SCNNode, snow: inout SnowMesh, bark: SCNMaterial) {
        var water = SnowMesh()
        let up = SIMD3<Float>(0, 1, 0), middle = at + SIMD3<Float>(0, 0.012, 0)
        for k in 0..<16 {
            let a = Float(k) / 16 * 2 * Float.pi, b = Float(k + 1) / 16 * 2 * Float.pi
            water.corner(middle, up)
            water.corner(middle + SIMD3<Float>(cos(b), 0, sin(b)) * 0.55, up)
            water.corner(middle + SIMD3<Float>(cos(a), 0, sin(a)) * 0.55, up)
        }
        root.addChildNode(water.node(finish(SIMD3<Float>(0.008, 0.03, 0.05), rough: 0.06)))
        for k in 0..<11 {
            let a = Float(k) / 11 * 2 * Float.pi
            let spot = at + SIMD3<Float>(cos(a), 0, sin(a)) * 0.68
            let size = SIMD3<Float>(dice.next(0.18, 0.28), dice.next(0.07, 0.14), dice.next(0.16, 0.24))
            snowLump(at: spot, size: size, uneven: 0.18, smooth: true, &dice, into: &snow)
        }
        let rod = box(0.03, 1.1, 0.03, bark, at: at + SIMD3<Float>(0.72, 0.42, 0.1))
        rod.simdEulerAngles = SIMD3<Float>(0, 0, 0.85)
        root.addChildNode(rod)
        root.addChildNode(box(0.05, 0.34, 0.05, bark, at: at + SIMD3<Float>(0.75, 0.16, 0.1)))
    }

    // MARK: Snow and ice

    /// A linear colour as it is written into a picture.
    private static func snowShown(_ v: SIMD3<Float>) -> SIMD3<Float> {
        func curve(_ c: Float) -> Float { c <= 0.0031308 ? c * 12.92 : 1.055 * pow(c, 1 / 2.4) - 0.055 }
        return SIMD3<Float>(curve(v.x), curve(v.y), curve(v.z))
    }

    /// Wind-packed snow: broad drifts, ripples across the wind, grain, and here and there a crystal that catches the light.
    private static func snowDrifts(across: Float, along: Float) -> SCNMaterial {
        let side = 256
        func height(_ x: Int, _ y: Int) -> Float {
            let broad = noise(x, y, side: side, cells: 3, seed: 5)
            let ripple = noise(x, y * 3, side: side, cells: 7, seed: 9)
            let grain = noise(x, y, side: side, cells: 64, seed: 13)
            return broad * 0.64 + ripple * 0.3 + grain * 0.06
        }
        // Hollows lean blue.
        func color(_ x: Int, _ y: Int, _ h: Float) -> SIMD3<Float> {
            let hollow = SIMD3<Float>(0.885, 0.915, 0.96), crest = SIMD3<Float>(0.94, 0.95, 0.962)
            return simd_mix(hollow, crest, SIMD3<Float>(repeating: h))
        }
        func rough(_ x: Int, _ y: Int, _ h: Float) -> Float {
            let glint = noise(x, y, side: side, cells: 128, seed: 31)
            return glint > 0.82 ? 0.34 : 0.84 - h * 0.12
        }
        return textured(side: side, across: across, along: along, relief: 2.6, height: height, color: color, rough: rough)
    }

    /// Patches where the wind has swept the ice bare. Each fades into the snow at its ragged rim.
    private static func snowIce(_ dice: inout Dice) -> SCNNode {
        let side = 256
        // 0 on bare ice, 1 where snow covers it.
        func cover(_ x: Int, _ y: Int) -> Float {
            let dx = Float(x) / Float(side) - 0.5, dy = Float(y) / Float(side) - 0.5
            let r = (dx * dx + dy * dy).squareRoot() * 2
            let ragged = (noise(x, y, side: side, cells: 9, seed: 17) - 0.5) * 0.7
            let soft = min(1, max(0, (r + ragged - 0.48) / 0.4))
            let rim = min(1, max(0, (r - 0.82) / 0.14))
            return max(soft, rim)
        }
        func height(_ x: Int, _ y: Int) -> Float { cover(x, y) * 0.4 + noise(x, y, side: side, cells: 6, seed: 19) * 0.08 }
        func color(_ x: Int, _ y: Int, _ h: Float) -> SIMD3<Float> {
            let depth = noise(x, y, side: side, cells: 5, seed: 23)
            var ice = simd_mix(SIMD3<Float>(0.42, 0.57, 0.7), SIMD3<Float>(0.64, 0.77, 0.86), SIMD3<Float>(repeating: depth))
            // Thin pale cracks.
            if abs(noise(x, y, side: side, cells: 7, seed: 29) - 0.5) < 0.012 { ice = SIMD3<Float>(0.8, 0.88, 0.93) }
            let snow = SIMD3<Float>(0.912, 0.932, 0.961)
            return simd_mix(ice, snow, SIMD3<Float>(repeating: cover(x, y)))
        }
        func rough(_ x: Int, _ y: Int, _ h: Float) -> Float { 0.1 + cover(x, y) * 0.68 }
        let material = textured(side: side, across: 1, along: 1, relief: 1.5, height: height, color: color, rough: rough)

        var mesh = SnowMesh()
        // x, z, half width, half depth.
        let patches: [SIMD4<Float>] = [SIMD4(-3.6, -4, 1.9, 1.5), SIMD4(3.9, -8.5, 2.6, 2), SIMD4(-2.2, -17, 3.6, 2.6), SIMD4(7.5, -22, 4, 3), SIMD4(-11, -11, 3, 2.2), SIMD4(2.8, 3.5, 1.5, 1.2)]
        let up = SIMD3<Float>(0, 1, 0), around = 22
        for patch in patches {
            let middle = SIMD3<Float>(patch.x, 0.004, patch.y)
            var ring: [SIMD3<Float>] = [], spots: [CGPoint] = []
            for k in 0..<around {
                let a = Float(k) / Float(around) * 2 * Float.pi, swell = dice.next(0.82, 1.18)
                ring.append(middle + SIMD3<Float>(cos(a) * patch.z * swell, 0, sin(a) * patch.w * swell))
                spots.append(CGPoint(x: CGFloat(0.5 + 0.5 * cos(a)), y: CGFloat(0.5 + 0.5 * sin(a))))
            }
            for k in 0..<around {
                let n = (k + 1) % around
                mesh.corner(middle, up)
                mesh.corner(ring[n], up)
                mesh.corner(ring[k], up)
                mesh.spots += [CGPoint(x: 0.5, y: 0.5), spots[n], spots[k]]
            }
        }
        return mesh.node(material)
    }
}
#endif
