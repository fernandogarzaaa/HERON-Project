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
    struct Match: Equatable {
        let scene: String
        /// True where Heron stands on the place's own ground. Otherwise the floor keeps its own boards or tiles and the
        /// place is only what lies beyond them, as a pond beyond a deck must not cover its feet.
        let standsOnIt: Bool
    }

    /// False draws the floors as before, so a test can put the two side by side.
    static var isOn = true

    /// Only places with dry ground are stood on, since every floor here is dry.
    static func match(_ floor: String) -> Match? {
        guard isOn else { return nil }
        return switch floor {
        case "terrace": Match(scene: "city", standsOnIt: true)
        case "sand": Match(scene: "desert", standsOnIt: true)
        case "snowfield": Match(scene: "snow", standsOnIt: true)
        case "deck": Match(scene: "lake", standsOnIt: false)
        case "plaza": Match(scene: "city", standsOnIt: false)
        case "lawn": Match(scene: "garden", standsOnIt: false)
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
    static func picture(_ scene: String, hour: String, eye: SIMD3<Float>, aim: SIMD3<Float>, fov: Float) -> CGImage? {
        let key = "\(scene) \(hour) \(eye) \(aim) \(fov)" as NSString
        if let known = drawn.object(forKey: key) { return known }
        let colors = colors(scene, hour: hour)
        guard let device = MTLCreateSystemDefaultDevice(),
              let built = PlaceScenery.build(scene, hour: hour, colors: colors) else { return nil }
        let world = SCNScene()
        built.node.simdScale = SIMD3<Float>(repeating: size)
        if let keep = kept[hour] {
            let shade = PlatformColor(white: keep, alpha: 1)
            built.node.enumerateHierarchy { node, _ in
                for material in node.geometry?.materials ?? [] { material.multiply.contents = shade }
            }
        }
        world.rootNode.addChildNode(built.node)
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
