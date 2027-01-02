import QuartzCore
import SceneKit
import simd

/// What an avatar shows. The app says which one it is; the avatar never decides that itself.
public enum AvatarMood: String, Sendable, CaseIterable {
    case idle, thinking, speaking, listening, waiting, error, done, fishing, reading, sleeping

    public var pose: OfficePose {
        switch self {
        case .idle: .stand
        case .thinking: .think
        case .speaking: .talk
        case .listening: .listen
        case .waiting: .wave
        case .error: .slump
        case .done: .cheer
        case .fishing: .fish
        case .reading: .read
        case .sleeping: .sleep
        }
    }
}

public enum AvatarFraming: String, Sendable, CaseIterable {
    /// Head and shoulders, for a round picture.
    case portrait
    /// From the waist up, as on a video call.
    case call
    /// The whole character.
    case full
}

/// A place to stand a single character in: which one, at which hour, in the place's eight colours for that hour.
public struct AvatarScenery: Equatable, Sendable {
    public var scene: String
    public var hour: String
    public var colors: [String]

    public init(scene: String, hour: String, colors: [String]) {
        self.scene = scene
        self.hour = hour
        self.colors = colors
    }
}

/// One character, two lamps and a camera, on nothing: the background stays clear unless the character is given a place.
@MainActor
final class AvatarStage {
    let scene = SCNScene()
    let camera = SCNNode()
    private(set) var look: AgentLook
    private(set) var mood: AvatarMood
    /// Whose sound the mouth follows.
    weak var voice: (any AvatarVoice)?
    /// Called when the shapes of a look are ready to be drawn.
    var onReady: (() -> Void)?
    private let body: AvatarCharacter
    private let lens = SCNCamera()
    private let key = SCNLight(), rim = SCNLight()
    /// The studio's light as it was before a place took over.
    private var studioLight: (environment: CGFloat, key: Any, keyStrength: CGFloat, rim: Any, rimStrength: CGFloat)?
    private var framing: AvatarFraming
    private var size = CGSize(width: 1, height: 1)
    private var time: Float = 0
    private var since: Float = 0

    /// `light` draws fewer, larger feathers. `now` builds the character at once, for a still picture, unless its `model` is given.
    init(look: AgentLook, mood: AvatarMood, framing: AvatarFraming, light: Bool, now: Bool = false, model: CharacterModel? = nil) {
        self.look = look
        self.mood = mood
        self.framing = framing
        body = AvatarCharacter(look: look, light: light, film: true, now: now, model: model)
        body.eye = Self.turn
        scene.background.contents = PlatformColor.clear
        scene.rootNode.addChildNode(body.node)
        AvatarCharacter.light(scene)

        key.castsShadow = true
        key.shadowMode = .forward
        key.shadowMapSize = CGSize(width: 1024, height: 1024)
        key.shadowRadius = 4
        key.shadowSampleCount = 12
        key.shadowBias = 2
        key.shadowColor = PlatformColor.black
        key.automaticallyAdjustsShadowProjection = false
        key.orthographicScale = 1.7
        key.zNear = 1
        key.zFar = 10
        lamp(key, 0xFFEBD0, 2.7, from: v3(2.4, 4.2, 3.4))
        lamp(SCNLight(), 0xD7E6F5, 1.35, from: v3(-2.8, 2.6, 2.4))
        lamp(rim, 0xFFD089, 1.85, from: v3(-2.6, 3, -3.4))

        lens.fieldOfView = CGFloat(Self.angle)
        lens.projectionDirection = .vertical
        lens.zNear = 0.5
        lens.zFar = 30
        camera.camera = lens
        scene.rootNode.addChildNode(camera)
        body.whenReady = { [weak self] in
            self?.aim()
            self?.onReady?()
        }
        aim()
    }

    /// How wide the camera sees, and how far it stands to the side, so a beak or a snout shows as well.
    private static let angle: Float = 22, turn: Float = 0.35

    /// The same light in dark mode, as in the browser: by night light a small face is too dim to read.
    private func lamp(_ light: SCNLight, _ color: UInt32, _ strength: Float, from place: SIMD3<Float>) {
        light.type = .directional
        light.color = OfficeColor(color).platformColor
        light.intensity = CGFloat(strength / Float.pi * 1000)
        let node = SCNNode()
        node.light = light
        node.simdPosition = place
        node.simdLook(at: v3(0, 0.6, 0))
        scene.rootNode.addChildNode(node)
    }

    private var place: AvatarScenery?
    private var surroundings: SCNNode?
    /// The places are built for the lake's larger characters.
    private static let placeSize: Float = 0.6
    /// How open the lens is in a place: smaller is softer behind the character.
    static var placeStop: CGFloat = 0.45
    /// How much of the day's light the surroundings keep at each hour. The character takes the place's own light (`shine`),
    /// which dims less, so a face can still be read at night.
    private static let placeLight: [String: CGFloat] = ["dawn": 0.86, "dusk": 0.72, "night": 0.34]

    /// Stands the character in a 3D place, or back on nothing. The place is turned to lie behind the character as the camera
    /// sees it, fades into its air with distance, and is out of focus, as behind someone on a video call. True when it changed.
    /// `soon` builds it away from the main thread: the place before, or nothing, stays until it is there, and then `onReady` is called.
    @discardableResult
    func surround(_ next: AvatarScenery?, soon: Bool = false) -> Bool {
        guard next != place else { return false }
        place = next
        arriving?.cancel()
        arriving = nil
        guard let next else {
            stand(in: nil)
            return true
        }
        let keep = Self.placeLight[next.hour]
        guard soon else {
            let built = PlaceScenery.build(next.scene, hour: next.hour, colors: next.colors)
            if let built { Self.dim(built.node, to: keep) }
            stand(in: built.map { PlaceScenery.Made(built: $0, light: PlaceScenery.light(next.scene, hour: next.hour, colors: next.colors)) })
            return true
        }
        arriving = Task { [weak self] in
            let made = await PlaceScenery.made(next.scene, hour: next.hour, colors: next.colors) { Self.dim($0, to: keep) }
            guard !Task.isCancelled, let self else { return }
            self.arriving = nil
            self.stand(in: made)
            self.onReady?()
        }
        return true
    }

    /// The place on its way.
    private var arriving: Task<Void, Never>?
    /// True while a place is being built for it.
    var awaitsPlace: Bool { arriving != nil }

    nonisolated private static func dim(_ root: SCNNode, to keep: CGFloat?) {
        guard let keep else { return }
        let shade = PlatformColor(white: keep, alpha: 1)
        var seen = Set<ObjectIdentifier>()
        root.enumerateHierarchy { node, _ in
            for material in node.geometry?.materials ?? [] where seen.insert(ObjectIdentifier(material)).inserted {
                material.multiply.contents = shade
            }
        }
    }

    private func stand(in made: PlaceScenery.Made?) {
        surroundings?.removeFromParentNode()
        surroundings = nil
        if let built = made?.built {
            let size = Self.placeSize
            built.node.simdScale = SIMD3<Float>(repeating: size)
            built.node.simdEulerAngles.y = Self.turn
            // The water of a place stays just under the character's feet.
            built.node.simdPosition.y = -PlaceScenery.waterLevel * size - 0.01
            scene.rootNode.addChildNode(built.node)
            surroundings = built.node
            scene.background.contents = built.sky
            scene.fogColor = built.air
            scene.fogStartDistance = built.airFrom * CGFloat(size)
            scene.fogEndDistance = built.airTo * CGFloat(size)
            scene.fogDensityExponent = 1.4
            lens.zFar = 460 * Double(size)
            lens.wantsDepthOfField = true
            lens.fStop = Self.placeStop
            lens.focalBlurSampleCount = 16
            lens.apertureBladeCount = 7
            shine(made?.light)
        } else {
            shine(nil)
            scene.background.contents = PlatformColor.clear
            scene.fogStartDistance = 0
            scene.fogEndDistance = 0
            lens.zFar = 30
            lens.wantsDepthOfField = false
        }
        aim()
    }

    /// Lights the character by the place around it, or by the studio again.
    func shine(_ place: PlaceScenery.Light?) {
        if let studioLight {
            AvatarCharacter.light(scene)
            scene.lightingEnvironment.intensity = studioLight.environment
            (key.color, key.intensity) = (studioLight.key, studioLight.keyStrength)
            (rim.color, rim.intensity) = (studioLight.rim, studioLight.rimStrength)
            self.studioLight = nil
        }
        guard let place else { return }
        studioLight = (scene.lightingEnvironment.intensity, key.color, key.intensity, rim.color, rim.intensity)
        AvatarCharacter.light(scene, place: place)
        key.color = place.sun
        // This stage's own lamp by day, and as much less at other hours as the lake's.
        key.intensity *= place.sunStrength / PlaceScenery.daySun
        rim.color = place.rim
        rim.intensity = place.rimStrength
    }

    var isReady: Bool { body.isReady }
    private var studio = false

    func prepareStudio() -> Bool {
        guard body.isReady else { return false }
        studio = true
        aim()
        key.intensity = 720
        key.color = OfficeColor(0xFFE6C8).platformColor
        key.shadowRadius = 6
        key.shadowColor = PlatformColor.black.withAlphaComponent(0.68)
        for node in scene.rootNode.childNodes {
            guard let lamp = node.light, lamp !== key else { continue }
            let rim = node.simdPosition.z < 0
            lamp.intensity = rim ? 480 : 385
            lamp.color = OfficeColor(rim ? 0xFFDCAD : 0xDCEAFF).platformColor
        }
        scene.lightingEnvironment.intensity *= 0.86
        body.node.enumerateChildNodes { node, _ in
            guard let geometry = node.geometry else { return }
            for surface in geometry.materials {
                if surface.name == "glass" { surface.transparency = 0.02 }
                guard surface.lightingModel == .physicallyBased else { continue }
                guard let rough = surface.roughness.contents as? NSNumber else { continue }
                let value = rough.floatValue
                if value >= 0.24 && value < 0.4 {
                    surface.roughness.contents = NSNumber(value: Float(0.4))
                    surface.clearCoat.intensity = 0.35
                }
            }
        }
        return true
    }

    func studioAngle(_ radians: Float) {
        body.node.simdEulerAngles.y = Self.turn - radians
        body.eye = max(-0.35, min(0.35, radians))
    }

    func frame(_ framing: AvatarFraming) {
        self.framing = framing
        aim()
    }

    func fit(_ size: CGSize) {
        guard size.width > 0, size.height > 0 else { return }
        self.size = size
        aim()
    }

    /// Puts the camera where the character, with its hat, just fits.
    private func aim() {
        guard let model = body.model else { return }
        var f = model.framing(framing)
        if studio && framing == .full {
            f.height = max(f.height, (model.top * 1.13 + 0.06) * AvatarCharacter.tall)
            f.height *= 1.09
            f.middle = f.height * 0.435
            f.width = max(f.width, (model.wide * 2 + 0.1) * 1.15 * AvatarCharacter.tall)
        }
        let shape = Float(size.width / size.height), lift: Float = 0.09
        let far: Float = max(f.height, f.width / shape) / 2 / tan(Self.angle * Float.pi / 360) + 0.35 * AvatarCharacter.tall
        camera.simdPosition = v3(sin(Self.turn) * cos(lift) * far, f.middle + sin(lift) * far, cos(Self.turn) * cos(lift) * far)
        camera.simdLook(at: v3(0, f.middle, 0))
        lens.focusDistance = CGFloat(far)
    }

    /// True when something changed.
    @discardableResult
    func show(look: AgentLook, mood: AvatarMood) -> Bool {
        var changed = false
        if look != self.look {
            self.look = look
            body.look = look
            changed = true
        }
        if mood != self.mood {
            self.mood = mood
            since = time
            changed = true
        }
        return changed
    }

    /// Moves on by a moment. `still` puts the character in its pose at once. `clock` is when it will be seen, for the voice.
    func step(_ dt: Float, still: Bool, at clock: CFTimeInterval = CACurrentMediaTime()) {
        time += dt
        // A cheer is news for a moment only. A still picture keeps it.
        let over = !still && mood == .done && time - since > 3
        body.move(over ? .stand : mood.pose, seated: false, time: time, dt: dt, still: still, mouth: voice.map { $0.mouth(at: clock) ?? .closed }, owner: voice?.ownerLevel)
    }
}
