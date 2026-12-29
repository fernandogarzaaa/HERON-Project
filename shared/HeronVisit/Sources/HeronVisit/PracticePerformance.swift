import Foundation

struct PracticePerformance {
    struct Pose: Equatable, Sendable {
        var mouth: Float = 0, blink: Float = 0
        var gazeX: Float = 0, gazeY: Float = 0
        var nod: Float = 0, tilt: Float = 0, turn: Float = 0
        var lift: Float = 0, brimPitch: Float = 0

        static let neutral = Pose()
    }

    private enum Speech {
        case listening, speaking, pause(ticks: Int)
    }

    private var pose = Pose.neutral
    private var speech = Speech.listening
    private var fraction: Float = 0
    private var tick = 0
    private var mean: Float = 0
    private var stress: Float = 0
    private static let ticksPerSecond = 120
    private static let accentCooldown = 72
    private static let onsetWindow = 8
    private var sinceAccent = Self.accentCooldown
    private var trailingAngle: Float = 0

    mutating func step(_ elapsed: Float, still: Bool, level: Float) -> Pose {
        guard !still, elapsed.isFinite, elapsed >= 0, elapsed <= 1 else {
            self = Self()
            return .neutral
        }
        let opening: Float = level.isFinite && level > 0.012 ? min(1, level) : 0

        fraction += elapsed * Float(Self.ticksPerSecond)
        while fraction >= 1 {
            fraction -= 1
            advance(opening)
        }
        return pose
    }

    private mutating func advance(_ opening: Float) {
        tick = (tick + 1) % (23 * Self.ticksPerSecond)
        let time = Float(tick) / Float(Self.ticksPerSecond)
        let attention = listeningTilt(opening)
        let emphasis = accent(opening)
        pose.mouth = ease(pose.mouth, to: opening, by: opening > pose.mouth ? 0.5 : 0.3)
        pose.blink = 0
        for start in Self.blinks where time >= start && time < start + 0.2 {
            pose.blink = pulse(time - start, rise: 0.05, hold: 0.025, fall: 0.115)
        }

        let right = pulse(time - 3.85, rise: 0.08, hold: 0.32, fall: 0.14)
                  + pulse(time - 13.48, rise: 0.07, hold: 0.19, fall: 0.12)
        let left = pulse(time - 8.12, rise: 0.09, hold: 0.25, fall: 0.16)
                 + pulse(time - 19.7, rise: 0.08, hold: 0.42, fall: 0.15)
        pose.gazeX = 0.32 * right - 0.27 * left
        pose.gazeY = -0.12 * right + 0.08 * left
        pose.nod = 0.073 * emphasis
        pose.lift = 0.004 * emphasis
        pose.tilt = ease(pose.tilt, to: 0.072 * attention, by: 0.13)
        pose.turn = ease(pose.turn, to: 0.42 * pose.tilt + 0.06 * pose.gazeX, by: 0.075)

        let angle = pose.nod + 0.6 * pose.tilt
        trailingAngle = ease(trailingAngle, to: angle, by: 0.085)
        pose.brimPitch = trailingAngle - angle
    }

    private static let blinks: [Float] = [2.28, 6.91, 7.22, 11.82, 16.12, 20.94]

    private mutating func listeningTilt(_ opening: Float) -> Float {
        if opening > 0 {
            speech = .speaking
            return 0
        }
        let ticks: Int
        switch speech {
        case .listening: return 0
        case .speaking: ticks = 1
        case .pause(let previous): ticks = previous + 1
        }
        let quiet = Float(ticks) / Float(Self.ticksPerSecond)
        speech = quiet < 1.6 ? .pause(ticks: ticks) : .listening
        return pulse(quiet - 0.32, rise: 0.28, hold: 0.36, fall: 0.54)
    }

    private mutating func accent(_ opening: Float) -> Float {
        let onset = opening - mean
        mean += 0.03 * onset
        if sinceAccent >= Self.accentCooldown && onset > 0.2 {
            stress = onset
            sinceAccent = 0
        } else if sinceAccent < Self.onsetWindow {
            stress = max(stress, onset)
        }
        sinceAccent = min(Self.accentCooldown, sinceAccent + 1)
        return stress * pulse(Float(sinceAccent) / Float(Self.ticksPerSecond), rise: 0.13, hold: 0.015, fall: 0.28)
    }

    private func pulse(_ time: Float, rise: Float, hold: Float, fall: Float) -> Float {
        let remaining = rise + hold + fall - time
        guard time > 0, remaining > 0 else { return 0 }
        let x = min(1, time / rise, remaining / fall)
        return x * x * (3 - 2 * x)
    }

    private func ease(_ current: Float, to target: Float, by amount: Float) -> Float {
        let next = current + (target - current) * amount
        return abs(target - next) < 0.0001 ? target : next
    }
}
