import SwiftUI

/// A colour as three numbers from 0 to 1, so that two can be mixed.
public struct PlaceColor: Equatable, Sendable {
    public var rgb: SIMD3<Double>

    public init(_ rgb: SIMD3<Double>) { self.rgb = rgb }

    public init(_ hex: UInt32) {
        rgb = SIMD3(Double(hex >> 16 & 0xFF), Double(hex >> 8 & 0xFF), Double(hex & 0xFF)) / 255
    }

    /// `#rrggbb`. Anything else is grey, which nobody would choose.
    public init(_ text: String) { self.init(Self.hex(text) ?? 0x808080) }

    public static func hex(_ text: String) -> UInt32? {
        guard text.count == 7, text.hasPrefix("#") else { return nil }
        let digits = text.dropFirst()
        guard digits.allSatisfy({ $0.isASCII && $0.isHexDigit }) else { return nil }
        return UInt32(digits, radix: 16)
    }

    public func mixed(_ other: PlaceColor, _ part: Double) -> PlaceColor { PlaceColor(rgb + (other.rgb - rgb) * part) }
    public func dimmed(_ to: Double) -> PlaceColor { PlaceColor(rgb * to) }

    /// The number `0xRRGGBB`.
    public var hex: UInt32 {
        func part(_ v: Double) -> UInt32 { UInt32((min(1, max(0, v)) * 255).rounded()) }
        return part(rgb.x) << 16 | part(rgb.y) << 8 | part(rgb.z)
    }

    public func color(_ opacity: Double = 1) -> Color { Color(.sRGB, red: rgb.x, green: rgb.y, blue: rgb.z, opacity: opacity) }

    static let white = PlaceColor(0xFFFFFF)
}

public extension PlaceBook {
    /// The eight colours of a place at an hour, with the owner's own colours for land and water mixed in.
    func colors(_ place: HeronPlace, _ hour: String) -> [PlaceColor] {
        guard let scene = scenes[place.scene], let names = scene.colors[hour], names.count == 8 else { return Array(repeating: PlaceColor(0x808080), count: 8) }
        var all = names.map { PlaceColor($0) }
        let light = self.light[hour] ?? 1
        func own(_ text: String, _ much: Double, _ i: Int) { all[i] = all[i].mixed(PlaceColor(text).dimmed(light), much) }
        if let land = place.land {
            own(land, 0.55, 3)
            own(land, 0.7, 4)
            own(land, 0.5, 7)
            if !scene.isWater {
                own(land, 0.7, 5)
                own(land, 0.75, 6)
            }
        }
        if let water = place.water, scene.isWater {
            own(water, 0.62, 5)
            own(water, 0.8, 6)
        }
        return all
    }

    /// The colour of the water where Heron stands.
    func water(_ place: HeronPlace, _ hour: String) -> PlaceColor {
        guard let scene = scenes[place.scene] else { return PlaceColor(0x4F86A6) }
        if scene.isWater {
            let all = colors(place, hour)
            return all[5].mixed(all[6], 0.5)
        }
        return PlaceColor(place.water ?? scene.pool ?? "#4F86A6").dimmed((light[hour] ?? 1) * 0.8 + 0.2)
    }

    /// The edge of the pool, in a place that has no lake.
    func rim(_ place: HeronPlace, _ hour: String) -> PlaceColor? {
        scenes[place.scene]?.rim.map { PlaceColor($0).dimmed((light[hour] ?? 1) * 0.75 + 0.25) }
    }
}
