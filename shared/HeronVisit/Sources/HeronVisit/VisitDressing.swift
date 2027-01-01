import Foundation

/// Shared Dress-Up placement so the crown sits above the skull and the scarf stays in front of the belly.
public enum VisitDressing {
    /// Measured `heron_dreamworks.usdz` head mesh: max Y 1.2311 m, Xform Z 0.04 m.
    public static let headTopY: Float = 1.2311
    public static let headCenterZ: Float = 0.04
    public static let crestTopY: Float = 1.3151
    public static let crownClearance: Float = 0.02
    /// Band sits on the measured skull top so the gold points rise past the crest.
    public static var crownWorldY: Float { headTopY }
    public static let crownRadius: Float = 0.175
    /// Cream belly front: center z 0.28 plus radius 0.24 × scale 0.78.
    public static let bellyFrontZ: Float = 0.467
    public static let scarfTailZ: Float = 0.52
    public static let neckRadius: Float = 0.085
    /// Radial knit thickness. The old tube() path had no Y extent, so the collar read as a flat ring.
    public static let scarfMinorRadius: Float = 0.058
    public static let scarfMinorY: Float = 0.095
    /// Tube center sits just outside the neck so the wrap is visible and not a saucer.
    public static var scarfMajorRadius: Float { neckRadius + scarfMinorRadius }

    public static func crownClearsHead(crownY: Float, headTopY: Float = headTopY) -> Bool {
        crownY + 0.07 > headTopY
    }

    /// Glasses sit in front of the eyes, never inside the skull.
    public static let glassesWorldY: Float = 1.06
    public static let glassesWorldZ: Float = 0.26
    public static let eyeFrontZ: Float = 0.22

    public static func glassesClearFace(glassesZ: Float, eyeZ: Float = eyeFrontZ) -> Bool {
        glassesZ > eyeZ
    }

    public static func hatSitsOnHead(hatY: Float, headTopY: Float = headTopY) -> Bool {
        hatY + 0.001 >= headTopY
    }
}
