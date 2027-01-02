import Foundation
import simd

public struct CompanionPose: Sendable {
    public struct Side: Sendable {
        public var reach: Float = 0
        public var raise: Float = 0
        public var twist: Float = 0
        public var stride: Float = 0
        public var lift: Float = 0
        public init() {}
    }

    public var head = simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)
    public var headOffset = SIMD3<Float>.zero
    public var gaze = SIMD2<Float>.zero
    public var brim: Float = 0
    public var blink: Float = 0
    public var alertness: Float = 0
    public var mouth: Float = 0
    public var brow: Float = 0
    public var tuckBrim = false
    /// How far long arms have come forward to hold a book, from 0 to 1.
    public var hold: Float = 0
    public var left = Side()
    public var right = Side()
    public init() {}

    public func delta(for joint: String, body: CompanionBody) -> simd_float4x4 {
        let rig = body.binding
        func bounded(_ value: Float, _ lo: Float = -1, _ hi: Float = 1) -> Float {
            value.isFinite ? min(hi, max(lo, value)) : 0
        }
        func pitch(_ a: Float) -> simd_quatf { simd_quatf(angle: a, axis: [1, 0, 0]) }
        func yaw(_ a: Float) -> simd_quatf { simd_quatf(angle: a, axis: [0, 1, 0]) }
        func roll(_ a: Float) -> simd_quatf { simd_quatf(angle: a, axis: [0, 0, 1]) }
        func moved(_ rotation: simd_quatf, _ offset: SIMD3<Float>) -> simd_float4x4 {
            var transform = simd_float4x4(rotation)
            transform.columns.3 = SIMD4(offset, 1)
            return transform
        }
        switch joint {
        case "head":
            let length = simd_length(head.vector)
            guard length.isFinite, length > 0 else { return matrix_identity_float4x4 }
            let q = simd_quatf(vector: head.vector / (head.real < 0 ? -length : length))
            let arc = q.angle
            let turn = arc > 0.31 ? simd_slerp(pitch(0), q, 0.31 / arc) : q
            return moved(turn, [bounded(headOffset.x, -0.012, 0.012),
                                bounded(headOffset.y, -0.012, 0.012),
                                bounded(headOffset.z, -0.012, 0.012)])
        case "brim":
            if tuckBrim {
                let scale: SIMD4<Float> = body == .heron ? [0.56, 0.075, 0.50, 1] : SIMD4(body.traits?.tuck ?? [0.70, 0.36, 0.85], 1)
                return simd_float4x4(diagonal: scale)
            }
            return simd_float4x4(pitch(bounded(brim, -0.12, 0.12)))
        case "jaw":
            let open = bounded(mouth, 0, 1)
            return moved(pitch(open * rig.jawPitch), [0, open * rig.jawLocalY, 0])
        case "eyeL", "eyeR":
            return simd_float4x4(yaw(bounded(gaze.x) * rig.gazeYaw) * pitch(bounded(gaze.y) * rig.gazePitch))
        case "lidUpperL", "lidUpperR":
            let shut = bounded(blink, 0, 1)
            let lift = bounded(alertness, 0, 1) * (1 - shut) * 0.18
            return simd_float4x4(pitch(shut * rig.upperPitch - lift))
        case "lidLowerL", "lidLowerR":
            return simd_float4x4(pitch(bounded(blink, 0, 1) * rig.lowerPitch))
        case "browL", "browR":
            guard body == .heron else { return matrix_identity_float4x4 }
            let lift = bounded(brow)
            return moved(roll((joint == "browL" ? -0.048 : 0.048) * lift), [0, 0.006 * lift, 0])
        case "wingL", "wingR":
            guard body == .heron else { return matrix_identity_float4x4 }
            let spread = joint == "wingL" ? -bounded(left.raise) : bounded(right.raise)
            return simd_float4x4(roll(spread * 0.114) * yaw(spread * 0.045))
        case "armL", "armR":
            guard body != .heron else { return matrix_identity_float4x4 }
            let side = joint == "armL" ? left : right
            if body.freeLimbs {
                let reach = bounded(side.reach) * (side.reach > 0 ? 0.140 : 0.420)
                let lift = bounded(side.raise) * (side.raise > 0 ? 0.300 : 0.050)
                let free = yaw(bounded(side.twist) * 0.080) * pitch(reach) * roll(joint == "armL" ? -lift : lift)
                let held = bounded(hold, 0, 1)
                guard held > 0 else { return simd_float4x4(free) }
                let arms = body.bookHold.arms
                return simd_float4x4(simd_slerp(free, yaw(joint == "armL" ? arms.y : -arms.y) * pitch(-arms.x), held))
            }
            let reach = bounded(side.reach) * (side.reach > 0 ? 0.067 : 0.160)
            let lift = bounded(side.raise) * (side.raise > 0 ? 0.120 : 0.056)
            return simd_float4x4(yaw(bounded(side.twist) * 0.041) * pitch(reach) * roll(joint == "armL" ? -lift : lift))
        case "legL", "legR":
            let isLeft = joint == "legL"
            let side = isLeft ? left : right
            if body == .heron {
                let stride = bounded(side.stride)
                let maxLift: Float = 0.016
                let lift = bounded(side.lift, 0, maxLift)
                return moved(pitch(-0.085 * stride * (lift / maxLift)), [0, lift, 0.022 * stride])
            }
            if body.freeLimbs, let hulls = body.traits?.hulls {
                let angle = bounded(side.stride) * 0.150
                let ground = FootContact.rise(hulls[isLeft ? 0 : 1], pitch: angle)
                return moved(pitch(angle), [0, min(0.030, ground + bounded(side.lift, 0, 0.018)), 0])
            }
            func swing(_ side: Side) -> Float {
                bounded(side.stride) * (side.stride > 0 ? 0.095 : 0.105)
            }
            let angle = swing(side)
            let extraLift = bounded(left.lift, 0, 0.018) - bounded(right.lift, 0, 0.018)
            let rise = CocoaFootContact.offset(left: swing(left), right: swing(right), extraLift: extraLift)
            return moved(pitch(angle), [0, isLeft ? rise.x : rise.y, 0])
        default:
            return matrix_identity_float4x4
        }
    }
}

extension CompanionBody {
    /// Longer arms and legs than Cocoa's, on their own joints.
    var freeLimbs: Bool { traits?.hulls.isEmpty == false }

    /// Where an open book is held, in the body's own measure, and how far long arms come forward and in to hold it.
    /// Checked from the front and the side for each body: clear of a scarf, and between the hands. The person's
    /// sleeves tear if the arms come further.
    var bookHold: (place: SIMD3<Float>, arms: SIMD2<Float>) {
        switch self {
        case .heron: ([0, 0.370, 0.470], .zero)
        case .bear, .dog, .rabbit: ([0, 0.400, 0.285], .zero)
        case .owl: ([0, 0.400, 0.300], [0.60, 0.30])
        case .fox, .cat: ([0, 0.435, 0.215], [0.95, 0.30])
        case .frog: ([0, 0.415, 0.300], [0.95, 0.45])
        case .dragon: ([0, 0.400, 0.315], [0.95, 0.35])
        case .person: ([0, 0.365, 0.225], [0.30, 0.30])
        case .robot: ([0, 0.350, 0.315], [0.45, 0.50])
        }
    }

    /// How much further out the book is when a scarf hangs down in front. The heron's place has room for it already.
    var scarfRoom: Float {
        switch self {
        case .owl: 0.130
        case .bear, .dog, .rabbit: 0.060
        default: 0
        }
    }
}

private enum FootContact {
    /// How far a leg moves up or down so its lowest point stays on the floor when it swings.
    static func rise(_ hull: [SIMD2<Float>], pitch: Float) -> Float {
        guard pitch != 0 else { return 0 }
        func lowest(_ angle: Float) -> Float {
            hull.reduce(Float.infinity) { min($0, cos(angle) * $1.x - sin(angle) * $1.y) }
        }
        return lowest(0) - lowest(pitch)
    }
}

private enum CocoaFootContact {
    private static let leftSoleYZ: [SIMD2<Float>] = [
        [-0.153840020, -0.005601375],
        [-0.159300793, 0.049585108],
        [-0.156551808, 0.093645707]
    ]
    private static let rightSoleYZ: [SIMD2<Float>] = [
        [-0.163700432, 0.011200409],
        [-0.164383978, 0.017949038],
        [-0.165171296, 0.025804070],
        [-0.165846735, 0.032553241],
        [-0.166467875, 0.039305155],
        [-0.167016059, 0.046061878],
        [-0.167535812, 0.052820497],
        [-0.168040365, 0.059579045],
        [-0.168474704, 0.066339486],
        [-0.168785781, 0.073101037],
        [-0.169000000, 0.078769252],
        [-0.168973476, 0.085533627],
        [-0.168801695, 0.091224462],
        [-0.168447823, 0.096900777]
    ]

    private static func ground(_ points: [SIMD2<Float>], pitch: Float) -> Float {
        let vertical = SIMD2<Float>(cos(pitch), -sin(pitch))
        let lowest = points.reduce(Float.infinity) { min($0, simd_dot(vertical, $1)) }
        return -0.169 - lowest
    }

    private static func blend(_ start: Float, _ end: Float, _ value: Float) -> Float {
        let t = min(1, max(0, (value - start) / (end - start)))
        return t * t * (3 - 2 * t)
    }

    static func offset(left: Float, right: Float, extraLift: Float) -> SIMD2<Float> {
        if left == 0, right == 0, extraLift == 0 { return .zero }
        let plantL = ground(leftSoleYZ, pitch: left)
        let plantR = ground(rightSoleYZ, pitch: right)
        let engage = blend(0, 0.04, left)
        let release = blend(0.04, 0.09, left) * blend(0, 0.07, -right)
        let gapL = max(0, -plantL) * (1 - engage)
        let gapR = max(0, -plantR) * release
        let clearance = gapL - gapR + extraLift
        return [min(0.018, plantL + max(0, clearance)),
                min(0.018, plantR + max(0, -clearance))]
    }
}
