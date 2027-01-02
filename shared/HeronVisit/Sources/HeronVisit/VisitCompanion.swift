#if (os(iOS) || os(macOS)) && canImport(RealityKit)
import Foundation
import HeronAvatar
import RealityKit
import simd
import os

@MainActor
final class VisitCompanion {
    private static let log = Logger(subsystem: "HeronVisit", category: "Companion")
    private static let originals: NSCache<NSURL, Entity> = {
        let cache = NSCache<NSURL, Entity>()
        cache.countLimit = 8
        cache.totalCostLimit = 56 * 1024 * 1024
        return cache
    }()
    /// The cache may drop any figure, even the one just read. Whoever is on stage keeps theirs, for the next change of clothes.
    private struct OnStage { weak var figure: Entity? }
    private static var onStage: [URL: OnStage] = [:]
    private let original: Entity

    let root = Entity()
    let body: CompanionBody
    private let model: ModelEntity
    private let rest: [Transform]
    private let joints: [String]
    private let head = Entity()
    private let brim = Entity()
    private let reflections = Entity()
    private let clothes = Entity()
    private let tucksCrest: Bool
    private var gaze = SIMD2<Float>.zero

    init?(_ wardrobe: StageWardrobe) {
        guard let kind = CompanionBody(look: wardrobe.look) else { return nil }
        guard let original = Self.original(kind.url) else { return nil }
        let actor = original.clone(recursive: true)
        guard let model = actor.findEntity(named: "Performance") as? ModelEntity else {
            Self.log.error("Visit model is unavailable. Falling back to the classic figure.")
            return nil
        }
        let joints = model.jointNames.map { String($0.split(separator: "/").last ?? "") }
        let rest = model.jointTransforms
        guard rest.count == joints.count, Set(joints).count == joints.count,
              Set(["body", "head", "brim", "jaw", "eyeL", "eyeR", "lidUpperL", "lidLowerL", "lidUpperR", "lidLowerR"]).isSubset(of: joints) else {
            Self.log.error("Visit model has an incomplete skeleton. Falling back to the classic figure.")
            return nil
        }
        self.original = original
        Self.onStage = Self.onStage.filter { $0.value.figure != nil }
        if let url = kind.url { Self.onStage[url] = OnStage(figure: original) }
        self.model = model
        self.body = kind
        self.rest = rest
        self.joints = joints
        let look = wardrobe.look
        tucksCrest = kind == .heron ? !["none", "headphones", "flower", "cowboy"].contains(look.hat)
            : look.hat != "cowboy" && CompanionBody.closedHats.contains(look.hat)
        root.name = "heron"
        clothes.name = kind.rawValue
        let height: Float = kind.visit.height
        clothes.scale = SIMD3(repeating: height)
        clothes.position.z = -kind.visit.centerZ * height
        VisitFabric.dress(actor, body: kind, wardrobe: wardrobe)
        clothes.addChild(actor)
        root.addChild(clothes)
        let shadow = RealityFigure.contactShadow(width: 1.33, depth: 0.93)
        for sole in kind.visit.soles {
            let center = clothes.convert(position: sole.center, to: root)
            OfficeInterior.contact(in: shadow, at: center, footprint: sole.size * height)
        }
        root.addChild(shadow)
        head.name = "companion-head"
        brim.name = "companion-brim"
        clothes.addChild(head)
        head.addChild(brim)
        addCatchlights()
        dress(wardrobe)
        reset()
    }

    private func addCatchlights() {
        reflections.name = "eye-reflections"
        head.addChild(reflections)
        // The robot's eyes are lights of their own.
        guard body != .robot else { return }
        let radius = body.visit.eyeRadius
        let anchors = body.binding
        let mesh = MeshResource.generateSphere(radius: radius * 0.115)
        var glint = UnlitMaterial()
        glint.color = .init(tint: VisitPaint.rgb(1, 0.965, 0.885))
        for eye in [anchors.eyeL, anchors.eyeR] {
            let spot = ModelEntity(mesh: mesh, materials: [glint])
            spot.position = eye - anchors.head + SIMD3(-0.20, 0.245, 0.955) * radius
            spot.scale = [1.12, 0.95, 0.34]
            reflections.addChild(spot)
        }
    }

    private static func copy(_ url: URL?) -> Entity? { original(url)?.clone(recursive: true) }

    private static func original(_ url: URL?) -> Entity? {
        guard let url else { return nil }
        let key = url as NSURL
        if let figure = onStage[url]?.figure { return figure }
        if let figure = originals.object(forKey: key) { return figure }
        do {
            let figure = try Entity.load(contentsOf: url)
            keep(figure, from: url)
            return figure
        } catch {
            log.error("Companion import failed \(error.localizedDescription, privacy: .private)")
            return nil
        }
    }

    private static func keep(_ figure: Entity, from url: URL) {
        let bytes = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        originals.setObject(figure, forKey: url as NSURL, cost: bytes)
    }

    /// Reads the body and hair without holding up the main thread. Before iOS 18 they are read when the figure is made.
    static func prepare(_ wardrobe: StageWardrobe) async {
        guard #available(iOS 18.0, macOS 15.0, *), let body = CompanionBody(look: wardrobe.look) else { return }
        for url in [body.url, body.hairURL(wardrobe.look)].compactMap({ $0 }) {
            guard onStage[url]?.figure == nil, originals.object(forKey: url as NSURL) == nil else { continue }
            if let figure = try? await Entity(contentsOf: url) { keep(figure, from: url) }
        }
    }

    private func dress(_ wardrobe: StageWardrobe) {
        let look = wardrobe.look
        if let hair = body.hair(look), let part = Self.copy(body.hairURL(look)) {
            VisitFabric.dress(part, body: body, wardrobe: wardrobe, tiled: true)
            let mount = Entity()
            mount.name = "hair:" + hair
            mount.position = -body.binding.head
            mount.addChild(part)
            head.addChild(mount)
        }
        var custom = Set<CompanionAccessory>()
        for accessory in CompanionAccessory.selected(by: look) {
            guard accessory.rawValue != body.sculptedGlasses else { continue }
            guard let part = Self.copy(body.url(for: accessory)) else {
                Self.log.error("Using the classic \(accessory.rawValue, privacy: .public) accessory")
                continue
            }
            VisitFabric.dress(part, body: body, wardrobe: wardrobe, accessory: accessory)
            let joint = accessory.joint
            let parent = joint == "brim" ? brim : (joint == "head" ? head : clothes)
            let mount = Entity()
            let slot = accessory == .cowboy ? "hat" : (accessory == .monocle ? "glasses" : "wear")
            mount.name = slot + ":" + accessory.rawValue
            mount.position = -(body.binding.pivots[joint] ?? .zero)
            let place = Entity()
            place.transform = Transform(matrix: body.placement(accessory))
            place.addChild(part)
            mount.addChild(place)
            parent.addChild(mount)
            custom.insert(accessory)
        }
        let outfit = OfficeColor.named(look.outfit)
        RealityAccessories.details(look, head: head, torso: clothes, body: body)
        let anchors = body.binding
        if look.hat != "none", !custom.contains(.cowboy) {
            let hat = RealityAccessories.hat(look.hat, outfit: outfit)
            hat.name = "hat:" + look.hat
            let closed = !["party", "flower", "headphones"].contains(look.hat)
            let radii = body.fit.hatRadii
            let width = closed ? radii.x / 0.14 : 1
            let length = closed ? radii.y / 0.14 : 1
            hat.scale = [width, min(width, 1.12), length]
            hat.position = anchors.hat - anchors.brim
            if look.hat == "headphones" {
                hat.position.y -= 0.113
                hat.scale.x = body.fit.temple / 0.18
            }
            brim.addChild(hat)
        }
        if look.glasses != "none", !custom.contains(.monocle), !body.wearsSculptedGlasses(look) {
            let item = RealityAccessories.glasses(look.glasses)
            let centers = anchors.lensR - anchors.lensL
            item.position = (anchors.lensR + anchors.lensL) * 0.5 - anchors.head
            item.scale = [centers.x / 0.14, body.fit.lensRadius / 0.045, 1]
            item.orientation = simd_quatf(from: [1, 0, 0], to: simd_normalize(centers))
            head.addChild(item)
        }
        if look.wear != "none", custom.isDisjoint(with: [.scarf, .bowtie, .tie]) {
            let item = RealityAccessories.wear(look.wear, outfit: outfit)
            let collar = anchors.collar
            switch look.wear {
            case "cape", "backpack":
                let rear: Float = body.visit.rear
                item.position = [0, collar.y - 0.67, rear + 0.20]
            case "scarf":
                let radii = body.fit.collarRadii
                item.scale = [radii.x / 0.14, 1, radii.y / 0.14]
                item.position = collar - [0, 0.8, radii.y]
            case "tie":
                item.findEntity(named: "tieKnot")?.position = collar + [0, -0.017, 0.018]
                item.findEntity(named: "tieBlade")?.position = anchors.chest + [0, -0.035, 0.04]
            default:
                item.position = collar - [0, 0.74, 0.16]
            }
            clothes.addChild(item)
        }
    }

    func apply(_ pose: CompanionPose) {
        var transforms = rest
        for i in rest.indices {
            let delta = pose.delta(for: joints[i], body: body)
            transforms[i] = Transform(matrix: rest[i].matrix * delta)
        }
        model.jointTransforms = transforms
        let anchors = body.binding
        head.transform = Transform(matrix: pose.delta(for: "head", body: body))
        head.position += anchors.head
        reflections.isEnabled = pose.blink < 0.36
        brim.transform = pose.tuckBrim ? Transform() : Transform(matrix: pose.delta(for: "brim", body: body))
        brim.position += anchors.brim - anchors.head
    }

    /// Where its mouth is when it bites, with the size of its sculpture.
    func bite(relativeTo room: Entity?) -> simd_float4x4 {
        clothes.transformMatrix(relativeTo: room) * Transform(translation: body.bite).matrix
    }

    func reset() {
        gaze = .zero
        var pose = CompanionPose()
        pose.alertness = body.visit.alert ? 1 : 0
        pose.tuckBrim = tucksCrest
        apply(pose)
    }

    func animate(time: Float, dt: Float, gazeTarget: SIMD2<Float>, typing: Bool, speech: Float, meal: FeedingAct?, curious: Float, hop: Float) {
        gaze += (gazeTarget - gaze) * (1 - exp(-dt * 10))
        let voice = min(1, max(0, speech))
        let blinkTime = time.truncatingRemainder(dividingBy: 11.2)
        let close = min(abs(blinkTime - 2.11), abs(blinkTime - 6.38), abs(blinkTime - 9.26))
        let nod = voice * sin(time * 7.5)
        let pitch = -gaze.y * 0.11 + nod * 0.024 + (typing ? 0.065 : 0)
        let yaw = gaze.x * 0.205 + 0.021 * sin(time * 0.94)
        let roll = curious * 0.094 + 0.012 * sin(time * 1.61)
        var pose = CompanionPose()
        pose.alertness = body.visit.alert ? 1 : 0
        pose.head = simd_quatf(angle: yaw, axis: [0, 1, 0])
            * simd_quatf(angle: pitch, axis: [1, 0, 0])
            * simd_quatf(angle: roll, axis: [0, 0, 1])
        pose.headOffset.y = 0.003 * nod
        pose.gaze = gaze * 0.78
        pose.blink = min(1, max(0, (0.105 - close) / 0.075))
        pose.mouth = voice
        pose.brow = 0.68 * curious + 0.16 * nod - (typing ? 0.12 : 0)
        pose.brim = -min(0.038, max(0, hop * 0.14))
        pose.tuckBrim = tucksCrest
        pose.left.raise = min(1, max(0, hop) * 3.2)
        pose.right.raise = pose.left.raise * 0.80
        pose.left.reach = typing ? -0.55 : 0
        pose.right.reach = typing ? -0.43 : 0
        meal?.lead(&pose, body: body)
        apply(pose)
    }
}
#endif
