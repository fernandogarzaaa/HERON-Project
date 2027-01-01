#if os(iOS) || os(macOS)
import SceneKit
import simd

@MainActor
final class StudioPuppet {
    private struct Joint {
        let bone: SCNNode
        let rest: simd_float4x4

        init?(_ name: String, in bones: [SCNNode]) {
            guard let joint = bones.first(where: { $0.name == name }) else { return nil }
            bone = joint
            rest = joint.simdTransform
        }

        func pose(_ rotation: simd_quatf, offset: SIMD3<Float> = .zero) {
            var delta = simd_float4x4(rotation)
            delta.columns.3 = SIMD4(offset, 1)
            bone.simdTransform = rest * delta
        }
    }

    private let partner: StudioPartner
    let node = SCNNode()
    let meshes: [SCNNode]
    private let head, brim, jaw, eyeL, eyeR: Joint
    private let upperL, upperR, lowerL, lowerR: Joint

    init?(scene: SCNScene?, partner: StudioPartner) {
        self.partner = partner
        guard let root = scene?.rootNode else { return nil }
        meshes = root.childNodes(passingTest: { node, _ in node.geometry != nil && node.skinner != nil })
        let bones = meshes.compactMap(\.skinner).flatMap(\.bones)
        guard bones.contains(where: { $0.name == "body" }),
              let head = Joint("head", in: bones),
              let brim = Joint("brim", in: bones),
              let jaw = Joint("jaw", in: bones),
              let eyeL = Joint("eyeL", in: bones),
              let eyeR = Joint("eyeR", in: bones),
              let upperL = Joint("lidUpperL", in: bones),
              let upperR = Joint("lidUpperR", in: bones),
              let lowerL = Joint("lidLowerL", in: bones),
              let lowerR = Joint("lidLowerR", in: bones) else { return nil }
        for material in meshes.flatMap({ $0.geometry?.materials ?? [] }) {
            if let name = material.name, name == "BrushedWool" || name.hasSuffix("Nap") {
                material.isDoubleSided = false
            }
        }
        self.head = head
        self.brim = brim
        self.jaw = jaw
        self.eyeL = eyeL
        self.eyeR = eyeR
        self.upperL = upperL
        self.upperR = upperR
        self.lowerL = lowerL
        self.lowerR = lowerR
        for child in root.childNodes { node.addChildNode(child) }
        apply(.neutral)
    }

    func apply(_ pose: PracticePerformance.Pose) {
        node.simdPosition.y = pose.lift
        let face = FacialPerformance(pose, partner: partner)
        head.pose(face.head)
        brim.pose(face.brim)
        jaw.pose(face.jaw, offset: face.jawOffset)
        eyeL.pose(face.gaze)
        eyeR.pose(face.gaze)
        upperL.pose(face.upper)
        upperR.pose(face.upper)
        lowerL.pose(face.lower)
        lowerR.pose(face.lower)
    }
}

private extension StudioPartner {
    func jawHeight(_ opening: Float) -> Float {
        switch self {
        case .vesper: 0.027 - 0.031 * opening
        case .maple: -0.0325 * opening
        case .quill: -0.031 * opening
        case .basil: -0.042 * opening
        case .iris: -0.01285 * opening
        case .ember: -0.04 * opening
        }
    }

    var jawPitch: Float { self == .iris ? 0.064 : 0.068 }
    var upperLidPitch: Float { self == .iris ? 0.757 : 0.755 }
    var lowerLidPitch: Float { self == .iris ? -0.416 : -0.51 }
}

private struct FacialPerformance {
    let head, brim, jaw, gaze, upper, lower: simd_quatf
    let jawOffset: SIMD3<Float>

    init(_ pose: PracticePerformance.Pose, partner: StudioPartner) {
        func pitch(_ angle: Float) -> simd_quatf { simd_quatf(angle: angle, axis: [1, 0, 0]) }
        func yaw(_ angle: Float) -> simd_quatf { simd_quatf(angle: angle, axis: [0, 1, 0]) }
        head = yaw(pose.turn) * pitch(pose.nod) * simd_quatf(angle: pose.tilt, axis: [0, 0, 1])
        brim = pitch(pose.brimPitch)
        jaw = pitch(partner.jawPitch * pose.mouth)
        jawOffset = [0, partner.jawHeight(pose.mouth), 0]
        let x = min(1, max(-1, pose.gazeX))
        let y = min(1, max(-1, pose.gazeY))
        gaze = yaw(0.135 * x) * pitch(-0.135 * y)
        upper = pitch(partner.upperLidPitch * pose.blink)
        lower = pitch(partner.lowerLidPitch * pose.blink)
    }
}
#endif
