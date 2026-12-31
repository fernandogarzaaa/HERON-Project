import SwiftUI

/// The sky over the lake. It follows the hour.
public enum LakeSky: String, CaseIterable, Sendable {
    case dawn, day, dusk, night

    public static func at(hour: Int) -> LakeSky {
        switch hour {
        case 5..<9: .dawn
        case 9..<17: .day
        case 17..<21: .dusk
        default: .night
        }
    }

    public static var now: LakeSky { at(hour: Calendar.current.component(.hour, from: .now)) }

    public var isDark: Bool { self == .dusk || self == .night }

    /// Sky top and low, sun, far and near hills, water top and low, reeds. They stay clear of gold and violet, which
    /// mean "waiting for you" and "outside content".
    public var colors: [UInt32] {
        switch self {
        case .dawn: [0x8FB2D6, 0xF8D5C6, 0xFFF3EC, 0xB9A6A8, 0x7B828F, 0xDDB9B0, 0x6C8CA8, 0x4A5F55]
        case .day: [0xA9CDEB, 0xE6F1F8, 0xFFFFFF, 0x9DB9C6, 0x6E93A0, 0x8FBAD0, 0x4F86A6, 0x3F6650]
        case .dusk: [0x2F4A73, 0xE79A84, 0xFFDCCB, 0x6F6478, 0x3E4A60, 0xC08078, 0x2C4468, 0x22362F]
        case .night: [0x0B1830, 0x24466B, 0xE9F1F8, 0x1D3550, 0x132740, 0x234768, 0x0C1C34, 0x0B1A22]
        }
    }

    /// Where the sun or the moon stands, in parts of the width and of the sky's height.
    public var sun: CGPoint {
        switch self {
        case .dawn: CGPoint(x: 0.2, y: 0.72)
        case .day, .night:
            #if os(watchOS)
            // The clock is in that corner.
            CGPoint(x: 0.6, y: 0.62)
            #else
            CGPoint(x: 0.8, y: 0.3)
            #endif
        case .dusk: CGPoint(x: 0.17, y: 0.66)
        }
    }
}
