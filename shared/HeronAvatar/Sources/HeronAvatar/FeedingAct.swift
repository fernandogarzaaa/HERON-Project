import Foundation
import simd

/// The food a character can be given. Each is a model of its own in `Companions`, made by Tools/treats.py: whole, and after
/// one and two bites. It lies along +x with the end that is eaten first at 0, in the space of a character that is 1 high.
public enum AvatarTreat: String, Sendable, CaseIterable {
    case goldenFish = "golden-fish", espressoBean = "espresso-bean", berryTart = "berry-tart", warmCroissant = "warm-croissant"

    public var url: URL? {
        switch self {
        case .goldenFish: CompanionBody.resource("GoldenFish")
        case .espressoBean: CompanionBody.resource("EspressoBean")
        case .berryTart: CompanionBody.resource("BerryTart")
        case .warmCroissant: CompanionBody.resource("WarmCroissant")
        }
    }

    public var length: Float {
        switch self {
        case .goldenFish: 0.300
        case .espressoBean: 0.185
        case .berryTart: 0.215
        case .warmCroissant: 0.285
        }
    }

    /// Where what is left begins, before and after each bite but the last.
    public var cuts: [Float] {
        switch self {
        case .goldenFish: [0, 0.0750, 0.1740]
        case .espressoBean: [0, 0.0629, 0.1240]
        case .berryTart: [0, 0.0709, 0.1419]
        case .warmCroissant: [0, 0.0855, 0.1795]
        }
    }

    public var crumb: UInt32 {
        switch self {
        case .goldenFish: 0xF2AD3D
        case .espressoBean: 0x4D2B17
        case .berryTart: 0xE8B86B
        case .warmCroissant: 0xD99445
        }
    }
}

extension CompanionBody {
    /// The middle of the lips or the tip of the bill, measured on the models.
    var lips: SIMD3<Float> {
        switch self {
        case .heron: [0, 0.668, 0.412]
        case .bear: [0.020, 0.708, 0.280]
        case .fox: [0, 0.737, 0.125]
        case .frog: [0.008, 0.778, 0.165]
        case .robot: [0, 0.704, 0.232]
        case .owl: [0.029, 0.683, 0.250]
        case .dragon: [0.019, 0.700, 0.210]
        case .cat: [0, 0.737, 0.075]
        case .dog: [0.020, 0.708, 0.310]
        case .rabbit: [0.020, 0.708, 0.265]
        case .person: [0.007, 0.695, 0.160]
        }
    }

    /// Where the mouth is at the moment it bites.
    public var bite: SIMD3<Float> {
        binding.head + FeedingAct.turn(lean: 1).act(lips - binding.head)
    }
}

/// A character is given something and eats it in three bites. Only time moves it on, so it looks the same at any frame rate.
public struct FeedingAct: Sendable {
    public struct Food: Sendable, Equatable {
        /// How many bites are gone.
        public var stage: Int
        /// From the mouth, in the space of a character that is 1 high.
        public var place: SIMD3<Float>
        public var turn: simd_quatf
        public var scale: Float
    }

    public struct Crumb: Sendable, Equatable {
        public var place: SIMD3<Float>
        public var size: Float
    }

    static let arrives: Float = 0.9
    static let bites: [Float] = [1.30, 2.25, 3.20]
    static let swallows: Float = 4.0
    public static let ends: Float = 4.6
    public static let crumbs = 7

    public let treat: AvatarTreat
    public private(set) var time: Float = 0
    /// How far the act had the head already, when one treat follows another.
    private let before: Float

    public init(_ treat: AvatarTreat, after last: FeedingAct? = nil) {
        self.treat = treat
        before = last?.weight ?? 0
    }

    public var isOver: Bool { time >= Self.ends }

    /// Moves on. True at the moment the last of it goes down.
    public mutating func step(_ dt: Float) -> Bool {
        let was = time
        time += min(0.1, max(0, dt.isFinite ? dt : 0))
        return was < Self.swallows && time >= Self.swallows
    }

    /// The food, or nil when it is all eaten. `still` shows it beside the mouth, a bite smaller each time, and nothing glides.
    public func food(still: Bool = false) -> Food? {
        let stage = Self.bites.filter { time >= $0 }.count
        if still {
            guard stage < 3 else { return nil }
            return Food(stage: stage, place: Self.way * (Self.gap - treat.cuts[stage]), turn: Self.held, scale: 1)
        }
        let last = Self.bites[2], left = treat.length - treat.cuts[2]
        guard time < last + 0.08 else { return nil }
        // It stays where it was bitten, and is then offered again with the new end at the mouth.
        var gone: Float = 0
        for k in 1..<3 { gone += (treat.cuts[k] - treat.cuts[k - 1]) * Self.ease(Self.bites[k - 1] + 0.16, Self.bites[k - 1] + 0.58, time) }
        let goesIn = Self.ease(last - 0.10, last + 0.08, time)
        // The last piece gets smaller where it is, with its middle in the mouth, or it would come out at the other cheek.
        var turn = Self.held, scale = 1 - 0.65 * goesIn
        let along: Float = Self.gap * (1 - lean) - (gone + goesIn * left * 0.5) * scale
        var place = Self.way * along
        place.z -= 0.05 * goesIn
        // It comes from whoever looks on, in an arc, and slows down all the way.
        let u = min(1, time / Self.arrives), far = pow(1 - u, 3)
        place += SIMD3<Float>(0.34, -0.20, 0.72) * far
        place.y += 0.10 * sin(.pi * (1 - far)) * (1 - u)
        turn = simd_quatf(angle: -0.9 * far, axis: [0, 1, 0]) * turn
        scale *= 0.25 + 0.75 * Self.ease(0, 0.22, time)
        // A tug at each bite.
        for bite in Self.bites.prefix(2) where time >= bite {
            let t = time - bite
            turn = simd_quatf(angle: 0.16 * exp(-9 * t) * sin(26 * t), axis: [0, 0, 1]) * turn
        }
        return Food(stage: min(stage, 2), place: place, turn: turn, scale: scale)
    }

    /// What falls at a bite, from the mouth. Always `crumbs` of them, or none.
    public var falling: [Crumb] {
        guard let bite = Self.bites.last(where: { time >= $0 }), time - bite < 0.6 else { return [] }
        let t = time - bite
        return (0..<Self.crumbs).map { i in
            let a = Float(i) * 2.4 + bite, out = 0.10 + 0.05 * Float(i % 3)
            let speed = SIMD3<Float>(0.06 + cos(a) * out, 0.16 + 0.07 * Float(i % 4), 0.12 + abs(sin(a)) * out)
            let place = speed * t + SIMD3<Float>(0.01, 0, 0.012) + SIMD3<Float>(0, -0.95 * t * t, 0)
            return Crumb(place: place, size: (0.0065 + 0.0022 * Float(i % 3)) * (1 - Self.ease(0.34, 0.6, t)))
        }
    }

    /// Takes the head, the eyes and the mouth for as long as it eats, and gives them back. What it does otherwise goes on below.
    public func lead(_ pose: inout CompanionPose, body: CompanionBody) {
        let w = weight, keep = 1 - w
        pose.head = simd_slerp(pose.head, Self.turn(lean: lean, chew: chew), w)
        pose.headOffset *= keep
        pose.gaze = pose.gaze * keep + SIMD2<Float>(0.55, -0.35) * w * (1 - Self.ease(3.3, 3.8, time))
        pose.mouth = max(pose.mouth * keep, open)
        // It enjoys the last bite with its eyes closed.
        let bliss = Self.ease(3.45, 3.65, time) * (1 - Self.ease(3.95, 4.15, time))
        pose.blink = pose.blink * keep + bliss * w
        pose.brow = pose.brow * keep + 0.5 * open * w
        let hand: Float = body == .heron ? 0.35 : 0.75
        pose.right.raise += (hand - pose.right.raise) * w
        pose.right.reach += (-hand - pose.right.reach) * w
        pose.left.reach += (-0.4 * hand - pose.left.reach) * w
    }

    /// From 0 to 1: how far it leans in to bite.
    public var lean: Float {
        Self.bites.reduce(0) { $0 + Self.ease($1 - 0.36, $1 - 0.03, time) * (1 - Self.ease($1 + 0.06, $1 + 0.42, time)) }
    }

    /// From 0 to 1: how far the mouth is open.
    public var open: Float {
        let wide = Self.bites.reduce(0) { $0 + Self.ease($1 - 0.36, $1 - 0.12, time) * (1 - Self.ease($1 - 0.02, $1 + 0.07, time)) }
        return max(wide, 0.34 * chew)
    }

    /// From 0 to 1 and back, three times after each bite.
    private var chew: Float {
        Self.bites.reduce(0) { sum, bite in
            let t = time - bite - 0.10
            return t > 0 && t < 0.5 ? sum + pow(sin(.pi * t / 0.1667), 2) : sum
        }
    }

    private var weight: Float { max(before * (1 - Self.ease(0, 0.3, time)), Self.ease(0.05, 0.45, time)) * (1 - Self.ease(Self.swallows + 0.05, Self.ends - 0.05, time)) }

    /// The food points away from the mouth to one side, toward whoever looks on and a little down, so it never covers the face.
    private static let way = simd_normalize(SIMD3<Float>(0.86, -0.20, 0.42))
    private static let gap: Float = 0.045
    private static let held: simd_quatf = {
        let z = simd_normalize(simd_cross(way, SIMD3<Float>(0, 1, 0)))
        return simd_quatf(simd_float3x3(way, simd_cross(z, way), z))
    }()

    static func turn(lean: Float, chew: Float = 0) -> simd_quatf {
        simd_quatf(angle: 0.07 + 0.05 * lean, axis: [0, 1, 0]) * simd_quatf(angle: -0.02 + 0.20 * lean + 0.025 * chew, axis: [1, 0, 0])
    }

    private static func ease(_ from: Float, _ to: Float, _ at: Float) -> Float { simd_smoothstep(from, to, at) }
}
