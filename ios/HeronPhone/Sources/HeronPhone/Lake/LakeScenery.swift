#if os(iOS)
import HeronAvatar
import HeronPlaces
import SceneKit
import UIKit

/// The surroundings of a place as real 3D: a floor with a surface, things that stand at their true distance, a sky, and air
/// that gets thicker with distance. The camera focuses on whoever it looks at, so what is far is soft, as behind someone on a
/// video call. A place without an entry here keeps its painted backdrop.
@MainActor
enum LakeScenery {
    struct Built {
        /// Everything that stands there. Nothing in it casts a shadow or can be tapped.
        let node: SCNNode
        /// The whole sky, as a picture wrapped around the world.
        let sky: UIImage
        /// The colour things fade to with distance.
        let air: UIColor
        let airFrom: CGFloat, airTo: CGFloat
    }

    /// What a place is built from: the hour, and the place's own colours for it as the painted backdrop uses them
    /// (0 sky above, 1 sky at the horizon, 2 sun or clouds, 3 far ridge, 4 near ridge, 5 and 6 the ground, 7 what grows in front).
    struct Palette {
        let hour: String
        let colors: [SIMD3<Float>]
        var night: Bool { hour == "night" }
        var top: SIMD3<Float> { colors[0] }
        var low: SIMD3<Float> { colors[1] }
        var far: SIMD3<Float> { colors[3] }
        var near: SIMD3<Float> { colors[4] }
        var ground: SIMD3<Float> { colors[6] }
    }

    /// The places that stand in 3D, each built in a file of its own.
    private static let builders: [String: @MainActor (Palette) -> Built] = [
        "city": city, "snow": snow, "desert": desert, "space": moon, "lake": lake, "beach": beach, "forest": forest, "garden": garden,
    ]

    static func has(_ scene: String) -> Bool { builders[scene] != nil }

    static func build(_ scene: String, hour: String) -> Built? {
        guard let builder = builders[scene] else { return nil }
        let colors = PlaceBook.shared.scenes[scene]?.colors[hour] ?? PlaceBook.shared.scenes[scene]?.colors["day"] ?? []
        guard colors.count >= 8 else { return nil }
        return builder(Palette(hour: hour, colors: colors.map { OfficeColor(css: $0).rgb }))
    }

    /// Call last on a place's root: nothing of the surroundings casts a shadow, so the shadow picture stays sharp for the characters.
    static func settle(_ root: SCNNode) {
        root.enumerateHierarchy { node, _ in
            node.castsShadow = false
            node.categoryBitMask = 1
        }
    }

    // MARK: City rooftop

    /// A roof terrace of stone slabs behind a glass rail, some forty metres up, and the town around it.
    private static func city(_ p: Palette) -> Built {
        let hour = p.hour, top = p.top, low = p.low, far = p.far
        let night = p.night, lit: Float = switch hour { case "night": 0.55; case "dusk": 0.42; case "dawn": 0.16; default: 0.03 }
        var dice = Dice(7)
        let root = SCNNode()

        // The terrace. It takes the characters' shadows.
        let deck = SCNPlane(width: 44, height: 30)
        deck.materials = [slabs(night: night)]
        let floor = SCNNode(geometry: deck)
        floor.simdEulerAngles = SIMD3(-.pi / 2, 0, 0)
        floor.simdPosition = SIMD3(0, 0, 2)
        floor.renderingOrder = -1
        root.addChildNode(floor)

        // Its edge: a low wall, glass above it, posts and a rail.
        let edge: Float = -13
        let concrete = finish(SIMD3(0.63, 0.61, 0.58), rough: 0.82)
        root.addChildNode(box(44, 0.46, 0.34, concrete, at: SIMD3(0, 0.23, edge - 0.17)))
        let steel = finish(SIMD3(0.72, 0.73, 0.75), rough: 0.32, metal: 1)
        root.addChildNode(box(44, 0.05, 0.09, steel, at: SIMD3(0, 1.3, edge - 0.17)))
        for i in -11...11 { root.addChildNode(box(0.05, 0.84, 0.05, steel, at: SIMD3(Float(i) * 2, 0.88, edge - 0.17))) }
        let glass = finish(SIMD3(0.78, 0.9, 0.95), rough: 0.04)
        glass.transparency = 0.16
        glass.isDoubleSided = true
        glass.writesToDepthBuffer = false
        let pane = box(44, 0.8, 0.015, glass, at: SIMD3(0, 0.87, edge - 0.17))
        pane.renderingOrder = 1
        root.addChildNode(pane)

        // The town. Rows further away are wider, taller and fewer to a metre, and the air takes them one by one.
        let faces = (0..<4).map { facade(seed: UInt64($0) + 11, lit: lit, night: night, tone: [SIMD3<Float>(0.63, 0.65, 0.69), SIMD3(0.72, 0.68, 0.62), SIMD3(0.33, 0.39, 0.47), SIMD3(0.52, 0.5, 0.52)][$0]) }
        let roof = finish(SIMD3(0.36, 0.36, 0.38), rough: 0.9)
        let beacon = SCNMaterial()
        beacon.lightingModel = .constant
        beacon.diffuse.contents = UIColor(red: 1, green: 0.22, blue: 0.16, alpha: 1)
        let below: Float = -42
        for (row, away) in [Float(26), 40, 58, 82, 112, 150, 196].enumerated() {
            let reach = away * 1.05 + 14
            var x = -reach
            while x < reach {
                let wide = dice.next(7, 15) * (1 + Float(row) * 0.12), deep = dice.next(8, 16)
                // Nearer roofs are mostly below the terrace, so the eye goes over them. Further back they rise.
                let over = row < 2 ? dice.next(-22, 7) : dice.next(-10, 16 + Float(row) * 11) * (dice.next(0, 1) < 0.2 ? 1.5 : 1)
                let tall = over - below
                let one = SCNBox(width: CGFloat(wide), height: CGFloat(tall), length: CGFloat(deep), chamferRadius: 0)
                let face = faces[Int(dice.next(0, 3.999))].copy() as! SCNMaterial
                // One window is about 1.6 m wide and a floor 3.2 m high. A picture holds eight by eight.
                let repeatX = max(1, (wide / 12.8).rounded()), repeatY = max(1, (tall / 25.6).rounded())
                for slot in [face.diffuse, face.emission, face.roughness] {
                    slot.contentsTransform = SCNMatrix4MakeScale(repeatX, repeatY, 1)
                    (slot.wrapS, slot.wrapT) = (.repeat, .repeat)
                }
                one.materials = [face, face, face, face, roof, roof]
                let node = SCNNode(geometry: one)
                node.simdPosition = SIMD3(x + wide / 2, below + tall / 2, edge - away - deep / 2 + dice.next(-4, 4))
                node.simdEulerAngles = SIMD3(0, dice.next(-0.05, 0.05), 0)
                root.addChildNode(node)
                // Something on the roof: a plant room, and on the tall ones a mast with a light.
                if dice.next(0, 1) < 0.6 {
                    let hut = box(wide * dice.next(0.25, 0.5), dice.next(1.2, 3), deep * 0.4, roof, at: SIMD3(dice.next(-wide, wide) * 0.2, tall / 2 + 1, 0))
                    node.addChildNode(hut)
                }
                if over > 24 {
                    node.addChildNode(box(0.18, 7, 0.18, steel, at: SIMD3(0, tall / 2 + 3.5, 0)))
                    if hour != "day" { node.addChildNode(box(0.5, 0.5, 0.5, beacon, at: SIMD3(0, tall / 2 + 7.2, 0))) }
                }
                x += wide + dice.next(1.5, 7)
            }
        }
        // The streets far below, so no sky shows between the houses.
        let streets = SCNPlane(width: 700, height: 500)
        streets.materials = [finish(night ? SIMD3(0.05, 0.06, 0.09) : SIMD3(0.3, 0.31, 0.33), rough: 1)]
        let ground = SCNNode(geometry: streets)
        ground.simdEulerAngles = SIMD3(-.pi / 2, 0, 0)
        ground.simdPosition = SIMD3(0, below, edge - 200)
        root.addChildNode(ground)

        settle(root)
        let air = simd_mix(low, far, SIMD3(repeating: 0.45))
        return Built(node: root, sky: sky(top: shown(top), low: shown(low), air: shown(air), night: night, clouds: hour == "night" ? 0 : 9),
                     air: OfficeColor(rgb: air).platformColor, airFrom: 30, airTo: night ? 330 : 260)
    }

    // MARK: Surfaces

    static func finish(_ color: SIMD3<Float>, rough: Float, metal: Float = 0) -> SCNMaterial {
        let material = SCNMaterial()
        material.lightingModel = .physicallyBased
        material.diffuse.contents = OfficeColor(rgb: color).platformColor
        material.roughness.contents = NSNumber(value: rough)
        material.metalness.contents = NSNumber(value: metal)
        return material
    }

    static func box(_ w: Float, _ h: Float, _ d: Float, _ material: SCNMaterial, at: SIMD3<Float>) -> SCNNode {
        let shape = SCNBox(width: CGFloat(w), height: CGFloat(h), length: CGFloat(d), chamferRadius: 0)
        shape.materials = [material]
        let node = SCNNode(geometry: shape)
        node.simdPosition = at
        return node
    }

    /// Stone slabs, four by four to a picture of 2.4 m: each a little different in tone, speckled, with joints that sit deeper.
    private static func slabs(night: Bool) -> SCNMaterial {
        let side = 512, slab = side / 4, joint = 3
        var dice = Dice(3)
        let tones = (0..<16).map { _ in dice.next(-0.035, 0.035) }
        var color = [UInt8](repeating: 255, count: side * side * 4), bump = [UInt8](repeating: 255, count: side * side * 4), rough = [UInt8](repeating: 255, count: side * side * 4)
        // How deep a point lies: 0 in a joint, 1 on a slab.
        func level(_ x: Int, _ y: Int) -> Float {
            let a = (x % side + side) % side % slab, b = (y % side + side) % side % slab
            let near = Float(min(a, slab - 1 - a, b, slab - 1 - b))
            return min(1, max(0, (near - Float(joint) + 2) / 4))
        }
        for y in 0..<side {
            for x in 0..<side {
                let i = (y * side + x) * 4, up = level(x, y)
                let speck = dice.next(-0.022, 0.022), tone = tones[(y / slab) * 4 + x / slab] + speck
                let stone = SIMD3<Float>(0.73, 0.7, 0.655) + SIMD3(repeating: tone)
                let shown = simd_mix(SIMD3<Float>(0.36, 0.35, 0.33), stone, SIMD3(repeating: up))
                (color[i], color[i + 1], color[i + 2]) = (byte(shown.x), byte(shown.y), byte(shown.z))
                let slope = SIMD3<Float>(level(x - 1, y) - level(x + 1, y), level(x, y - 1) - level(x, y + 1), 0.55), n = simd_normalize(slope) * 0.5 + 0.5
                (bump[i], bump[i + 1], bump[i + 2]) = (byte(n.x), byte(n.y), byte(n.z))
                let r = byte(0.5 + speck * 3 + (1 - up) * 0.35)
                (rough[i], rough[i + 1], rough[i + 2]) = (r, r, r)
            }
        }
        let material = SCNMaterial()
        material.lightingModel = .physicallyBased
        material.metalness.contents = NSNumber(value: 0)
        for (slot, bytes) in [(material.diffuse, color), (material.normal, bump), (material.roughness, rough)] {
            slot.contents = image(bytes, side)
            slot.contentsTransform = SCNMatrix4MakeScale(44 / 2.4, 30 / 2.4, 1)
            (slot.wrapS, slot.wrapT) = (.repeat, .repeat)
            slot.mipFilter = .linear
            slot.maxAnisotropy = 8
        }
        material.normal.intensity = 0.8
        if night { material.multiply.contents = UIColor(red: 0.72, green: 0.76, blue: 0.9, alpha: 1) }
        return material
    }

    /// The front of a house: eight windows by eight floors. Some windows have the light on, more of them as it gets dark.
    private static func facade(seed: UInt64, lit: Float, night: Bool, tone: SIMD3<Float>) -> SCNMaterial {
        let side = 256, cell = side / 8
        var dice = Dice(seed)
        var color = [UInt8](repeating: 255, count: side * side * 4), glow = [UInt8](repeating: 255, count: side * side * 4), rough = [UInt8](repeating: 255, count: side * side * 4)
        let on = (0..<64).map { _ in dice.next(0, 1) < lit }, warm = (0..<64).map { _ in dice.next(0.75, 1.15) }
        let pane = night ? SIMD3<Float>(0.07, 0.09, 0.13) : SIMD3(0.3, 0.38, 0.47)
        for y in 0..<side {
            for x in 0..<side {
                let i = (y * side + x) * 4, a = x % cell, b = y % cell, which = (y / cell) * 8 + x / cell
                let isWindow = a >= 6 && a < cell - 6 && b >= 7 && b < cell - 9
                let lamp = isWindow && on[which]
                let shown = isWindow ? (lamp ? SIMD3<Float>(1, 0.86, 0.6) * warm[which] : pane + SIMD3(repeating: dice.next(-0.015, 0.015))) : tone + SIMD3(repeating: dice.next(-0.012, 0.012))
                (color[i], color[i + 1], color[i + 2]) = (byte(shown.x), byte(shown.y), byte(shown.z))
                let shine = lamp ? SIMD3<Float>(1, 0.8, 0.5) * warm[which] * (night ? 1 : 0.7) : .zero
                (glow[i], glow[i + 1], glow[i + 2]) = (byte(shine.x), byte(shine.y), byte(shine.z))
                let r = byte(isWindow ? 0.12 : 0.85)
                (rough[i], rough[i + 1], rough[i + 2]) = (r, r, r)
            }
        }
        let material = SCNMaterial()
        material.lightingModel = .physicallyBased
        material.metalness.contents = NSNumber(value: 0)
        for (slot, bytes) in [(material.diffuse, color), (material.emission, glow), (material.roughness, rough)] {
            slot.contents = image(bytes, side)
            slot.mipFilter = .linear
        }
        return material
    }

    /// Still water to the horizon at the height the characters stand in it. It mirrors them and whatever stands around,
    /// takes their shadows, and hides what is under it. `color` is the water's own, in linear light.
    static func water(_ color: SIMD3<Float>, mirror: CGFloat = 0.34) -> SCNNode {
        let sheet = SCNFloor()
        sheet.reflectivity = mirror
        sheet.reflectionFalloffEnd = 0
        // Half the sharpness is enough for a mirror that ripples, and costs a quarter.
        sheet.reflectionResolutionScaleFactor = 0.5
        let ripples = textured(across: 1, along: 1, relief: 0.6,
                               height: { x, y in noise(x, y, side: 256, cells: 6, seed: 21) * 0.6 + noise(x, y, side: 256, cells: 17, seed: 22) * 0.4 },
                               color: { _, _, _ in SIMD3<Float>(1, 1, 1) }, rough: { _, _, h in 0.06 + h * 0.08 })
        let surface = SCNMaterial()
        surface.lightingModel = .physicallyBased
        surface.diffuse.contents = OfficeColor(rgb: color).platformColor
        surface.metalness.contents = NSNumber(value: 0)
        surface.roughness.contents = ripples.roughness.contents
        surface.normal.contents = ripples.normal.contents
        surface.normal.intensity = 0.35
        for slot in [surface.normal, surface.roughness] {
            // One picture of ripples covers three metres.
            slot.contentsTransform = SCNMatrix4MakeScale(1.0 / 3, 1.0 / 3, 1)
            (slot.wrapS, slot.wrapT) = (.repeat, .repeat)
            slot.mipFilter = .linear
            slot.maxAnisotropy = 8
        }
        sheet.materials = [surface]
        let node = SCNNode(geometry: sheet)
        node.simdPosition = SIMD3(0, LakeWorld.water, 0)
        node.name = "water"
        return node
    }

    /// A colour of the palette, which is in linear light, as the screen shows it. Pictures are drawn in screen colours.
    static func shown(_ linear: SIMD3<Float>) -> SIMD3<Float> {
        func one(_ v: Float) -> Float { v <= 0.0031308 ? v * 12.92 : 1.055 * pow(max(v, 0), 1 / 2.4) - 0.055 }
        return SIMD3(one(linear.x), one(linear.y), one(linear.z))
    }

    /// The sky all around: deep above, pale at the horizon, with soft clouds low down. Below the horizon it is air.
    /// Its colours are screen colours: pass palette colours through `shown` first, or the sky is darker than the haze.
    static func sky(top: SIMD3<Float>, low: SIMD3<Float>, air: SIMD3<Float>, night: Bool, clouds: Int) -> UIImage {
        let size = CGSize(width: 1024, height: 512)
        let format = UIGraphicsImageRendererFormat()
        (format.scale, format.opaque) = (1, true)
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            let c = context.cgContext, space = CGColorSpaceCreateDeviceRGB()
            func ui(_ v: SIMD3<Float>, _ alpha: CGFloat = 1) -> CGColor { UIColor(red: CGFloat(v.x), green: CGFloat(v.y), blue: CGFloat(v.z), alpha: alpha).cgColor }
            let deep = simd_mix(top, top * 0.72, SIMD3(repeating: 0.6))
            if let fall = CGGradient(colorsSpace: space, colors: [ui(deep), ui(top), ui(low), ui(air), ui(air * 0.8)] as CFArray, locations: [0, 0.26, 0.485, 0.52, 1]) {
                c.drawLinearGradient(fall, start: .zero, end: CGPoint(x: 0, y: size.height), options: [])
            }
            var dice = Dice(5)
            if night {
                for _ in 0..<420 {
                    let s = CGFloat(dice.next(0.6, 1.8))
                    c.setFillColor(UIColor(white: 1, alpha: CGFloat(dice.next(0.25, 0.9))).cgColor)
                    c.fillEllipse(in: CGRect(x: CGFloat(dice.next(0, 1024)), y: CGFloat(dice.next(0, 215)), width: s, height: s))
                }
            }
            // A cloud is a handful of soft round puffs side by side, flat below.
            let white = simd_mix(low, SIMD3(repeating: 1), SIMD3(repeating: 0.75))
            for _ in 0..<clouds {
                let x = CGFloat(dice.next(0, 1024)), y = CGFloat(dice.next(150, 232)), wide = CGFloat(dice.next(60, 150))
                for _ in 0..<7 {
                    let r = wide * CGFloat(dice.next(0.16, 0.3)), at = CGPoint(x: x + CGFloat(dice.next(-0.5, 0.5)) * wide, y: y - CGFloat(dice.next(0, 0.5)) * r)
                    guard let puff = CGGradient(colorsSpace: space, colors: [ui(white, 0.5), ui(white, 0)] as CFArray, locations: [0, 1]) else { continue }
                    c.saveGState()
                    c.translateBy(x: at.x, y: at.y)
                    c.scaleBy(x: 1.7, y: 0.62)
                    c.drawRadialGradient(puff, startCenter: .zero, startRadius: 0, endCenter: .zero, endRadius: r, options: [])
                    c.restoreGState()
                    // The picture meets itself behind the viewer.
                    if at.x < 160 || at.x > 864 {
                        c.saveGState()
                        c.translateBy(x: at.x + (at.x < 160 ? 1024 : -1024), y: at.y)
                        c.scaleBy(x: 1.7, y: 0.62)
                        c.drawRadialGradient(puff, startCenter: .zero, startRadius: 0, endCenter: .zero, endRadius: r, options: [])
                        c.restoreGState()
                    }
                }
            }
        }
    }

    /// A ground or wall with a surface: colour, small bumps and how rough it is, all from one height at each point.
    /// `height` gives 0 to 1 for a point of the picture and must wrap around at `side`, since the picture repeats.
    /// `color` and `rough` get the point and its height. `across` and `along` say how often the picture repeats.
    static func textured(side: Int = 256, across: Float, along: Float, relief: Float = 1,
                         height: (Int, Int) -> Float, color: (Int, Int, Float) -> SIMD3<Float>, rough: (Int, Int, Float) -> Float) -> SCNMaterial {
        var tint = [UInt8](repeating: 255, count: side * side * 4), bump = tint, coarse = tint
        var high = [Float](repeating: 0, count: side * side)
        for y in 0..<side { for x in 0..<side { high[y * side + x] = height(x, y) } }
        func at(_ x: Int, _ y: Int) -> Float { high[((y + side) % side) * side + (x + side) % side] }
        for y in 0..<side {
            for x in 0..<side {
                let i = (y * side + x) * 4, h = at(x, y), c = color(x, y, h)
                (tint[i], tint[i + 1], tint[i + 2]) = (byte(c.x), byte(c.y), byte(c.z))
                let n = simd_normalize(SIMD3<Float>((at(x - 1, y) - at(x + 1, y)) * relief, (at(x, y - 1) - at(x, y + 1)) * relief, 0.5)) * 0.5 + 0.5
                (bump[i], bump[i + 1], bump[i + 2]) = (byte(n.x), byte(n.y), byte(n.z))
                let r = byte(rough(x, y, h))
                (coarse[i], coarse[i + 1], coarse[i + 2]) = (r, r, r)
            }
        }
        let material = SCNMaterial()
        material.lightingModel = .physicallyBased
        material.metalness.contents = NSNumber(value: 0)
        for (slot, bytes) in [(material.diffuse, tint), (material.normal, bump), (material.roughness, coarse)] {
            slot.contents = image(bytes, side)
            slot.contentsTransform = SCNMatrix4MakeScale(across, along, 1)
            (slot.wrapS, slot.wrapT) = (.repeat, .repeat)
            slot.mipFilter = .linear
            slot.maxAnisotropy = 8
        }
        return material
    }

    /// Smooth hills of noise that wrap around: the same at `x` and `x + side`. `cells` is how many bumps fit across.
    static func noise(_ x: Int, _ y: Int, side: Int, cells: Int, seed: UInt64 = 1) -> Float {
        func corner(_ cx: Int, _ cy: Int) -> Float {
            var h = UInt64(truncatingIfNeeded: (cx % cells + cells) % cells) &* 0x9E37_79B9 ^ UInt64(truncatingIfNeeded: (cy % cells + cells) % cells) &* 0x85EB_CA6B ^ seed &* 0xC2B2_AE35
            h = (h ^ (h >> 15)) &* 0x2C1B_3C6D
            h ^= h >> 12
            return Float(h & 0xFFFF) / 65535
        }
        let fx = Float(x) / Float(side) * Float(cells), fy = Float(y) / Float(side) * Float(cells)
        let x0 = Int(fx.rounded(.down)), y0 = Int(fy.rounded(.down)), tx = fx - Float(x0), ty = fy - Float(y0)
        let sx = tx * tx * (3 - 2 * tx), sy = ty * ty * (3 - 2 * ty)
        let top = corner(x0, y0) + (corner(x0 + 1, y0) - corner(x0, y0)) * sx, low = corner(x0, y0 + 1) + (corner(x0 + 1, y0 + 1) - corner(x0, y0 + 1)) * sx
        return top + (low - top) * sy
    }

    static func byte(_ v: Float) -> UInt8 { UInt8(max(0, min(255, (v * 255).rounded()))) }

    static func image(_ bytes: [UInt8], _ side: Int) -> CGImage? {
        guard let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
        return CGImage(width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    /// The same numbers every time, so a place looks the same on every phone and in every picture.
    struct Dice {
        private var state: UInt64
        init(_ seed: UInt64) { state = seed &* 0x9E37_79B9_7F4A_7C15 &+ 0x1234_5678 }
        mutating func next(_ from: Float, _ to: Float) -> Float {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return from + (to - from) * Float((state >> 40) & 0xFF_FFFF) / Float(0xFF_FFFF)
        }
    }
}
#endif
