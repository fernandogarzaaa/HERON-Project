#if os(iOS)
import HeronAvatar
import HeronGlance
import HeronPlaces
import Observation
import SceneKit
import UIKit

/// The camera's numbers. It looks down a little, and the painted horizon follows from that (`LakeBackdrop.horizon`).
enum LakeLens {
    static let half: Float = 18 * .pi / 180
    static let lift: Float = 0.17
}

/// One of the owner's bots, as the lake shows it.
struct LakeBot: Equatable, Identifiable {
    var id: String
    var look: AgentLook
    var mood: LakeMood
}

/// Heron in the lake, each bot on a home of its own, the light, the ripples and the splashes. Units are about metres.
@MainActor
final class LakeWorld {
    /// Height of the water.
    static let water: Float = 0.17
    private static let heronSize: Float = 1.35, botSize: Float = 1.12

    /// Where the camera looks.
    private struct Aim: Equatable {
        var x: Float = 0, y: Float = 1.95, z: Float = 0
        /// How much of the world fits in the part of the screen that is free.
        var tall: Float = 5.85
        /// How much must fit from side to side.
        var wide: Float = 2.7
        var turn: Float = 0
        /// How much of the screen is free, from the top. Nil is all of it.
        var free: Float?
    }

    /// Says when the camera is on its way, for the views that must keep up with it. It changes only at both ends of a move.
    @Observable
    final class Pace {
        fileprivate(set) var isMoving = false
        fileprivate(set) var here: [String] = []
        fileprivate(set) var afloat: [String] = []
        fileprivate(set) var arrived: Set<String> = []
        /// Where everyone stands now, and at what hour. A new 3D place takes a moment to build, and until then the last one
        /// stays, so what is painted behind it follows this and not what was asked for. nil before anything was shown.
        fileprivate(set) var place: HeronPlace?
        fileprivate(set) var sky: LakeSky?
    }

    private struct Mate {
        var bot: LakeBot
        var slot: Int
        var home: SCNNode
        let body: LakeCharacter
        let since: Float
        /// Which way it faces now.
        var turn: Float = 0
    }

    private struct Slot { let home: LakeProps.Home; let at: SIMD2<Float>; let stand: SIMD2<Float>; let face: Float }
    private static let slots = [
        Slot(home: .raft, at: SIMD2(-1.18, -3.3), stand: SIMD2(0.34, 0.12), face: 0.22),
        Slot(home: .dock, at: SIMD2(1.34, -2.7), stand: .zero, face: -0.22),
        Slot(home: .pad, at: SIMD2(0.7, -9.2), stand: .zero, face: 0),
        Slot(home: .pad, at: SIMD2(-2.7, -11.5), stand: .zero, face: 0.12),
        Slot(home: .pad, at: SIMD2(3.0, -11.0), stand: .zero, face: -0.12),
    ]
    static var most: Int { slots.count }
    /// Where the bots of one chat stand: in a half circle behind Heron, close enough to talk.
    private static let circle = [
        Slot(home: .pad, at: SIMD2(-1.8, -2.35), stand: .zero, face: 0.3),
        Slot(home: .pad, at: SIMD2(1.8, -2.35), stand: .zero, face: -0.3),
        Slot(home: .pad, at: SIMD2(-0.95, -4.3), stand: .zero, face: 0.12),
        Slot(home: .pad, at: SIMD2(0.95, -4.3), stand: .zero, face: -0.12),
    ]
    /// The bots of one chat are together, and nobody else is there.
    private var isGathered = false
    private var slots: [Slot] { isGathered ? Self.circle : Self.slots }

    let scene = SCNScene()
    let camera = SCNNode()
    private let key = SCNLight(), back = SCNLight()
    /// How bright the room that shines in the characters is by itself.
    private let shine: CGFloat
    private var sky: LakeSky
    private var place = HeronPlace()
    /// Indoor rooms and outdoor floors stand here. The circular pool is never shown.
    var stageGround = StageGround.water { didSet { if stageGround != oldValue { applyGround(); isStale = true } } }
    /// The pool of a place without a lake, and its edge. Kept, and always hidden: scenes no longer stand on it.
    private let pool = SCNNode(), edge = SCNNode()
    private let waterPlane = SCNNode(), shadePlane = SCNNode(), dryPlane = SCNNode()
    /// The place in real 3D, where `PlaceScenery` has one, and which place and hour it was built for.
    private var scenery: SCNNode?
    private var sceneryOf = ""
    /// How that scenery lights the characters. nil keeps the studio's light.
    private var sceneryLight: PlaceScenery.Light?
    private var isLitByPlace = false
    private let soon: Bool
    /// A place that was built before it was needed. nil inside: it can't be built.
    private var prepared: (key: String, made: PlaceScenery.Made?)?
    /// The place on its way, what was last asked to be shown, and the pages that float.
    private var arriving: (key: String, task: Task<Void, Never>)?
    private struct Asked { var sky: LakeSky, place: HeronPlace, heron: AgentLook, mood: LakeMood, bots: [LakeBot], gathered: Bool }
    private var asked: Asked?
    private var pages: [LakeBoat] = []
    /// A soft dark patch under everyone's feet, which ties them to the floor. Only shown on a 3D place.
    private var grounding: [SCNNode] = []
    private struct Prop { let node: SCNNode; let size: Float; let height: Float; let floats: Bool; let since: Float }
    private var props: [Prop] = []
    let heron: LakeCharacter
    private var mates: [Mate] = []
    private let boats: LakeBoats
    private var heronMood = LakeMood.idle
    private(set) var time: Float = 0

    private var aim = Aim() { didSet { isStale = true } }
    private var now = Aim()
    private var nowFree: Float = 0
    /// From 1 on the way past Heron to 0 where the camera comes to rest near it.
    private var passing: Float = 1
    /// How fast each number of the camera changes, in the order of `moveCamera`.
    private var speed = SIMD8<Float>.zero
    let pace = Pace()
    private var size = CGSize(width: 390, height: 844)
    private(set) var eye = SIMD3<Float>(0, 3, 10), forward = SIMD3<Float>(0, 0, -1), right = SIMD3<Float>(1, 0, 0), up = SIMD3<Float>(0, 1, 0)

    private let surface = SCNMaterial(), gold: SCNNode
    private struct Ring { let node: SCNNode; var age: Float = 9, life: Float = 1, size: Float = 1 }
    private var rings: [Ring] = []
    private struct Drop { let node: SCNNode; var at = SIMD3<Float>(0, -9, 0), speed = SIMD3<Float>.zero }
    private var drops: [Drop] = []
    private var nextDrop = 0
    private var later: [(at: Float, water: Bool, what: () -> Void)] = []
    private let fish = LakeProps.fish()
    private var leap: (at: Float, x: Float, z: Float, way: Float)?

    var still = false
    /// Something changed that must be drawn, also when everything stands still.
    var isStale = true
    /// A page is over the lake, so nobody would see it move.
    var isCovered = false
    /// Gets someone new ready for the graphics chip before they are seen, so nothing stops when they are.
    var warm: ((SCNNode) -> Void)?
    /// Whose legs the gold ring is around.
    var waiting: String?
    /// Whose sound the mouth follows on a call, and who speaks.
    weak var voice: (any AvatarVoice)?
    var speaker: String?
    /// Who has the word in a chat of several. The others turn to them.
    var talker: String?
    /// Something touched the water, for the buzz in the hand.
    var onSplash: (() -> Void)?

    var showsWaterEffects: Bool {
        !fish.isHidden || rings.contains { $0.node.opacity > 0 } || drops.contains { !$0.node.isHidden }
    }

    /// `made` is this place at this hour, built beforehand (`LakeScenery.made`), so nothing waits for it here. With `soon` the
    /// places after it are also built away from the main thread. Without it each is there at once.
    init(heron look: AgentLook, sky: LakeSky, place: HeronPlace = HeronPlace(), made: PlaceScenery.Made? = nil, soon: Bool = false) {
        self.sky = sky
        self.place = place
        self.soon = soon
        if let made { prepared = (LakeScenery.key(place, hour: sky.rawValue), made) }
        heron = LakeCharacter(look, rich: true)
        AvatarCharacter.light(scene)
        shine = scene.lightingEnvironment.intensity
        gold = Self.ringNode(OfficeColor(0xEDB92B), inner: 0.94)
        boats = LakeBoats(in: scene)
        scene.background.contents = UIColor.clear
        key.castsShadow = true
        key.shadowMode = .forward
        key.shadowSampleCount = 12
        key.shadowRadius = 4
        key.shadowBias = 2
        key.shadowMapSize = CGSize(width: 2048, height: 2048)
        key.shadowColor = UIColor.black
        lamp(key, from: SIMD3(5, 8.8, 8.8))
        lamp(back, from: SIMD3(-2.6, 3, -3.4))
        let lens = SCNCamera()
        lens.fieldOfView = CGFloat(LakeLens.half * 2 * 180 / .pi)
        lens.projectionDirection = .vertical
        (lens.zNear, lens.zFar) = (0.5, 80)
        camera.camera = lens
        scene.rootNode.addChildNode(camera)
        addWater()
        placeHeron()
        light()
        if !place.things.isEmpty { furnish(night: sky == .night, anew: true) }
        step(0.001)
    }

    // MARK: Building

    private func lamp(_ light: SCNLight, from place: SIMD3<Float>) {
        light.type = .directional
        let node = SCNNode()
        node.light = light
        node.simdPosition = place
        node.simdLook(at: SIMD3(0, 0.8, -2.2))
        scene.rootNode.addChildNode(node)
    }

    private static func ringNode(_ color: OfficeColor, inner: CGFloat) -> SCNNode {
        let tube = SCNTube(innerRadius: inner, outerRadius: 1, height: 0.001)
        tube.radialSegmentCount = 64
        let paint = OfficeLight.flat(color)
        paint.writesToDepthBuffer = false
        tube.materials = [paint]
        let node = SCNNode(geometry: tube)
        node.castsShadow = false
        node.opacity = 0
        return node
    }

    private func addWater() {
        // The water hides what stands under it, most of all close to the legs.
        let fade = UIGraphicsImageRenderer(size: CGSize(width: 128, height: 128)).image { context in
            let colors = [UIColor(white: 1, alpha: 0.88), UIColor(white: 1, alpha: 0.7), UIColor(white: 1, alpha: 0)].map(\.cgColor)
            guard let shade = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors as CFArray, locations: [0, 0.45, 1]) else { return }
            context.cgContext.drawRadialGradient(shade, startCenter: CGPoint(x: 64, y: 64), startRadius: 6, endCenter: CGPoint(x: 64, y: 64), endRadius: 64, options: .drawsBeforeStartLocation)
        }
        surface.lightingModel = .constant
        surface.transparent.contents = fade
        surface.writesToDepthBuffer = false
        waterPlane.addChildNode(flat(surface, 3.4, 3, SIMD3(0, Self.water, 0), order: 1, opacity: 1))
        scene.rootNode.addChildNode(waterPlane)
        for (node, wide, deep, down, order) in [(edge, Self.shore.x + 0.17, Self.shore.y + 0.16, Float(0.004), -2), (pool, Self.shore.x, Self.shore.y, Float(0.002), -1)] {
            let disc = SCNCylinder(radius: 1, height: 0.001)
            disc.radialSegmentCount = 72
            let paint = OfficeLight.flat(.white)
            paint.writesToDepthBuffer = false
            disc.materials = [paint]
            node.geometry = disc
            node.simdPosition = SIMD3(0, Self.water - down, 0.05)
            node.simdScale = SIMD3(wide, 1, deep)
            node.renderingOrder = order
            node.castsShadow = false
            node.isHidden = true
            scene.rootNode.addChildNode(node)
        }
        let floorPaint = SCNMaterial()
        floorPaint.lightingModel = .physicallyBased
        floorPaint.roughness.contents = 0.42
        floorPaint.metalness.contents = 0.04
        floorPaint.diffuse.contents = OfficeColor(0xC8C2B6).platformColor
        dryPlane.addChildNode(flat(floorPaint, 16, 18, SIMD3(0, 0.0, -4), order: -1, opacity: 1))
        dryPlane.isHidden = true
        scene.rootNode.addChildNode(dryPlane)
        let shade = SCNMaterial()
        shade.lightingModel = .shadowOnly
        shade.writesToDepthBuffer = false
        shadePlane.addChildNode(flat(shade, 14, 22, SIMD3(0, Self.water + 0.002, -6), order: 2, opacity: 0.2))
        scene.rootNode.addChildNode(shadePlane)

        for _ in 0..<16 {
            let node = Self.ringNode(.white, inner: 0.93)
            node.renderingOrder = 3
            scene.rootNode.addChildNode(node)
            rings.append(Ring(node: node))
        }
        gold.renderingOrder = 4
        scene.rootNode.addChildNode(gold)

        let bead = SCNSphere(radius: 0.022)
        bead.segmentCount = 8
        bead.materials = [OfficeLight.flat(OfficeColor(0xDCEFFA))]
        for _ in 0..<56 {
            let node = SCNNode(geometry: bead)
            node.castsShadow = false
            node.isHidden = true
            node.opacity = 0.85
            scene.rootNode.addChildNode(node)
            drops.append(Drop(node: node))
        }
        fish.isHidden = true
        scene.rootNode.addChildNode(fish)
    }

    private func flat(_ material: SCNMaterial, _ w: CGFloat, _ d: CGFloat, _ at: SIMD3<Float>, order: Int, opacity: CGFloat) -> SCNNode {
        let plane = SCNPlane(width: w, height: d)
        plane.materials = [material]
        let node = SCNNode(geometry: plane)
        node.simdEulerAngles = SIMD3(-.pi / 2, 0, 0)
        node.simdPosition = at
        node.renderingOrder = order
        node.opacity = opacity
        node.castsShadow = false
        return node
    }

    /// Water scenes keep the lake. Every other ground is a dry floor, never the circular pool.
    private func applyGround() {
        surround()
        let water = isLake
        // Water in 3D mirrors, takes shadows and hides the legs by itself.
        waterPlane.isHidden = !water || scenery != nil
        shadePlane.isHidden = !water || scenery != nil
        dryPlane.isHidden = water || scenery != nil
        (pool.isHidden, edge.isHidden) = (true, true)
        guard !water else { return }
        fish.isHidden = true
        leap = nil
        later.removeAll { $0.water }
        for i in rings.indices {
            rings[i].node.opacity = 0
            rings[i].age = rings[i].life
        }
        for i in drops.indices {
            drops[i].node.isHidden = true
            drops[i].at.y = -9
        }
    }

    /// Builds the 3D surroundings of this place at this hour, or takes them away where the place is painted.
    private func surround() {
        let wanted = LakeScenery.key(place, hour: sky.rawValue)
        guard wanted != sceneryOf else { return }
        sceneryOf = wanted
        scenery?.removeFromParentNode()
        scenery = nil
        sceneryLight = nil
        let lens = camera.camera
        let made = prepared?.key == wanted ? prepared?.made : wanted.isEmpty ? nil : LakeScenery.build(place, hour: sky.rawValue)
        prepared = nil
        if let made {
            let built = made.built
            scenery = built.node
            sceneryLight = made.light
            scene.rootNode.addChildNode(built.node)
            scene.background.contents = built.sky
            (scene.fogColor, scene.fogStartDistance, scene.fogEndDistance, scene.fogDensityExponent) = (built.air, built.airFrom, built.airTo, 1.4)
            lens?.zFar = 460
            // The camera focuses on whoever it looks at. What is far behind them goes soft.
            lens?.wantsDepthOfField = true
            lens?.fStop = 1.1
            lens?.focalBlurSampleCount = 16
            lens?.apertureBladeCount = 7
            // The town is too far to need a place in the shadow picture, which stays sharp for the characters.
            key.maximumShadowDistance = 34
            warm?(built.node)
        } else {
            scene.background.contents = UIColor.clear
            (scene.fogStartDistance, scene.fogEndDistance) = (0, 0)
            lens?.zFar = 80
            lens?.wantsDepthOfField = false
            key.maximumShadowDistance = 100
        }
        for patch in grounding { patch.isHidden = scenery == nil }
        boats.dress(outdoors: scenery != nil && LakeProps.isBuilt)
        isStale = true
    }

    /// Whether this place stands in 3D, so nothing needs to be painted behind it.
    var hasScenery: Bool { scenery != nil }

    /// A dark soft patch under someone's feet.
    private func ground(_ one: LakeCharacter) {
        let fade = UIGraphicsImageRenderer(size: CGSize(width: 64, height: 64)).image { context in
            let colors = [UIColor(white: 0, alpha: 0.5), UIColor(white: 0, alpha: 0.22), UIColor(white: 0, alpha: 0)].map(\.cgColor)
            guard let shade = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors as CFArray, locations: [0, 0.5, 1]) else { return }
            context.cgContext.drawRadialGradient(shade, startCenter: CGPoint(x: 32, y: 32), startRadius: 0, endCenter: CGPoint(x: 32, y: 32), endRadius: 32, options: [])
        }
        let paint = SCNMaterial()
        paint.lightingModel = .constant
        paint.diffuse.contents = fade
        paint.writesToDepthBuffer = false
        let patch = flat(paint, 1.1, 0.9, SIMD3(0, 0.006, 0.02), order: 0, opacity: 1)
        patch.isHidden = scenery == nil
        one.root.addChildNode(patch)
        grounding.append(patch)
    }

    private func placeHeron() {
        heron.root.simdScale = SIMD3(repeating: Self.heronSize)
        heron.onSplash = { [weak self] in
            guard let self, self.isLake else { return }
            self.splash(-0.6, 0.5, 30, 1.15)
            self.onSplash?()
        }
        ready(heron)
        ground(heron)
        scene.rootNode.addChildNode(heron.root)
    }

    private func ready(_ one: LakeCharacter) {
        one.onReady = { [weak self, weak one] in
            guard let self, let one else { return }
            self.isStale = true
            self.warm?(one.root)
            self.welcome()
        }
    }

    /// Whose shapes are there. A name above empty water says nothing, so it waits for them, but not for ever.
    func hasArrived(_ id: String) -> Bool { pace.arrived.contains(id) || time - (mates.first { $0.bot.id == id }?.since ?? 0) > 5 }

    private func welcome() {
        let there = Set(mates.filter { $0.body.isReady }.map(\.bot.id) + (heron.isReady ? ["heron"] : []))
        if pace.arrived != there { pace.arrived = there }
    }

    /// The lamps and what shines in the characters: the place's own where it stands in 3D, else the studio's by the hour.
    private func lamps() {
        if let place = sceneryLight {
            AvatarCharacter.light(scene, place: place)
            // The lake shows its characters a little brighter than a single stage does, by day 0.76 of the room against 0.62.
            scene.lightingEnvironment.intensity = place.environmentStrength * (0.76 / 0.62)
            (key.color, key.intensity) = (place.sun, place.sunStrength)
            (back.color, back.intensity) = (place.rim, place.rimStrength)
            isLitByPlace = true
            return
        }
        if isLitByPlace {
            AvatarCharacter.light(scene)
            isLitByPlace = false
        }
        let (color, strength, behind, room): (UInt32, Float, UInt32, CGFloat) = switch sky {
        case .dawn: (0xFFD9C2, 2.4, 0xFFD089, 0.64)
        case .day: (0xFFF3E0, 2.8, 0xFFE0A8, 0.76)
        case .dusk: (0xFFB48A, 2.5, 0xFFC078, 0.54)
        case .night: (0xC9D6F2, 1.5, 0xFFD089, 0.38)
        }
        key.color = OfficeColor(color).platformColor
        key.intensity = CGFloat(strength / .pi * 1000)
        back.color = OfficeColor(behind).platformColor
        back.intensity = CGFloat(2 / Float.pi * 1000)
        scene.lightingEnvironment.intensity = shine * room / 0.62
    }

    private func light() {
        // As the painted water is about where Heron stands.
        if place.isPlainLake {
            let a = OfficeColor(sky.colors[5]).rgb, b = OfficeColor(sky.colors[6]).rgb
            surface.diffuse.contents = OfficeColor(rgb: (a + b) / 2).platformColor
        } else { surface.diffuse.contents = OfficeColor(PlaceBook.shared.water(place, sky.rawValue).hex).platformColor }
        applyGround()
        // After the ground: that is where the scenery, and with it its light, comes and goes.
        lamps()
        guard !isLake else { return }
        let hour = sky.rawValue
        if let hex = PlaceBook.shared.scenes[place.scene]?.colors[hour]?[6] ?? PlaceBook.shared.scenes[place.scene]?.colors["day"]?[6] {
            dryPlane.childNodes.first?.geometry?.firstMaterial?.diffuse.contents = OfficeColor(css: hex).platformColor
        }
    }

    // MARK: What it shows

    func show(sky nextSky: LakeSky, place nextPlace: HeronPlace, heron look: AgentLook, mood: LakeMood, bots: [LakeBot], gathered: Bool = false) {
        asked = Asked(sky: nextSky, place: nextPlace, heron: look, mood: mood, bots: bots, gathered: gathered)
        // Everyone else changes now, and the place as soon as it is built.
        let waits = awaits(nextPlace, nextSky), sky = waits ? self.sky : nextSky, place = waits ? self.place : nextPlace
        if pace.place != place { pace.place = place }
        if pace.sky != sky { pace.sky = sky }
        let night = sky == .night, moved = place.scene != self.place.scene, turned = moved || night != (self.sky == .night)
        let rearranged = place.things != self.place.things
        let was3D = hasScenery
        if sky != self.sky || place != self.place {
            (self.sky, self.place) = (sky, place)
            light()
        }
        // Homes and things are drawn differently in a 3D place, so they are made again when it comes or goes.
        let redrawn = turned || was3D != hasScenery
        if rearranged || redrawn { furnish(night: night, anew: moved) }
        heronMood = mood
        if look != heron.look {
            heron.look = look
            sprinkle(.zero)
        }
        let regrouped = gathered != isGathered
        isGathered = gathered
        let shown = Array(bots.prefix(slots.count))
        for gone in mates where !shown.contains(where: { $0.id == gone.bot.id }) { gone.home.removeFromParentNode() }
        mates.removeAll { mate in !shown.contains { $0.id == mate.bot.id } }
        // Everyone who stays gets a place of the other arrangement first, so no two stand on one.
        if regrouped { for i in mates.indices { mates[i].slot = i } }
        for bot in shown {
            if let i = mates.firstIndex(where: { $0.bot.id == bot.id }) {
                if mates[i].bot.look != bot.look {
                    mates[i].body.look = bot.look
                    mates[i].body.celebrate()
                    sprinkle(slots[mates[i].slot].at)
                }
                mates[i].bot = bot
                if redrawn || regrouped {
                    mates[i].home.removeFromParentNode()
                    mates[i].home = home(mates[i].slot, night: night)
                    stand(&mates[i])
                }
            } else if let slot = slots.indices.first(where: { n in !mates.contains { $0.slot == n } }) {
                var mate = Mate(bot: bot, slot: slot, home: home(slot, night: night), body: LakeCharacter(bot.look, rich: false), since: time)
                ready(mate.body)
                ground(mate.body)
                stand(&mate)
                mates.append(mate)
                warm?(mate.home)
            }
        }
        let ids = mates.map(\.bot.id)
        if pace.here != ids { pace.here = ids }
        welcome()
    }

    /// Starts to build a 3D place that isn't there yet. True while it is on its way.
    private func awaits(_ place: HeronPlace, _ sky: LakeSky) -> Bool {
        let wanted = LakeScenery.key(place, hour: sky.rawValue)
        guard soon, !wanted.isEmpty, wanted != sceneryOf, wanted != prepared?.key else {
            arriving?.task.cancel()
            arriving = nil
            return false
        }
        if arriving?.key == wanted { return true }
        arriving?.task.cancel()
        arriving = (wanted, Task { [weak self] in
            let made = await LakeScenery.made(place, hour: sky.rawValue)
            guard !Task.isCancelled, let self, let asked = self.asked else { return }
            self.arriving = nil
            self.prepared = (wanted, made)
            self.show(sky: asked.sky, place: asked.place, heron: asked.heron, mood: asked.mood, bots: asked.bots, gathered: asked.gathered)
            self.float(self.pages)
        })
        return true
    }

    /// True while a place is being built for it.
    var awaitsPlace: Bool { arriving != nil }

    /// The pages the owner keeps, as paper boats.
    func float(_ pages: [LakeBoat]) {
        self.pages = pages
        for at in boats.show(pages, night: sky == .night) { ring(at.x, at.y, 0.7, life: 1.6) }
        let names = boats.here.map(\.name)
        if pace.afloat != names { pace.afloat = names }
        isStale = true
    }

    /// The boats on the water, by name.
    var afloat: [String] { pace.afloat }

    private func home(_ slot: Int, night: Bool) -> SCNNode {
        let spot = slots[slot], home = LakeProps.home(spot.home, in: place.scene, night: night, outdoors: hasScenery)
        home.simdPosition = SIMD3(spot.at.x, Self.water, spot.at.y)
        scene.rootNode.addChildNode(home)
        return home
    }

    /// Heron's pool, half as wide and half as deep as it is.
    private static let shore = SIMD2<Float>(1.55, 1.26)
    /// Where things stand and float: x, height, z and size.
    private static let ground: [SIMD4<Float>] = [SIMD4(-2.25, water, -6.4, 1.05), SIMD4(2.35, water, -6.2, 1.05), SIMD4(-0.95, water, -13.2, 1.5)]
    private static let air: [SIMD4<Float>] = [SIMD4(-1.55, 4.5, -8.5, 0.8), SIMD4(1.5, 4.9, -9.5, 0.8), SIMD4(0.1, 5.1, -11, 0.8)]

    /// Water from shore to shore. Ground places and visits stand on a dry floor.
    private var isLake: Bool { stageGround.usesWater && PlaceBook.shared.scenes[place.scene]?.isWater != false }

    /// Puts the owner's things around everyone.
    private func furnish(night: Bool, anew: Bool) {
        let before = Set(props.compactMap(\.node.name))
        for prop in props { prop.node.removeFromParentNode() }
        var free = (ground: Self.ground[...], air: Self.air[...])
        props = place.things.compactMap { id in
            guard let thing = PlaceBook.shared.things[id] else { return nil }
            let floats = thing.spot == "sky"
            guard let at = floats ? free.air.popFirst() : free.ground.popFirst() else { return nil }
            let node = LakeProps.node(thing.shapes, night: night, outdoors: hasScenery)
            node.name = id
            node.simdPosition = SIMD3(at.x, at.y, at.z)
            scene.rootNode.addChildNode(node)
            warm?(node)
            return Prop(node: node, size: at.w, height: at.y, floats: floats, since: before.contains(id) && !anew ? -9 : time)
        }
        moveProps()
    }

    /// New things grow in their place, and what hangs in the air drifts a little.
    private func moveProps() {
        for prop in props {
            let f = still ? 1 : min(1, (time - prop.since) / 0.55), back = f - 1
            let grown: Float = 1 + 2.2 * back * back * back + 1.2 * back * back
            prop.node.simdScale = SIMD3(repeating: max(0.01, prop.size * grown))
            guard prop.floats, !still else { continue }
            prop.node.simdPosition.y = prop.height + 0.12 * sin(time * 0.7 + prop.node.simdPosition.x)
            prop.node.simdEulerAngles = SIMD3(0, 0.3 * sin(time * 0.3), 0.04 * sin(time * 0.8))
        }
    }

    private func stand(_ mate: inout Mate) {
        let place = slots[mate.slot]
        mate.turn = place.face
        mate.body.root.simdPosition = SIMD3(place.stand.x, 0.075, place.stand.y)
        mate.body.root.simdEulerAngles = SIMD3(0, place.face, 0)
        mate.body.root.simdScale = SIMD3(repeating: Self.botSize)
        mate.home.addChildNode(mate.body.root)
    }

    /// Who stands on the lake.
    var here: [String] { pace.here }

    private func body(_ id: String) -> LakeCharacter { mates.first { $0.bot.id == id }?.body ?? heron }

    func greet(_ id: String) {
        guard !still else { return }
        // A tap pokes first and greets right after. The wave waits until the hop is seen.
        if let at = pokedAt[id], time - at < Self.hopSeen {
            pokedAt[id] = nil
            later.append((at: at + Self.hopSeen, water: false, what: { [weak self] in self?.body(id).greet() }))
        } else { body(id).greet() }
    }
    func celebrate(_ id: String) { if !still { body(id).celebrate() } }

    /// How long a poke's hop takes before a greeting wave may start.
    private static let hopSeen: Float = 0.6
    private var pokedAt: [String: Float] = [:]

    /// A tap on someone: a small hop.
    func poke(_ id: String) {
        guard !still, isSomeone(id) else { return }
        body(id).poke()
        pokedAt[id] = time
    }

    /// A long press on someone: a cheer, as if tickled.
    /// True when someone was tickled, so the tap that follows the long press can be left out.
    func tickle(_ id: String) -> Bool {
        guard !still, isSomeone(id) else { return false }
        body(id).tickle()
        return true
    }

    /// A boat is not someone.
    private func isSomeone(_ id: String) -> Bool { id == "heron" || mates.contains { $0.bot.id == id } }

    /// A finger dragged across the lake, or nil when it lifts. Everyone looks toward it and leans a little that way.
    func follow(_ point: CGPoint?) {
        guard let point, !still else {
            heron.look(toward: nil)
            for mate in mates { mate.body.look(toward: nil) }
            return
        }
        heron.look(toward: toward(point, from: project(SIMD3(0, 1, 0))))
        for mate in mates { mate.body.look(toward: toward(point, from: spot(mate.bot.id, up: 0.8))) }
    }

    /// Where the finger is from someone, from -1 to 1 across and up, reaching 1 about a third of the screen away.
    private func toward(_ point: CGPoint, from middle: CGPoint) -> SIMD2<Float> {
        let reach = max(60, size.width * 0.35)
        return SIMD2(Float(max(-1, min(1, (point.x - middle.x) / reach))), Float(max(-1, min(1, (middle.y - point.y) / reach))))
    }

    /// The page in Heron's beak goes to the book.
    func letGo() { heron.holdsPage = false }

    /// Heron catches a finished job.
    func dive() { heron.dive(still: still) }

    /// Heron eats. The camera comes closer for it when nothing else holds its attention.
    func feed(_ treat: AvatarTreat) {
        heron.feed(treat)
        if heron.isEating, aim == Aim() { aim = Self.meal }
        isStale = true
    }

    private static let meal = Aim(y: 1.45, tall: 3.5, wide: 2.1)

    /// Something changes also when everything else stands still.
    var isServing: Bool { heron.isEating }

    // MARK: Looking

    func lookAtAll() { aim = Aim() }

    /// At everyone, in the top `free` points of the screen.
    func lookAtAll(free: CGFloat) { aim = Aim(y: 1.75, turn: 0.04, free: Float(free)) }

    /// At the bots of one chat, in the top `free` points of the screen.
    func lookAtCircle(free: CGFloat) { aim = Aim(y: 1.75, wide: 5.3, free: Float(free)) }

    /// Heron, framed in the part of the screen the keyboard leaves free.
    func lookWhileTyping(free: CGFloat) {
        aim = Aim(x: 0, y: 1.38, z: 0, tall: 2.7, wide: 1.55, turn: -0.04, free: Float(free))
    }

    /// At one character, in the top `free` points of the screen.
    func look(at id: String, free: CGFloat) {
        if let at = place(id), at.y < -6, abs(at.x) < 1 {
            // Right behind Heron and beside the dock. From nearer by, the camera is past them both.
            aim = Aim(x: at.x, y: 1.24, z: at.y, tall: 2.6, wide: 1.5, turn: -0.05, free: Float(free))
        } else if let at = place(id) { aim = Aim(x: at.x, y: 1.24, z: at.y, tall: 2.9, wide: 1.5, turn: at.x < 0 ? -0.2 : at.x > 1 ? 0.2 : 0.08, free: Float(free)) } else { aim = Aim(x: 0, y: 1.2, z: 0, tall: 3.5, wide: 1.5, turn: -0.06, free: Float(free)) }
    }

    /// Face to face, for a call.
    func face(_ id: String, free: CGFloat) {
        if let at = place(id) { aim = Aim(x: at.x, y: 1.16, z: at.y, tall: 1.9, wide: 1.5, turn: 0, free: Float(free)) } else { aim = Aim(x: 0, y: 1.16, z: 0, tall: 2.3, wide: 1.5, turn: 0.08, free: Float(free)) }
    }

    private func place(_ id: String) -> SIMD2<Float>? {
        mates.first { $0.bot.id == id }.map { let s = slots[$0.slot]; return s.at + s.stand }
    }

    /// Where the camera is, for the painted hills.
    var pan: Double { Double(now.x) }

    func fit(_ size: CGSize) {
        guard size.width > 0, size.height > 0 else { return }
        if nowFree == 0 || nowFree == Float(self.size.height) { nowFree = Float(size.height) }
        self.size = size
        point()
    }

    private func point() {
        let h = Float(size.height), w = Float(size.width), free = max(80, nowFree)
        let tall = max(now.tall * h / free, now.wide * h / w)
        let far = tall / 2 / tan(LakeLens.half), y = now.y - (h - free) / 2 / h * tall
        let level = cos(LakeLens.lift) * far
        let over = passing * height()
        let target = SIMD3<Float>(now.x, y + over, now.z)
        eye = target + SIMD3<Float>(sin(now.turn) * level, sin(LakeLens.lift) * far, cos(now.turn) * level)
        forward = simd_normalize(target - eye)
        right = simd_normalize(simd_cross(forward, SIMD3(0, 1, 0)))
        up = simd_cross(right, forward)
        camera.simdPosition = eye
        camera.simdLook(at: target)
        if scenery != nil { camera.camera?.focusDistance = CGFloat(simd_distance(eye, target)) }
    }

    /// What `clearance` asks where the camera is now.
    private func height() -> Float { height(base(now, free: nowFree)) }

    private func height(_ at: SIMD3<Float>) -> Float { clearance(x: at.x, y: at.y, z: at.z) }

    /// Where the camera is for an aim, when nothing is in its way.
    private func base(_ aim: Aim, free: Float) -> SIMD3<Float> {
        let h = max(1, Float(size.height)), w = max(1, Float(size.width)), free = max(80, free)
        let tall = max(aim.tall * h / free, aim.wide * h / w), far = tall / 2 / tan(LakeLens.half), level = cos(LakeLens.lift) * far
        return SIMD3(aim.x + sin(aim.turn) * level, aim.y - (h - free) / 2 / h * tall + sin(LakeLens.lift) * far, aim.z + cos(aim.turn) * level)
    }

    /// Whether Heron stands on the way from here to where the camera goes.
    private var meetsHeron: Bool {
        let from = base(now, free: nowFree), to = base(aim, free: aim.free ?? Float(size.height))
        let a = SIMD2(from.x, from.z), way = SIMD2(to.x, to.z) - a, long = simd_length_squared(way)
        let part = long == 0 ? 0 : min(1, max(0, -simd_dot(a, way) / long))
        return simd_length(a + way * part) < 1.2
    }

    /// How much higher the camera flies on its way past Heron, who stands between it and the far lily pads. It keeps its angle,
    /// so the painted hills stay where they are.
    private func clearance(x: Float, y: Float, z: Float) -> Float {
        let ahead = z > 0 ? simd_smoothstep(3.6, 1.4, z) : simd_smoothstep(-1.1, -0.3, z)
        return max(0, 3.1 - y) * ahead * simd_smoothstep(1.9, 1.1, abs(x))
    }

    private var restsBesideHeron: Bool { height(base(aim, free: aim.free ?? Float(size.height))) > 0 }

    /// Where a point of the world is on the screen.
    private func project(_ p: SIMD3<Float>) -> CGPoint {
        let d = p - eye, deep = max(0.1, simd_dot(d, forward)), k = Float(size.height) / 2 / tan(LakeLens.half) / deep
        return CGPoint(x: size.width / 2 + CGFloat(simd_dot(d, right) * k), y: size.height / 2 - CGFloat(simd_dot(d, up) * k))
    }

    /// Worked out here and not read from the scene, which is being drawn on another thread meanwhile.
    private func feet(_ mate: Mate) -> SIMD3<Float> {
        let place = slots[mate.slot]
        return SIMD3(place.at.x + place.stand.x, bob(place) + 0.075, place.at.y + place.stand.y)
    }

    /// How high a home floats now.
    private func bob(_ place: Slot) -> Float { Self.water + (still || !isLake ? 0 : 0.014 * sin((time + place.at.x * 3) * 1.25)) }

    /// Where someone is on the screen, `up` above their feet.
    func spot(_ id: String, up: Float) -> CGPoint {
        if let boat = boats.place(id, water: Self.water) { return project(boat + SIMD3(0, up, 0)) }
        guard let mate = mates.first(where: { $0.bot.id == id }) else { return project(SIMD3(0, up, 0)) }
        return project(feet(mate) + SIMD3(0, up, 0))
    }

    /// How far above its feet a name sits: just over the character's own highest point. A frog is shorter than a fox,
    /// and a name at one height for all hung a head above the short ones.
    func crown(_ id: String) -> Float {
        if id == "heron" { return heron.height.map { $0 * Self.heronSize + Self.headroom } ?? 1.98 }
        return mates.first { $0.bot.id == id }?.body.height.map { $0 * Self.botSize + Self.headroom } ?? 1.55
    }
    private static let headroom: Float = 0.1

    /// Who is under a finger, or which boat.
    func who(at point: CGPoint) -> String? {
        for name in afloat {
            let boat = spot(name, up: 0.16)
            if hypot(boat.x - point.x, boat.y - point.y) < max(30, abs(spot(name, up: 0.42).y - boat.y)) { return name }
        }
        let everyone = mates.map(\.bot.id) + (heronBlocks ? [] : ["heron"])
        let near = everyone.map { id -> (String, CGFloat) in
            let middle = spot(id, up: id == "heron" ? 1 : 0.8), top = spot(id, up: 1.4)
            let reach = max(34, abs(top.y - spot(id, up: 0.8).y) * 2.2)
            return (id, hypot(middle.x - point.x, (middle.y - point.y) * 0.7) / reach)
        }
        return near.min { $0.1 < $1.1 }.flatMap { $0.1 < 1 ? $0.0 : nil }
    }

    /// A tap on the water makes a fish jump there. False when there is no water under the finger.
    func tapWater(_ point: CGPoint) -> Bool {
        let k = tan(LakeLens.half) / Float(size.height) * 2
        let x = Float(point.x - size.width / 2) * k, y = Float(size.height / 2 - point.y) * k
        let ray = forward + right * x + up * y
        guard ray.y < -0.001 else { return false }
        let hit = eye + ray * ((Self.water - eye.y) / ray.y)
        guard hit.z > -16 else { return false }
        guard isLake else { return false }
        jump(SIMD2(hit.x, hit.z))
        return true
    }

    // MARK: Water

    private func ring(_ x: Float, _ z: Float, _ size: Float = 1, life: Float = 2.4) {
        guard isLake, !still, let i = rings.indices.max(by: { rings[$0].age / rings[$0].life < rings[$1].age / rings[$1].life }) else { return }
        rings[i].node.simdPosition = SIMD3(x, Self.water + 0.004, z)
        (rings[i].age, rings[i].life, rings[i].size) = (0, life, size)
    }

    private func splash(_ x: Float, _ z: Float, _ count: Int = 22, _ power: Float = 1) {
        guard isLake, !still else { return }
        for _ in 0..<count {
            let a = Float.random(in: 0..<(2 * .pi)), out = Float.random(in: 0.25...1) * power
            drops[nextDrop].at = SIMD3(x + cos(a) * 0.06, Self.water + 0.02, z + sin(a) * 0.06)
            drops[nextDrop].speed = SIMD3(cos(a) * out, Float.random(in: 1.6...3.2) * power, sin(a) * out)
            drops[nextDrop].node.simdScale = SIMD3(repeating: Float.random(in: 0.5...1.6))
            nextDrop = (nextDrop + 1) % drops.count
        }
        for i in 0..<3 {
            later.append((at: time + Float(i) * 0.17, water: true, what: { [weak self] in
                self?.ring(x, z, 1 + Float(i) * 0.3, life: 1.6)
            }))
        }
    }

    private func sprinkle(_ at: SIMD2<Float>) {
        guard isLake else { return }
        ring(at.x, at.y, 1.9, life: 1.6)
        for side: Float in [-0.8, 0.8] { splash(at.x + side, at.y + 0.7, 9, 0.7) }
    }

    private func jump(_ at: SIMD2<Float>? = nil) {
        guard isLake, !still, leap == nil else { return }
        let way: Float = Bool.random() ? 1 : -1
        let x = at.map { $0.x - way * 0.35 } ?? -way * 0.1 + Float.random(in: -0.6...0.6)
        let z = at?.y ?? Float.random(in: -4.6 ... -1.6)
        leap = (time, x, z, way)
        splash(x, z, 6, 0.45)
    }

    // MARK: Time

    /// Moves on by a moment. `clock` is when it will be seen, for the voice.
    func step(_ dt: Float, at clock: CFTimeInterval = CACurrentMediaTime()) {
        time += dt
        SCNTransaction.begin()
        SCNTransaction.animationDuration = 0
        let due = later.filter { $0.at <= time }
        later.removeAll { $0.at <= time }
        for one in due { one.what() }
        if aim == Self.meal, !heron.isEating { aim = Aim() }
        moveCamera(dt)
        moveCharacters(dt, clock)
        boats.step(dt, time: time, water: Self.water, still: still)
        moveProps()
        if !still, isLake {
            moveWater(dt)
            moveFish(dt)
        }
        moveGold(dt)
        SCNTransaction.commit()
    }

    private func toward(_ k: Float, _ dt: Float) -> Float { still ? 1 : 1 - exp(-k * dt) }

    /// The camera starts gently, and keeps its speed when it is sent elsewhere on the way: a spring that never swings over.
    private func moveCamera(_ dt: Float) {
        let whole = Float(size.height)
        if nowFree == 0 { nowFree = whole }
        let goal = SIMD8<Float>(aim.x, aim.y, aim.z, aim.tall, aim.turn, aim.free ?? whole, aim.wide, 0)
        var at = SIMD8<Float>(now.x, now.y, now.z, now.tall, now.turn, nowFree, now.wide, 0)
        if still { (at, speed) = (goal, .zero) } else {
            let k: Float = 7.5, off = at - goal, push = (speed + off * k) * dt, left = exp(-k * dt)
            at = goal + (off + push) * left
            speed = (speed - push * k) * left
        }
        (now.x, now.y, now.z, now.tall, now.turn, nowFree, now.wide) = (at[0], at[1], at[2], at[3], at[4], at[5], at[6])
        // The free part is in points, the rest in metres.
        var off = at - goal
        off[5] /= max(1, whole)
        let moves = (off * off).sum() > 0.0001
        if pace.isMoving != moves { pace.isMoving = moves }
        // Where the camera rests beside Heron, it looks straight at whoever it is about.
        let left = simd_distance(SIMD2(now.x, now.z), SIMD2(aim.x, aim.z))
        if restsBesideHeron { passing += (simd_smoothstep(0, 1.5, left) - passing) * toward(18, dt) } else if height() == 0 || meetsHeron {
            // Going away from beside Heron, there is nothing to pass.
            passing += (1 - passing) * toward(18, dt)
        }
        point()
        // A Heron that stepped aside comes back once the camera has left its place.
        let seen: CGFloat = heronBlocks || !heron.isReady || (simd_length(SIMD2(eye.x, eye.z)) < 1 && eye.y < 2.4) ? 0 : 1, shown = heron.root.opacity
        if shown != seen { heron.root.opacity = abs(seen - shown) < 0.01 ? seen : shown + (seen - shown) * CGFloat(toward(9, dt)) }
    }

    /// Whether Heron would stand between the resting camera and the one it looks at. That happens when a tall panel leaves so
    /// little of the lake free that the camera has to stay far back.
    var heronBlocks: Bool {
        guard aim.z < -1, let free = aim.free, size.height > 0, size.width > 0 else { return false }
        let h = Float(size.height), tall = max(aim.tall * h / max(80, free), aim.wide * h / Float(size.width))
        let level = cos(LakeLens.lift) * tall / 2 / tan(LakeLens.half)
        let from = SIMD2(aim.x + sin(aim.turn) * level, aim.z + cos(aim.turn) * level)
        // It may also rest where Heron stands.
        if simd_length(from) < 1 { return true }
        guard from.y > 0 else { return false }
        return abs(from.x + (aim.x - from.x) * from.y / (from.y - aim.z)) < 1.3
    }

    private func moveCharacters(_ dt: Float, _ clock: CFTimeInterval) {
        heron.show(heronMood)
        heron.step(dt, still: still, voice: speaker == "heron" ? voice : nil, eye: atan2(eye.x, eye.z), at: clock)
        for i in mates.indices {
            let place = slots[mates[i].slot], b = still ? 0 : time + place.at.x * 3
            let home = mates[i].home, body = mates[i].body
            home.simdPosition = SIMD3(place.at.x, bob(place), place.at.y)
            let rock: Float = isLake ? 1 : 0
            home.simdEulerAngles = SIMD3(0.010 * sin(b * 0.9), 0, 0.012 * sin(b * 1.25)) * rock
            let from = SIMD2(eye.x - place.at.x, eye.z - place.at.y)
            mates[i].turn += (facing(mates[i], place) - mates[i].turn) * toward(4, dt)
            body.root.simdEulerAngles = SIMD3(0, mates[i].turn, 0)
            // Whoever comes fades in, as Heron does.
            let shown = body.root.opacity
            if !body.isReady { body.root.opacity = 0 } else if shown < 1 { body.root.opacity = shown > 0.99 ? 1 : shown + (1 - shown) * CGFloat(toward(9, dt)) }
            body.show(mates[i].bot.mood)
            body.step(dt, still: still, voice: speaker == mates[i].bot.id ? voice : nil, eye: atan2(from.x, from.y) - mates[i].turn, at: clock)
        }
    }

    /// Toward whoever has the word, but never so far that its own face can't be seen.
    private func facing(_ mate: Mate, _ home: Slot) -> Float {
        guard isGathered, let talker, talker != mate.bot.id else { return home.face }
        let way = (place(talker) ?? .zero) - home.at
        // Straight ahead is toward the owner. Whoever stands behind is looked at sideways.
        return min(max(atan2(way.x, max(way.y, 0.4)), -0.95), 0.95)
    }

    private func moveWater(_ dt: Float) {
        let beat = Int(time / 2.3)
        if beat != Int((time - dt) / 2.3) {
            if waiting == nil { ring(0, 0, 0.85, life: 3) }
            if !mates.isEmpty, isLake {
                let at = slots[mates[beat % mates.count].slot].at
                ring(at.x, at.y, 1.5, life: 3.4)
            }
        }
        for i in rings.indices {
            rings[i].age += dt
            let f = rings[i].age / rings[i].life
            guard f < 1 else {
                rings[i].node.opacity = 0
                continue
            }
            let s = 0.12 + rings[i].size * (1 - pow(1 - f, 2.2))
            rings[i].node.simdScale = SIMD3(s, 1, s)
            rings[i].node.opacity = CGFloat(0.6 * pow(1 - f, 1.4))
        }
        for i in drops.indices where drops[i].at.y > -5 {
            drops[i].speed.y -= 7.4 * dt
            drops[i].at += drops[i].speed * dt
            if drops[i].at.y < Self.water { drops[i].at.y = -9 }
            drops[i].node.isHidden = drops[i].at.y < 0
            drops[i].node.simdPosition = drops[i].at
        }
    }

    private func moveFish(_ dt: Float) {
        if leap == nil, waiting == nil, Float.random(in: 0...1) < dt / 9 { jump() }
        guard let l = leap else { return }
        let f = (time - l.at) / 0.85
        guard f < 1 else {
            fish.isHidden = true
            leap = nil
            splash(l.x + l.way * 0.7, l.z, 7, 0.5)
            return
        }
        fish.isHidden = false
        fish.simdPosition = SIMD3(l.x + l.way * f * 0.7, Self.water + sin(f * .pi) * 0.5, l.z)
        // Its nose goes along the arc.
        let steep = atan(cos(f * .pi) * 2.1)
        fish.simdOrientation = simd_quatf(angle: l.way * .pi / 2, axis: SIMD3(0, 1, 0)) * simd_quatf(angle: -steep, axis: SIMD3(1, 0, 0))
    }

    private func moveGold(_ dt: Float) {
        gold.opacity += ((waiting == nil ? 0 : 0.95) - gold.opacity) * CGFloat(toward(6, dt))
        guard let waiting else { return }
        if let mate = mates.first(where: { $0.bot.id == waiting }) {
            gold.simdPosition = feet(mate) + SIMD3(0, 0.012, 0.02)
        } else {
            gold.simdPosition = SIMD3(0, Self.water + 0.008, 0)
        }
        let s = 0.42 + (still ? 0 : 0.015 * sin(time * 2))
        gold.simdScale = SIMD3(s, 1, s)
    }
}
#endif
