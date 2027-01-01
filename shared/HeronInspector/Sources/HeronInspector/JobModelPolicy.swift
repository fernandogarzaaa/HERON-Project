import Foundation

public enum JobModelPolicy: String, Decodable, Hashable, Sendable {
    case configured
    case localOnly = "local_only"
    case zeroRetention = "zero_retention"
    case unavailable

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = Self(rawValue: raw) ?? .unavailable
    }

    public var title: String {
        switch self {
        case .configured: return "Configured accounts"
        case .localOnly: return "This Mac only"
        case .zeroRetention: return "Require zero retention"
        case .unavailable: return "Privacy setting unavailable"
        }
    }

    public func combined(with other: Self) -> Self {
        if self == .unavailable || other == .unavailable { return .unavailable }
        if self == .zeroRetention || other == .zeroRetention { return .zeroRetention }
        if self == .localOnly || other == .localOnly { return .localOnly }
        return .configured
    }
}
