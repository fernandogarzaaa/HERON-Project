#if os(iOS)
import HeronAvatar
import HeronPlaces
import SceneKit

/// What someone on the lake is doing.
enum LakeMood: Equatable, Sendable {
    case idle, listening, thinking, working, fishing, reading, waiting, talking, asleep, upset
    /// The computer can't be reached, so nobody knows.
    case away
}

/// Someone who lives on the lake. This is the one file that knows how a character is drawn.
@MainActor
final class LakeCharacter {
    /// The feet are at its origin and it faces +z.
    let root = SCNNode()
    private let body: AvatarCharacter
    /// Leans and turns toward a finger dragged across the lake. The root itself may be turned by whoever places the character.
    private let pose = SCNNode()
    private let page = LakeProps.page()
    private var paper = LakePage()
    /// Where a finger asks it to look, from -1 to 1 across and up. Nil when no finger is down.
    private var toward: SIMD2<Float>?
    /// Where it looks now, following `toward` or coming back to rest.
    private var looking = SIMD2<Float>.zero
    private var mood = LakeMood.idle
    private var since: Float = 0, time: Float = 0
    /// The water breaks under the dive.
    var onSplash: (() -> Void)?
    /// Its shapes are there, at first or after a new look.
    var onReady: (() -> Void)?

    var isReady: Bool { body.isReady }
    /// Its highest point above its feet, before the lake scales it.
    var height: Float? { body.height }

    /// `rich` draws every feather, for the one closest to the camera.
    init(_ look: AgentLook, rich: Bool) {
        body = AvatarCharacter(look: look, light: !rich)
        root.addChildNode(pose)
        pose.addChildNode(body.node)
        page.isHidden = true
        page.simdPosition = LakePage.rest
        pose.addChildNode(page)
        body.whenReady = { [weak self] in self?.onReady?() }
        body.onMoment = { [weak self] moment in
            guard let self else { return }
            switch moment {
            case .splash: self.onSplash?()
            // The page waits for `rise`, and then for Heron to stand upright again.
            case .rise: self.paper.rose()
            }
        }
    }

    /// A new look grows in its place with a small pop.
    var look: AgentLook {
        get { body.look }
        set { body.look = newValue }
    }

    var holdsPage: Bool {
        get { !page.isHidden }
        set {
            paper.hold(newValue)
            showPage()
        }
    }

    func show(_ mood: LakeMood) {
        guard mood != self.mood else { return }
        (self.mood, since) = (mood, time)
    }

    /// Plunge into the water, and come up with a page.
    func dive(still: Bool) {
        if still { holdsPage = true } else {
            paper.dive()
            showPage()
            body.react(.plunge)
        }
    }

    func feed(_ treat: AvatarTreat) { body.feed(treat) }
    var isEating: Bool { body.isEating }
    func celebrate() { body.react(.celebrate) }
    func greet() { body.react(.wave) }
    /// Poked: a small hop.
    func poke() { body.react(.tap) }
    /// Tickled with a long press: a cheer.
    func tickle() { body.react(.celebrate) }

    /// A finger dragged across the lake asks it to look there, from -1 to 1 across and up. Nil lets it look ahead again.
    func look(toward: SIMD2<Float>?) { self.toward = toward }

    /// `voice` is what its mouth follows on a call. `eye` is where the camera is, as a turn from straight ahead.
    func step(_ dt: Float, still: Bool, voice: (any AvatarVoice)?, eye: Float?, at clock: CFTimeInterval) {
        time += dt
        body.voice = voice
        body.eye = eye
        body.state = state
        // While a finger is down it looks there, not at the camera.
        if let toward, !still { body.eye = toward.x * 0.9 }
        body.step(dt, still: still, at: clock)
        paper.step(dt)
        showPage()
        follow(dt, still: still)
    }

    private func showPage() {
        page.isHidden = !paper.isShown
        let (scale, at) = paper.placement
        page.simdScale = SIMD3(repeating: scale)
        page.simdPosition = at
    }

    /// Turns and leans a little toward the finger, and settles back when it lifts. With Reduce Motion it stays as it is.
    private func follow(_ dt: Float, still: Bool) {
        let goal = still ? .zero : toward ?? .zero
        looking += (goal - looking) * (still ? 1 : 1 - exp(-9 * dt))
        if simd_length(looking) < 0.0005, goal == .zero { looking = .zero }
        pose.simdEulerAngles = SIMD3(-looking.y * 0.1, looking.x * 0.22, -looking.x * 0.09)
    }

    private var state: AvatarCharacter.State {
        switch mood {
        case .idle: .idle
        case .listening: .listening
        case .thinking: .thinking
        case .working: .working
        case .fishing: .fishing
        case .reading: .reading
        // A wave now and then, not all the time.
        case .waiting: (time - since).truncatingRemainder(dividingBy: 7) < 2 ? .waiting : .listening
        case .talking: .speaking
        case .asleep: .sleeping
        case .upset: .error
        case .away: .unreachable
        }
    }
}

/// Homes on the water, and small things.
@MainActor
enum LakeProps {
    enum Home: Int, CaseIterable { case raft, dock, pad }

    /// Another scene has three homes of its own, in the same order.
    /// `outdoors` is for a place in real 3D, where a flat colour would look like cut paper.
    static func home(_ kind: Home, in scene: String, night: Bool, outdoors: Bool = false) -> SCNNode {
        // In 3D the lake's own homes are built from the same list of solids as every other scene's.
        if outdoors, isBuilt, let names = PlaceBook.shared.scenes[scene]?.homes ?? PlaceBook.shared.scenes[HeronPlace.lake]?.homes,
           names.indices.contains(kind.rawValue), let shapes = PlaceBook.shared.homes[names[kind.rawValue]] {
            return node(shapes, night: night, outdoors: true)
        }
        guard scene != HeronPlace.lake, let names = PlaceBook.shared.scenes[scene]?.homes, names.indices.contains(kind.rawValue), let shapes = PlaceBook.shared.homes[names[kind.rawValue]] else { return home(kind, night: night, outdoors: outdoors) }
        return node(shapes, night: night, outdoors: outdoors)
    }

    /// The solids of a thing or a home, as one.
    static func node(_ shapes: [PlaceBook.Shape], night: Bool, outdoors: Bool = false) -> SCNNode {
        if outdoors, isBuilt { return OfficeModels.home(shapes.map { solid($0) }, night: night) }
        let s = OfficeShape()
        for one in shapes {
            let color = OfficeColor(one.color), at = one.at, size = one.size, turn = one.turn
            switch one.kind {
            case .box: s.box(size[0], size[1], size[2], color, at.x, at.y, at.z, size[3], rx: turn.x, ry: turn.y, rz: turn.z)
            case .cyl: s.cylinder(size[0], size[1], size[2], color, at.x, at.y, at.z, rx: turn.x, ry: turn.y, rz: turn.z)
            case .ball: s.ball(1, color, at.x, at.y, at.z, scale: SIMD3(size[0], size[1], size[2]), rx: turn.x, ry: turn.y, rz: turn.z)
            case .cone: s.cone(size[0], size[1], color, at.x, at.y, at.z, rx: turn.x, ry: turn.y, rz: turn.z)
            }
        }
        return s.node(clay(night: night, outdoors: outdoors))
    }

    /// False draws a 3D place's homes with the flat solids, for the pictures that compare the two.
    static var isBuilt = true

    private static func solid(_ one: PlaceBook.Shape) -> OfficeModels.HomeSolid {
        let kind: OfficeModels.HomeSolid.Kind = switch one.kind {
        case .box: .box
        case .cyl: .cylinder
        case .ball: .ball
        case .cone: .cone
        }
        return OfficeModels.HomeSolid(kind: kind, color: one.color, at: one.at, size: one.size, turn: one.turn)
    }

    /// Homes and things stand at the height of the water, or of the ground that is level with it.
    private static func clay(night: Bool, outdoors: Bool) -> SCNMaterial {
        // `sun` is from where `LakeWorld`'s key light looks to where it stands.
        OfficeLight.clay(night: night, props: outdoors, ground: LakeWorld.water, sun: SIMD3<Float>(5, 8, 11))
    }

    private static func home(_ kind: Home, night: Bool, outdoors: Bool) -> SCNNode {
        let s = OfficeShape()
        switch kind {
        case .raft:
            planks(s, 1.75, 1.35)
            pole(s, 0.8, -0.78, 0.4, -0.58, lean: -0.42)
            pole(s, 0.8, 0.02, 0.4, -0.58, lean: 0.42)
            s.box(0.05, 0.85, 0.95, .lagoon, -0.62, 0.42, -0.15, 0.02, rz: -0.52)
            s.box(0.05, 0.85, 0.95, OfficeColor(0x38ABA3), -0.16, 0.42, -0.15, 0.02, rz: 0.52)
            s.cylinder(0.012, 0.012, 1.05, wood, 0.80, 0.55, -0.55)
            s.box(0.3, 0.19, 0.012, .clay, 0.64, 0.96, -0.55, 0.004)
            s.cylinder(0.05, 0.045, 0.1, .white, 0.72, 0.12, 0.45)
        case .dock:
            planks(s, 1.6, 1.3)
            s.box(0.62, 0.34, 0.36, OfficeColor(0x9C744E), 0, 0.24, 0.44, 0.03)
            s.box(0.38, 0.02, 0.24, .night, 0, 0.42, 0.42, 0.008)
            s.box(0.38, 0.24, 0.02, .night, 0, 0.53, 0.55, 0.008, rx: 0.25)
            s.cylinder(0.014, 0.014, 1.35, .night, 0.68, 0.7, -0.5)
            s.box(0.24, 0.02, 0.24, .night, 0.68, 1.42, -0.5, 0.008)
            s.box(0.17, 0.2, 0.17, OfficeColor(0xFFE9C4), 0.68, 1.3, -0.5, 0.03)
            s.box(0.3, 0.22, 0.3, OfficeColor(0xC49767), -0.6, 0.18, -0.42, 0.03)
            s.box(0.24, 0.2, 0.24, OfficeColor(0xB98A5E), -0.6, 0.38, -0.42, 0.03)
        case .pad:
            s.cylinder(0.92, 0.86, 0.07, OfficeColor(0x5E9A4B), 0, 0.02, 0, sides: 40)
            s.cylinder(0.42, 0.40, 0.06, .reed, -1.15, 0, 0.35, sides: 30)
            s.cylinder(0.30, 0.28, 0.06, OfficeColor(0x6A9F4E), 1.1, 0, 0.55, sides: 30)
            for i in 0..<8 {
                let a: Float = Float(i) * 0.785
                let petal = OfficeColor(i % 2 == 1 ? 0xF3B9C8 : 0xFBE3EA)
                let x: Float = -0.62 + cos(a) * 0.1, z: Float = 0.28 + sin(a) * 0.1
                s.ball(0.09, petal, x, 0.15, z, scale: SIMD3<Float>(0.65, 1.25, 0.65))
            }
            s.ball(0.05, .white, -0.62, 0.2, 0.28)
        }
        return s.node(clay(night: night, outdoors: outdoors))
    }

    private static let wood = OfficeColor(0x8F6A48)

    private static func pole(_ s: OfficeShape, _ long: Float, _ x: Float, _ y: Float, _ z: Float, lean: Float) {
        s.cylinder(0.016, 0.016, long, wood, x, y, z, rz: lean)
    }

    private static func planks(_ s: OfficeShape, _ w: Float, _ d: Float) {
        let count = Int((w / 0.3).rounded()), colors: [UInt32] = [0xB98A5E, 0xC49767, 0xAD7F55]
        let wide: Float = w / Float(count)
        for i in 0..<count {
            let x: Float = (Float(i) + 0.5) * wide - w / 2
            s.box(wide - 0.015, 0.09, d, OfficeColor(colors[i % 3]), x, 0.03, 0, 0.03)
        }
        for z: Float in [-d * 0.32, d * 0.32] { s.cylinder(0.13, 0.13, w + 0.1, wood, 0, -0.07, z, rz: .pi / 2) }
    }

    static func fish() -> SCNNode {
        let s = OfficeShape()
        s.ball(0.07, OfficeColor(0xC9D9E4), 0, 0, 0, scale: SIMD3<Float>(0.55, 0.8, 1.7))
        s.cone(0.06, 0.1, OfficeColor(0x8FB0C6), 0, 0, -0.15, rx: .pi / 2)
        for side: Float in [-1, 1] { s.ball(0.012, .ink, side * 0.03, 0.02, 0.08, sides: 8, rows: 6) }
        return s.node(OfficeLight.clay(night: false))
    }

    /// The finished page.
    static func page() -> SCNNode {
        let s = OfficeShape()
        s.box(0.34, 0.44, 0.012, OfficeColor(0xFFFDF8), 0, 0, 0, 0.005)
        for (i, w) in ([0.14, 0.24, 0.24, 0.18] as [Float]).enumerated() {
            s.box(w, 0.014, 0.004, OfficeColor(i == 0 ? 0x58504A : 0xC9C0B8), w / 2 - 0.13, 0.15 - Float(i) * 0.05, 0.008, 0.001)
        }
        s.cylinder(0.055, 0.055, 0.006, OfficeColor(0x24704F), 0, -0.12, 0.008, rx: .pi / 2)
        s.box(0.022, 0.05, 0.004, .white, 0.012, -0.115, 0.013, 0.001, rz: -0.7)
        s.box(0.022, 0.03, 0.004, .white, -0.018, -0.127, 0.013, 0.001, rz: 0.75)
        let node = s.node(OfficeLight.clay(night: false))
        node.simdOrientation = simd_quatf(angle: -0.12, axis: SIMD3(1, 0, 0))
        return node
    }
}
#endif
