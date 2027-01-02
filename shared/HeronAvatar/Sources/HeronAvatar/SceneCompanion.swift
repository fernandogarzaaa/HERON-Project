import SceneKit
import simd

@MainActor
final class SceneCompanion {
    let materials: [SCNMaterial]
    let root: SCNNode
    private let style: CompanionStyle
    private let skin: CompanionSkin
    private let binding: CompanionBinding
    private let rest: [String: simd_float4x4]
    private let cover: Bool
    private var sources = [String: SCNNode]()
    private var hold: Float = 0

    init?(style: CompanionStyle, look: AgentLook, film: Bool) {
        guard let skin = CompanionLibrary.skin(for: style.body, without: style.body.hiddenMaterial(look)),
              let geometry = skin.mesh.geometry else { return nil }
        self.skin = skin
        self.style = style
        binding = style.body.binding
        rest = skin.joints.mapValues(\.simdTransform)
        cover = !style.accessories.contains(.cowboy)
            && CompanionBody.closedHats.contains(look.hat)
        let palette = CompanionPalette(body: style.body, look: look, film: film)
        var paints = geometry.materials
        for paint in paints { palette.apply(to: paint) }
        func wear(_ item: SCNNode, on joint: String, paint: (SCNMaterial) -> Void) -> Bool {
            guard let mount = skin.joints[joint] else { return false }
            let holder = SCNNode()
            holder.simdTransform = mount.simdConvertTransform(matrix_identity_float4x4, from: skin.root)
            holder.addChildNode(item)
            mount.addChildNode(holder)
            for node in item.childNodes(passingTest: { node, _ in node.geometry != nil }) {
                for material in node.geometry?.materials ?? [] {
                    paint(material)
                    paints.append(material)
                }
            }
            return true
        }
        if style.hair != nil {
            guard let item = CompanionLibrary.hair(look, for: style.body),
                  wear(item, on: "head", paint: { palette.apply(to: $0, tiled: true) }) else { return nil }
        }
        for accessory in style.accessories {
            guard let item = CompanionLibrary.accessory(accessory, for: style.body),
                  wear(item, on: accessory.joint, paint: { palette.apply(to: $0, accessory: accessory) }) else { return nil }
        }
        materials = paints
        root = SCNNode()
        root.simdScale = SIMD3(repeating: style.height)
        root.simdPosition = style.position(.zero)
        root.addChildNode(skin.root)
    }

    func attach(to nodes: [String: SCNNode]) {
        sources = nodes
        nodes["root"]?.addChildNode(root)
    }

    var body: CompanionBody { style.body }

    /// Where an open book is held, as seen from the root bone.
    var bookPlace: SIMD3<Float> {
        var place = style.body.bookHold.place
        if style.accessories.contains(.scarf) { place.z += style.body.scarfRoom }
        return style.position(place)
    }

    /// The arms come to the book, and go back when it is put away.
    func read(_ reads: Bool, dt: Float, still: Bool) {
        let goal: Float = reads ? 1 : 0
        hold = still || abs(goal - hold) < 0.001 ? goal : hold + (goal - hold) * (1 - exp(-9 * dt))
    }

    /// `meal` leads the head and the mouth of someone who eats.
    func step(meal: FeedingAct? = nil) {
        guard let head = sources["head"], let jaw = sources["jaw"],
              let lid = sources["lidL"], let eye = sources["eyeL"] else { return }
        var pose = CompanionPose()
        let origin = style.position(binding.head)
        pose.head = head.simdOrientation
        pose.headOffset = (head.simdPosition - origin) / style.height
        pose.mouth = jaw.simdOrientation.angle / 0.36
        let closed = lid.simdOrientation
        pose.blink = (2 * atan2(closed.imag.x, closed.real) + 0.52) / 1.68
        let forward = eye.simdOrientation.act([0, 0, 1])
        pose.gaze = [atan2(forward.x, forward.z) / binding.gazeYaw,
                     asin(min(1, max(-1, forward.y))) / -binding.gazePitch]
        let ears = (sources["ears"]?.simdOrientation.imag.x ?? 0) * 2
        pose.brim = ears * 0.48
        pose.tuckBrim = cover
        pose.brow = pose.mouth - pose.blink - ears
        pose.left = limb("L", sign: -1)
        pose.right = limb("R", sign: 1)
        pose.hold = hold
        meal?.lead(&pose, body: style.body)
        for (name, node) in skin.joints where name != "body" {
            guard let bind = rest[name] else { continue }
            let delta = pose.delta(for: name, body: style.body)
            node.simdTransform = bind * delta
            if name == "head" {
                head.simdOrientation = simd_quatf(delta)
                let offset = delta.columns.3
                head.simdPosition = origin + SIMD3(offset.x, offset.y, offset.z) * style.height
            }
        }
    }

    private func limb(_ side: String, sign: Float) -> CompanionPose.Side {
        var result = CompanionPose.Side()
        if let arm = sources["arm" + side] {
            let turn = arm.simdOrientation.imag
            let restRoll: Float = style.body == .heron ? 0.065 : 0.080
            result.reach = (turn.x + 0.025) * 1.6
            result.raise = (sign * turn.z - restRoll) * 1.30
            result.twist = turn.y / 0.041
            if style.body == .heron { result.raise += max(0, -result.reach) * 0.33 }
        }
        if let leg = sources["leg" + side] {
            result.stride = leg.simdOrientation.imag.x * 3.25
            result.lift = leg.simdPosition.y / style.height
        }
        return result
    }
}
