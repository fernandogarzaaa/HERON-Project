import CoreGraphics
import Foundation
import SceneKit
import simd

extension PlaceScenery {
    /// An oasis in the desert: rippled sand with gravel and cracked crust underfoot, dry brush and bleached wood, a pool with
    /// reeds and date palms, ribbed cacti and broken sandstone behind, then dunes and layered mesas fading into warm haze.
    static func desert(_ p: Palette) -> Built {
        var dice = Dice(23)
        let root = SCNNode()
        let air = simd_mix(p.low, p.far, SIMD3<Float>(repeating: 0.42))

        // Every colour comes from the palette, so the hours carry through. A little grey keeps sand and rock quieter than the toys.
        let sandTone = desertMuted(p.ground, 0.24) * (p.night ? 1.7 : 0.82)
        let rockTone = desertMuted(p.near, 0.18) * (p.night ? 1.5 : 0.92)
        let stoneTone = simd_mix(rockTone, sandTone, SIMD3<Float>(repeating: 0.4))
        // How much daylight the hour has, for things whose colour the palette does not name.
        let light: Float = max(0.13, min(1, desertLuma(p.ground) / 0.46))

        let sand = desertSand(desertEncoded(sandTone))
        let crust = desertCrust(desertEncoded(simd_min(sandTone * 1.1, SIMD3<Float>(repeating: 1))))
        let stone = desertStone(desertEncoded(stoneTone))
        let cliff = desertStrata(desertEncoded(simd_mix(rockTone, air, SIMD3<Float>(repeating: 0.1))))
        let farCliff = finish(simd_mix(rockTone, air, SIMD3<Float>(repeating: 0.5)), rough: 0.96)
        let cactusSkin = desertSkin(desertEncoded(SIMD3<Float>(0.105, 0.185, 0.085) * light))
        let bark = desertBark(light)
        let wood = desertDriftwood(desertEncoded(simd_mix(SIMD3<Float>(0.42, 0.37, 0.3) * light, sandTone, SIMD3<Float>(repeating: 0.25))))
        let green = finish(SIMD3<Float>(0.085, 0.16, 0.048) * light, rough: 0.68)
        green.isDoubleSided = true
        let straw = finish(SIMD3<Float>(0.34, 0.24, 0.095) * light, rough: 0.86)
        straw.isDoubleSided = true

        // One mesh for each surface, so thousands of things cost only a few draws. Near meshes cast shadows, far ones do not.
        var stones = DesertMesh(), cactus = DesertMesh(), trunks = DesertMesh(), drift = DesertMesh()
        var leaves = DesertMesh(), dry = DesertMesh(), plates = DesertMesh()
        var mesas = DesertMesh(), farMesas = DesertMesh(), dunes = DesertMesh()
        // Where something sits on the sand: x, z, how far the dark ring reaches, how dark.
        var spots: [SIMD4<Float>] = []

        // MARK: Near: gravel, stones, crust, brush and wood

        // Boulders: x, z, size. None stands where it could hide a character.
        let shapes: [DesertMesh] = [desertRock(1.3, 12, 8), desertRock(4.1, 12, 8), desertRock(7.7, 12, 8)]
        let boulders: [SIMD3<Float>] = [
            SIMD3<Float>(-10, -14.5, 1.3), SIMD3<Float>(-11.6, -15.4, 0.7), SIMD3<Float>(8.4, -15, 1.7), SIMD3<Float>(10.2, -13.8, 0.8),
            SIMD3<Float>(7.2, -16.6, 0.5), SIMD3<Float>(-15, -27, 2.3), SIMD3<Float>(13, -31, 2.8), SIMD3<Float>(4.2, -28, 0.9),
            SIMD3<Float>(-8.6, -6, 0.5), SIMD3<Float>(9.4, -3, 0.7), SIMD3<Float>(-9.5, 3, 0.4), SIMD3<Float>(15, -22, 1.5),
            SIMD3<Float>(3.6, -19.5, 0.5)]
        let small = desertRock(2.6, 9, 6)
        for (i, one) in boulders.enumerated() {
            let scale = SIMD3<Float>(one.z * dice.next(0.9, 1.25), one.z * dice.next(0.65, 0.9), one.z * dice.next(0.8, 1.05))
            let at = SIMD3<Float>(one.x, desertHeight(one.x, one.y) + scale.y * 0.28, one.y)
            let turn = simd_quatf(angle: dice.next(0, 6.28), axis: SIMD3<Float>(0, 1, 0))
            stones.add(shapes[i % 3], at: at, scale: scale, turn: turn, mapped: 0.6, grounded: true)
            spots.append(SIMD4<Float>(one.x, one.y, one.z * 1.9, 0.38))
            // A few broken pieces lie where they fell.
            for _ in 0..<2 {
                let x = one.x + dice.next(-1.5, 1.5) * one.z, z = one.y + dice.next(0.5, 1.3) * one.z
                let size = one.z * dice.next(0.12, 0.28)
                let spin = simd_quatf(angle: dice.next(0, 6.28), axis: simd_normalize(SIMD3<Float>(0.3, 1, 0.2)))
                stones.add(small, at: SIMD3<Float>(x, desertHeight(x, z) + size * 0.2, z), scale: SIMD3<Float>(size, size * 0.65, size), turn: spin, mapped: 0.6, grounded: true)
                spots.append(SIMD4<Float>(x, z, size * 2, 0.3))
            }
        }

        // Flat stones close by, half sunk: x, z, size. Low enough to lie beside anyone's feet.
        let close: [SIMD3<Float>] = [
            SIMD3<Float>(-1.45, 1.35, 0.11), SIMD3<Float>(-1.75, 1.1, 0.055), SIMD3<Float>(1.5, 1.75, 0.08), SIMD3<Float>(2.05, -0.5, 0.17),
            SIMD3<Float>(2.35, -0.2, 0.07), SIMD3<Float>(-2.35, -1.0, 0.13), SIMD3<Float>(-3.4, 1.9, 0.2), SIMD3<Float>(3.5, 2.6, 0.14),
            SIMD3<Float>(-3.1, -5.2, 0.22), SIMD3<Float>(3.2, -5.6, 0.16), SIMD3<Float>(-0.2, -6.7, 0.1), SIMD3<Float>(-4.6, -2.4, 0.28),
            SIMD3<Float>(4.4, -4.1, 0.24), SIMD3<Float>(0.9, -13.2, 0.2), SIMD3<Float>(-2.2, -14.6, 0.3), SIMD3<Float>(2.6, -15.2, 0.16)]
        for one in close {
            let scale = SIMD3<Float>(one.z * dice.next(1, 1.4), one.z * dice.next(0.45, 0.62), one.z * dice.next(0.85, 1.1))
            let at = SIMD3<Float>(one.x, desertHeight(one.x, one.y) + scale.y * 0.3, one.y)
            let turn = simd_quatf(angle: dice.next(0, 6.28), axis: SIMD3<Float>(0, 1, 0))
            stones.add(small, at: at, scale: scale, turn: turn, mapped: 1.6, grounded: true)
            spots.append(SIMD4<Float>(one.x, one.y, max(0.34, one.z * 2.4), 0.34))
        }

        // Gravel, thicker in drifts. It lies closest round where the characters are.
        let grit = desertGrit()
        for i in 0..<360 {
            let drifted = i % 3 != 0
            let heap = SIMD2<Float>(sin(Float(i / 14) * 2.4) * 3.6, cos(Float(i / 14) * 1.7) * 4.4 - 2.4)
            let x: Float = drifted ? heap.x + dice.next(-0.55, 0.55) : dice.next(-7, 7)
            let z: Float = drifted ? heap.y + dice.next(-0.4, 0.4) : dice.next(-14, 5)
            let size = dice.next(0.009, 0.024) * (i % 29 == 0 ? 2.1 : 1)
            let shade = dice.next(0.6, 1.15)
            let turn = simd_quatf(angle: dice.next(0, 6.28), axis: SIMD3<Float>(0, 1, 0))
            stones.add(grit, at: SIMD3<Float>(x, desertHeight(x, z) + size * 0.18, z), scale: SIMD3<Float>(size * dice.next(0.9, 1.6), size * 0.6, size), turn: turn, tint: SIMD3<Float>(repeating: shade), mapped: 3)
        }

        // Patches where old mud has dried and cracked into plates: x, z, reach.
        let patches: [SIMD3<Float>] = [SIMD3<Float>(-2.7, 0.5, 1.3), SIMD3<Float>(2.9, 0.9, 1.15), SIMD3<Float>(1.7, -6, 1.5), SIMD3<Float>(-3.9, -8, 1.9), SIMD3<Float>(-0.6, -14, 1.4)]
        for one in patches {
            desertCracked(&plates, one, &dice)
            spots.append(SIMD4<Float>(one.x, one.y, one.z, 0.3))
        }

        // Dry brush: bushes of thin forked twigs.
        let bush = desertBrush(seed: 47)
        let other = desertBrush(seed: 61)
        let brush: [SIMD3<Float>] = [
            SIMD3<Float>(-2.15, -0.55, 0.62), SIMD3<Float>(2.75, -1.5, 0.75), SIMD3<Float>(-3.6, -4.4, 0.9), SIMD3<Float>(3.9, -7.2, 1),
            SIMD3<Float>(-4.9, -11, 1.15), SIMD3<Float>(2.1, -14.2, 0.9), SIMD3<Float>(-1.4, -16, 0.7), SIMD3<Float>(5.6, -12, 1.2),
            SIMD3<Float>(6.4, -1.5, 1), SIMD3<Float>(-6.2, 0.5, 0.9), SIMD3<Float>(-7.4, -9, 1.3), SIMD3<Float>(8.2, -8, 1.1)]
        var tufts = brush
        for i in 0..<22 {
            let side: Float = i % 2 == 0 ? -1 : 1
            let x = side * dice.next(6.8, 26), z = dice.next(-42, 2)
            tufts.append(SIMD3<Float>(x, z, dice.next(0.6, 1.4)))
        }
        for (i, one) in tufts.enumerated() {
            let turn = simd_quatf(angle: dice.next(0, 6.28), axis: SIMD3<Float>(0, 1, 0))
            dry.add(i % 2 == 0 ? bush : other, at: SIMD3<Float>(one.x, desertHeight(one.x, one.y) - 0.01, one.y), scale: SIMD3<Float>(repeating: one.z), turn: turn)
            spots.append(SIMD4<Float>(one.x, one.y, max(0.35, one.z * 0.5), 0.3))
        }

        // Bleached wood, lying half in the sand: where, which way, how long, how thick.
        desertBranch(&drift, SIMD3<Float>(1.35, 0, 0.75), 0.5, 1.05, 0.036, &dice)
        desertBranch(&drift, SIMD3<Float>(-4.3, 0, -3.6), 2.6, 2.1, 0.11, &dice)
        desertBranch(&drift, SIMD3<Float>(3.6, 0, -11.5), -0.4, 1.9, 0.13, &dice)
        spots.append(contentsOf: [SIMD4<Float>(1.8, 0.5, 0.45, 0.22), SIMD4<Float>(-5.1, -4.2, 1, 0.3), SIMD4<Float>(4.5, -11.1, 1, 0.3)])

        // MARK: Middle: the pool, cacti and palms

        let centre = SIMD3<Float>(-5.5, 0, -21)

        // Reeds round the water, short on the near side so the pool still shows.
        let reeds = desertTuft(seed: 31, blades: 16, tall: 0.95)
        let deadReeds = desertTuft(seed: 53, blades: 16, tall: 0.6)
        for i in 0..<48 {
            let angle = (Float(i) + dice.next(-0.4, 0.4)) / 48 * 2 * Float.pi
            let out = desertShore(angle) * dice.next(1.04, 1.2)
            let front: Float = sin(angle) > 0.25 ? 0.38 : 1
            let size = dice.next(0.6, 1.25) * front
            let at = centre + SIMD3<Float>(cos(angle) * out * 7, 0, sin(angle) * out * 3.6)
            let turn = simd_quatf(angle: dice.next(0, 6.28), axis: SIMD3<Float>(0, 1, 0))
            if i % 5 == 0 {
                dry.add(deadReeds, at: at, scale: SIMD3<Float>(repeating: size), turn: turn)
            } else {
                leaves.add(reeds, at: at, scale: SIMD3<Float>(repeating: size), turn: turn)
            }
        }

        // Tall ribbed cacti: x, z, height, how many arms.
        let giants: [SIMD4<Float>] = [SIMD4<Float>(3.7, -15.5, 3.3, 2), SIMD4<Float>(-3.4, -13.6, 1.9, 1), SIMD4<Float>(10.5, -22, 4.4, 2), SIMD4<Float>(-13, -10, 3.6, 1), SIMD4<Float>(6.4, -34, 3.8, 0)]
        for one in giants {
            desertSaguaro(&cactus, SIMD3<Float>(one.x, desertHeight(one.x, one.y) - 0.05, one.y), one.z, Int(one.w), &dice)
            spots.append(SIMD4<Float>(one.x, one.y, one.z * 0.32, 0.42))
        }
        // Flat-padded cacti in low clumps.
        let clumps: [SIMD3<Float>] = [SIMD3<Float>(-3.1, -6.9, 0.8), SIMD3<Float>(3.5, -9.6, 1), SIMD3<Float>(-8, -12.6, 1.2)]
        for one in clumps {
            desertPear(&cactus, SIMD3<Float>(one.x, desertHeight(one.x, one.y), one.y), one.z, &dice)
            spots.append(SIMD4<Float>(one.x, one.y, one.z * 0.6, 0.4))
        }

        // Date palms: x, z, height.
        let frond = desertFrond()
        let palms: [SIMD3<Float>] = [
            SIMD3<Float>(-12.6, -18.6, 5.6), SIMD3<Float>(-9.6, -26, 6.6), SIMD3<Float>(-3.2, -27.5, 5), SIMD3<Float>(2.4, -25, 6),
            SIMD3<Float>(-14.5, -23, 4.4), SIMD3<Float>(8.8, -21, 6.2), SIMD3<Float>(11.5, -27, 5.2), SIMD3<Float>(-7, -30, 4.2)]
        for one in palms {
            let base = SIMD3<Float>(one.x, desertHeight(one.x, one.y) - 0.05, one.y), tall = one.z
            let lean = SIMD3<Float>(dice.next(-1.2, 1.2), 0, dice.next(-0.6, 0.6))
            var from = base
            for i in 0..<9 {
                let t = Float(i + 1) / 9
                let to = base + lean * (t * t) + SIMD3<Float>(0, tall * t, 0)
                let r: Float = 0.2 - Float(i) * 0.009
                trunks.tube([from, from + (to - from) * 1.06], [r * 0.94, r * 1.2], sides: 9, repeatU: 2, repeatV: 1.4)
                from = to
            }
            spots.append(SIMD4<Float>(one.x, one.y, 0.9, 0.4))
            let count = 9 + Int(dice.next(0, 3.99))
            // One or two of the lowest leaves have dried out.
            for i in 0..<(count + 2) {
                let hanging = i >= count
                let turn = Float(i) / Float(count) * 2 * Float.pi + dice.next(-0.25, 0.25)
                let tilt: Float = hanging ? dice.next(-0.9, -0.6) : (i % 3 == 0 ? dice.next(0.55, 0.85) : dice.next(-0.15, 0.35))
                let size = SIMD3<Float>(repeating: dice.next(0.85, 1.1))
                let way = simd_quatf(angle: turn, axis: SIMD3<Float>(0, 1, 0)) * simd_quatf(angle: tilt, axis: SIMD3<Float>(0, 0, 1))
                if hanging {
                    dry.add(frond, at: from, scale: size, turn: way)
                } else {
                    leaves.add(frond, at: from, scale: size, turn: way, tint: SIMD3<Float>(repeating: dice.next(0.75, 1.15)))
                }
            }
        }

        // MARK: Far: dunes and mesas

        // Three ranges of dunes: how far, how high, how far apart, how far to each side. All take the same wind.
        let ranges: [SIMD4<Float>] = [SIMD4<Float>(-48, 2.2, 18, 62), SIMD4<Float>(-76, 4.2, 30, 108), SIMD4<Float>(-172, 8.5, 62, 250)]
        for range in ranges {
            var x = -range.w
            while x <= range.w {
                let high = range.y * dice.next(0.65, 1.15)
                let at = SIMD3<Float>(x + dice.next(-0.25, 0.25) * range.z, 0, range.x + dice.next(-0.12, 0.12) * range.z)
                // The steep side faces left, away from the light, so each crest splits light from shade.
                let turn = simd_quatf(angle: dice.next(1.65, 2.05), axis: SIMD3<Float>(0, 1, 0))
                let dune = desertDune(high: high, long: high * dice.next(7, 9), bend: high * dice.next(1.2, 2.4))
                dunes.add(dune, at: SIMD3<Float>(at.x, desertHeight(at.x, at.z) - 0.12, at.z), scale: SIMD3<Float>(repeating: 1), turn: turn, mapped: 0.14)
                x += range.z * dice.next(0.8, 1.15)
            }
        }

        // Mesas and buttes with their fallen rock: x, z, radius, height.
        let hills: [SIMD4<Float>] = [SIMD4<Float>(-14, -116, 8.5, 15), SIMD4<Float>(11.5, -97, 3.4, 11.5), SIMD4<Float>(31, -138, 12, 13), SIMD4<Float>(-48, -128, 13, 12)]
        let block = desertGrit()
        for (i, one) in hills.enumerated() {
            desertMesa(&mesas, SIMD3<Float>(one.x, -0.9, one.y), one.z, one.w, cols: 40, seed: Float(i) * 2.3 + 0.7)
            for _ in 0..<32 {
                let angle = dice.next(0, 6.28), out = dice.next(1.35, 1.95)
                let size = dice.next(0.25, 0.9) * (2.1 - out)
                let x = one.x + cos(angle) * one.z * out, z = one.y - sin(angle) * one.z * out
                let up: Float = max(0, 1.75 - out) * one.w * 0.33
                let turn = simd_quatf(angle: dice.next(0, 6.28), axis: simd_normalize(SIMD3<Float>(0.4, 1, 0.3)))
                mesas.add(block, at: SIMD3<Float>(x, desertHeight(x, z) + up, z), scale: SIMD3<Float>(size, size * 0.75, size), turn: turn, mapped: 0.2)
            }
        }
        let beyond: [SIMD4<Float>] = [SIMD4<Float>(4, -255, 13, 25), SIMD4<Float>(-52, -275, 28, 23), SIMD4<Float>(62, -244, 22, 19), SIMD4<Float>(-128, -262, 30, 20), SIMD4<Float>(134, -282, 40, 26), SIMD4<Float>(34, -305, 5, 27)]
        for (i, one) in beyond.enumerated() {
            desertMesa(&farMesas, SIMD3<Float>(one.x, -1, one.y), one.z, one.w, cols: 22, seed: Float(i) * 1.9 + 4)
        }

        // MARK: The ground, last, so it knows what sits on it

        root.addChildNode(desertGround(spots, sand))
        // The dark wet sand round the pool, and the water.
        root.addChildNode(desertDisc(centre, from: 0.98, to: 1.24, height: 0.01, finish(sandTone * 0.46, rough: 0.36)))
        root.addChildNode(desertDisc(centre, from: 0, to: 1, height: 0.018, desertWater(desertEncoded(SIMD3<Float>(0.018, 0.13, 0.13) * light))))

        let near = SCNNode()
        for (mesh, material) in [(stones, stone), (cactus, cactusSkin), (trunks, bark), (drift, wood), (leaves, green), (dry, straw)] {
            near.addChildNode(SCNNode(geometry: mesh.geometry(material)))
        }
        root.addChildNode(near)
        for (mesh, material) in [(plates, crust), (dunes, sand), (mesas, cliff), (farMesas, farCliff)] {
            root.addChildNode(SCNNode(geometry: mesh.geometry(material)))
        }

        settle(root)
        // Only what stands close throws a shadow, so the shadow picture stays sharp.
        near.enumerateHierarchy { node, _ in node.castsShadow = true }
        // The sky picture takes screen colours, so the linear palette is encoded first. That way it meets the haze without a seam.
        return Built(node: root, sky: sky(top: desertEncoded(p.top), low: desertEncoded(p.low), air: desertEncoded(air), night: p.night, clouds: 0),
                     air: OfficeColor(rgb: air).platformColor, airFrom: 24, airTo: p.night ? 500 : 390)
    }

    // MARK: Desert ground

    private static func desertSmooth(_ from: Float, _ to: Float, _ v: Float) -> Float {
        let t = max(0, min(1, (v - from) / (to - from)))
        return t * t * (3 - 2 * t)
    }

    /// How high the sand lies. Flat where Heron stands and at the pool; a low bank behind, where the others' rugs and rocks
    /// are set down a little higher; gentle swells further out.
    private static func desertHeight(_ x: Float, _ z: Float) -> Float {
        let behind: Float = desertSmooth(0.85, 1.85, -z) * (1 - desertSmooth(12.5, 15.5, -z))
        let bank: Float = 0.16 * behind * (1 - desertSmooth(4.6, 7, abs(x)))
        let from = sqrt(x * x + z * z)
        let pool = sqrt(pow((x + 5.5) / 7, 2) + pow((z + 21) / 3.6, 2))
        let dry: Float = desertSmooth(1.35, 1.9, pool)
        let ruffle: Float = 0.014 * sin(x * 2.3 + z * 0.9) * sin(z * 1.9 - x * 0.6) * desertSmooth(1, 2.6, from)
        let roll: Float = 0.07 * sin(x * 0.47 + 1.3) * sin(z * 0.39 + 0.4) * desertSmooth(5, 11, from)
        let far: Float = desertSmooth(30, 90, from)
        let swell: Float = far * (0.5 * sin(x * 0.061 + z * 0.023) * sin(z * 0.047 - 1) + 0.25 * sin(x * 0.13 - z * 0.09))
        return bank + (ruffle + roll + swell) * dry
    }

    /// The sand as one sheet with small cells near and wide ones far. Its colour changes in broad patches and darkens under things.
    private static func desertGround(_ spots: [SIMD4<Float>], _ material: SCNMaterial) -> SCNNode {
        var side: [Float] = [0]
        var x: Float = 0, step: Float = 0.4
        while x < 320 {
            if x >= 4 { step *= 1.15 }
            x += step
            side.append(x)
        }
        var xs: [Float] = side.dropFirst().reversed().map { -$0 }
        xs.append(contentsOf: side)
        var zs: [Float] = []
        var z: Float = 18
        step = 0.8
        while z > -390 {
            zs.append(z)
            if z > 6 { z -= 1.5 } else if z > -5 { z -= 0.34 } else if z > -18 { z -= 0.65 } else {
                step *= 1.15
                z -= step
            }
        }
        var mesh = DesertMesh()
        let wide = xs.count
        for atZ in zs {
            for atX in xs {
                let broad: Float = 0.09 * sin(atX * 0.37 + sin(atZ * 0.21) * 2) * sin(atZ * 0.29 + 1)
                let middle: Float = 0.06 * sin(atX * 1.3 + atZ * 0.7) * sin(atZ * 1.1 - atX * 0.4)
                var shade: Float = 0.98 + broad + middle
                for spot in spots {
                    let dx = atX - spot.x, dz = atZ - spot.y
                    let part = (dx * dx + dz * dz) / (spot.z * spot.z)
                    if part < 1 { shade *= 1 - spot.w * (1 - part) }
                }
                mesh.points.append(SIMD3<Float>(atX, desertHeight(atX, atZ), atZ))
                // Two metres to a picture.
                mesh.uvs.append(CGPoint(x: CGFloat(atX * 0.5), y: CGFloat(atZ * 0.5)))
                // Darker sand is a shade browner as well.
                mesh.colors.append(SIMD3<Float>(shade, shade * (0.985 + 0.015 * shade), shade * (0.97 + 0.03 * shade)))
            }
        }
        for j in 0..<(zs.count - 1) {
            for i in 0..<(wide - 1) {
                let a = UInt32(j * wide + i), b = a + 1, c = a + UInt32(wide), d = c + 1
                mesh.indices.append(contentsOf: [a, b, c, b, d, c])
            }
        }
        let node = SCNNode(geometry: mesh.geometry(material))
        node.renderingOrder = -1
        return node
    }

    /// Plates of dried mud over a round patch, ragged at its rim. Neighbours share their corners, so the cracks run on.
    private static func desertCracked(_ mesh: inout DesertMesh, _ patch: SIMD3<Float>, _ dice: inout Dice) {
        let cell: Float = 0.3
        func corner(_ i: Float, _ j: Float) -> SIMD3<Float> {
            let x = patch.x + i * cell + sin(i * 12.9 + j * 4.7 + patch.x) * cell * 0.3
            let z = patch.y + j * cell + sin(i * 5.3 + j * 9.1 + patch.y) * cell * 0.3
            return SIMD3<Float>(x, desertHeight(x, z) + 0.011, z)
        }
        let reach = Int(patch.z / cell) + 1
        for j in -reach...reach {
            for i in -reach...reach {
                let a = Float(i), b = Float(j)
                let from = sqrt(a * a + b * b) * cell / patch.z
                let ragged: Float = 1 + 0.25 * sin(atan2(b, a) * 3 + patch.x)
                let edge = from / ragged
                let chance = dice.next(0, 1)
                if edge > 1 || (edge > 0.65 && chance < (edge - 0.65) * 2.4) { continue }
                let rim: [SIMD3<Float>] = [
                    corner(a, b + 1), corner(a + 0.5, b + 1), corner(a + 1, b + 1), corner(a + 1, b + 0.5),
                    corner(a + 1, b), corner(a + 0.5, b), corner(a, b), corner(a, b + 0.5)]
                var middle = SIMD3<Float>(0, 0, 0)
                for one in rim { middle += one }
                middle /= 8
                // Gaps open wider toward the rim of the patch.
                let keep: Float = 0.94 - 0.22 * max(0, edge - 0.5)
                let shade = SIMD3<Float>(repeating: dice.next(0.9, 1.08))
                let heart = middle - SIMD3<Float>(0, 0.002, 0)
                for k in 0..<8 {
                    let one = middle + (rim[k] - middle) * keep
                    let two = middle + (rim[(k + 1) % 8] - middle) * keep
                    mesh.flat(heart, one, two, shade, mapped: 0.9)
                }
            }
        }
    }

    // MARK: Desert shapes

    /// Points and triangles of one surface, gathered before it becomes geometry. Counter-clockwise faces the viewer.
    private struct DesertMesh {
        var points: [SIMD3<Float>] = []
        var uvs: [CGPoint] = []
        /// Multiplies the surface's own colour at each point.
        var colors: [SIMD3<Float>] = []
        var indices: [UInt32] = []
        /// Pairs of points at the same place, which must share a normal.
        var seams: [(Int, Int)] = []

        /// One picture laid on a point from the side it faces most, at that many repeats a metre.
        static func lay(_ at: SIMD3<Float>, facing: SIMD3<Float>, _ repeats: Float) -> CGPoint {
            let n = simd_abs(facing)
            if n.y >= n.x && n.y >= n.z { return CGPoint(x: CGFloat(at.x * repeats), y: CGFloat(at.z * repeats)) }
            if n.x >= n.z { return CGPoint(x: CGFloat(at.z * repeats), y: CGFloat(at.y * repeats)) }
            return CGPoint(x: CGFloat(at.x * repeats), y: CGFloat(at.y * repeats))
        }

        /// A triangle with a flat face of its own.
        mutating func flat(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>, _ color: SIMD3<Float> = SIMD3<Float>(1, 1, 1), mapped: Float = 1) {
            let first = UInt32(points.count), facing = simd_cross(b - a, c - a)
            points.append(contentsOf: [a, b, c])
            uvs.append(contentsOf: [DesertMesh.lay(a, facing: facing, mapped), DesertMesh.lay(b, facing: facing, mapped), DesertMesh.lay(c, facing: facing, mapped)])
            colors.append(contentsOf: [color, color, color])
            indices.append(contentsOf: [first, first + 1, first + 2])
        }

        /// A sheet of `cols` by `rows` cells. It faces the way "along u" crossed with "along v" points.
        mutating func sheet(_ cols: Int, _ rows: Int, mapped: Float? = nil, color: SIMD3<Float> = SIMD3<Float>(1, 1, 1), point: (Float, Float) -> SIMD3<Float>) {
            let start = points.count, wide = cols + 1
            for j in 0...rows {
                for i in 0...cols {
                    let u = Float(i) / Float(cols), v = Float(j) / Float(rows)
                    let at = point(u, v)
                    points.append(at)
                    if let mapped {
                        uvs.append(CGPoint(x: CGFloat(at.x * mapped), y: CGFloat(at.z * mapped)))
                    } else {
                        uvs.append(CGPoint(x: CGFloat(u), y: CGFloat(v)))
                    }
                    colors.append(color)
                }
            }
            for j in 0..<rows {
                for i in 0..<cols {
                    let a = UInt32(start + j * wide + i), b = a + 1, c = a + UInt32(wide), d = c + 1
                    indices.append(contentsOf: [a, b, c, b, d, c])
                }
            }
        }

        /// A round limb along a path. With `ribs` it is fluted, darker in the grooves.
        mutating func tube(_ path: [SIMD3<Float>], _ radii: [Float], sides: Int, ribs: Int = 0, depth: Float = 0, repeatU: Float, repeatV: Float,
                           color: SIMD3<Float> = SIMD3<Float>(1, 1, 1)) {
            let start = points.count, wide = sides + 1, last = path.count - 1
            var keep = SIMD3<Float>(1, 0, 0), run: Float = 0
            for j in 0...last {
                let axis = simd_normalize(path[min(j + 1, last)] - path[max(j - 1, 0)])
                if j > 0 { run += simd_length(path[j] - path[j - 1]) }
                var first = keep - axis * simd_dot(keep, axis)
                if simd_length(first) < 0.05 { first = SIMD3<Float>(0, 0, 1) - axis * axis.z }
                first = simd_normalize(first)
                keep = first
                let second = simd_cross(first, axis)
                for i in 0...sides {
                    let angle = Float(i % sides) / Float(sides) * 2 * Float.pi
                    let wave: Float = ribs > 0 ? cos(angle * Float(ribs)) : 0
                    let out = first * cos(angle) - second * sin(angle)
                    points.append(path[j] + out * (radii[j] * (1 + depth * wave)))
                    uvs.append(CGPoint(x: CGFloat(Float(i) / Float(sides) * repeatU), y: CGFloat(run * repeatV)))
                    colors.append(color * (1 - depth * 1.6 * (1 - wave)))
                }
            }
            for j in 0..<last {
                for i in 0..<sides {
                    let a = UInt32(start + j * wide + i), b = a + 1, c = a + UInt32(wide), d = c + 1
                    indices.append(contentsOf: [a, b, c, b, d, c])
                }
            }
            for j in 0...last { seams.append((start + j * wide, start + j * wide + sides)) }
        }

        /// Puts a copy of another shape here. `mapped` lays the picture anew at the copy's true size;
        /// `grounded` darkens the underside, as a stone is where it meets the sand.
        mutating func add(_ other: DesertMesh, at: SIMD3<Float>, scale: SIMD3<Float>, turn: simd_quatf, tint: SIMD3<Float> = SIMD3<Float>(1, 1, 1),
                          mapped: Float? = nil, grounded: Bool = false) {
            let start = points.count, first = UInt32(start)
            for (i, one) in other.points.enumerated() {
                points.append(at + turn.act(one * scale))
                uvs.append(other.uvs[i])
                var shade: Float = 1
                if grounded { shade = 0.52 + 0.48 * max(0, min(1, (one.y + 0.35) / 0.8)) }
                colors.append(other.colors[i] * tint * shade)
            }
            indices.append(contentsOf: other.indices.map { $0 + first })
            seams.append(contentsOf: other.seams.map { ($0.0 + start, $0.1 + start) })
            guard let mapped else { return }
            var i = 0
            while i + 2 < other.indices.count {
                let a = start + Int(other.indices[i]), b = start + Int(other.indices[i + 1]), c = start + Int(other.indices[i + 2])
                let facing = simd_cross(points[b] - points[a], points[c] - points[a])
                for k in [a, b, c] { uvs[k] = DesertMesh.lay(points[k], facing: facing, mapped) }
                i += 3
            }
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
            let vertices: [SCNVector3] = points.map { SCNVector3($0) }
            let upright: [SCNVector3] = normals.map { n -> SCNVector3 in
                let length = simd_length(n)
                let unit = length > 0 ? n / length : SIMD3<Float>(0, 1, 0)
                return SCNVector3(unit)
            }
            var parts: [Float] = []
            parts.reserveCapacity(colors.count * 3)
            for one in colors { parts.append(contentsOf: [one.x, one.y, one.z]) }
            let data = parts.withUnsafeBufferPointer { Data(buffer: $0) }
            let size = MemoryLayout<Float>.size
            let tints = SCNGeometrySource(data: data, semantic: .color, vectorCount: colors.count, usesFloatComponents: true,
                                          componentsPerVector: 3, bytesPerComponent: size, dataOffset: 0, dataStride: size * 3)
            let shape = SCNGeometry(sources: [SCNGeometrySource(vertices: vertices), SCNGeometrySource(normals: upright), SCNGeometrySource(textureCoordinates: uvs), tints],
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
        mesh.sheet(64, 1, mapped: 0.4) { u, v in
            let angle = u * 2 * Float.pi
            let out = desertShore(angle) * (from + (to - from) * v)
            return centre + SIMD3<Float>(cos(angle) * out * 7, height, sin(angle) * out * 3.6)
        }
        return SCNNode(geometry: mesh.geometry(material))
    }

    /// A broken stone about one metre in radius: a lumpy ball with flat faces knocked off it.
    private static func desertRock(_ seed: Float, _ cols: Int, _ rows: Int) -> DesertMesh {
        var dice = Dice(UInt64(seed * 10))
        var cuts: [SIMD4<Float>] = []
        for _ in 0..<8 {
            let way = simd_normalize(SIMD3<Float>(dice.next(-1, 1), dice.next(-0.4, 1), dice.next(-1, 1)) + SIMD3<Float>(0.01, 0, 0))
            cuts.append(SIMD4<Float>(way.x, way.y, way.z, dice.next(0.62, 0.95)))
        }
        func point(_ i: Int, _ j: Int) -> SIMD3<Float> {
            let turn = Float(i % cols) / Float(cols) * 2 * Float.pi, up = Float(j) / Float(rows) * Float.pi
            let d = SIMD3<Float>(cos(turn) * sin(up), -cos(up), -sin(turn) * sin(up))
            // Waves over the direction, not over the sheet, so the two ends meet.
            let broad: Float = 0.24 * sin(d.x * 3.1 + seed) * sin(d.y * 2.7 + seed * 2)
            let fine: Float = 0.13 * sin(d.z * 5.3 + d.x * 4.1 + seed)
            var at = d * (1 + broad + fine)
            for cut in cuts {
                let way = SIMD3<Float>(cut.x, cut.y, cut.z)
                let over = simd_dot(at, way) - cut.w
                if over > 0 { at -= way * over }
            }
            return at
        }
        var mesh = DesertMesh()
        for j in 0..<rows {
            for i in 0..<cols {
                let a = point(i, j), b = point(i + 1, j), c = point(i, j + 1), d = point(i + 1, j + 1)
                if j > 0 { mesh.flat(a, b, c) }
                if j < rows - 1 { mesh.flat(b, d, c) }
            }
        }
        return mesh
    }

    /// A bit of grit or a fallen block: eight faces, one metre in radius.
    private static func desertGrit() -> DesertMesh {
        var mesh = DesertMesh()
        let round: [SIMD3<Float>] = [SIMD3<Float>(1, 0.1, 0.15), SIMD3<Float>(-0.1, -0.1, -0.85), SIMD3<Float>(-0.9, 0.15, 0.1), SIMD3<Float>(0.2, -0.05, 1)]
        let top = SIMD3<Float>(0.15, 0.85, -0.1), foot = SIMD3<Float>(0, -0.8, 0)
        for i in 0..<4 {
            mesh.flat(round[i], round[(i + 1) % 4], top)
            mesh.flat(round[(i + 1) % 4], round[i], foot)
        }
        return mesh
    }

    /// A clump of thin blades that lean out from one root.
    private static func desertTuft(seed: UInt64, blades: Int, tall: Float) -> DesertMesh {
        var dice = Dice(seed)
        var mesh = DesertMesh()
        for _ in 0..<blades {
            let turn = dice.next(0, 6.28), lean = dice.next(0.1, 0.55), high = tall * dice.next(0.55, 1.1)
            let out = SIMD3<Float>(cos(turn), 0, sin(turn))
            let across = SIMD3<Float>(-out.z, 0, out.x) * 0.018
            let root = out * dice.next(0, 0.14)
            let middle = root + out * (lean * high * 0.35) + SIMD3<Float>(0, high * 0.68, 0)
            let tip = root + out * (lean * high) + SIMD3<Float>(0, high, 0)
            let shade = SIMD3<Float>(repeating: dice.next(0.7, 1.2))
            mesh.flat(root - across, root + across, middle + across * 0.6, shade * 0.75)
            mesh.flat(root - across, middle + across * 0.6, middle - across * 0.6, shade * 0.75)
            mesh.flat(middle - across * 0.6, middle + across * 0.6, tip, shade)
        }
        return mesh
    }

    /// A dry bush about half a metre high: stems from one root, each forking into twigs.
    private static func desertBrush(seed: UInt64) -> DesertMesh {
        var dice = Dice(seed)
        var mesh = DesertMesh()
        func twig(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ thick: Float, _ shade: Float) {
            let side = simd_cross(b - a, SIMD3<Float>(0.3, 0.2, 1))
            let across = simd_normalize(side) * thick
            let tint = SIMD3<Float>(repeating: shade)
            mesh.flat(a - across, a + across, b, tint)
        }
        for _ in 0..<18 {
            let turn = dice.next(0, 6.28), reach = dice.next(0.06, 0.34), high = dice.next(0.18, 0.5)
            let out = SIMD3<Float>(cos(turn), 0, sin(turn))
            let root = out * dice.next(0, 0.05)
            let tip = out * reach + SIMD3<Float>(0, high, 0)
            let shade = dice.next(0.6, 1.25)
            twig(root, tip, 0.008, shade * 0.8)
            for k in 0..<3 {
                let from = root + (tip - root) * (0.35 + 0.22 * Float(k))
                let to = from + SIMD3<Float>(dice.next(-0.13, 0.13), dice.next(0.02, 0.17), dice.next(-0.13, 0.13))
                twig(from, to, 0.004, shade)
            }
        }
        return mesh
    }

    /// A weathered branch lying on the sand, crooked, with two stubs.
    private static func desertBranch(_ mesh: inout DesertMesh, _ at: SIMD3<Float>, _ heading: Float, _ long: Float, _ thick: Float, _ dice: inout Dice) {
        let way = SIMD3<Float>(cos(heading), 0, -sin(heading)), across = SIMD3<Float>(sin(heading), 0, cos(heading))
        var path: [SIMD3<Float>] = []
        var radii: [Float] = []
        for i in 0...8 {
            let t = Float(i) / 8
            let bend: Float = sin(t * 5.1 + heading) * long * 0.07 + dice.next(-0.025, 0.025) * long
            var one = at + way * (t * long) + across * bend
            one.y = desertHeight(one.x, one.z) + thick * 0.6 * (1 - t * 0.6) + thick * 1.4 * max(0, t - 0.65)
            path.append(one)
            radii.append(thick * (1 - 0.75 * t) * dice.next(0.85, 1.15))
        }
        mesh.tube(path, radii, sides: 7, repeatU: 2, repeatV: 1.5)
        for i in [3, 5] {
            let from = path[i]
            let side: Float = i == 3 ? 1 : -1
            let bend = from + (across * side + way) * (long * 0.1) + SIMD3<Float>(0, thick * 1.1, 0)
            let tip = bend + (across * side * 0.3 + way) * (long * 0.1) + SIMD3<Float>(0, thick * 1.3, 0)
            mesh.tube([from, bend, tip], [radii[i] * 0.65, radii[i] * 0.4, 0.004], sides: 5, repeatU: 1, repeatV: 1.5)
        }
    }

    /// A tall cactus: a fluted column with a round top, and arms that reach out and turn up.
    private static func desertSaguaro(_ mesh: inout DesertMesh, _ foot: SIMD3<Float>, _ tall: Float, _ arms: Int, _ dice: inout Dice) {
        let thick: Float = 0.055 * tall + 0.03
        var path: [SIMD3<Float>] = []
        var radii: [Float] = []
        let heights: [Float] = [0, 0.08, 0.22, 0.4, 0.58, 0.74, 0.86]
        for h in heights {
            path.append(foot + SIMD3<Float>(sin(h * 3 + foot.x) * 0.04, h * tall, 0))
            radii.append(thick * (0.9 + 0.14 * sin(h * 3.1)))
        }
        // The top is a dome.
        let end = path[path.count - 1], r = radii[radii.count - 1]
        let dome: [SIMD2<Float>] = [SIMD2<Float>(0.5, 0.9), SIMD2<Float>(0.8, 0.68), SIMD2<Float>(0.96, 0.38), SIMD2<Float>(1.04, 0.05)]
        for one in dome {
            path.append(end + SIMD3<Float>(0, tall * 0.14 * one.x, 0))
            radii.append(max(0.004, r * one.y))
        }
        mesh.tube(path, radii, sides: 44, ribs: 11, depth: 0.11, repeatU: 11, repeatV: 5)
        let spin = dice.next(-0.4, 0.4)
        for i in 0..<arms {
            // One arm each side, as seen from the front.
            let turn: Float = (i == 0 ? 0 : Float.pi) + spin
            let out = SIMD3<Float>(cos(turn), 0, -sin(turn))
            let low = dice.next(0.34, 0.52), up = dice.next(0.24, 0.36) * tall
            let from = foot + SIMD3<Float>(0, low * tall, 0)
            let reach = thick * 2.7, slim = thick * 0.68
            // Each point of the bend: how far out, and how far up.
            let bend: [SIMD2<Float>] = [SIMD2<Float>(0, 0), SIMD2<Float>(0.55, 0.06), SIMD2<Float>(0.9, 0.28), SIMD2<Float>(1, 0.65)]
            var limb: [SIMD3<Float>] = bend.map { one -> SIMD3<Float> in
                let sideways: SIMD3<Float> = out * (reach * one.x)
                return from + sideways + SIMD3<Float>(0, reach * one.y, 0)
            }
            let elbow = limb[limb.count - 1]
            let rise: [Float] = [0.45, 0.82, 0.93, 1, 1.03]
            for part in rise { limb.append(elbow + SIMD3<Float>(0, up * part, 0)) }
            let girth: [Float] = [slim * 0.75, slim * 0.85, slim * 0.95, slim, slim * 1.03, slim * 0.96, slim * 0.8, slim * 0.45, 0.004]
            mesh.tube(limb, girth, sides: 36, ribs: 9, depth: 0.11, repeatU: 9, repeatV: 5)
        }
    }

    /// A clump of flat oval pads that grow one out of another.
    private static func desertPear(_ mesh: inout DesertMesh, _ foot: SIMD3<Float>, _ size: Float, _ dice: inout Dice) {
        var pad = DesertMesh()
        // One pad, standing on its narrow end, one metre high.
        let along: [Float] = [0, 0.1, 0.28, 0.5, 0.72, 0.9, 1]
        let path: [SIMD3<Float>] = along.map { SIMD3<Float>(0, $0, 0) }
        let girth: [Float] = [0.06, 0.2, 0.33, 0.39, 0.34, 0.2, 0.004]
        pad.tube(path, girth, sides: 8, repeatU: 3, repeatV: 3)
        for stem in 0..<3 {
            var at = foot + SIMD3<Float>(Float(stem - 1) * 0.28 * size, -0.03, dice.next(-0.15, 0.15) * size)
            var lean = Float(1 - stem) * 0.45
            var high = size * dice.next(0.34, 0.44)
            for k in 0..<3 {
                let way = simd_quatf(angle: dice.next(-0.7, 0.7), axis: SIMD3<Float>(0, 1, 0)) * simd_quatf(angle: lean, axis: SIMD3<Float>(0, 0, 1))
                let shade = SIMD3<Float>(repeating: dice.next(0.85, 1.2))
                mesh.add(pad, at: at, scale: SIMD3<Float>(high, high, high * 0.3), turn: way, tint: shade)
                // The next pad grows from near this one's top.
                at += way.act(SIMD3<Float>(0, high * 0.9, 0))
                lean += dice.next(-0.7, 0.7)
                high *= k == 0 ? 0.85 : 0.7
            }
        }
    }

    /// Where the rib of a palm leaf is, from its stem (0) to its tip (1). It rises, then hangs.
    private static func desertRib(_ t: Float) -> SIMD3<Float> {
        SIMD3<Float>(2.7 * t, 1.25 * t - 1.75 * t * t, 0)
    }

    /// One palm leaf along +x: a rib and narrow leaflets to both sides, all real geometry.
    private static func desertFrond() -> DesertMesh {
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
                mesh.flat(a, b, tip, SIMD3<Float>(repeating: 0.85 + 0.3 * t))
            }
        }
        return mesh
    }

    /// A crescent dune: a rounded windward slope to +z, a sharp crest along x, a steep face to -z that eases at its foot.
    private static func desertDune(high: Float, long: Float, bend: Float) -> DesertMesh {
        func crest(_ u: Float) -> SIMD3<Float> {
            let side = u * 2 - 1
            let rise = pow(max(0, 1 - side * side), 0.9)
            let wave = 1 + 0.12 * sin(u * 11 + long) + 0.05 * sin(u * 23 + bend)
            return SIMD3<Float>((u - 0.5) * long, high * rise * wave, bend * (0.5 - side * side) + high * 0.22 * sin(u * 8 + high))
        }
        var mesh = DesertMesh()
        // Each face is a sheet of its own, so the light does not round the crest off.
        mesh.sheet(18, 6) { u, v in
            let top = crest(u)
            let back = (1 - v) * top.y * 3.9
            let lift = top.y * (0.25 * v + 0.75 * sin(v * Float.pi / 2))
            return SIMD3<Float>(top.x, lift, top.z + back)
        }
        mesh.sheet(18, 4, color: SIMD3<Float>(0.9, 0.86, 0.84)) { u, v in
            // v runs from the foot of the steep face up to the crest's far side, seen from -z.
            let top = crest(1 - u)
            let down = (1 - v) * top.y * 1.6
            let lift = top.y * (0.4 * v + 0.6 * v * v)
            return SIMD3<Float>(top.x, lift, top.z - down)
        }
        return mesh
    }

    /// A mesa: a skirt of fallen rock, then cliffs in hard and soft beds that jut and step back, split by gullies.
    private static func desertMesa(_ mesh: inout DesertMesh, _ foot: SIMD3<Float>, _ radius: Float, _ tall: Float, cols: Int, seed: Float) {
        // How far out and how high, from the ground to the middle of the flat top; and the colour of the bed above each step.
        let profile: [SIMD3<Float>] = [
            SIMD3<Float>(1.9, 0, 1.08), SIMD3<Float>(1.55, 0.1, 1.02), SIMD3<Float>(1.22, 0.25, 0.95), SIMD3<Float>(1.04, 0.33, 0.78),
            SIMD3<Float>(1.0, 0.45, 1.1), SIMD3<Float>(1.06, 0.462, 1.2), SIMD3<Float>(1.05, 0.5, 0.62), SIMD3<Float>(0.95, 0.505, 0.9),
            SIMD3<Float>(0.935, 0.6, 1.05), SIMD3<Float>(0.93, 0.66, 0.72), SIMD3<Float>(0.99, 0.672, 1.16), SIMD3<Float>(0.97, 0.7, 0.68),
            SIMD3<Float>(0.87, 0.706, 0.98), SIMD3<Float>(0.85, 0.8, 0.82), SIMD3<Float>(0.845, 0.86, 0.66), SIMD3<Float>(0.9, 0.872, 1.18),
            SIMD3<Float>(0.885, 0.93, 0.94), SIMD3<Float>(0.8, 0.975, 1.04), SIMD3<Float>(0.5, 1, 1.0), SIMD3<Float>(0.02, 1.012, 1.0)]
        func point(_ i: Int, _ k: Int) -> SIMD3<Float> {
            let angle = Float(i % cols) / Float(cols) * 2 * Float.pi
            let step = profile[k]
            let lobes: Float = 0.17 * sin(angle * 3 + seed) + 0.1 * sin(angle * 5 + seed * 2.7)
            let crack: Float = max(0, sin(angle * 11 + seed * 5 + 2 * sin(angle * 4 + seed)))
            // Gullies cut the cliffs; on the skirt they are shallow fans.
            let cut: Float = step.y > 0.3 && step.x > 0.6 ? 0.11 * crack * crack : 0.035 * crack
            let chip: Float = 0.035 * sin(Float(i % cols) * 7.3 + Float(k) * 3.1 + seed)
            let r = radius * step.x * (1 + lobes - cut + chip)
            let sag: Float = step.y > 0.05 ? 0.018 * sin(angle * 7 + Float(k) * 1.7 + seed) : 0
            return foot + SIMD3<Float>(cos(angle) * r, tall * (step.y + sag), -sin(angle) * r)
        }
        let around = radius * 2 * Float.pi / Float(cols)
        for k in 0..<(profile.count - 1) {
            let bed = profile[k].z
            for i in 0..<cols {
                let a = point(i, k), b = point(i + 1, k), c = point(i, k + 1), d = point(i + 1, k + 1)
                // Dark streaks run down the faces here and there.
                let streak: Float = 1 - 0.13 * max(0, sin(Float(i % cols) * 2.9 + seed * 3))
                let shade = SIMD3<Float>(bed * streak, bed * streak * (0.94 + 0.06 * bed), bed * streak * (0.9 + 0.1 * bed))
                let first = UInt32(mesh.points.count)
                let u = Float(i) * around / 7, next = Float(i + 1) * around / 7
                mesh.points.append(contentsOf: [a, b, c, b, d, c])
                let low = foot.y
                func lay(_ across: Float, _ at: SIMD3<Float>) -> CGPoint { CGPoint(x: CGFloat(across), y: CGFloat((at.y - low) / 7)) }
                mesh.uvs.append(contentsOf: [lay(u, a), lay(next, b), lay(u, c), lay(next, b), lay(next, d), lay(u, c)])
                for _ in 0..<6 { mesh.colors.append(shade) }
                mesh.indices.append(contentsOf: [first, first + 1, first + 2, first + 3, first + 4, first + 5])
            }
        }
    }

    // MARK: Desert surfaces

    /// Screen colour from linear light.
    private static func desertEncoded(_ v: SIMD3<Float>) -> SIMD3<Float> { shown(simd_max(v, SIMD3<Float>(repeating: 0))) }

    private static func desertLuma(_ v: SIMD3<Float>) -> Float { simd_dot(v, SIMD3<Float>(0.2126, 0.7152, 0.0722)) }

    /// A colour with some of its strength taken out.
    private static func desertMuted(_ v: SIMD3<Float>, _ by: Float) -> SIMD3<Float> {
        simd_mix(v, SIMD3<Float>(repeating: desertLuma(v)), SIMD3<Float>(repeating: by))
    }

    /// Firm sand, two metres to a picture: wind ripples some eight centimetres apart, coarse grains gathered in the
    /// troughs, and small dark and pale stones.
    private static func desertSand(_ tone: SIMD3<Float>) -> SCNMaterial {
        let side = 512
        func ripple(_ x: Int, _ y: Int) -> Float {
            let bend: Float = noise(x, y, side: side, cells: 5, seed: 3) * 2.1 + noise(x, y, side: side, cells: 19, seed: 4) * 0.5
            let phase: Float = Float(y) / Float(side) * 22 + bend
            let part = phase - phase.rounded(.down)
            // A long rise and a short drop, as the wind leaves them.
            let wave: Float = part < 0.68 ? part / 0.68 : (1 - part) / 0.32
            let strength: Float = desertSmooth(0.22, 0.72, noise(x, y, side: side, cells: 4, seed: 8))
            return wave * (0.25 + 0.75 * strength)
        }
        return textured(side: side, across: 1, along: 1, relief: 2.2, height: { x, y in
            let grain: Float = noise(x, y, side: side, cells: 190, seed: 5)
            let pebble: Float = max(0, noise(x, y, side: side, cells: 72, seed: 9) - 0.78) * 2.2
            return 0.12 + 0.5 * ripple(x, y) + 0.13 * grain + pebble
        }, color: { x, y, h in
            let speck: Float = (noise(x, y, side: side, cells: 230, seed: 6) - 0.5) * 0.14
            let patch: Float = (noise(x, y, side: side, cells: 7, seed: 7) - 0.5) * 0.07
            let stoneHere: Float = noise(x, y, side: side, cells: 72, seed: 9)
            var shade: Float = 0.9 + 0.13 * min(h, 0.8) + speck + patch
            if stoneHere > 0.81 { shade *= noise(x, y, side: side, cells: 11, seed: 10) > 0.5 ? 0.76 : 1.1 }
            return tone * shade
        }, rough: { x, y, h in 0.98 - 0.1 * min(h, 1) - 0.08 * noise(x, y, side: side, cells: 130, seed: 11) })
    }

    /// Dried mud: pale, fine-grained, with hair cracks.
    private static func desertCrust(_ tone: SIMD3<Float>) -> SCNMaterial {
        let side = 256
        func hair(_ x: Int, _ y: Int) -> Float {
            let n = noise(x, y, side: side, cells: 9, seed: 61) * 0.75 + noise(x, y, side: side, cells: 31, seed: 62) * 0.25
            return max(0, 1 - abs(n - 0.5) * 28)
        }
        return textured(side: side, across: 1, along: 1, relief: 1.5, height: { x, y in
            0.5 + 0.25 * noise(x, y, side: side, cells: 60, seed: 63) - 0.4 * hair(x, y)
        }, color: { x, y, h in
            let mottle: Float = (noise(x, y, side: side, cells: 6, seed: 64) - 0.5) * 0.12
            let shade: Float = 0.86 + 0.24 * h + mottle
            return tone * shade
        }, rough: { _, _, h in 0.97 - 0.1 * h })
    }

    /// Still, dark teal water with a faint stir on it.
    private static func desertWater(_ tone: SIMD3<Float>) -> SCNMaterial {
        let side = 128
        return textured(side: side, across: 1, along: 1, relief: 0.35, height: { x, y in
            noise(x, y, side: side, cells: 9, seed: 21) * 0.7 + noise(x, y, side: side, cells: 23, seed: 22) * 0.3
        }, color: { _, _, _ in tone }, rough: { _, _, _ in 0.08 })
    }

    /// Sandstone up close: beds of slightly different colour, pitted all over.
    private static func desertStone(_ tone: SIMD3<Float>) -> SCNMaterial {
        let side = 256
        return textured(side: side, across: 1, along: 1, relief: 2, height: { x, y in
            let lump: Float = noise(x, y, side: side, cells: 9, seed: 31)
            let pit: Float = noise(x, y, side: side, cells: 48, seed: 32)
            let grain: Float = noise(x, y, side: side, cells: 120, seed: 34)
            return 0.5 * lump + 0.32 * pit + 0.18 * grain
        }, color: { x, y, h in
            let sway: Float = noise(x, y, side: side, cells: 4, seed: 33) * 3
            let bed: Float = sin(Float(y) / Float(side) * 2 * Float.pi * 7 + sway) * 0.09
            let shade: Float = 0.7 + 0.55 * h + bed
            return tone * shade
        }, rough: { _, _, h in 0.97 - 0.14 * h })
    }

    /// A cliff face, seven metres to a picture: thin level beds, upright joints and weathering.
    private static func desertStrata(_ tone: SIMD3<Float>) -> SCNMaterial {
        let side = 256
        func joint(_ x: Int, _ y: Int) -> Float {
            let wander = Int(noise(x, y, side: side, cells: 6, seed: 70) * 12)
            let n = noise(x + wander, 0, side: side, cells: 13, seed: 71)
            return max(0, 1 - abs(n - 0.5) * 14)
        }
        func bed(_ x: Int, _ y: Int) -> Float {
            let sway: Float = noise(x, y, side: side, cells: 3, seed: 72) * 1.6
            let at = Float(y) / Float(side) * 2 * Float.pi
            return 0.6 * sin(at * 11 + sway) + 0.4 * sin(at * 29 + sway * 2)
        }
        return textured(side: side, across: 1, along: 1, relief: 2.2, height: { x, y in
            let rough: Float = noise(x, y, side: side, cells: 38, seed: 73)
            return 0.5 + 0.18 * bed(x, y) + 0.25 * rough - 0.3 * joint(x, y)
        }, color: { x, y, h in
            let stain: Float = (noise(x, y, side: side, cells: 5, seed: 74) - 0.5) * 0.2
            let shade: Float = 0.78 + 0.4 * h + 0.1 * bed(x, y) + stain
            return tone * shade
        }, rough: { _, _, h in 0.98 - 0.1 * h })
    }

    /// Cactus skin, one picture to a rib: waxy green with tufts of pale spines down the ridge, which is at the sides.
    private static func desertSkin(_ tone: SIMD3<Float>) -> SCNMaterial {
        let side = 128
        func spine(_ x: Int, _ y: Int) -> Float {
            let across = Float(min(x, side - x)) / 7, down = Float(y % 32 - 16) / 6
            return max(0, 1 - across * across - down * down)
        }
        return textured(side: side, across: 1, along: 1, relief: 1.2, height: { x, y in
            0.4 + 0.15 * noise(x, y, side: side, cells: 40, seed: 81) + 0.45 * spine(x, y)
        }, color: { x, y, _ in
            let mottle: Float = 0.85 + 0.3 * noise(x, y, side: side, cells: 6, seed: 82)
            let skin = tone * mottle
            // The spines are straw-pale, as bright as the hour allows.
            let pale = tone.y * 1.9
            let dot: Float = min(1, spine(x, y) * 1.6)
            return simd_mix(skin, SIMD3<Float>(pale * 1.1, pale, pale * 0.75), SIMD3<Float>(repeating: dot))
        }, rough: { x, y, _ in 0.62 + 0.3 * spine(x, y) })
    }

    /// Wood the sun has bleached: long grain and splits.
    private static func desertDriftwood(_ tone: SIMD3<Float>) -> SCNMaterial {
        let side = 128
        func grain(_ x: Int, _ y: Int) -> Float {
            let wander = x + Int(noise(x, y, side: side, cells: 4, seed: 90) * 9)
            let broad = noise(wander, 0, side: side, cells: 27, seed: 91)
            let fine = noise(wander, y, side: side, cells: 40, seed: 92)
            return broad * 0.75 + fine * 0.25
        }
        return textured(side: side, across: 1, along: 1, relief: 2, height: { x, y in grain(x, y) }, color: { x, y, h in
            let weather: Float = 0.9 + 0.2 * noise(x, y, side: side, cells: 5, seed: 93)
            let shade: Float = (0.62 + 0.75 * h) * weather
            return tone * shade
        }, rough: { _, _, _ in 0.9 })
    }

    /// Palm bark: rows of old leaf stubs.
    private static func desertBark(_ light: Float) -> SCNMaterial {
        let side = 128
        // Screen colours, dimmed with the hour.
        let dim = pow(light, 1 / 2.2)
        return textured(side: side, across: 1, along: 1, relief: 1.8, height: { x, y in
            let row = y * 4 / side
            let shifted = x + (row % 2) * 8
            let across = Float(shifted % 16) / 16, down = Float(y % 32) / 32
            let stub: Float = (1 - abs(across - 0.5) * 1.4) * down
            return 0.8 * stub + 0.2 * noise(x, y, side: side, cells: 32, seed: 41)
        }, color: { _, _, h in (SIMD3<Float>(0.28, 0.2, 0.13) + SIMD3<Float>(0.24, 0.19, 0.12) * h) * dim }, rough: { _, _, _ in 0.92 })
    }
}
