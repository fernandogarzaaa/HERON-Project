import AppKit
import HeronAvatar
import HeronLake
import HeronPlaces
import Metal
import SceneKit
import SwiftUI
import simd

/// The Mac's lake in real 3D: the same place, sky, air, mirror water and place light as the iPhone's lake, with Heron
/// wading in it. The place is the shared `PlaceScenery`; only the camera is the Mac's own, for a wide window.
@MainActor
final class LakeStage3D {
    /// False draws the painted lake as before, so a test can put the two side by side.
    static var isOn = true
    /// A computer that can't draw in 3D keeps the painted lake.
    static var canShow: Bool { isOn && AvatarPicture.canDraw }

    /// Where the camera's picture puts things. One lens serves the wide strip on Today and the whole window of the guide.
    enum Framing: Equatable {
        case banner
        /// The guide's panel covers this much of the right side.
        case guide(covered: CGFloat)

        /// Where the water at Heron's legs is, how tall Heron is and where the horizon runs, all in points.
        func places(in size: CGSize) -> (feet: CGPoint, tall: CGFloat, horizon: CGFloat) {
            switch self {
            case .banner:
                return (CGPoint(x: size.width * 0.61, y: size.height * 0.86), size.height * 0.69, size.height * 0.45)
            case .guide(let covered):
                // The same spot as the flat heron stood on, so what it says stays over its head.
                let free: CGFloat = max(CGFloat(220), size.width - covered)
                let widest: CGFloat = free * CGFloat(1.05)
                let highest: CGFloat = size.height * CGFloat(0.62)
                let side: CGFloat = min(widest, highest)
                let waterline: CGFloat = size.height * CGFloat(GuideLakePainter.waterline)
                let lowest: CGFloat = size.height * CGFloat(0.86)
                let wading: CGFloat = waterline + side * CGFloat(0.42)
                let feet = CGPoint(x: free / CGFloat(2), y: min(lowest, wading))
                let tall: CGFloat = side * CGFloat(0.8)
                let horizon: CGFloat = size.height * CGFloat(0.46)
                return (feet, tall, horizon)
            }
        }
    }

    struct Shown: Equatable {
        var look: AgentLook
        var mood: AvatarMood = .idle
        var hour: Int
        /// nil: the plain lake of the hour.
        var day: LakeDay?
        /// The owner is waited for: a gold ring lies round Heron's legs.
        var waiting = false
        var gold = NSColor(srgbRed: 0.93, green: 0.72, blue: 0.16, alpha: 1)
    }

    let scene = SCNScene()
    let camera = SCNNode()
    /// Called when Heron's shapes or a new place have arrived, so a still picture is drawn again.
    var onChange: (() -> Void)?
    var framing: Framing
    private let lens = SCNCamera()
    private let key = SCNLight(), back = SCNLight()
    private let heron = SCNNode()
    private let body: AvatarCharacter
    private var shown: Shown?
    private var place: SCNNode?
    private var placeKey = ""
    /// The place being built, until it stands.
    private var building: Task<Void, Never>?
    /// False until a first place and its lamps are up. The painted lake stands in until then.
    private(set) var isReady = false
    /// How long this stage took to build its last place, for the proof test. nil when it was built already.
    private(set) var buildMilliseconds: Double?
    /// Builds everything before returning, for a picture drawn at once.
    private let now: Bool
    private var guests: SCNNode?
    private var guestKey = ""
    /// What of the day stands on the water, by the names the core gives.
    private(set) var guestNames: [String] = []
    private var bobbing: [(node: SCNNode, height: Float, offset: Float)] = []
    private var rainbow: SCNNode?
    private let gold: SCNNode
    private struct Ring { let node: SCNNode; var age: Float = 9, life: Float = 1, size: Float = 1 }
    private var rings: [Ring] = []
    private let fish = SCNNode()
    private var leap: Float?
    private var time: Float = 0, since: Float = 0
    private var size = CGSize(width: 900, height: 205)
    private var lastHover = Date.distantPast
    private var pointer: CGPoint?
    private var eye = SIMD3<Float>(0, 1.2, 7)
    private var pitch: Float = 0
    /// Points of the picture to one metre at one metre from the camera.
    private var focal: Float = 560

    private static let water: Float = PlaceScenery.waterLevel
    /// The camera's distance to Heron, as the places are composed for.
    private static let far: Float = 7
    /// Heron as large as on the iPhone's lake, and about how tall that stands above the water.
    private static let heronScale: Float = 1.35, heronTall: Float = 1.8

    /// `now` builds Heron and the place at once, for a still picture. Without it a new place arrives a moment later.
    init(framing: Framing, shown: Shown, now: Bool = false) {
        self.framing = framing
        self.now = now
        body = AvatarCharacter(look: shown.look, light: false, now: now)
        gold = Self.ring(shown.gold, inner: 0.93)
        AvatarCharacter.light(scene)

        key.castsShadow = true
        key.shadowMode = .forward
        key.shadowSampleCount = 12
        key.shadowRadius = 4
        key.shadowBias = 2
        key.shadowMapSize = CGSize(width: 2048, height: 2048)
        key.shadowColor = NSColor.black
        // What is far needs no place in the shadow picture, which stays sharp for Heron.
        key.maximumShadowDistance = 34
        lamp(key, from: SIMD3(5, 8.8, 8.8))
        lamp(back, from: SIMD3(-2.6, 3, -3.4))

        lens.projectionDirection = .vertical
        lens.zNear = 0.5
        lens.zFar = 460
        lens.wantsDepthOfField = true
        lens.focalBlurSampleCount = 16
        lens.apertureBladeCount = 7
        camera.camera = lens
        scene.rootNode.addChildNode(camera)

        heron.simdScale = SIMD3(repeating: Self.heronScale)
        heron.addChildNode(body.node)
        // Darker where its legs meet the water.
        let touch = Self.patch()
        let touchHeight: Float = 0.075 / Self.heronScale
        touch.simdPosition = SIMD3<Float>(0, touchHeight, 0)
        heron.addChildNode(touch)
        scene.rootNode.addChildNode(heron)
        body.whenReady = { [weak self] in self?.onChange?() }
        body.onMoment = { [weak self] moment in
            guard let self, moment == .splash else { return }
            let at = self.heron.simdPosition
            let splashX: Float = at.x - 0.5
            let splashZ: Float = at.z + 0.5
            for i in 0..<3 {
                let order: Float = Float(i)
                let wide: Float = 0.7 + order * 0.35
                let lasts: Float = 1.6 + order * 0.3
                self.ripple(x: splashX, z: splashZ, size: wide, life: lasts)
            }
            self.leap = 0
        }

        gold.opacity = 0
        scene.rootNode.addChildNode(gold)
        for _ in 0..<10 {
            let node = Self.ring(.white, inner: 0.94)
            scene.rootNode.addChildNode(node)
            rings.append(Ring(node: node))
        }
        let s = OfficeShape()
        s.ball(0.07, OfficeColor(0xC9D9E4), 0, 0, 0, scale: SIMD3<Float>(0.55, 0.8, 1.7))
        s.cone(0.06, 0.1, OfficeColor(0x8FB0C6), 0, 0, -0.15, rx: .pi / 2)
        fish.addChildNode(s.node(OfficeLight.clay(night: false)))
        fish.isHidden = true
        scene.rootNode.addChildNode(fish)

        show(shown)
        fit(size)
        step(0.001, still: true)
    }

    // MARK: What it shows

    /// True when something changed.
    @discardableResult
    func show(_ next: Shown) -> Bool {
        guard next != shown else { return false }
        if next.mood != shown?.mood { since = time }
        shown = next
        body.look = next.look
        gold.geometry?.firstMaterial?.diffuse.contents = next.gold
        surround(next)
        invite(next)
        return true
    }

    var isWaiting: Bool { shown?.waiting == true }

    var pose: AvatarCharacter.State {
        guard let shown else { return .idle }
        return switch shown.mood {
        // A cheer is news for a moment only.
        case .done: time - since > 3 ? .idle : .done
        // What Heron really does comes first. While it is free it reads beside an owner who focuses.
        case .idle: shown.day?.work ?? (shown.day?.focus.until != nil ? .reading : .idle)
        case .thinking: .thinking
        case .speaking: .speaking
        case .listening: .listening
        case .waiting: .waiting
        case .error: .error
        case .fishing: .fishing
        case .reading: .reading
        case .sleeping: .sleeping
        }
    }

    /// The place's eight colours at this hour. A day's season and weather tint and grey them as on the painted lake.
    static func colors(sky: LakeSky, day: LakeDay?) -> [String] {
        guard let day else {
            let all = PlaceBook.shared.scenes[HeronPlace.lake]?.colors
            return all?[sky.rawValue] ?? all?["day"] ?? []
        }
        let mixed = LakeColors(sky: sky, day: day)
        return [mixed.top, mixed.low, mixed.sun, mixed.far, mixed.near, mixed.waterTop, mixed.waterLow, mixed.reed].map { color in
            guard let c = NSColor(color).usingColorSpace(.sRGB) else { return "#888888" }
            func byte(_ v: CGFloat) -> Int { max(0, min(255, Int((v * 255).rounded()))) }
            return String(format: "#%02X%02X%02X", byte(c.redComponent), byte(c.greenComponent), byte(c.blueComponent))
        }
    }

    /// A place as it is kept: darkened for its hour, with its light.
    private struct Place {
        let built: PlaceScenery.Built
        let light: PlaceScenery.Light?
    }

    /// Places already built, since building one takes a moment and Today is opened often. The one used longest ago is
    /// last in `recent` and goes first. There is room for dawn, day, dusk and night with the weather changing between.
    private static var built: [String: Place] = [:]
    private static var recent: [String] = []
    private static let kept = 12

    /// For a test that times a first build.
    static func forgetPlaces() {
        built = [:]
        recent = []
    }

    private static func cached(_ key: String) -> Place? {
        guard let place = built[key] else { return nil }
        recent.removeAll { $0 == key }
        recent.insert(key, at: 0)
        return place
    }

    private static func keep(_ place: Place, as key: String) {
        built[key] = place
        recent.removeAll { $0 == key }
        recent.insert(key, at: 0)
        while recent.count > kept { built[recent.removeLast()] = nil }
    }

    /// Until the new place is ready, the one before stays up with its own sky, air and lamps.
    private func surround(_ next: Shown) {
        let sky = LakeSky.at(hour: next.hour), colors = Self.colors(sky: sky, day: next.day)
        // The colours are part of the key: a day's weather changes the pictures themselves, not only their shade.
        let wanted: String = sky.rawValue + " " + colors.joined()
        guard wanted != placeKey else { return }
        placeKey = wanted
        building?.cancel()
        building = nil
        if let ready = Self.cached(wanted) {
            put(ready, sky: sky, colors: colors)
            return
        }
        if now {
            put(make(wanted, sky: sky, colors: colors), sky: sky, colors: colors)
            return
        }
        // Away from the main thread, so the page opens and everything on it moves on meanwhile.
        building = Task { [weak self] in
            let start = Date()
            // Once for each built place: its shapes and surfaces are shared with every copy.
            let made = await PlaceScenery.made(HeronPlace.lake, hour: sky.rawValue, colors: colors) { Self.darken($0, sky: sky) }
            let fresh = made.map { Place(built: $0.built, light: $0.light) }
            // Kept even when it is no longer wanted here: the next page that shows this hour has it at once.
            if let fresh { Self.keep(fresh, as: wanted) }
            guard !Task.isCancelled, let self else { return }
            self.buildMilliseconds = Date().timeIntervalSince(start) * 1000
            self.put(fresh, sky: sky, colors: colors)
            self.building = nil
            self.onChange?()
        }
    }

    private func make(_ key: String, sky: LakeSky, colors: [String]) -> Place? {
        let start = Date()
        guard let fresh = PlaceScenery.build(HeronPlace.lake, hour: sky.rawValue, colors: colors) else { return nil }
        // Once for each built place: its shapes and surfaces are shared with every copy.
        Self.darken(fresh.node, sky: sky)
        let place = Place(built: fresh, light: PlaceScenery.light(HeronPlace.lake, hour: sky.rawValue, colors: colors))
        buildMilliseconds = Date().timeIntervalSince(start) * 1000
        Self.keep(place, as: key)
        return place
    }

    private func put(_ next: Place?, sky: LakeSky, colors: [String]) {
        place?.removeFromParentNode()
        place = nil
        if let made = next?.built {
            // A node stands in one scene only, and Today and the guide may both be up. The shapes are shared.
            let node = made.node.clone()
            scene.rootNode.addChildNode(node)
            place = node
            scene.background.contents = made.sky
            scene.fogColor = made.air
            scene.fogStartDistance = made.airFrom
            scene.fogEndDistance = made.airTo
            scene.fogDensityExponent = 1.4
        }
        let light: PlaceScenery.Light? = PlaceScenery.matchesPlace
            ? next?.light ?? PlaceScenery.light(HeronPlace.lake, hour: sky.rawValue, colors: colors)
            : nil
        lamps(sky, light: light)
        isReady = true
    }

    /// Leaves, grass and water have colours of their own that a dim lamp alone leaves looking like day. They keep this
    /// much of it, as behind the character on a call.
    nonisolated private static func darken(_ root: SCNNode, sky: LakeSky) {
        let keep: CGFloat
        switch sky {
        case .dawn: keep = 0.86
        case .day: return
        case .dusk: keep = 0.72
        case .night: keep = 0.34
        }
        let shade = NSColor(white: keep, alpha: 1)
        root.enumerateHierarchy { node, _ in
            for material in node.geometry?.materials ?? [] { material.multiply.contents = shade }
        }
    }

    /// The place's own light. At night the moon draws Heron's edge and the rest stays low.
    private func lamps(_ sky: LakeSky, light: PlaceScenery.Light?) {
        AvatarCharacter.light(scene, place: light)
        if let light {
            // By day the lake shows its characters a little brighter than a single stage does.
            let (room, front, edge): (CGFloat, CGFloat, CGFloat) = switch sky {
            case .dawn: (1.15, 0.92, 1.1)
            case .day: (0.76 / 0.62, 1, 1)
            case .dusk: (1.05, 0.85, 1.25)
            case .night: (0.85, 0.6, 1.8)
            }
            scene.lightingEnvironment.intensity = light.environmentStrength * room
            (key.color, key.intensity) = (light.sun, light.sunStrength * front)
            (back.color, back.intensity) = (light.rim, light.rimStrength * edge)
            return
        }
        let (color, strength): (UInt32, Float) = switch sky {
        case .dawn: (0xFFD9C2, 2.4)
        case .day: (0xFFF3E0, 2.8)
        case .dusk: (0xFFB48A, 2.5)
        case .night: (0xC9D6F2, 1.5)
        }
        key.color = OfficeColor(color).platformColor
        let front: Float = strength / Float.pi * 1000
        key.intensity = CGFloat(front)
        back.color = OfficeColor(0xFFE0A8).platformColor
        let behind: Float = Float(2) / Float.pi * 1000
        back.intensity = CGFloat(behind)
    }

    // MARK: The day

    /// The visitors and what grew, as small solids on the water and the banks. The words under the lake name them.
    private func invite(_ next: Shown) {
        let night = LakeSky.at(hour: next.hour) == .night
        let visitors = next.day?.visitors ?? [], grown = next.day?.focus.grown.map(\.id) ?? []
        let rainy = next.day?.weather == "rainbow"
        let who: [String] = visitors.map { "\($0.id)\($0.count)" }
        let wanted: String = ([String(night), String(rainy)] + who + grown).joined(separator: " ")
        guard wanted != guestKey else { return }
        guestKey = wanted
        guests?.removeFromParentNode()
        rainbow?.removeFromParentNode()
        rainbow = nil
        bobbing = []
        guestNames = []
        let all = SCNNode()
        let paint = OfficeLight.clay(night: night, props: true, ground: Self.water, sun: SIMD3<Float>(5, 8, 11))
        func add(_ name: String, x: Float, y: Float? = nil, z: Float, size: Float = 1, floats: Bool = true, _ draw: (OfficeShape) -> Void) {
            let shape = OfficeShape()
            draw(shape)
            let node = shape.node(paint)
            node.name = name
            let high = y ?? PlaceScenery.waterLevel
            node.simdPosition = SIMD3(x, high, z)
            node.simdScale = SIMD3(repeating: size)
            all.addChildNode(node)
            if floats { bobbing.append((node, high, x)) }
            if !guestNames.contains(name) { guestNames.append(name) }
        }
        for visitor in visitors {
            switch visitor.id {
            case "ducks":
                add("ducks", x: -2.2, z: -1, size: 1) { Self.duck($0, OfficeColor(0x8A6B4E), head: OfficeColor(0x3E6B52)) }
                for i in 0..<max(0, min(8, visitor.count)) {
                    let along: Float = Float(i) * 0.24
                    let beside: Float = Float(i % 2) * 0.12
                    let duckX: Float = -1.8 + along
                    let duckZ: Float = -1.05 - beside
                    add("ducks", x: duckX, z: duckZ, size: 0.5) { Self.duck($0, OfficeColor(0xE8CF7A), head: OfficeColor(0xE8CF7A)) }
                }
            case "otter":
                add("otter", x: 2.8, z: -0.7) { s in
                    let fur = OfficeColor(0x7A5A43)
                    s.ball(0.22, fur, 0, 0.01, 0, scale: SIMD3<Float>(1.5, 0.6, 0.9))
                    s.ball(0.14, fur, -0.3, 0.14, 0.02)
                    s.ball(0.07, OfficeColor(0xD9C3A5), -0.36, 0.11, 0.1)
                    s.ball(0.022, .ink, -0.37, 0.16, 0.14)
                    for side: Float in [-0.09, 0.09] { s.ball(0.035, fur, -0.3 + side, 0.27, 0) }
                }
            case "turtle":
                add("turtle", x: 2.6, z: -3.4) { s in
                    s.ball(0.42, OfficeColor(0x8A867C), 0, -0.08, 0, scale: SIMD3<Float>(1.2, 0.45, 1))
                    s.ball(0.17, OfficeColor(0x55733F), 0, 0.14, 0, scale: SIMD3<Float>(1.2, 0.75, 1))
                    s.ball(0.07, OfficeColor(0x8FA862), -0.25, 0.16, 0.03)
                    s.ball(0.015, .ink, -0.28, 0.19, 0.085)
                }
            case "deer":
                add("deer", x: -6.1, y: 0.28, z: -7, size: 1.1, floats: false) { s in
                    let coat = OfficeColor(0xB07D52), dark = OfficeColor(0x6E4C33)
                    s.ball(0.32, coat, 0, 0.72, 0, scale: SIMD3<Float>(1.35, 0.85, 0.8))
                    for (x, z) in [(-0.28, 0.14), (-0.28, -0.14), (0.28, 0.14), (0.28, -0.14)] as [(Float, Float)] {
                        s.cylinder(0.05, 0.035, 0.6, coat, x, 0.3, z)
                    }
                    s.cylinder(0.08, 0.11, 0.46, coat, 0.38, 0.98, 0, rz: -0.5)
                    s.ball(0.15, coat, 0.52, 1.22, 0, scale: SIMD3<Float>(1.25, 0.9, 0.9))
                    s.ball(0.035, dark, 0.7, 1.2, 0)
                    for z: Float in [-0.09, 0.09] {
                        s.cylinder(0.012, 0.018, 0.32, dark, 0.46, 1.46, z, rz: 0.25)
                        s.ball(0.02, .ink, 0.6, 1.26, z * 1.3)
                    }
                }
            case "owl":
                add("owl", x: -3, z: -3.6, floats: false) { s in
                    let feathers = OfficeColor(0x8C6E54)
                    s.cylinder(0.09, 0.11, 0.9, OfficeColor(0x6E533C), 0, 0.3, 0)
                    s.ball(0.17, feathers, 0, 0.93, 0, scale: SIMD3<Float>(0.9, 1.15, 0.85))
                    s.ball(0.11, OfficeColor(0xD9C3A5), 0, 0.88, 0.09, scale: SIMD3<Float>(0.85, 1.1, 0.6))
                    for x: Float in [-0.065, 0.065] {
                        s.ball(0.055, .white, x, 1.03, 0.12)
                        s.ball(0.028, .ink, x, 1.03, 0.17)
                        s.cone(0.04, 0.1, feathers, x * 1.5, 1.14, 0)
                    }
                    s.cone(0.025, 0.06, .beak, 0, 0.98, 0.17, rx: .pi / 2)
                }
            default: break
            }
        }
        if grown.contains("lilies") {
            add("lilies", x: -0.9, z: 0.8) { s in
                for (x, z) in [(0, 0), (0.42, -0.22), (-0.36, -0.3)] as [(Float, Float)] {
                    s.cylinder(0.17, 0.15, 0.02, .reed, x, 0.008, z, sides: 24)
                    for i in 0..<6 {
                        let a: Float = Float(i) * 1.047
                        let across: Float = cos(a) * 0.045
                        let along: Float = sin(a) * 0.045
                        let petalX: Float = x + across
                        let petalZ: Float = z + along
                        s.ball(0.035, OfficeColor(0xF3B9C8), petalX, 0.045, petalZ, scale: SIMD3<Float>(0.8, 1.3, 0.8))
                    }
                    s.ball(0.022, .white, x, 0.07, z)
                }
            }
        }
        if grown.contains("lantern") {
            add("lantern", x: 0.1, z: -1.8, floats: false) { s in
                s.cylinder(0.025, 0.03, 0.95, .night, 0, 0.4, 0)
                s.box(0.18, 0.2, 0.18, OfficeColor(0xFFE9C4), 0, 0.96, 0, 0.03)
                s.box(0.24, 0.03, 0.24, .night, 0, 1.08, 0, 0.008)
            }
        }
        if grown.contains("boat") {
            add("boat", x: -3.5, z: -5.5) { s in
                s.ball(0.5, OfficeColor(0xA9784F), 0, 0.02, 0, scale: SIMD3<Float>(1.7, 0.36, 0.7))
                s.box(1.05, 0.05, 0.4, OfficeColor(0x7E5738), 0, 0.17, 0, 0.02)
                s.box(0.14, 0.06, 0.52, OfficeColor(0xC49767), 0.1, 0.22, 0, 0.02)
            }
        }
        if grown.contains("hut") {
            add("hut", x: 6.4, y: 0.25, z: -9, floats: false) { s in
                s.box(1.2, 0.85, 1, OfficeColor(0xB98A5E), 0, 0.42, 0, 0.04)
                for side: Float in [-1, 1] { s.box(0.82, 0.08, 1.16, OfficeColor(0x9A5A42), side * 0.32, 1.07, 0, 0.02, rz: -side * 0.62) }
                s.box(0.28, 0.5, 0.04, OfficeColor(0x6E4C33), -0.2, 0.25, 0.51, 0.02)
                s.box(0.24, 0.22, 0.04, OfficeColor(0xFFE9C4), 0.28, 0.5, 0.51, 0.02)
            }
        }
        if grown.contains("balloon") {
            add("balloon", x: 3.6, y: 3.3, z: -14) { s in
                s.ball(0.6, .rose, 0, 0.65, 0, scale: SIMD3<Float>(1, 1.15, 1))
                s.ball(0.61, .cream, 0, 0.65, 0, scale: SIMD3<Float>(0.4, 1.14, 1))
                s.box(0.24, 0.2, 0.24, OfficeColor(0x9C744E), 0, -0.22, 0, 0.04)
                for x: Float in [-0.1, 0.1] { s.cylinder(0.008, 0.008, 0.4, .night, x, 0.03, 0) }
            }
        }
        if night {
            // The lantern and the hut's window are the only warm lights out there.
            if let lantern = all.childNode(withName: "lantern", recursively: false) { Self.glow(lantern, SIMD3(0.19, 0.18, 0.19), at: SIMD3(0, 0.96, 0)) }
            if let hut = all.childNode(withName: "hut", recursively: false) { Self.glow(hut, SIMD3(0.22, 0.2, 0.03), at: SIMD3(0.28, 0.5, 0.53)) }
        }
        scene.rootNode.addChildNode(all)
        guests = all
        if rainy { raise() }
    }

    /// A lit pane, with a little warm light that ends before it reaches Heron's face.
    private static func glow(_ owner: SCNNode, _ size: SIMD3<Float>, at: SIMD3<Float>) {
        let pane = SCNBox(width: CGFloat(size.x), height: CGFloat(size.y), length: CGFloat(size.z), chamferRadius: 0.02)
        pane.materials = [OfficeLight.flat(OfficeColor(0xFFC46B))]
        let node = SCNNode(geometry: pane)
        node.name = "glow"
        node.simdPosition = at
        node.castsShadow = false
        let light = SCNLight()
        light.type = .omni
        light.color = OfficeColor(0xFFB257).platformColor
        light.intensity = 220
        light.attenuationStartDistance = 0.2
        light.attenuationEndDistance = 1.8
        node.light = light
        owner.addChildNode(node)
    }

    private static func duck(_ s: OfficeShape, _ coat: OfficeColor, head: OfficeColor) {
        s.ball(0.17, coat, 0, 0.06, 0, scale: SIMD3<Float>(1.35, 0.75, 0.95))
        s.cone(0.08, 0.16, coat, 0.24, 0.1, 0, rz: -1.1)
        s.ball(0.095, head, -0.17, 0.23, 0)
        s.cone(0.035, 0.09, .beak, -0.28, 0.22, 0, rz: .pi / 2)
        for z: Float in [-0.075, 0.075] { s.ball(0.016, .ink, -0.22, 0.26, z) }
    }

    /// A rainbow far off, in front of the farthest hills, so the nearer ones stand before its feet.
    private func raise() {
        let width = 512, height = 256
        guard let c = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
        // Soft colours, clear of the gold and violet that mean something elsewhere.
        let bands: [(CGFloat, CGFloat, CGFloat)] = [(0.93, 0.55, 0.52), (0.95, 0.70, 0.50), (0.93, 0.90, 0.62), (0.62, 0.84, 0.62), (0.55, 0.74, 0.90), (0.62, 0.66, 0.86)]
        c.setLineWidth(9)
        for (i, band) in bands.enumerated() {
            c.setStrokeColor(CGColor(srgbRed: band.0, green: band.1, blue: band.2, alpha: 0.45))
            c.addArc(center: CGPoint(x: width / 2, y: 0), radius: 240 - CGFloat(i) * 8, startAngle: 0, endAngle: .pi, clockwise: false)
            c.strokePath()
        }
        guard let picture = c.makeImage() else { return }
        let paint = SCNMaterial()
        paint.lightingModel = .constant
        paint.diffuse.contents = picture
        paint.writesToDepthBuffer = false
        let sheet = SCNPlane(width: 68, height: 34)
        sheet.materials = [paint]
        let node = SCNNode(geometry: sheet)
        node.simdPosition = SIMD3(-14, 14, -200)
        node.castsShadow = false
        scene.rootNode.addChildNode(node)
        rainbow = node
    }

    // MARK: Looking

    private func lamp(_ light: SCNLight, from at: SIMD3<Float>) {
        light.type = .directional
        let node = SCNNode()
        node.light = light
        node.simdPosition = at
        node.simdLook(at: SIMD3(0, 0.8, -2.2))
        scene.rootNode.addChildNode(node)
    }

    /// Puts the camera so that Heron stands on its spot in a picture of this size, however wide. The height of the view
    /// sets the lens, so a wider window only shows more shore at the sides.
    func fit(_ size: CGSize) {
        guard size.width > 0, size.height > 0 else { return }
        self.size = size
        let at = framing.places(in: size)
        focal = Float(at.tall) * Self.far / Self.heronTall
        let half = Float(size.height) / 2
        pitch = atan((half - Float(at.horizon)) / focal)
        let below: Float = Float(at.feet.y - at.horizon)
        let rise: Float = below / focal * Self.far
        let eyeHeight: Float = Self.water + rise
        eye = SIMD3<Float>(0, eyeHeight, Self.far)
        camera.simdPosition = eye
        camera.simdEulerAngles = SIMD3(-pitch, 0, 0)
        let halfAngle: Float = atan(half / focal)
        let degrees: Float = Float(2) * halfAngle * 180 / Float.pi
        lens.fieldOfView = CGFloat(degrees)
        lens.focusDistance = CGFloat(Self.far)
        // A longer lens blurs more: as soft behind Heron as through the iPhone's, whose half angle is 18 degrees.
        let phoneAngle: Float = Float(18) * Float.pi / 180
        let ratio: Float = tan(phoneAngle) * focal / half
        let stop: Float = Float(1.1) * ratio * ratio
        lens.fStop = CGFloat(stop)
        let offCentre: Float = Float(at.feet.x - size.width / 2)
        let x: Float = offCentre / focal * Self.far
        let wading: Float = Self.water - 0.07
        heron.simdPosition = SIMD3<Float>(x, wading, 0)
        let turn: Float = atan2(-x, Self.far)
        heron.simdEulerAngles = SIMD3<Float>(0, turn, 0)
        let floating: Float = Self.water + 0.006
        gold.simdPosition = SIMD3<Float>(x, floating, 0)
    }

    /// The point of the water under a point of the picture. nil over the sky.
    func water(at point: CGPoint) -> SIMD3<Float>? {
        let sine: Float = sin(pitch)
        let cosine: Float = cos(pitch)
        let forward: SIMD3<Float> = SIMD3<Float>(0, -sine, -cosine)
        let up: SIMD3<Float> = SIMD3<Float>(0, cosine, -sine)
        let across: Float = Float(point.x - size.width / 2)
        let high: Float = Float(size.height / 2 - point.y)
        let ahead: SIMD3<Float> = forward * focal
        let sideways: SIMD3<Float> = SIMD3<Float>(across, 0, 0)
        let upward: SIMD3<Float> = up * high
        let level: SIMD3<Float> = ahead + sideways
        let ray: SIMD3<Float> = level + upward
        guard ray.y < -0.001 else { return nil }
        let drop: Float = Self.water - eye.y
        let reach: Float = drop / ray.y
        let along: SIMD3<Float> = ray * reach
        let hit: SIMD3<Float> = eye + along
        return hit.z > -30 ? hit : nil
    }

    /// The pointer crossed the picture, or left it. Heron looks that way, and the water it crossed ripples.
    func hover(at point: CGPoint?, now: Date = Date()) {
        pointer = point
        guard let point, now.timeIntervalSince(lastHover) >= 0.14, let hit = water(at: point) else { return }
        lastHover = now
        ripple(x: hit.x, z: hit.z, size: 0.35, life: 1.9)
    }

    func tap(at point: CGPoint) {
        guard let hit = water(at: point) else { return }
        ripple(x: hit.x, z: hit.z, size: 1, life: 1.9)
        ripple(x: hit.x, z: hit.z, size: 0.6, life: 1.5)
    }

    /// A job is finished: Heron dives for a fish.
    func catchFish() { body.react(.plunge) }

    var ringsOnWater: Int { rings.filter { $0.age < $0.life }.count }

    private func ripple(x: Float, z: Float, size: Float, life: Float) {
        let oldest: Int? = rings.indices.max(by: { (a: Int, b: Int) -> Bool in
            let first: Float = rings[a].age / rings[a].life
            let second: Float = rings[b].age / rings[b].life
            return first < second
        })
        guard let i = oldest else { return }
        let surface: Float = Self.water + 0.004
        rings[i].node.simdPosition = SIMD3<Float>(x, surface, z)
        (rings[i].age, rings[i].life, rings[i].size) = (0, life, size)
    }

    // MARK: Time

    /// Moves on by a moment. `still` holds everything where it is, for Reduce Motion.
    func step(_ dt: Float, still: Bool) {
        time += dt
        SCNTransaction.begin()
        SCNTransaction.animationDuration = 0
        body.state = pose
        let at = framing.places(in: size)
        if let pointer, !still {
            let off: CGFloat = pointer.x - at.feet.x
            let span: CGFloat = max(CGFloat(60), size.width * CGFloat(0.35))
            let lean: CGFloat = max(CGFloat(-1), min(CGFloat(1), off / span))
            body.eye = Float(lean) * Float(0.9)
        } else {
            body.eye = 0
        }
        body.step(dt, still: still)
        let wave: Float = sin(time * 3)
        let pulse: Float = 0.7 + 0.25 * wave
        let shine: Float = still ? 0.9 : pulse
        gold.opacity = isWaiting ? CGFloat(shine) : CGFloat(0)
        gold.simdScale = SIMD3(repeating: 0.75)
        // Rings spread from Heron's legs now and then.
        let earlier: Float = time - dt
        let beat: Int = Int(time / 2.6)
        let lastBeat: Int = Int(earlier / 2.6)
        if !still, !isWaiting, beat != lastBeat { ripple(x: heron.simdPosition.x, z: 0, size: 0.85, life: 2.6) }
        for i in rings.indices {
            if !still { rings[i].age += dt }
            let f: Float = rings[i].age / rings[i].life
            guard f < 1, !still else {
                rings[i].node.opacity = 0
                continue
            }
            let left: Float = 1 - f
            let eased: Float = 1 - left * left
            let grown: Float = 0.12 + 0.88 * eased
            let wide: Float = rings[i].size * grown
            rings[i].node.simdScale = SIMD3<Float>(repeating: max(Float(0.01), wide))
            let fading: Float = 1 - eased
            let seen: Float = 0.75 * fading
            rings[i].node.opacity = CGFloat(seen)
        }
        for one in bobbing where !still {
            let drift: Float = time * 1.2
            let phase: Float = drift + one.offset * 3
            let lift: Float = 0.012 * sin(phase)
            one.node.simdPosition.y = one.height + lift
        }
        if var flying = leap, !still {
            flying += dt / 0.9
            leap = flying < 1 ? flying : nil
            fish.isHidden = flying >= 1
            let from: Float = heron.simdPosition.x - 0.9
            let x: Float = from + flying * 0.6
            let arc: Float = sin(flying * Float.pi) * 0.8
            let height: Float = Self.water + arc
            fish.simdPosition = SIMD3<Float>(x, height, 0.5)
            let tipped: Float = (flying - 0.5) * 2
            let sideOn: Float = Float.pi / 2
            fish.simdEulerAngles = SIMD3<Float>(tipped, sideOn, 0)
        }
        SCNTransaction.commit()
    }

    /// One picture, drawn away from the screen, for tests.
    func picture(_ size: CGSize) -> NSImage? {
        guard let device = MTLCreateSystemDefaultDevice() else { return nil }
        fit(size)
        step(2, still: true)
        let renderer = SCNRenderer(device: device, options: nil)
        renderer.scene = scene
        renderer.pointOfView = camera
        renderer.autoenablesDefaultLighting = false
        return renderer.snapshot(atTime: 0, with: size, antialiasingMode: .multisampling4X)
    }

    // MARK: Small shapes

    /// A flat ring on the water.
    private static func ring(_ color: NSColor, inner: CGFloat) -> SCNNode {
        let tube = SCNTube(innerRadius: inner, outerRadius: 1, height: 0.001)
        tube.radialSegmentCount = 64
        let paint = SCNMaterial()
        paint.lightingModel = .constant
        paint.diffuse.contents = color
        paint.writesToDepthBuffer = false
        tube.materials = [paint]
        let node = SCNNode(geometry: tube)
        node.castsShadow = false
        node.opacity = 0
        node.renderingOrder = 3
        return node
    }

    /// A soft dark patch, which ties Heron to the water it stands in.
    private static func patch() -> SCNNode {
        let plane = SCNPlane(width: 1, height: 0.8)
        let paint = SCNMaterial()
        paint.lightingModel = .constant
        if let space = CGColorSpace(name: CGColorSpace.sRGB),
           let c = CGContext(data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
           let fade = CGGradient(colorsSpace: space, colors: [CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.4), CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0)] as CFArray, locations: [0, 1]) {
            c.drawRadialGradient(fade, startCenter: CGPoint(x: 32, y: 32), startRadius: 0, endCenter: CGPoint(x: 32, y: 32), endRadius: 32, options: [])
            paint.diffuse.contents = c.makeImage()
        }
        paint.writesToDepthBuffer = false
        plane.materials = [paint]
        let node = SCNNode(geometry: plane)
        node.simdEulerAngles = SIMD3(-.pi / 2, 0, 0)
        node.castsShadow = false
        node.renderingOrder = 2
        return node
    }
}

/// The way from the pointer to the stage, which the view makes when it appears.
@MainActor
final class LakeTouch {
    weak var stage: LakeStage3D?
}

/// The 3D lake in a SwiftUI page, with the painted lake under it until the first place stands. Clicks go through to
/// the page, which says what they mean.
struct LakeStageView: View {
    let framing: LakeStage3D.Framing
    let shown: LakeStage3D.Shown
    /// Reduce Motion: drawn only when something changed.
    let still: Bool
    /// Behind other windows, so it costs nothing while nobody looks.
    let paused: Bool
    var caughtAt: Date?
    var touch: LakeTouch?
    @State private var ready = false

    var body: some View {
        ZStack {
            if !ready { painted.allowsHitTesting(false) }
            LakeStageHost(framing: framing, shown: shown, still: still, paused: paused, caughtAt: caughtAt, touch: touch,
                          onReady: { if !ready { ready = true } })
        }
    }

    /// The same hour and day as a still painting.
    @ViewBuilder private var painted: some View {
        let sky = LakeSky.at(hour: shown.hour)
        let ring: Color = shown.waiting ? Color(nsColor: shown.gold) : Color.white
        switch framing {
        case .banner:
            let painter = TodayLakePainter(palette: sky.palette(on: shown.day), day: shown.day, hour: shown.hour, now: Date(), still: true,
                                           rings: [], lookedAt: nil, caughtAt: nil, legRing: ring)
            Canvas { ctx, size in painter.draw(ctx, size) }
        case .guide:
            GeometryReader { geo in
                let at = framing.places(in: geo.size)
                let side: CGFloat = at.tall / CGFloat(0.8)
                let middle: CGFloat = at.feet.y - side * CGFloat(0.44)
                ZStack(alignment: .topLeading) {
                    Canvas { ctx, size in
                        let night = sky == .night
                        let sun: Double = shown.hour == 7 || shown.hour == 19 ? 0 : 1
                        GuideLakePainter.drawLand(ctx, size, palette: sky.palette, sun: sun, night: night)
                        GuideLakePainter.drawWater(ctx, size, t: 0, still: true, feet: at.feet, ring: ring)
                    }
                    GuideHeron(look: shown.look, mood: shown.mood)
                        .frame(width: side, height: side)
                        .position(x: at.feet.x, y: middle)
                }
            }
        }
    }
}

private struct LakeStageHost: NSViewRepresentable {
    let framing: LakeStage3D.Framing
    let shown: LakeStage3D.Shown
    let still: Bool
    let paused: Bool
    let caughtAt: Date?
    let touch: LakeTouch?
    let onReady: @MainActor () -> Void

    func makeNSView(context: Context) -> LakeCanvas {
        let canvas = LakeCanvas(stage: LakeStage3D(framing: framing, shown: shown), framing: framing)
        touch?.stage = canvas.stage
        canvas.caughtAt = caughtAt
        canvas.set(still: still, paused: paused)
        canvas.onReady = onReady
        // A place built before is up already. SwiftUI takes no change of state while it is making the view.
        if canvas.stage.isReady {
            let report = onReady
            Task { @MainActor in report() }
        }
        return canvas
    }

    func updateNSView(_ canvas: LakeCanvas, context: Context) {
        touch?.stage = canvas.stage
        canvas.show(shown, framing: framing)
        canvas.set(still: still, paused: paused)
        if caughtAt != canvas.caughtAt {
            canvas.caughtAt = caughtAt
            if !still, caughtAt != nil { canvas.stage.catchFish() }
        }
    }

    static func dismantleNSView(_ canvas: LakeCanvas, coordinator: ()) { canvas.stop() }
}

/// Holds the SceneKit view and moves the stage on while it can be seen, in even steps (`ScenePace`).
@MainActor
final class LakeCanvas: NSView {
    private(set) var stage: LakeStage3D
    private var framing: LakeStage3D.Framing
    private let picture = SCNView(frame: .zero, options: nil)
    var caughtAt: Date?
    var onReady: (@MainActor () -> Void)?
    private var still = false, paused = false, stale = true
    private var link: CADisplayLink?
    private var last: CFTimeInterval = 0

    init(stage: LakeStage3D, framing: LakeStage3D.Framing) {
        self.stage = stage
        self.framing = framing
        super.init(frame: .zero)
        picture.antialiasingMode = .multisampling4X
        picture.allowsCameraControl = false
        picture.autoenablesDefaultLighting = false
        picture.rendersContinuously = false
        picture.isPlaying = false
        picture.setAccessibilityElement(false)
        addSubview(picture)
        hold(stage)
        NotificationCenter.default.addObserver(self, selector: #selector(visibilityChanged), name: NSWindow.didChangeOcclusionStateNotification, object: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("LakeCanvas is made in code") }

    private func hold(_ next: LakeStage3D) {
        stage = next
        picture.scene = next.scene
        picture.pointOfView = next.camera
        next.onChange = { [weak self] in self?.changed() }
        next.fit(bounds.size)
        changed()
    }

    /// Unseen until there is a place to show, so the painted lake under it stays in view.
    private func changed() {
        stale = true
        alphaValue = stage.isReady ? 1 : 0
        if stage.isReady { onReady?() }
    }

    func show(_ shown: LakeStage3D.Shown, framing: LakeStage3D.Framing) {
        // The guide's panel changes width from step to step, which only moves the camera.
        if framing != self.framing {
            self.framing = framing
            stage.framing = framing
            stage.fit(bounds.size)
            stale = true
        }
        if stage.show(shown) { changed() }
    }

    func set(still: Bool, paused: Bool) {
        if still != self.still { stale = true }
        (self.still, self.paused) = (still, paused)
    }

    private func start() {
        guard link == nil else { return }
        last = 0
        let link = displayLink(target: self, selector: #selector(tick(_:)))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    func stop() {
        link?.invalidate()
        link = nil
    }

    @objc private func tick(_ link: CADisplayLink) {
        let passed: CFTimeInterval = last == 0 ? 1.0 / 30 : link.timestamp - last
        if still || paused ? !stale : !ScenePace.smooth.isDue(passed: passed, refresh: link.refresh, sparing: ScenePace.isSparing) { return }
        guard !visibleRect.isEmpty else { return }
        last = link.timestamp
        stage.step(Float(min(0.1, passed)), still: still)
        stale = false
    }

    @objc private func visibilityChanged() {
        if let window, window.occlusionState.contains(.visible), !isHiddenOrHasHiddenAncestor { start() } else { stop() }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        visibilityChanged()
    }

    override func viewDidHide() {
        super.viewDidHide()
        visibilityChanged()
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        visibilityChanged()
    }

    override func layout() {
        super.layout()
        guard bounds.width >= 1, bounds.height >= 1 else { return }
        picture.frame = bounds
        stage.fit(bounds.size)
        stale = true
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

extension LakeDay {
    /// What Heron shows while it works, as on the iPhone's lake. nil while it is free, or while it waits, which the ring at its legs says.
    var work: AvatarCharacter.State? {
        switch heron {
        case "working": .fishing
        case "thinking": .thinking
        case "talking": .speaking
        case "listening": .listening
        case "error": .error
        default: nil
        }
    }
}
