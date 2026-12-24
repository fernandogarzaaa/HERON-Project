import SceneKit
import simd

/// What an avatar shows. The app says which one it is; the avatar never decides that itself.
public enum AvatarMood: String, Sendable, CaseIterable {
    case idle, thinking, speaking, listening, waiting, error, done

    public var pose: OfficePose {
        switch self {
        case .idle: .stand
        case .thinking: .think
        case .speaking: .talk
        case .listening: .listen
        case .waiting: .wave
        case .error: .slump
        case .done: .cheer
        }
    }
}

public enum AvatarFraming: String, Sendable, CaseIterable {
    /// Head and shoulders, for a round picture.
    case portrait
    /// The whole character.
    case full
}

/// One character, one light and a camera, on nothing: the background stays clear.
@MainActor
final class AvatarStage {
    let scene = SCNScene()
    let camera = SCNNode()
    private(set) var look: AgentLook
    private(set) var night: Bool
    private(set) var mood: AvatarMood
    private var body: OfficeCharacter
    private let lens = SCNCamera()
    private let sun = SCNLight()
    private var time: Float = 0
    private var since: Float = 0

    init(look: AgentLook, mood: AvatarMood, framing: AvatarFraming, night: Bool) {
        self.look = look
        self.mood = mood
        self.night = night
        body = OfficeCharacter(look, night: night)
        scene.background.contents = PlatformColor.clear
        scene.rootNode.addChildNode(body.root)

        sun.type = .directional
        let sunNode = SCNNode()
        sunNode.light = sun
        sunNode.simdPosition = v3(2.5, 4, 5)
        sunNode.simdLook(at: v3(0, 0, 0))
        scene.rootNode.addChildNode(sunNode)
        light()

        lens.fieldOfView = CGFloat(Self.angle)
        lens.zNear = 0.5
        lens.zFar = 30
        camera.camera = lens
        scene.rootNode.addChildNode(camera)
        frame(framing)
    }

    private static let angle: Float = 22

    private func light() {
        sun.color = OfficeColor(night ? 0xB9CCF2 : 0xFFF3DF).platformColor
        sun.intensity = CGFloat((night ? Float(1.1) : Float(2.3)) / Float.pi * 1000)
    }

    /// How much of the character is in the picture. The camera stands a little to the side, so a beak or a snout shows as
    /// well. These are the browser's numbers (`booth` in `assets/office/office.js`).
    func frame(_ framing: AvatarFraming) {
        let portrait = framing == .portrait
        let far: Float = portrait ? 2.95 : 5.4, middle: Float = portrait ? 1.05 : 0.84
        let turn: Float = 0.3
        camera.simdPosition = v3(sin(turn) * far, middle + 0.18, cos(turn) * far)
        camera.simdLook(at: v3(portrait ? 0.03 : 0, middle, 0))
    }

    /// The narrower side of the view is the one that must fit.
    func fit(_ size: CGSize) {
        lens.projectionDirection = size.width < size.height ? .horizontal : .vertical
    }

    /// True when something changed.
    @discardableResult
    func show(look: AgentLook, mood: AvatarMood, night: Bool) -> Bool {
        var changed = false
        if look != self.look || night != self.night {
            self.look = look
            self.night = night
            body.root.removeFromParentNode()
            body = OfficeCharacter(look, night: night)
            scene.rootNode.addChildNode(body.root)
            light()
            changed = true
        }
        if mood != self.mood {
            self.mood = mood
            since = time
            changed = true
        }
        return changed
    }

    /// Moves on by a moment. `still` puts the character in its pose at once.
    func step(_ dt: Float, still: Bool) {
        time += dt
        SCNTransaction.begin()
        SCNTransaction.animationDuration = 0
        // A cheer is news for a moment only. A still picture keeps it.
        let over = !still && mood == .done && time - since > 3
        body.step(over ? .stand : mood.pose, seated: false, time: time, dt: dt, still: still)
        SCNTransaction.commit()
    }
}
