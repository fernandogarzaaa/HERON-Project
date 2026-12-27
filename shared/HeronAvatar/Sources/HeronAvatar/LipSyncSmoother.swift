import Foundation

/// Smooths live voice amplitude into beak aperture and small head and crest motion.
public struct LipSyncSmoother: Equatable, Sendable {
    /// 0 is closed, 1 is wide open.
    public private(set) var open: Float = 0
    /// Extra nod while speaking, 0...1.
    public private(set) var head: Float = 0
    /// Crest sway while speaking, 0...1.
    public private(set) var crest: Float = 0

    private var velocity: Float = 0

    public init() {}

    /// `level` is RMS or mouth openness in 0...1. `dt` is seconds since the last step.
    public mutating func step(level: Float, dt: Float) {
        let target = min(1, max(0, level))
        let dt = min(max(dt, 0), 0.05)
        // Critically damped spring: opens quickly, closes a little slower, never overshoots past 1.
        let stiffness: Float = target > open ? 42 : 28
        let damping: Float = 12
        let accel = (target - open) * stiffness - velocity * damping
        velocity += accel * dt
        open = min(1, max(0, open + velocity * dt))
        if abs(target - open) < 0.002, abs(velocity) < 0.01 {
            open = target
            velocity = 0
        }
        head += ((open > 0.08 ? open : 0) - head) * min(1, dt * 8)
        crest += ((open > 0.12 ? open * 0.7 : 0) - crest) * min(1, dt * 6)
    }

    public mutating func reset() {
        open = 0
        head = 0
        crest = 0
        velocity = 0
    }

    /// Beak angle in radians, matching the visit stage's 0.18 rad at full open.
    public var beakAngle: Float { open * 0.18 }
}
