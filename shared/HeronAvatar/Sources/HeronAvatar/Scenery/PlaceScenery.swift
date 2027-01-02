import CoreGraphics
import Foundation
import SceneKit
import os
import simd

/// The surroundings of a place as real 3D: a floor with a surface, things that stand at their true distance, a sky, and air
/// that gets thicker with distance. The camera focuses on whoever it looks at, so what is far is soft, as behind someone on a
/// video call. A place without an entry here keeps its painted backdrop.
///
/// Building one takes a tenth to half a second, so it belongs to no thread: `made` builds it away from the main one.
public enum PlaceScenery {
    public struct Built {
        /// Everything that stands there. Nothing in it can be tapped; only things near the characters cast shadows.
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
    private static let builders: [String: @Sendable (Palette) -> Built] = [
        "city": city, "snow": snow, "desert": desert, "space": moon, "lake": lake, "beach": beach, "forest": forest, "garden": garden,
    ]

    public static func has(_ scene: String) -> Bool { builders[scene] != nil }

    /// `colors` are the place's eight CSS colours for that hour.
    public static func build(_ scene: String, hour: String, colors: [String]) -> Built? {
        guard let builder = builders[scene] else { return nil }
        guard colors.count >= 8 else { return nil }
        return builder(Palette(hour: hour, colors: colors.map { OfficeColor(css: $0).rgb }))
    }

    /// A place with its light, ready to be put into a scene. `@unchecked`: whoever built it lets go of it here.
    public struct Made: @unchecked Sendable {
        public let built: Built
        public let light: Light?

        public init(built: Built, light: Light?) { (self.built, self.light) = (built, light) }
    }

    /// The same as `build` and `light`, without holding up whoever asks. `finish` is the last touch to the place, such as
    /// darkening it, and runs there too. nil where there is no such place.
    public static func made(_ scene: String, hour: String, colors: [String], finish: (@Sendable (SCNNode) -> Void)? = nil) async -> Made? {
        guard has(scene), colors.count >= 8 else { return nil }
        return await Task.detached(priority: .userInitiated) { () -> Made? in
            guard let built = build(scene, hour: hour, colors: colors) else { return nil }
            finish?(built.node)
            let made = Made(built: built, light: light(scene, hour: hour, colors: colors))
            // SceneKit keeps the changes of each thread apart until they are handed over.
            SCNTransaction.flush()
            return made
        }.value
    }

    // MARK: The light of a place

    /// How a place lights whoever stands in it at one hour. Without it the characters keep the light of a photo studio, whose
    /// pale warm room shows as the same bright edge round their fur on a snowfield at night as on a desert at noon.
    /// `@unchecked`: nothing here changes once made.
    public struct Light: @unchecked Sendable, Equatable {
        /// What shines in eyes, beaks and the edges of fur: the place's sky, ground and sun as six faces of a cube.
        public let environment: [CGImage]
        public let environmentStrength: CGFloat
        /// The lamp that casts the shadows.
        public let sun: PlatformColor
        public let sunStrength: CGFloat
        /// The lamp behind, which draws the edge of a character.
        public let rim: PlatformColor
        public let rimStrength: CGFloat
        /// Place, hour and colours. Everything else follows from them, so two lights are the same when this is.
        fileprivate let made: String

        public static func == (a: Light, b: Light) -> Bool { a.made == b.made }
    }

    /// False draws every place in the studio's light, as before, so a test can put the two side by side.
    public static var matchesPlace: Bool {
        get { matching.withLock { $0 } }
        set { matching.withLock { $0 = newValue } }
    }
    private static let matching = OSAllocatedUnfairLock(initialState: true)

    /// The lamp that casts the shadows by day.
    static let daySun = CGFloat(2.8 / Float.pi * 1000)

    /// The light of the place that `build` makes from the same three. nil where it makes none.
    public static func light(_ scene: String, hour: String, colors: [String]) -> Light? {
        guard matchesPlace, builders[scene] != nil, colors.count >= 8 else { return nil }
        let palette = Palette(hour: hour, colors: colors.map { OfficeColor(css: $0).rgb })
        let space = scene == "space", night = palette.night
        // The hour's lamp, how much light there is next to the day's, and how strong the lamp behind is next to the studio's.
        let (key, strength, level, edge): (UInt32, Float, Float, Float) = switch hour {
        case "dawn": (0xFFD9C2, 2.4, 0.64 / 0.76, 0.35)
        case "dusk": (0xFFB48A, 2.5, 0.54 / 0.76, 0.35)
        case "night": (0xC9D6F2, 1.5, 0.38 / 0.76, 0.18)
        default: (0xFFF3E0, 2.8, 1, 0.45)
        }
        // The sun takes on some of the sky it comes through, as strong as before. The Moon has no air to colour it.
        var sun = OfficeColor(key).rgb
        if !space {
            let tint = palette.low / max(palette.low.max(), 0.0001)
            let mixed = sun * 0.7 + tint * 0.3
            sun = mixed * (sun.max() / max(mixed.max(), 0.0001))
        }
        // The sky behind, which draws the edge. Lifted where it is dark, so the strength says how strong the edge is.
        var rim = simd_mix(palette.low, palette.top, SIMD3<Float>(repeating: 0.3))
        rim *= max(1, 0.5 / max(rim.max(), 0.0001))
        // No air on the Moon to scatter light round a character.
        let behind: Float = space ? (night ? 0.01 : 0.02) : edge
        let faces = surroundingsSeen(palette, space: space, sun: sun)
        guard faces.count == 6 else { return nil }
        return Light(environment: faces, environmentStrength: CGFloat(environmentPeak * 0.62 * level),
                     sun: OfficeColor(rgb: sun).platformColor, sunStrength: CGFloat(strength / Float.pi * 1000),
                     rim: OfficeColor(rgb: rim).platformColor, rimStrength: CGFloat(behind * 2 / Float.pi * 1000),
                     made: ([scene, hour] + colors).joined(separator: " "))
    }

    /// The brightest the six pictures can show, on the scale of the studio room's lamps (`CharacterSurface.room`).
    private static let environmentPeak: Float = 6
    /// The studio room's light averaged over every direction, worked out from its lamps and walls.
    private static let studioAverage: Float = 0.618

    /// Sky above, ground below and the sun or moon where the shadow lamp stands, on average as bright as the studio room.
    /// The same faces, in the same order, as `CharacterSurface.room`.
    private static func surroundingsSeen(_ palette: Palette, space: Bool, sun: SIMD3<Float>) -> [CGImage] {
        let night = palette.night, dim = night || space
        let brightness = SIMD3<Float>(0.2126, 0.7152, 0.0722)
        /// Part of the way to grey, so a character keeps its own colours. At night the ground and the sky are also brought
        /// nearer to each other, or the little light there is would all come from one thin band at the horizon.
        func soft(_ color: SIMD3<Float>) -> SIMD3<Float> {
            let light = simd_dot(color, brightness)
            let paled = simd_mix(color, SIMD3<Float>(repeating: light), SIMD3<Float>(repeating: dim ? 0.65 : 0.4))
            return dim ? paled * pow(max(light, 0.0001), -0.4) : paled
        }
        // The ground gives back about half the light that falls on it.
        let floor = soft(simd_mix(palette.ground, palette.near, SIMD3<Float>(repeating: 0.25)) * 0.55)
        var low = soft(palette.low), top = soft(palette.top)
        if space {
            // A black sky over bright dust would light a face from below only.
            let glow = SIMD3<Float>(repeating: simd_dot(floor, brightness) * 0.4)
            low += glow
            top += glow
        }
        func eased(_ from: Float, _ to: Float, _ value: Float) -> Float {
            let t = min(1, max(0, (value - from) / (to - from)))
            return t * t * (3 - 2 * t)
        }
        // From the middle of the scene toward the lamp that casts the shadows: the catch in an eye agrees with them.
        let toSun = simd_normalize(v3(5, 8, 11))
        // How wide the patch is and how soft its edge, and how bright: a sun, a moon, or a small hard sun in a black sky.
        let (inner, outer, peak): (Float, Float, Float) = space ? (4, 6, 6) : night ? (5, 12, 4.4) : (8, 20, 5)
        let side = 64
        let directions: [(Float, Float) -> SIMD3<Float>] = [
            { v3(1, $1, -$0) }, { v3(-1, $1, $0) }, { v3($0, 1, -$1) }, { v3($0, -1, $1) }, { v3($0, $1, 1) }, { v3(-$0, $1, -1) },
        ]
        var around: [SIMD3<Float>] = [], patch: [SIMD3<Float>] = []
        var aroundSum: Float = 0, patchSum: Float = 0, weights: Float = 0
        for direction in directions {
            for y in 0..<side {
                for x in 0..<side {
                    let u: Float = (Float(x) + 0.5) / Float(side) * 2 - 1, v: Float = 1 - (Float(y) + 0.5) / Float(side) * 2
                    let d = simd_normalize(direction(u, v))
                    let sky = simd_mix(low, top, SIMD3<Float>(repeating: eased(0, 0.8, d.y)))
                    let seen = simd_mix(floor, sky, SIMD3<Float>(repeating: eased(-0.08, 0.08, d.y)))
                    let angle = acos(min(1, max(-1, simd_dot(d, toSun)))) * 180 / Float.pi
                    let shine = sun * (peak * (1 - eased(inner, outer, angle)))
                    // A corner of a cube's face covers less of the view than its middle.
                    let weight = pow(u * u + v * v + 1, -1.5)
                    around.append(seen)
                    patch.append(shine)
                    aroundSum += simd_dot(seen, brightness) * weight
                    patchSum += simd_dot(shine, brightness) * weight
                    weights += weight
                }
            }
        }
        let scale = max(0, studioAverage * weights - patchSum) / max(aroundSum, 0.0001)
        guard let screenColors = CGColorSpace(name: CGColorSpace.sRGB) else { return [] }
        return (0..<6).compactMap { face -> CGImage? in
            var bytes: [UInt8] = []
            bytes.reserveCapacity(side * side * 4)
            for i in face * side * side..<(face + 1) * side * side {
                let screen = shown(simd_min((around[i] * scale + patch[i]) / environmentPeak, SIMD3<Float>(repeating: 1)))
                bytes += [byte(screen.x), byte(screen.y), byte(screen.z), 255]
            }
            guard let data = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
            return CGImage(width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: side * 4, space: screenColors,
                           bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: data, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        }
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

    /// Makes a see-through sheet fade as a whole. SceneKit keeps the sky's mirror image at full strength on a
    /// see-through surface, as on glass, so seen from low over the water a sheet showed as a pale patch with the hard
    /// edges of its triangles. No part of the sheet may be brighter than it is solid.
    static func fadeWhole(_ material: SCNMaterial) {
        var all = material.shaderModifiers ?? [:]
        all[.fragment] = """
        #pragma body
        _output.color.rgb = min(_output.color.rgb, float3(_output.color.a));
        """
        material.shaderModifiers = all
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
