import Foundation

/// What the mouth does at one moment of speech.
public struct AvatarMouth: Sendable, Equatable {
    /// 0 is closed, 1 is wide open.
    public var open: Float
    /// -1 is rounded, as for "oo". 1 is spread, as for "ee".
    public var wide: Float
    /// Rises to 1 on the syllables that are said with weight. Nods and gestures go with it.
    public var stress: Float

    public init(open: Float = 0, wide: Float = 0, stress: Float = 0) {
        self.open = open
        self.wide = wide
        self.stress = stress
    }

    public static let closed = AvatarMouth()
}

/// Whoever plays the sound says what the mouth does.
@MainActor
public protocol AvatarVoice: AnyObject {
    /// The mouth for what is heard at `time`, on the clock of `CACurrentMediaTime`. nil while nothing is said.
    func mouth(at time: CFTimeInterval) -> AvatarMouth?
    /// How loud the person speaking to the character is now, 0 to 1. nil when that is not known.
    var ownerLevel: Float? { get }
}

public extension AvatarVoice {
    var ownerLevel: Float? { nil }
}

/// Mouth movement worked out from the sound itself, so it fits any voice and any language. How loud a moment is opens the
/// mouth, hissing ("s", "f") nearly closes it, and the balance of low and high sound rounds or spreads it.
public struct SpeechMotion: Sendable, Equatable {
    /// Moments a second.
    public static let rate: Double = 60
    public let frames: [AvatarMouth]

    public var duration: Double { Double(frames.count) / Self.rate }

    /// `samples` is mono sound. Long text takes a while, so call this away from the main thread.
    public init(samples: [Float], rate: Double) {
        guard rate >= 8_000, !samples.isEmpty else {
            frames = []
            return
        }
        let hop = rate / Self.rate
        let count = Int((Double(samples.count) / hop).rounded(.up))
        var loud = [Float](repeating: 0, count: count), low = loud, middle = loud, turns = loud, sizes = loud
        // Three one-pole filters split the sound: below 700 Hz, 700 to 2,800 Hz, and the rest.
        let lowStep = Self.step(700, rate), middleStep = Self.step(2_800, rate)
        var lowState: Float = 0, middleState: Float = 0, before: Float = 0
        samples.withUnsafeBufferPointer { sound in
            for i in 0..<sound.count {
                let x = sound[i], at = min(count - 1, Int(Double(i) / hop))
                lowState += (x - lowState) * lowStep
                middleState += (x - middleState) * middleStep
                let band = middleState - lowState
                loud[at] += x * x
                low[at] += lowState * lowState
                middle[at] += band * band
                if (x < 0) != (before < 0) { turns[at] += 1 }
                sizes[at] += 1
                before = x
            }
        }
        for i in 0..<count where sizes[i] > 0 {
            loud[i] = (loud[i] / sizes[i]).squareRoot()
            turns[i] = turns[i] / sizes[i] * Float(rate) / 2
        }
        // The sentence's own loud moments are the measure, so a quiet voice moves its mouth as much as a loud one.
        var full = Self.nearlyLoudest(loud)
        // A short word in a long pause is measured by itself.
        if full <= Self.silence { full = Self.nearlyLoudest(Self.sustained(loud)) }
        guard full > Self.silence else {
            frames = [AvatarMouth](repeating: .closed, count: count)
            return
        }
        let voiced = (0..<count).filter { loud[$0] > full * 0.25 && turns[$0] < 2_500 }
        let tones = voiced.map { Self.tone(low[$0], middle[$0]) }.sorted()
        let usual = tones.isEmpty ? 0 : tones[tones.count / 2]
        let slow = Self.averaged(loud, reach: 4), around = Self.averaged(loud, reach: 24)

        var made: [AvatarMouth] = []
        made.reserveCapacity(count)
        var lips: Float = 0, wide: Float = 0, stress: Float = 0
        for i in 0..<count {
            let level = max(0, min(1, (loud[i] / full - 0.06) / 0.94))
            let hiss = max(0, min(1, (turns[i] - 2_500) / 2_500))
            let wantsOpen = level.squareRoot() * (1 - 0.75 * hiss)
            let wantsWide = level < 0.05 ? 0 : max(-1, min(1, (Self.tone(low[i], middle[i]) - usual) * 0.9 + hiss * 0.6))
            let weight = (slow[i] - around[i] * 1.12) / max(around[i], full * 0.2)
            let wantsStress = max(0, min(1, weight * 2.2))
            // Lips open faster than they close.
            lips += (wantsOpen - lips) * (wantsOpen > lips ? 0.65 : 0.4)
            wide += (wantsWide - wide) * 0.3
            stress += (wantsStress - stress) * (wantsStress > stress ? 0.4 : 0.12)
            made.append(AvatarMouth(open: lips, wide: wide, stress: stress))
        }
        frames = made
    }

    /// The mouth `seconds` into the sound, and closed before and after it.
    public func mouth(at seconds: Double) -> AvatarMouth {
        let place = seconds * Self.rate
        guard place >= 0, place < Double(frames.count) else { return .closed }
        let i = Int(place), part = Float(place - Double(i))
        let a = frames[i], b = i + 1 < frames.count ? frames[i + 1] : .closed
        return AvatarMouth(open: a.open + (b.open - a.open) * part, wide: a.wide + (b.wide - a.wide) * part,
                           stress: a.stress + (b.stress - a.stress) * part)
    }

    private static func step(_ hertz: Double, _ rate: Double) -> Float { Float(1 - exp(-2 * Double.pi * hertz / rate)) }

    /// Quieter than this, nothing is said.
    private static let silence: Float = 0.0005

    /// Louder than nearly every other moment, and still not a single peak.
    private static func nearlyLoudest(_ values: [Float]) -> Float {
        values.isEmpty ? 0 : values.sorted()[min(values.count - 1, values.count * 92 / 100)]
    }

    /// The moments that are part of a sound of at least 70 milliseconds. A click is shorter than any word.
    private static func sustained(_ values: [Float]) -> [Float] {
        values.split { $0 <= silence }.filter { $0.count >= 5 }.flatMap { $0 }
    }

    /// Above 0 for a bright sound, below for a dark one.
    private static func tone(_ low: Float, _ middle: Float) -> Float {
        log((middle + 1e-9) / (low + 1e-9))
    }

    /// The mean of each moment and `reach` moments on both sides.
    private static func averaged(_ values: [Float], reach: Int) -> [Float] {
        var sums: [Float] = [0]
        for value in values { sums.append(sums[sums.count - 1] + value) }
        return values.indices.map { i in
            let from = max(0, i - reach), to = min(values.count, i + reach + 1)
            return (sums[to] - sums[from]) / Float(to - from)
        }
    }
}
