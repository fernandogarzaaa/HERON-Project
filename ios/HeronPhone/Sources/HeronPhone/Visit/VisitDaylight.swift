import Foundation

/// Local-clock lighting buckets for the visit stage. Midday is the default showcase.
public enum VisitDaylight: String, Equatable, Sendable {
    case morning, midday, golden, evening

    public static func at(hour: Int) -> VisitDaylight {
        switch hour {
        case 5..<10: .morning
        case 10..<16: .midday
        case 16..<19: .golden
        default: .evening
        }
    }

    public var sunElevation: Float {
        switch self {
        case .morning: 28
        case .midday: 62
        case .golden: 18
        case .evening: 8
        }
    }

    public var keyWarmth: Float {
        switch self {
        case .morning: 0.92
        case .midday: 1
        case .golden: 0.78
        case .evening: 0.7
        }
    }

    public var lampGlow: Float {
        switch self {
        case .evening: 1
        case .golden: 0.45
        case .morning: 0.2
        case .midday: 0.08
        }
    }
}
