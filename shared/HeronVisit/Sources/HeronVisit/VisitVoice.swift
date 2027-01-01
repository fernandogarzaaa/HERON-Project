import Foundation

/// Live voice amplitude for beak openness. Call sites set this from the active call.
public enum VisitVoice {
    public private(set) static var amplitude: Float = 0

    public static func setVoiceAmplitude(_ level: Float) {
        amplitude = min(1, max(0, level))
    }

    /// How far the lower beak opens for the current amplitude.
    public static var beakOpen: Float { amplitude * 0.18 }
}
