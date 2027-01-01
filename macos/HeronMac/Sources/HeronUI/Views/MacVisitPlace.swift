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
    nonisolated private static let pixels = CGSize(width: 2496, height: 960)
    /// The places are built for larger characters than the visit's.
    private static let size: Float = 0.8
    /// Farther than anything the stage itself draws.
    private static let far: Float = 40
    /// As on a call: how much of the day's light the surroundings keep at each hour.
    private static let kept: [String: CGFloat] = ["dawn": 0.86, "dusk": 0.72, "night": 0.34]

    /// A finished picture of a place from one shot, and the texture made from it the first time it is shown.
    @MainActor
    final class Picture {
        let image: CGImage
        private var made: TextureResource?

        init(_ image: CGImage) { self.image = image }

        func texture() -> TextureResource? {
            if made == nil { made = try? TextureResource.generate(from: image, options: .init(semantic: .color)) }
            return made
        }
    }

    private static let drawn: NSCache<NSString, Picture> = {
        let cache = NSCache<NSString, Picture>()
        cache.countLimit = 8
        return cache
    }()

    /// A scene ready to be photographed. `@unchecked`: it is handed to one background task and not touched again.
    private struct Shoot: @unchecked Sendable { let renderer: SCNRenderer }

    /// Drops every finished picture, so a test can time the first one.
    static func forget() { drawn.removeAllObjects() }

    private static func key(_ match: Match, _ hour: String, _ colors: [String], _ eye: SIMD3<Float>, _ aim: SIMD3<Float>, _ fov: Float) -> NSString {
        let place: String = "\(match.scene) \(match.ground) \(hour) \(colors.joined(separator: ","))"
        let shot: String = "\(eye) \(aim) \(fov)"
        return "\(place) \(shot)" as NSString
    }

    /// The picture, if it has been made already.
    static func known(_ match: Match, hour: String, eye: SIMD3<Float>, aim: SIMD3<Float>, fov: Float) -> Picture? {
        drawn.object(forKey: key(match, hour, colors(match.scene, hour: hour), eye, aim, fov))
    }

    /// False where no picture can ever be made, so the floor stays as it was.
    static func canDraw(_ match: Match, hour: String) -> Bool {
        PlaceScenery.has(match.scene) && colors(match.scene, hour: hour).count >= 8 && MTLCreateSystemDefaultDevice() != nil
    }

    /// The place as the stage's camera sees it, lit as it lights a call, soft with distance. nil where it can't be drawn.
    /// Holds the main thread until done; the stage uses `make`.
    static func picture(_ match: Match, hour: String, eye: SIMD3<Float>, aim: SIMD3<Float>, fov: Float) -> Picture? {
        if let known = known(match, hour: hour, eye: eye, aim: aim, fov: fov) { return known }
        let colors = colors(match.scene, hour: hour)
        guard let built = PlaceScenery.build(match.scene, hour: hour, colors: colors) else { return nil }
        let laid = floor(match.ground, colors: colors)
        guard let staged = assemble(built, laid: laid, match, hour: hour, colors: colors, eye: eye, aim: aim, fov: fov),
              let image = shoot(staged) else { return nil }
        return keep(image, as: key(match, hour, colors, eye, aim, fov))
    }

    /// The same picture without holding the main thread for long. PlaceScenery belongs to the main actor, so the place,
    /// the floor and the lights are built there in separate steps; the render runs off it. nil also when cancelled.
    static func make(_ match: Match, hour: String, eye: SIMD3<Float>, aim: SIMD3<Float>, fov: Float) async -> Picture? {
        await Task.yield()
        if Task.isCancelled { return nil }
        if let known = known(match, hour: hour, eye: eye, aim: aim, fov: fov) { return known }
        let colors = colors(match.scene, hour: hour)
        guard let built = PlaceScenery.build(match.scene, hour: hour, colors: colors) else { return nil }
        await Task.yield()
        if Task.isCancelled { return nil }
        let laid = floor(match.ground, colors: colors)
        await Task.yield()
        if Task.isCancelled { return nil }
        guard let staged = assemble(built, laid: laid, match, hour: hour, colors: colors, eye: eye, aim: aim, fov: fov) else { return nil }
        // Hand the finished scene over before another thread reads it.
        SCNTransaction.flush()
        let image = await Task.detached(priority: .userInitiated) { Self.shoot(staged) }.value
        guard let image else { return nil }
        // A finished picture is kept even if the visit has moved on: coming back is then instant.
        let picture = keep(image, as: key(match, hour, colors, eye, aim, fov))
        return Task.isCancelled ? nil : picture
    }

    private static func keep(_ image: CGImage, as key: NSString) -> Picture {
        let picture = Picture(image)
        drawn.setObject(picture, forKey: key)
        return picture
    }

    private static func assemble(_ built: PlaceScenery.Built, laid: SCNNode?, _ match: Match, hour: String, colors: [String],
                                 eye: SIMD3<Float>, aim: SIMD3<Float>, fov: Float) -> Shoot? {
        let scene = match.scene
        guard let device = MTLCreateSystemDefaultDevice() else { return nil }
        let world = SCNScene()
        built.node.simdScale = SIMD3<Float>(repeating: size)
        // The lake's water lies a little under the boards, and the garden's banks come level with the laid lawn.
        switch match.ground {
        case .boards:
            let water: Float = -PlaceScenery.waterLevel * size
            built.node.simdPosition.y = water - Float(0.14)
        case .lawn: built.node.simdPosition.y = Float(-0.32) * size
        case .own, .tiles: break
        }
        world.rootNode.addChildNode(built.node)
        if let laid { world.rootNode.addChildNode(laid) }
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
        return Shoot(renderer: renderer)
    }

    nonisolated private static func shoot(_ staged: Shoot) -> CGImage? {
        let shot = staged.renderer.snapshot(atTime: 0, with: pixels, antialiasingMode: .multisampling4X)
        return shot.cgImage(forProposedRect: nil, context: nil, hints: nil)
    }

    // MARK: Laid floors

    /// A floor with its top at Heron's feet, coloured by the hour's sky as the places colour their own things.
    static func floor(_ ground: Ground, colors: [String]) -> SCNNode? {
        guard ground != .own, colors.count >= 8 else { return nil }
        let low = OfficeColor(css: colors[1]).rgb
        let weights: SIMD3<Float> = SIMD3<Float>(0.21, 0.72, 0.07)
        let brightness: Float = simd_dot(low, weights)
        let lifted: Float = Float(0.36) + brightness * Float(0.8)
        let value: Float = min(Float(1), lifted)
        let most: Float = max(Float(0.001), low.max())
        let hue: SIMD3<Float> = low / most
        let white: SIMD3<Float> = SIMD3<Float>(repeating: 1)
        let mixed: SIMD3<Float> = simd_mix(white, hue, SIMD3<Float>(repeating: 0.22))
        let light: SIMD3<Float> = mixed * value
        var dice: UInt64 = 7
        /// The same numbers every time, so a floor looks the same in every picture.
        func next(_ from: Float, _ to: Float) -> Float {
            dice = dice &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            let bits: Float = Float((dice >> 40) & 0xFF_FFFF)
            let span: Float = to - from
            let scaled: Float = span * bits
            let part: Float = scaled / Float(0xFF_FFFF)
            return from + part
        }
        let root = SCNNode()
        root.name = "laid"
        switch ground {
        case .own: break
        case .boards: boards(into: root, light: light, next)
        case .tiles: tiles(into: root, light: light, next)
        case .lawn: lawn(into: root, near: OfficeColor(css: colors[4]).rgb, light: light, next)
        }
        // Boards and tiles are many small boxes: one shape for each material draws the same and faster. The lawn is
        // left as it is, because its stones are squashed and its blades carry their own colours.
        guard ground == .boards || ground == .tiles else { return root }
        let flat = root.flattenedClone()
        flat.name = root.name
        return flat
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
                let grainSeed: UInt64 = 31 + UInt64(i)
                let splitSeed: UInt64 = 51 + UInt64(i)
                let grain: Float = noise(u, v, 28, 3, grainSeed)
                let fibre: Float = noise(u, v, 90, 9, 41)
                let dark: Float = noise(u, v, 40, 2, splitSeed)
                let split: Float = dark > Float(0.8) ? Float(0.35) : Float(0)
                let coarse: Float = grain * Float(0.6)
                let fine: Float = fibre * Float(0.4)
                let both: Float = coarse + fine
                return both - split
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
                let room: Float = front - z
                let drawnLength: Float = first ? next(0.8, 2.6) : next(1.8, 2.8)
                let long: Float = min(room, drawnLength)
                first = false
                let width: Float = wide - gap
                let length: Float = long - Float(0.012)
                let half: Float = -thick / Float(2)
                let sunk: Float = next(-0.004, 0)
                let height: Float = half + sunk
                let middle: Float = z + long / Float(2)
                let place: SIMD3<Float> = SIMD3<Float>(x, height, middle)
                box(width, thick, length, woods[i % woods.count], at: place, into: root)
                let nearEnd: Float = z + Float(0.07)
                let farEnd: Float = z + long
                let farNail: Float = farEnd - Float(0.07)
                let ends: [Float] = [nearEnd, farNail]
                for end in ends {
                    for side: Float in [-1, 1] {
                        let head = SCNCylinder(radius: 0.011, height: 0.004)
                        head.radialSegmentCount = 8
                        head.materials = [iron]
                        let nail = SCNNode(geometry: head)
                        let across: Float = x + side * Float(0.065)
                        nail.simdPosition = SIMD3<Float>(across, Float(0.001), end)
                        root.addChildNode(nail)
                    }
                }
                z += long
                i += 2
            }
            x += wide
            i += 1
        }
        let beamDepth: Float = edge + Float(0.02)
        let beam: SIMD3<Float> = SIMD3<Float>(0, -0.13, beamDepth)
        box(16.4, 0.14, 0.12, woods[2], at: beam, into: root)
        let postDepth: Float = edge - Float(0.08)
        for post in stride(from: Float(-7.5), through: Float(7.5), by: Float(2.5)) {
            let stand: SIMD3<Float> = SIMD3<Float>(post, -0.4, postDepth)
            box(0.16, 0.7, 0.16, woods[2], at: stand, into: root)
        }
    }

    /// Square ceramic tiles with narrow joints, laid on the roof.
    private static func tiles(into root: SCNNode, light: SIMD3<Float>, _ next: (Float, Float) -> Float) {
        let tones: [SIMD3<Float>] = [SIMD3(0.62, 0.58, 0.51), SIMD3(0.57, 0.53, 0.47), SIMD3(0.66, 0.62, 0.55)]
        let clays = tones.enumerated().map { i, tone in
            surface(tone * light, seed: UInt64(60 + i), rough: 0.45) { u, v in
                let glazeSeed: UInt64 = 61 + UInt64(i)
                let glaze: Float = noise(u, v, 7, 7, glazeSeed)
                let speck: Float = noise(u, v, 90, 90, 71)
                let broad: Float = glaze * Float(0.25)
                let fine: Float = speck * Float(0.12)
                let both: Float = broad + fine
                return both + Float(0.5)
            }
        }
        let grout = plain(SIMD3<Float>(0.2, 0.185, 0.165) * light, rough: 0.95)
        let side: Float = 0.6
        box(16.2, 0.02, 11.4, grout, at: SIMD3(0, 0, 1.8), into: root)
        for row in 0..<19 {
            for column in 0..<27 {
                let across: Float = Float(column) - Float(13)
                let x: Float = across * side
                let along: Float = Float(row) * side
                let z: Float = Float(-3.6) + along
                let width: Float = side - Float(0.012)
                let clay: Int = Int(next(0, 2.99))
                let place: SIMD3<Float> = SIMD3<Float>(x, 0.008, z)
                box(width, 0.02, width, clays[clay], at: place, into: root)
            }
        }
    }

    /// Mown grass in the garden's own colour and stripes, blades standing on it, and stones where it meets the pond.
    private static func lawn(into root: SCNNode, near: SIMD3<Float>, light: SIMD3<Float>, _ next: (Float, Float) -> Float) {
        let grass = simd_mix(SIMD3<Float>(0.13, 0.24, 0.05), near, SIMD3<Float>(repeating: 0.12))
        let edge: Float = -4.4, front: Float = 7.5, half: Float = 14
        /// The same stripes and patches as the garden's lawn, in the garden's own measure.
        func tone(_ x: Float, _ z: Float) -> SIMD3<Float> {
            let px: Float = x / size
            let pz: Float = z / size
            let slant: Float = px + Float(0.12) * pz
            let turned: Float = slant * Float.pi
            let phase: Float = turned / Float(0.95)
            let stripe: Float = sin(phase) > Float(0) ? Float(1.18) : Float(0.86)
            let a: Float = px * Float(0.61) + pz * Float(0.23)
            let b: Float = pz * Float(0.47) - px * Float(0.31)
            let c: Float = px * Float(2.1) + pz * Float(1.7)
            let broadA: Float = Float(0.12) * sin(a)
            let broad: Float = broadA * sin(b)
            let fine: Float = Float(0.07) * sin(c)
            let first: Float = Float(1) + broad
            let patch: Float = first + fine
            let strength: Float = stripe * patch
            let striped: SIMD3<Float> = grass * strength
            return striped * light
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
                let wholeWidth: Float = Float(2) * half
                let stepX: Float = wholeWidth * Float(i)
                let shareX: Float = stepX / Float(columns)
                let x: Float = -half + shareX
                let depth: Float = front - edge
                let stepZ: Float = depth * Float(j)
                let shareZ: Float = stepZ / Float(rows)
                let z: Float = edge + shareZ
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
            let foot: SIMD3<Float> = SIMD3<Float>(x, -0.004, z)
            let tall: Float = next(0.025, 0.065)
            let leanX: Float = next(-0.6, 0.6) * tall
            let leanZ: Float = next(-0.5, 0.5) * tall
            let lean: SIMD3<Float> = SIMD3<Float>(leanX, tall, leanZ)
            let tip: SIMD3<Float> = foot + lean
            let base: SIMD3<Float> = tone(x, z)
            let shade: Float = next(0.8, 1.35)
            let color: SIMD3<Float> = base * shade
            let halfBlade: SIMD3<Float> = SIMD3<Float>(0.008, 0, 0)
            let left: SIMD3<Float> = foot - halfBlade
            let right: SIMD3<Float> = foot + halfBlade
            let tipColor: SIMD3<Float> = color * Float(1.15)
            let uv: SIMD2<Float> = SIMD2<Float>(x, z)
            let a = corner(left, color, uv)
            let b = corner(right, color, uv)
            let c = corner(tip, tipColor, uv)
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
            let clumps: Float = noise(u, v, 11, 11, 61)
            let upright: Float = noise(u, v, 60, 16, 62)
            let level: Float = noise(u, v, 16, 60, 64)
            let broad: Float = clumps * Float(0.4)
            let fine: Float = max(upright, level) * Float(0.6)
            return broad + fine
        }
        turf.isDoubleSided = true
        shape.materials = [turf]
        root.addChildNode(SCNNode(geometry: shape))

        let stone = surface(SIMD3<Float>(0.28, 0.265, 0.235) * light, seed: 90, rough: 0.9) { u, v in
            let lumps: Float = noise(u, v, 8, 8, 91)
            let grit: Float = noise(u, v, 40, 40, 92)
            let broad: Float = lumps * Float(0.7)
            let fine: Float = grit * Float(0.3)
            return broad + fine
        }
        var x = -half
        while x < half {
            let wide = next(0.22, 0.46)
            let rock = SCNSphere(radius: CGFloat(wide / 2))
            rock.segmentCount = 16
            rock.materials = [stone]
            let node = SCNNode(geometry: rock)
            let middle: Float = x + wide / Float(2)
            let stray: Float = next(-0.06, 0.06)
            let depth: Float = edge + stray
            node.simdPosition = SIMD3<Float>(middle, -0.07, depth)
            let squashed: Float = next(0.4, 0.6)
            let narrowed: Float = next(0.65, 0.9)
            node.simdScale = SIMD3<Float>(1, squashed, narrowed)
            node.simdEulerAngles.y = next(-0.5, 0.5)
            root.addChildNode(node)
            let advance: Float = wide * Float(0.9)
            x += advance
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
            for x in 0..<side {
                let u: Float = Float(x) / Float(side)
                let v: Float = Float(y) / Float(side)
                high[y * side + x] = height(u, v)
            }
        }
        func at(_ x: Int, _ y: Int) -> Float { high[((y + side) % side) * side + (x + side) % side] }
        func byte(_ v: Float) -> UInt8 { UInt8(max(0, min(255, (v * 255).rounded()))) }
        func gamma(_ v: Float) -> Float {
            if v <= Float(0.0031308) { return v * Float(12.92) }
            let exponent: Float = Float(1) / Float(2.4)
            let curved: Float = pow(max(v, Float(0)), exponent)
            let scaled: Float = Float(1.055) * curved
            return scaled - Float(0.055)
        }
        var tint = [UInt8](repeating: 255, count: side * side * 4), bump = tint
        for y in 0..<side {
            for x in 0..<side {
                let i = (y * side + x) * 4
                let u: Float = Float(x) / Float(side)
                let v: Float = Float(y) / Float(side)
                let broad: Float = noise(u, v, 4, 4, seed)
                let here: Float = at(x, y) * Float(0.7)
                let lifted: Float = Float(0.55) + here
                let drift: Float = (broad - Float(0.5)) * Float(0.3)
                let sum: Float = lifted + drift
                let strength: Float = max(Float(0.2), sum)
                let tone: SIMD3<Float> = color * strength
                let red: UInt8 = byte(gamma(tone.x))
                let green: UInt8 = byte(gamma(tone.y))
                let blue: UInt8 = byte(gamma(tone.z))
                (tint[i], tint[i + 1], tint[i + 2]) = (red, green, blue)
                let slopeX: Float = at(x - 1, y) - at(x + 1, y)
                let slopeY: Float = at(x, y - 1) - at(x, y + 1)
                let leanX: Float = slopeX * Float(1.6)
                let leanY: Float = slopeY * Float(1.6)
                let raw: SIMD3<Float> = SIMD3<Float>(leanX, leanY, 0.5)
                let unit: SIMD3<Float> = simd_normalize(raw)
                let halved: SIMD3<Float> = unit * Float(0.5)
                let n: SIMD3<Float> = halved + SIMD3<Float>(repeating: 0.5)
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
            let hx: UInt64 = UInt64(x % across) &* 0x9E37_79B9
            let hy: UInt64 = UInt64(y % down) &* 0x85EB_CA6B
            let hs: UInt64 = seed &* 0xC2B2_AE35
            var h: UInt64 = hx ^ hy ^ hs
            h = (h ^ (h >> 15)) &* 0x2C1B_3C6D
            h ^= h >> 12
            return Float(h & 0xFFFF) / 65535
        }
        let curveX: Float = Float(3) - Float(2) * tx
        let curveY: Float = Float(3) - Float(2) * ty
        let squareX: Float = tx * tx
        let squareY: Float = ty * ty
        let sx: Float = squareX * curveX
        let sy: Float = squareY * curveY
        let c00: Float = corner(x0, y0)
        let c10: Float = corner(x0 + 1, y0)
        let c01: Float = corner(x0, y0 + 1)
        let c11: Float = corner(x0 + 1, y0 + 1)
        let topRise: Float = (c10 - c00) * sx
        let top: Float = c00 + topRise
        let bottomRise: Float = (c11 - c01) * sx
        let bottom: Float = c01 + bottomRise
        let rise: Float = (bottom - top) * sy
        return top + rise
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
    static func plate(_ picture: Picture, eye: SIMD3<Float>, aim: SIMD3<Float>, fov: Float, dull: Bool) -> ModelEntity? {
        guard let texture = picture.texture() else { return nil }
        var paint: UnlitMaterial
        // The picture is already exposed; toning it a second time would wash it out.
        if #available(macOS 15.0, *) {
            paint = UnlitMaterial(applyPostProcessToneMap: false)
        } else {
            paint = UnlitMaterial()
        }
        let tint: NSColor = dull ? NSColor(srgbRed: 0.80, green: 0.82, blue: 0.85, alpha: 1) : .white
        paint.color = .init(tint: tint, texture: .init(texture))
        let turn: Float = fov * Float.pi
        let halfAngle: Float = turn / Float(360)
        let reach: Float = Float(2) * far
        let height: Float = reach * tan(halfAngle)
        let width: Float = height * shape
        let plate = ModelEntity(mesh: .generatePlane(width: width, height: height), materials: [paint])
        let toward: SIMD3<Float> = aim - eye
        let forward: SIMD3<Float> = simd_normalize(toward)
        let offset: SIMD3<Float> = forward * far
        let middle: SIMD3<Float> = eye + offset
        let beyond: SIMD3<Float> = middle + forward
        plate.look(at: beyond, from: middle, relativeTo: nil)
        return plate
    }
}
#endif
