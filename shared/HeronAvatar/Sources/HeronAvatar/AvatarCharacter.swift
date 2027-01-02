import SceneKit
import simd

/// What a character's body is doing.
public enum OfficePose: String, Sendable, CaseIterable { case stand, walk, sit, type, think, talk, wave, cheer, slump, sip, listen, sleep, work, fish, read, away }

/// One character to put in a scene of your own: about 1.3 tall, facing +z, with its feet at y = 0.
///
/// Its shapes are built away from the main thread, so `node` can be empty for a moment. `whenReady` says when it isn't.
/// Call `AvatarCharacter.light(_:)` once for the scene, and `step(_:)` for every picture.
@MainActor
public final class AvatarCharacter {
    /// What it shows until told otherwise. The app says which one it is; the character never decides that itself.
    public enum State: String, Sendable, CaseIterable {
        case idle, listening, thinking, speaking, waiting, working, fishing, reading, sleeping, done, error, unreachable

        public var pose: OfficePose {
            switch self {
            case .idle: .stand
            case .listening: .listen
            case .thinking: .think
            case .speaking: .talk
            case .waiting: .wave
            case .working: .work
            case .fishing: .fish
            case .reading: .read
            case .sleeping: .sleep
            case .done: .cheer
            case .error: .slump
            case .unreachable: .away
            }
        }
    }

    /// Something short, after which the state goes on.
    public enum Reaction: String, Sendable, CaseIterable {
        case tap, wave = "hello", celebrate = "party", plunge, stop, pop
    }

    /// The moments of a plunge that sounds and splashes go with.
    public enum Moment: String, Sendable { case splash, rise }

    /// The browser's characters have this size in the office too.
    nonisolated static let tall: Float = 0.76

    public let node = SCNNode()
    public var state: State = .idle
    /// A new look is built away from the main thread and then changes places with the old one, with a small pop.
    public var look: AgentLook { didSet { if look != oldValue { dress() } } }
    public var onMoment: ((Moment) -> Void)?
    /// Called when a look has been built and is on `node`.
    public var whenReady: (() -> Void)?
    public private(set) var isReady = false
    /// Extra categories of lamps that light it.
    private let lamps: Int
    /// Whose sound the mouth follows, and who hears the owner.
    public weak var voice: (any AvatarVoice)?
    /// Where whoever looks on is, as a turn from straight ahead. nil when nobody in particular does.
    public var eye: Float?

    private(set) var model: CharacterModel?
    /// How high its highest point is above its feet, before whoever places it scales it. nil until a look is built.
    public var height: Float? { model.map { $0.top * $0.stretch.y * Self.tall } }
    private let light: Bool, film: Bool
    private let inner = SCNNode()
    private var bones: [SCNNode] = []
    private var materials: [SCNMaterial] = [], bending: [SCNMaterial] = []
    private var motion: CharacterMotion?
    private var companion: SceneCompanion?
    private var meal: SceneMeal?
    private var time: Float = 0
    private var grey = false
    /// The book it reads. Made when it is first needed.
    private var book: SCNNode?

    /// `light` has fewer, larger feathers: for several at once and for small sizes. `now` builds it at once, for a still picture.
    public convenience init(look: AgentLook, light: Bool = true, now: Bool = false) { self.init(look: look, light: light, film: true, now: now) }

    /// `model` is the one for this look, from somebody who has it already.
    init(look: AgentLook, light: Bool, film: Bool, now: Bool, model: CharacterModel? = nil, lamps: Int = 0) {
        self.look = look
        self.lamps = lamps
        self.light = light
        self.film = film
        inner.simdScale = SIMD3(repeating: Self.tall)
        node.addChildNode(inner)
        if let model {
            put(model)
        } else if now {
            if let model = CompanionLibrary.now(look, light: light) { put(model) }
        } else {
            dress()
        }
    }

    /// The light that shines in eyes, beaks and shells. Characters are dull without it. With `place`, it is that of the
    /// 3D place they stand in.
    public static func light(_ scene: SCNScene, place: PlaceScenery.Light? = nil) { CharacterSurface.light(scene, place: place) }

    private func dress() {
        if let model = CompanionLibrary.ready(look, light: light) { return put(model) }
        let look = look, light = light
        Task { [weak self] in
            let made = await CompanionLibrary.made(look, light: light)
            // Another look may have been chosen meanwhile.
            guard let self, let made, self.look == look else { return }
            self.put(made)
        }
    }

    private func put(_ model: CharacterModel) {
        let companion = model.style.flatMap { SceneCompanion(style: $0, look: look, film: film) }
        if model.style != nil, companion == nil {
            if let fallback = CharacterWorkshop.shared.model(look, light: light) { put(fallback) }
            return
        }
        let again = self.model != nil
        guard let motion = CharacterMotion(model) else { return }
        // SceneKit settles which lamps reach a shape when the shape enters the scene, so it goes in finished.
        let holder = inner.parent
        inner.removeFromParentNode()
        inner.childNodes.forEach { $0.removeFromParentNode() }
        self.model = model
        self.motion = motion
        self.companion = companion
        if let companion { meal?.serve(companion) } else { meal = nil }
        materials = companion?.materials ?? []
        bending = []
        var named: [String: SCNNode] = [:]
        bones = model.bones.map { bone in
            let node = SCNNode()
            node.simdPosition = bone.rest
            (bone.parent.flatMap { named[$0] } ?? inner).addChildNode(node)
            named[bone.name] = node
            return node
        }
        // The stretch of a build is on the root, under the size the owner of `node` may give it.
        companion?.attach(to: named)
        inner.simdScale = model.stretch * Self.tall
        for (part, shape) in zip(model.parts, CharacterShapes.of(model, look: look, light: light)) {
            guard let bone = named[part.bone], let own = shape.copy() as? SCNGeometry else { continue }
            let bends = companion == nil && part.bone == "body", material = CharacterSurface.material(part.material, bends: bends, film: film, cuts: !light)
            if bends {
                material.setValue(NSValue(scnVector4: SCNVector4(model.low, model.high, model.chest, 0)), forKey: "heronNeck")
                bending.append(material)
            }
            materials.append(material)
            if companion != nil && part.material == "glass" { material.transparency = 0.045 }
            own.materials = [material]
            let node = SCNNode(geometry: own)
            node.castsShadow = CharacterSurface.castsShadow(part.material)
            if bends {
                // The bend moves points outside the box that SceneKit measured, and it would leave them out at the edge of a view.
                let box = node.boundingBox
                node.boundingBox = (SCNVector3(box.min.x - 0.4, box.min.y - 0.3, box.min.z - 0.4), SCNVector3(box.max.x + 0.4, box.max.y + 0.3, box.max.z + 0.4))
            }
            bone.addChildNode(node)
        }
        inner.enumerateHierarchy { node, _ in node.categoryBitMask |= lamps }
        holder?.addChildNode(inner)
        grey = false
        isReady = true
        move(state.pose, seated: false, time: time, dt: 1, still: true)
        if again { react(.pop) }
        whenReady?()
    }

    /// An open book in front of its chest while it reads, leaning and hopping with the body.
    private func hold(_ reads: Bool) {
        guard reads || book?.isHidden == false, let model, let root = bones.first else { return }
        if book == nil { book = Self.openBook() }
        guard let book else { return }
        if book.parent !== root {
            root.addChildNode(book)
            book.enumerateHierarchy { node, _ in node.categoryBitMask |= lamps }
        }
        let chest: Float = model.chest * 0.92 - model.bones[0].rest.y
        book.simdPosition = companion?.bookPlace ?? SIMD3(0, chest, 0.46)
        book.simdEulerAngles = SIMD3(-0.55, 0, 0)
        book.isHidden = !reads
    }

    private static func openBook() -> SCNNode {
        func sheet(_ size: SIMD3<Float>, _ color: OfficeColor, rough: Double) -> SCNGeometry {
            let box = SCNBox(width: CGFloat(size.x), height: CGFloat(size.y), length: CGFloat(size.z), chamferRadius: CGFloat(min(size.x, size.y, size.z) * 0.3))
            let paint = SCNMaterial()
            paint.lightingModel = .physicallyBased
            paint.diffuse.contents = color.platformColor
            paint.roughness.contents = NSNumber(value: rough)
            box.materials = [paint]
            return box
        }
        let book = SCNNode()
        book.name = "book"
        for side: Float in [-1, 1] {
            let half = SCNNode()
            // The covers open toward the reader, who is behind the book.
            half.simdEulerAngles = SIMD3(0, side * 0.32, 0)
            let cover = SCNNode(geometry: sheet(SIMD3(0.21, 0.29, 0.014), OfficeColor(0x3E6B73), rough: 0.75))
            cover.simdPosition = SIMD3(side * 0.105, 0, 0)
            let pages = SCNNode(geometry: sheet(SIMD3(0.19, 0.265, 0.022), OfficeColor(0xF4ECDC), rough: 0.9))
            pages.simdPosition = SIMD3(side * 0.099, 0, -0.016)
            half.addChildNode(cover)
            half.addChildNode(pages)
            book.addChildNode(half)
        }
        return book
    }

    public func react(_ reaction: Reaction) { motion?.react(reaction.rawValue, at: time) }

    /// Gives it something to eat: the food comes to its mouth and is gone in three bites, and then its state goes on as before.
    /// False when it can't be shown.
    @discardableResult
    public func feed(_ treat: AvatarTreat) -> Bool {
        guard let companion, let next = SceneMeal(treat, after: meal, lamps: lamps) else { return false }
        meal?.clear()
        next.serve(companion)
        meal = next
        return true
    }

    public var isEating: Bool { meal != nil }

    /// Moves on by a moment. `still` puts the character in its pose at once, for Reduce Motion. `clock` is when the picture
    /// will be seen, for the voice.
    public func step(_ dt: Float, still: Bool = false, at clock: CFTimeInterval = CACurrentMediaTime()) {
        time += dt
        move(state.pose, seated: false, time: time, dt: dt, still: still, mouth: voice.map { $0.mouth(at: clock) ?? .closed }, owner: voice?.ownerLevel)
    }

    /// The same for somebody who keeps the time and the pose, as the office does.
    func move(_ pose: OfficePose, seated: Bool, time: Float, dt: Float, still: Bool, mouth: AvatarMouth? = nil, owner: Float? = nil) {
        self.time = time
        guard let motion else { return }
        motion.step(pose.rawValue, seated: seated, time: time, dt: dt, still: still, mouth: mouth, owner: owner, eye: eye)
        SCNTransaction.begin()
        SCNTransaction.animationDuration = 0
        for (node, joint) in zip(bones, motion.joints) {
            node.simdPosition = joint.place
            node.simdOrientation = joint.turn
            node.simdScale = joint.size
            if node.isHidden == joint.seen { node.isHidden = !joint.seen }
        }
        let swallowed = meal?.step(dt, still: still) ?? false
        // With Reduce Motion only the food changes.
        companion?.read(pose == .read && meal == nil, dt: dt, still: still)
        companion?.step(meal: still ? nil : meal?.act)
        if meal?.act.isOver == true {
            meal?.clear()
            meal = nil
        }
        // The book is put away for a treat.
        hold(pose == .read && meal == nil)
        let b = motion.bend, bend = NSValue(scnVector4: SCNVector4(b.x, b.y, b.z, b.w))
        for material in bending { material.setValue(bend, forKey: "heronBend") }
        if grey != (pose == .away) {
            grey = pose == .away
            for material in materials { material.setValue(NSNumber(value: grey ? 0.85 : 0), forKey: "heronGrey") }
        }
        SCNTransaction.commit()
        if swallowed, !still, !seated { react(.tap) }
        if let onMoment { for name in motion.events() { if let moment = Moment(rawValue: name) { onMoment(moment) } } }
    }
}

/// SceneKit's own copies of the shapes. Two characters with the same look share them.
@MainActor
private enum CharacterShapes {
    private static let kept: NSCache<NSString, NSArray> = {
        let cache = NSCache<NSString, NSArray>()
        cache.countLimit = 24
        return cache
    }()

    static func of(_ model: CharacterModel, look: AgentLook, light: Bool) -> [SCNGeometry] {
        var worn = look
        worn.desk = ""
        let key = "\(worn)|\(light)|\(model.style?.key ?? "")" as NSString
        if let known = kept.object(forKey: key) as? [SCNGeometry] { return known }
        let made = model.parts.map { part in
            let sources = [source(part.places, .vertex, 3), source(part.facing, .normal, 3), source(part.spots, .texcoord, 2), source(part.paint, .color, 4)]
            return SCNGeometry(sources: sources, elements: [SCNGeometryElement(indices: part.corners, primitiveType: .triangles)])
        }
        kept.setObject(made as NSArray, forKey: key)
        return made
    }

    private static func source<Vector: SIMD>(_ values: [Vector], _ meaning: SCNGeometrySource.Semantic, _ parts: Int) -> SCNGeometrySource where Vector.Scalar == Float {
        SCNGeometrySource(data: values.withUnsafeBufferPointer { Data(buffer: $0) }, semantic: meaning, vectorCount: values.count, usesFloatComponents: true,
                          componentsPerVector: parts, bytesPerComponent: MemoryLayout<Float>.size, dataOffset: 0, dataStride: MemoryLayout<Vector>.stride)
    }
}

/// How the camera stands. The browser's numbers (`framing` in `Characters/characters.js`, `aim` in `assets/office/figure.js`).
extension CharacterModel {
    /// The middle, the height and the width that must fit, on a character in a scene.
    func framing(_ kind: AvatarFraming) -> (middle: Float, height: Float, width: Float) {
        let high: Float = top * stretch.y + (kind == .full ? 0.06 : 0.05), low: Float
        switch kind {
        case .portrait: low = (eye - 0.50) * stretch.y
        case .call: low = 0.50 * stretch.y
        case .full: low = 0
        }
        let width: Float = kind == .portrait ? max(0.80, wide * 2 + 0.06) : max(1.05, wide * 2 + 0.1)
        return ((low + high) / 2 * AvatarCharacter.tall, (high - low) * AvatarCharacter.tall, width * stretch.x * AvatarCharacter.tall)
    }
}
