import CoreGraphics
import Foundation
import SceneKit
import simd

/// The surroundings of a place as real 3D: a floor with a surface, things that stand at their true distance, a sky, and air
/// that gets thicker with distance. The camera focuses on whoever it looks at, so what is far is soft, as behind someone on a
/// video call. A place without an entry here keeps its painted backdrop.
@MainActor
public enum PlaceScenery {
    public struct Built {
        /// Everything that stands there. Nothing in it casts a shadow or can be tapped.
        public let node: SCNNode
        /// The whole sky, as a picture wrapped around the world.
        public let sky: CGImage
        /// The colour things fade to with distance.
        public let air: PlatformColor
        public let airFrom: CGFloat, airTo: CGFloat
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

    public static func has(_ scene: String) -> Bool { builders[scene] != nil }

    /// `colors` are the place's eight CSS colours for that hour.
    public static func build(_ scene: String, hour: String, colors: [String]) -> Built? {
        guard let builder = builders[scene] else { return nil }
        guard colors.count >= 8 else { return nil }
        return builder(Palette(hour: hour, colors: colors.map { OfficeColor(css: $0).rgb }))
    }

    /// The height of the water the characters stand in.
    public static let waterLevel: Float = 0.17

    /// Call last on a place's root: nothing of the surroundings casts a shadow, so the shadow picture stays sharp for the characters.
    static func settle(_ root: SCNNode) {
        root.enumerateHierarchy { node, _ in
            node.castsShadow = false
            node.categoryBitMask = 1
        }
    }

    // MARK: Surfaces

    /// A picture that repeats `x` times across and `y` times along. SceneKit's own numbers differ between iPhone and Mac.
    static func scale(_ x: Float, _ y: Float) -> SCNMatrix4 { SCNMatrix4(simd_float4x4(diagonal: SIMD4<Float>(x, y, 1, 1))) }

    /// A drawn picture of `size` pixels, with its origin at the top left.
    static func picture(_ size: CGSize, _ draw: (CGContext) -> Void) -> CGImage {
        let width = Int(size.width), height = Int(size.height)
        if let c = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
            c.translateBy(x: 0, y: size.height)
            c.scaleBy(x: 1, y: -1)
            draw(c)
            if let made = c.makeImage() { return made }
        }
        return image([0, 0, 0, 255], 1)!
    }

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
            slot.contentsTransform = PlaceScenery.scale(1.0 / 3, 1.0 / 3)
            (slot.wrapS, slot.wrapT) = (.repeat, .repeat)
            slot.mipFilter = .linear
            slot.maxAnisotropy = 8
        }
        sheet.materials = [surface]
        let node = SCNNode(geometry: sheet)
        node.simdPosition = SIMD3(0, PlaceScenery.waterLevel, 0)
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
    static func sky(top: SIMD3<Float>, low: SIMD3<Float>, air: SIMD3<Float>, night: Bool, clouds: Int) -> CGImage {
        let size = CGSize(width: 1024, height: 512)
        return picture(size) { c in
            let space = CGColorSpaceCreateDeviceRGB()
            func ui(_ v: SIMD3<Float>, _ alpha: CGFloat = 1) -> CGColor { CGColor(srgbRed: CGFloat(v.x), green: CGFloat(v.y), blue: CGFloat(v.z), alpha: alpha) }
            let deep = simd_mix(top, top * 0.72, SIMD3(repeating: 0.6))
            if let fall = CGGradient(colorsSpace: space, colors: [ui(deep), ui(top), ui(low), ui(air), ui(air * 0.8)] as CFArray, locations: [0, 0.26, 0.485, 0.52, 1]) {
                c.drawLinearGradient(fall, start: .zero, end: CGPoint(x: 0, y: size.height), options: [])
            }
            var dice = Dice(5)
            if night {
                for _ in 0..<420 {
                    let s = CGFloat(dice.next(0.6, 1.8))
                    c.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: CGFloat(dice.next(0.25, 0.9))))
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
            slot.contentsTransform = PlaceScenery.scale(across, along)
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
