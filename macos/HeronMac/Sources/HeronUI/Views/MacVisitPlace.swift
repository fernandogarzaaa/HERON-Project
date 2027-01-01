#if canImport(RealityKit)
import AppKit
import HeronAvatar
import HeronPlaces
import HeronVisit
import Metal
import RealityKit
import SceneKit
import simd

/// The real 3D place behind an outdoor floor. The visit stage is RealityKit and the places are SceneKit, so the place is
/// drawn once from the stage's own camera and shown far behind Heron. Seen from where it was drawn, its ground and
/// horizon meet Heron's feet exactly as built geometry would, and the camera only moves between two fixed shots.
@MainActor
enum MacVisitPlace {
    /// What is under Heron's feet in the picture: the place's own ground, or a floor laid into the place.
    enum Ground: Equatable { case own, boards, lawn, tiles }

    struct Match: Equatable {
        let scene: String
        let ground: Ground
    }

    /// False draws the floors as before, so a test can put the two side by side.
    static var isOn = true

    /// A floor is laid where the place has water or another paving under Heron, and drawn with the place, so it takes the
    /// same sun, shadow and distance and no edge shows between the two.
    static func match(_ floor: String) -> Match? {
        guard isOn else { return nil }
        return switch floor {
        case "terrace": Match(scene: "city", ground: .own)
        case "sand": Match(scene: "desert", ground: .own)
        case "snowfield": Match(scene: "snow", ground: .own)
        case "deck": Match(scene: "lake", ground: .boards)
        case "plaza": Match(scene: "city", ground: .tiles)
        case "lawn": Match(scene: "garden", ground: .lawn)
        default: nil
        }
    }

    /// The places know four hours; the visit's light knows five.
    static func hour(_ air: PlaceAtmosphere) -> String {
        switch air.hour {
        case .dawn: "dawn"
        case .morning, .golden: "day"
        case .dusk: "dusk"
        case .night: "night"
        }
    }

    static func colors(_ scene: String, hour: String) -> [String] {
        PlaceBook.shared.scenes[scene]?.colors[hour] ?? PlaceBook.shared.scenes[scene]?.colors["day"] ?? []
    }

    /// Wider than any window is likely to be: a narrower one cuts off the sides, which is still the true view.
    private static let shape: Float = 2.6
    private static let pixels = CGSize(width: 2496, height: 960)
    /// The places are built for larger characters than the visit's.
    private static let size: Float = 0.8
    /// Farther than anything the stage itself draws.
    private static let far: Float = 40
    /// As on a call: how much of the day's light the surroundings keep at each hour.
    private static let kept: [String: CGFloat] = ["dawn": 0.86, "dusk": 0.72, "night": 0.34]

    private static let drawn: NSCache<NSString, CGImage> = {
        let cache = NSCache<NSString, CGImage>()
        cache.countLimit = 4
        return cache
    }()

    /// The place as the stage's camera sees it, lit as it lights a call, soft with distance. nil where it can't be drawn.
    static func picture(_ match: Match, hour: String, eye: SIMD3<Float>, aim: SIMD3<Float>, fov: Float) -> CGImage? {
        let scene = match.scene
        let key = "\(scene) \(match.ground) \(hour) \(eye) \(aim) \(fov)" as NSString
        if let known = drawn.object(forKey: key) { return known }
        let colors = colors(scene, hour: hour)
        guard let device = MTLCreateSystemDefaultDevice(),
              let built = PlaceScenery.build(scene, hour: hour, colors: colors) else { return nil }
        let world = SCNScene()
        built.node.simdScale = SIMD3<Float>(repeating: size)
        // The lake's water lies a little under the boards, and the garden's banks come level with the laid lawn.
        switch match.ground {
        case .boards: built.node.simdPosition.y = -PlaceScenery.waterLevel * size - 0.14
        case .lawn: built.node.simdPosition.y = -0.32 * size
        case .own, .tiles: break
        }
        world.rootNode.addChildNode(built.node)
        if let laid = floor(match.ground, colors: colors) { world.rootNode.addChildNode(laid) }
        if let keep = kept[hour] {
            let shade = PlatformColor(white: keep, alpha: 1)
            world.rootNode.enumerateHierarchy { node, _ in
                for material in node.geometry?.materials ?? [] { material.multiply.contents = shade }
            }
        }
        world.background.contents = built.sky
        world.fogColor = built.air
        world.fogStartDistance = built.airFrom * CGFloat(size)
        world.fogEndDistance = built.airTo * CGFloat(size)
        world.fogDensityExponent = 1.4

        if let light = PlaceScenery.light(scene, hour: hour, colors: colors) {
            AvatarCharacter.light(world, place: light)
            lamp(in: world, light.sun, light.sunStrength, from: SIMD3<Float>(5, 8.8, 8.8), shadows: true)
            lamp(in: world, PlatformColor(srgbRed: 0.84, green: 0.90, blue: 0.96, alpha: 1), 430, from: SIMD3<Float>(-2.8, 2.6, 2.4))
            lamp(in: world, light.rim, light.rimStrength, from: SIMD3<Float>(-2.6, 3, -3.4))
        }

        let lens = SCNCamera()
        lens.fieldOfView = CGFloat(fov)
        lens.projectionDirection = .vertical
        lens.zNear = 0.1
        lens.zFar = 460
        lens.wantsDepthOfField = true
        lens.focusDistance = CGFloat(simd_distance(eye, aim))
        lens.fStop = 0.8
        lens.focalBlurSampleCount = 16
        lens.apertureBladeCount = 7
        let camera = SCNNode()
        camera.camera = lens
        camera.simdPosition = eye
        camera.simdLook(at: aim)
        world.rootNode.addChildNode(camera)

        let renderer = SCNRenderer(device: device, options: nil)
        renderer.autoenablesDefaultLighting = false
        renderer.scene = world
        renderer.pointOfView = camera
        let shot = renderer.snapshot(atTime: 0, with: pixels, antialiasingMode: .multisampling4X)
        guard let image = shot.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        drawn.setObject(image, forKey: key)
        return image
    }

    // MARK: Laid floors

    /// A floor with its top at Heron's feet, coloured by the hour's sky as the places colour their own things.
    static func floor(_ ground: Ground, colors: [String]) -> SCNNode? {
        guard ground != .own, colors.count >= 8 else { return nil }
        let low = OfficeColor(css: colors[1]).rgb
        let value = min(1, 0.36 + simd_dot(low, SIMD3<Float>(0.21, 0.72, 0.07)) * 0.8)
        let hue = low / max(0.001, low.max())
        let light = simd_mix(SIMD3<Float>(repeating: 1), hue, SIMD3<Float>(repeating: 0.22)) * value
        var dice: UInt64 = 7
        /// The same numbers every time, so a floor looks the same in every picture.
        func next(_ from: Float, _ to: Float) -> Float {
            dice = dice &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return from + (to - from) * Float((dice >> 40) & 0xFF_FFFF) / Float(0xFF_FFFF)
        }
        let root = SCNNode()
        root.name = "laid"
        switch ground {
        case .own: break
        case .boards: boards(into: root, light: light, next)
        case .tiles: tiles(into: root, light: light, next)
        case .lawn: lawn(into: root, near: OfficeColor(css: colors[4]).rgb, light: light, next)
        }
        return root
    }

    private static func box(_ w: Float, _ h: Float, _ d: Float, _ material: SCNMaterial, at: SIMD3<Float>, into root: SCNNode) {
        let shape = SCNBox(width: CGFloat(w), height: CGFloat(h), length: CGFloat(d), chamferRadius: 0.006)
        shape.materials = [material]
        let node = SCNNode(geometry: shape)
        node.simdPosition = at
        root.addChildNode(node)
    }

    /// Weathered boards running away from the camera, with gaps, staggered ends, nail heads and a beam along the water.
    private static func boards(into root: SCNNode, light: SIMD3<Float>, _ next: (Float, Float) -> Float) {
        let tones: [SIMD3<Float>] = [SIMD3(0.25, 0.17, 0.10), SIMD3(0.31, 0.22, 0.13), SIMD3(0.21, 0.16, 0.115),
                                     SIMD3(0.27, 0.21, 0.155), SIMD3(0.34, 0.24, 0.14)]
        let woods = tones.enumerated().map { i, tone in
            surface(tone * light, seed: UInt64(20 + i), rough: 0.8) { u, v in
                // Long grain with a few dark splits.
                let grain = noise(u, v, 28, 3, 31 + UInt64(i)), fibre = noise(u, v, 90, 9, 41)
                let split: Float = noise(u, v, 40, 2, 51 + UInt64(i)) > 0.8 ? 0.35 : 0
                return grain * 0.6 + fibre * 0.4 - split
            }
        }
        let iron = plain(SIMD3<Float>(0.055, 0.05, 0.048) * light, rough: 0.5, metal: 0.7)
        let wide: Float = 0.24, gap: Float = 0.018, edge: Float = -2.6, front: Float = 7.5, thick: Float = 0.06
        var x: Float = -8
        var i = 0
        while x < 8 {
            var z = edge
            var first = true
            while z < front {
                let long = min(front - z, first ? next(0.8, 2.6) : next(1.8, 2.8))
                first = false
                box(wide - gap, thick, long - 0.012, woods[i % woods.count], at: SIMD3(x, -thick / 2 + next(-0.004, 0), z + long / 2), into: root)
                for end in [z + 0.07, z + long - 0.07] {
                    for side: Float in [-1, 1] {
                        let head = SCNCylinder(radius: 0.011, height: 0.004)
                        head.radialSegmentCount = 8
                        head.materials = [iron]
                        let nail = SCNNode(geometry: head)
                        nail.simdPosition = SIMD3(x + side * 0.065, 0.001, end)
                        root.addChildNode(nail)
                    }
                }
                z += long
                i += 2
            }
            x += wide
            i += 1
        }
        box(16.4, 0.14, 0.12, woods[2], at: SIMD3(0, -0.13, edge + 0.02), into: root)
        for post in stride(from: Float(-7.5), through: 7.5, by: 2.5) {
            box(0.16, 0.7, 0.16, woods[2], at: SIMD3(post, -0.4, edge - 0.08), into: root)
        }
    }

    /// Square ceramic tiles with narrow joints, laid on the roof.
    private static func tiles(into root: SCNNode, light: SIMD3<Float>, _ next: (Float, Float) -> Float) {
        let tones: [SIMD3<Float>] = [SIMD3(0.62, 0.58, 0.51), SIMD3(0.57, 0.53, 0.47), SIMD3(0.66, 0.62, 0.55)]
        let clays = tones.enumerated().map { i, tone in
            surface(tone * light, seed: UInt64(60 + i), rough: 0.45) { u, v in
                noise(u, v, 7, 7, 61 + UInt64(i)) * 0.25 + noise(u, v, 90, 90, 71) * 0.12 + 0.5
            }
        }
        let grout = plain(SIMD3<Float>(0.2, 0.185, 0.165) * light, rough: 0.95)
        let side: Float = 0.6
        box(16.2, 0.02, 11.4, grout, at: SIMD3(0, 0, 1.8), into: root)
        for row in 0..<19 {
            for column in 0..<27 {
                let x = (Float(column) - 13) * side, z = -3.6 + Float(row) * side
                box(side - 0.012, 0.02, side - 0.012, clays[Int(next(0, 2.99))], at: SIMD3(x, 0.008, z), into: root)
            }
        }
    }

    /// Mown grass in the garden's own colour and stripes, blades standing on it, and stones where it meets the pond.
    private static func lawn(into root: SCNNode, near: SIMD3<Float>, light: SIMD3<Float>, _ next: (Float, Float) -> Float) {
        let grass = simd_mix(SIMD3<Float>(0.13, 0.24, 0.05), near, SIMD3<Float>(repeating: 0.12))
        let edge: Float = -4.4, front: Float = 7.5, half: Float = 14
        /// The same stripes and patches as the garden's lawn, in the garden's own measure.
        func tone(_ x: Float, _ z: Float) -> SIMD3<Float> {
            let px = x / size, pz = z / size
            let stripe: Float = sin((px + 0.12 * pz) * Float.pi / 0.95) > 0 ? 1.18 : 0.86
            let patch: Float = 1 + 0.12 * sin(px * 0.61 + pz * 0.23) * sin(pz * 0.47 - px * 0.31) + 0.07 * sin(px * 2.1 + pz * 1.7)
            return grass * (stripe * patch) * light
        }
        var points: [SCNVector3] = [], normals: [SCNVector3] = [], places: [CGPoint] = [], tints: [SIMD4<Float>] = []
        var order: [UInt32] = []
        func corner(_ at: SIMD3<Float>, _ color: SIMD3<Float>, _ uv: SIMD2<Float>) -> UInt32 {
            points.append(SCNVector3(at))
            normals.append(SCNVector3(SIMD3<Float>(0, 1, 0)))
            places.append(CGPoint(x: CGFloat(uv.x), y: CGFloat(uv.y)))
            tints.append(SIMD4(color.x, color.y, color.z, 1))
            return UInt32(points.count - 1)
        }
        let columns = 112, rows = 48
        for j in 0...rows {
            for i in 0...columns {
                let x = -half + 2 * half * Float(i) / Float(columns)
                let z = edge + (front - edge) * Float(j) / Float(rows)
                _ = corner(SIMD3(x, 0, z), tone(x, z), SIMD2(x, z))
            }
        }
        for j in 0..<rows {
            for i in 0..<columns {
                let a = UInt32(j * (columns + 1) + i), b = a + UInt32(columns + 1)
                order += [a, b, a + 1, a + 1, b, b + 1]
            }
        }
        // Blades, thickest where the camera looks closely.
        for n in 0..<5200 {
            let close = n % 3 != 0
            let x = close ? next(-3.2, 3.2) : next(-8, 8)
            let z = close ? next(-1.5, 4) : next(edge, 5)
            let foot = SIMD3<Float>(x, -0.004, z)
            let tall = next(0.025, 0.065)
            let tip = foot + SIMD3<Float>(next(-0.6, 0.6) * tall, tall, next(-0.5, 0.5) * tall)
            let color = tone(x, z) * next(0.8, 1.35)
            let a = corner(foot - SIMD3(0.008, 0, 0), color, SIMD2(x, z))
            let b = corner(foot + SIMD3(0.008, 0, 0), color, SIMD2(x, z))
            let c = corner(tip, color * 1.15, SIMD2(x, z))
            order += [a, b, c]
        }
        let raw = tints.withUnsafeBufferPointer { Data(buffer: $0) }
        let painted = SCNGeometrySource(data: raw, semantic: .color, vectorCount: tints.count, usesFloatComponents: true,
                                        componentsPerVector: 4, bytesPerComponent: 4, dataOffset: 0,
                                        dataStride: MemoryLayout<SIMD4<Float>>.stride)
        let shape = SCNGeometry(sources: [SCNGeometrySource(vertices: points), SCNGeometrySource(normals: normals),
                                          SCNGeometrySource(textureCoordinates: places), painted],
                                elements: [SCNGeometryElement(indices: order, primitiveType: .triangles)])
        let turf = surface(SIMD3<Float>(repeating: 0.9), seed: 81, rough: 0.95) { u, v in
            noise(u, v, 11, 11, 61) * 0.4 + max(noise(u, v, 60, 16, 62), noise(u, v, 16, 60, 64)) * 0.6
        }
        turf.isDoubleSided = true
        shape.materials = [turf]
        root.addChildNode(SCNNode(geometry: shape))

        let stone = surface(SIMD3<Float>(0.28, 0.265, 0.235) * light, seed: 90, rough: 0.9) { u, v in
            noise(u, v, 8, 8, 91) * 0.7 + noise(u, v, 40, 40, 92) * 0.3
        }
        var x = -half
        while x < half {
            let wide = next(0.22, 0.46)
            let rock = SCNSphere(radius: CGFloat(wide / 2))
            rock.segmentCount = 16
            rock.materials = [stone]
            let node = SCNNode(geometry: rock)
            node.simdPosition = SIMD3(x + wide / 2, -0.07, edge + next(-0.06, 0.06))
            node.simdScale = SIMD3(1, next(0.4, 0.6), next(0.65, 0.9))
            node.simdEulerAngles.y = next(-0.5, 0.5)
            root.addChildNode(node)
            x += wide * 0.9
        }
    }

    // MARK: Floor surfaces

    private static func plain(_ color: SIMD3<Float>, rough: Float, metal: Float = 0) -> SCNMaterial {
        let material = SCNMaterial()
        material.lightingModel = .physicallyBased
        material.diffuse.contents = OfficeColor(rgb: color).platformColor
        material.roughness.contents = NSNumber(value: rough)
        material.metalness.contents = NSNumber(value: metal)
        return material
    }

    /// Colour and small bumps from one height at each point of a picture that repeats. `color` is in linear light.
    private static func surface(_ color: SIMD3<Float>, seed: UInt64, rough: Float, _ height: (Float, Float) -> Float) -> SCNMaterial {
        let side = 256
        var high = [Float](repeating: 0, count: side * side)
        for y in 0..<side {
            for x in 0..<side { high[y * side + x] = height(Float(x) / Float(side), Float(y) / Float(side)) }
        }
        func at(_ x: Int, _ y: Int) -> Float { high[((y + side) % side) * side + (x + side) % side] }
        func byte(_ v: Float) -> UInt8 { UInt8(max(0, min(255, (v * 255).rounded()))) }
        func gamma(_ v: Float) -> Float { v <= 0.0031308 ? v * 12.92 : 1.055 * pow(max(v, 0), 1 / 2.4) - 0.055 }
        var tint = [UInt8](repeating: 255, count: side * side * 4), bump = tint
        for y in 0..<side {
            for x in 0..<side {
                let i = (y * side + x) * 4
                let broad = noise(Float(x) / Float(side), Float(y) / Float(side), 4, 4, seed)
                let tone = color * max(0.2, 0.55 + at(x, y) * 0.7 + (broad - 0.5) * 0.3)
                (tint[i], tint[i + 1], tint[i + 2]) = (byte(gamma(tone.x)), byte(gamma(tone.y)), byte(gamma(tone.z)))
                let n = simd_normalize(SIMD3<Float>((at(x - 1, y) - at(x + 1, y)) * 1.6, (at(x, y - 1) - at(x, y + 1)) * 1.6, 0.5)) * 0.5 + 0.5
                (bump[i], bump[i + 1], bump[i + 2]) = (byte(n.x), byte(n.y), byte(n.z))
            }
        }
        let material = plain(SIMD3<Float>(repeating: 1), rough: rough)
        for (slot, bytes) in [(material.diffuse, tint), (material.normal, bump)] {
            slot.contents = image(bytes, side)
            (slot.wrapS, slot.wrapT) = (.repeat, .repeat)
            slot.mipFilter = .linear
            slot.maxAnisotropy = 8
        }
        return material
    }

    /// Smooth noise that wraps round at 1, with `across` by `down` bumps in it.
    private static func noise(_ u: Float, _ v: Float, _ across: Int, _ down: Int, _ seed: UInt64) -> Float {
        let wu = u - u.rounded(.down), wv = v - v.rounded(.down)
        let fx = wu * Float(across), fy = wv * Float(down)
        let x0 = Int(fx), y0 = Int(fy)
        let tx = fx - Float(x0), ty = fy - Float(y0)
        func corner(_ x: Int, _ y: Int) -> Float {
            var h = UInt64(x % across) &* 0x9E37_79B9 ^ UInt64(y % down) &* 0x85EB_CA6B ^ seed &* 0xC2B2_AE35
            h = (h ^ (h >> 15)) &* 0x2C1B_3C6D
            h ^= h >> 12
            return Float(h & 0xFFFF) / 65535
        }
        let sx = tx * tx * (3 - 2 * tx), sy = ty * ty * (3 - 2 * ty)
        let top = corner(x0, y0) + (corner(x0 + 1, y0) - corner(x0, y0)) * sx
        let bottom = corner(x0, y0 + 1) + (corner(x0 + 1, y0 + 1) - corner(x0, y0 + 1)) * sx
        return top + (bottom - top) * sy
    }

    private static func image(_ bytes: [UInt8], _ side: Int) -> CGImage? {
        guard let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
        return CGImage(width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: provider, decode: nil,
                       shouldInterpolate: true, intent: .defaultIntent)
    }

    private static func lamp(in world: SCNScene, _ color: PlatformColor, _ strength: CGFloat, from: SIMD3<Float>, shadows: Bool = false) {
        let light = SCNLight()
        light.type = .directional
        light.color = color
        light.intensity = strength
        if shadows {
            light.castsShadow = true
            light.shadowMode = .deferred
            light.shadowMapSize = CGSize(width: 2048, height: 2048)
            light.shadowRadius = 4
            light.shadowSampleCount = 12
            light.maximumShadowDistance = 34
            light.shadowColor = PlatformColor.black.withAlphaComponent(0.55)
        }
        let node = SCNNode()
        node.light = light
        node.simdPosition = from
        node.simdLook(at: SIMD3<Float>(0, 0.8, -2.2))
        world.rootNode.addChildNode(node)
    }

    /// A flat sheet far along the camera's view, just large enough to fill it. `dull` greys it under cloud or rain.
    static func plate(_ image: CGImage, eye: SIMD3<Float>, aim: SIMD3<Float>, fov: Float, dull: Bool) -> ModelEntity? {
        guard let texture = try? TextureResource.generate(from: image, options: .init(semantic: .color)) else { return nil }
        var paint: UnlitMaterial
        // The picture is already exposed; toning it a second time would wash it out.
        if #available(macOS 15.0, *) {
            paint = UnlitMaterial(applyPostProcessToneMap: false)
        } else {
            paint = UnlitMaterial()
        }
        let tint: NSColor = dull ? NSColor(srgbRed: 0.80, green: 0.82, blue: 0.85, alpha: 1) : .white
        paint.color = .init(tint: tint, texture: .init(texture))
        let height = 2 * far * tan(fov * Float.pi / 360)
        let plate = ModelEntity(mesh: .generatePlane(width: height * shape, height: height), materials: [paint])
        let forward = simd_normalize(aim - eye)
        let middle = eye + forward * far
        plate.look(at: middle + forward, from: middle, relativeTo: nil)
        return plate
    }
}
#endif
