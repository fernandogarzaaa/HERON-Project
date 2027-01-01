import simd

/// The finished page Heron brings up from a dive. It stays out of sight while Heron is bent forward into the water, because
/// the chest then reaches past where the page hangs, and pops out in front of the chest once Heron stands upright again.
struct LakePage {
    /// Seconds after coming up (`rise`) before the page shows. By then the dive's pitch is back near upright.
    static let wait: Float = 0.42
    /// Seconds the page takes to pop out.
    static let entrance: Float = 0.32
    /// Where the page hangs, a little in front of the chest.
    static let rest = SIMD3<Float>(0, 0.55, 0.46)
    /// Where it starts, small, at the beak and upper chest.
    static let start = SIMD3<Float>(0, 0.8, 0.4)
    static let startScale: Float = 0.3

    private enum Phase: Equatable {
        case away, diving
        /// Came up this many seconds ago.
        case waiting(Float)
        /// Popping out, this many seconds in.
        case entering(Float)
        case held
    }

    private var phase = Phase.away

    var isShown: Bool {
        switch phase {
        case .away, .diving, .waiting: false
        case .entering, .held: true
        }
    }

    /// How big the page is and where it is, in the character's own space.
    var placement: (scale: Float, at: SIMD3<Float>) {
        guard case .entering(let t) = phase else { return (1, Self.rest) }
        let f = Self.overshoot(min(1, t / Self.entrance))
        return (Self.startScale + (1 - Self.startScale) * f, Self.start + (Self.rest - Self.start) * f)
    }

    /// A dive begins: the page of the last one goes.
    mutating func dive() { phase = .diving }

    /// Heron comes up from the water. The page follows once Heron is upright.
    mutating func rose() { if phase == .diving { phase = .waiting(0) } }

    /// Shown or taken away from outside, at once: Reduce Motion, or the page going into the book.
    mutating func hold(_ shown: Bool) { phase = shown ? .held : .away }

    mutating func step(_ dt: Float) {
        switch phase {
        case .waiting(let t): phase = t + dt >= Self.wait ? .entering(0) : .waiting(t + dt)
        case .entering(let t): phase = t + dt >= Self.entrance ? .held : .entering(t + dt)
        case .away, .diving, .held: break
        }
    }

    /// Goes from 0 to 1, a little past 1 on the way, and ends at exactly 1.
    static func overshoot(_ t: Float) -> Float {
        let c: Float = 1.9, u = t - 1
        return 1 + (c + 1) * u * u * u + c * u * u
    }
}
