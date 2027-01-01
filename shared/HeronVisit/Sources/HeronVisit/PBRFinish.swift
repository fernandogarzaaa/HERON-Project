import Foundation
import HeronAvatar

/// How a surface answers light. The RealityKit stage reads these numbers; tests check them without RealityKit.
public enum PBRFinish: String, Codable, Equatable, Sendable, CaseIterable {
    case matte, satin, wood, ceramic, anodized, glass

    public var roughness: Float {
        switch self {
        case .matte: 0.86
        case .satin: 0.42
        case .wood: 0.58
        case .ceramic: 0.22
        case .anodized: 0.28
        case .glass: 0.08
        }
    }

    public var metallic: Float {
        switch self {
        case .anodized: 0.92
        case .glass: 0.02
        default: 0
        }
    }

    public var clearcoat: Float {
        switch self {
        case .ceramic: 0.55
        case .satin: 0.35
        case .glass: 0.9
        case .anodized: 0.4
        case .matte, .wood: 0
        }
    }

    public var clearcoatRoughness: Float {
        switch self {
        case .matte: 0.82
        case .satin: 0.34
        case .wood: 0.52
        case .ceramic: 0.10
        case .anodized: 0.20
        case .glass: 0.06
        }
    }

    public var specular: Float {
        switch self {
        case .matte: 0.18
        case .satin: 0.48
        case .wood: 0.32
        case .ceramic: 0.78
        case .anodized: 0.92
        case .glass: 1.0
        }
    }

    /// Warm golden Fresnel rim. Stronger on glossy finishes, softer on matte feathers.
    public var rim: Float {
        switch self {
        case .matte: 0.18
        case .satin: 0.34
        case .wood: 0.22
        case .ceramic: 0.48
        case .anodized: 0.62
        case .glass: 0.78
        }
    }

    /// Soft subsurface feather warmth. Highest on matte plumage, lowest on metal and glass.
    public var subsurface: Float {
        switch self {
        case .matte: 0.42
        case .satin: 0.28
        case .wood: 0.18
        case .ceramic: 0.12
        case .anodized: 0.04
        case .glass: 0.08
        }
    }

    /// Feathers stay tactile. Satin and matte never drop below this, so plumage does not read as plastic.
    public var plumageRoughness: Float {
        switch self {
        case .matte, .satin: max(roughness, 0.62)
        case .wood, .ceramic, .anodized, .glass: roughness
        }
    }

    public var opacity: Float { self == .glass ? 0.28 : 1 }

    /// Figure glass stays readable; room glass keeps the thinner `opacity`.
    public var figureOpacity: Float { self == .glass ? 0.78 : 1 }

    public var title: String {
        switch self {
        case .matte: "Matte"
        case .satin: "Satin"
        case .wood: "Wood"
        case .ceramic: "Ceramic"
        case .anodized: "Anodized"
        case .glass: "Frosted glass"
        }
    }

    /// Picks a finish from a room colour and the piece it paints.
    public static func inferred(kind: String, color: OfficeColor) -> PBRFinish {
        if kind == "glass" || kind == "water" { return .glass }
        let rgb = color.rgb
        let high = rgb.max(), low = rgb.min()
        let grey = high - low < 0.08
        if grey && high < 0.45 { return .anodized }
        if rgb.x > rgb.z + 0.08 && rgb.x > 0.25 { return .wood }
        if high > 0.7 && grey { return .ceramic }
        return .satin
    }
}
