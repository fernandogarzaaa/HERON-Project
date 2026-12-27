import Foundation
import simd

/// Damped spring for crest plumes and the knit scarf tail.
public struct VisitSpring: Equatable, Sendable {
    public var value: Float
    public var velocity: Float
    public var stiffness: Float
    public var damping: Float

    public init(value: Float = 0, velocity: Float = 0, stiffness: Float = 42, damping: Float = 9) {
        (self.value, self.velocity, self.stiffness, self.damping) = (value, velocity, stiffness, damping)
    }

    public mutating func step(toward target: Float, dt: Float) {
        let dt = min(max(dt, 0), 1 / 20)
        let force = (target - value) * stiffness - velocity * damping
        velocity += force * dt
        value += velocity * dt
    }
}

/// Trailing springs that follow head yaw, hop height, and wing beat.
public struct VisitTrail: Equatable, Sendable {
    public var crest = VisitSpring(stiffness: 36, damping: 8)
    public var scarf = VisitSpring(stiffness: 28, damping: 7)
    public var wing = VisitSpring(stiffness: 32, damping: 8.5)

    public init() {}

    public mutating func step(headYaw: Float, hop: Float, dt: Float) {
        crest.step(toward: -headYaw * 0.55 + hop * 0.2, dt: dt)
        scarf.step(toward: -headYaw * 0.8 - hop * 0.35, dt: dt)
        wing.step(toward: hop * 0.45 + abs(headYaw) * 0.12, dt: dt)
    }
}
