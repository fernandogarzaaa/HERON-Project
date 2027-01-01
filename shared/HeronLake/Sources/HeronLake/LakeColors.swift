import SwiftUI

/// A colour as numbers from 0 to 255, so that colours can be mixed.
struct LakeRGB: Equatable, Sendable {
    var r, g, b: Double

    init(_ r: Double, _ g: Double, _ b: Double) { (self.r, self.g, self.b) = (r, g, b) }

    init(_ hex: UInt32) { self.init(Double(hex >> 16 & 0xFF), Double(hex >> 8 & 0xFF), Double(hex & 0xFF)) }

    /// `#RRGGBB`. Anything else is black.
    init(_ text: String) { self.init(UInt32(text.dropFirst(), radix: 16) ?? 0) }

    func mixed(with other: LakeRGB, _ much: Double) -> LakeRGB {
        LakeRGB(r + (other.r - r) * much, g + (other.g - g) * much, b + (other.b - b) * much)
    }

    func dimmed(_ k: Double) -> LakeRGB { LakeRGB(r * k, g * k, b * k) }

    var color: Color { Color(.sRGB, red: r / 255, green: g / 255, blue: b / 255, opacity: 1) }
}

extension Color {
    init(hex: UInt32) { self = LakeRGB(hex).color }
}

/// The colours of the water and the land at an hour. The season tints the land, and the weather greys all of it. The
/// page in the browser does the same sums (`liveLake` in assets/index.html).
public struct LakeColors: Sendable {
    let skyTop, skyLow, sunlight, farHills, nearHills, waterUp, waterDown, reeds: LakeRGB

    /// Without a day it is the lake of that hour, with no season and no weather.
    public init(sky: LakeSky, day: LakeDay? = nil) {
        let own = sky.colors.map { LakeRGB($0) }
        guard let day, let art = LakePictures.all, let land = art.land[day.season], let air = art.air[day.weather] else {
            (skyTop, skyLow, sunlight, farHills) = (own[0], own[1], own[2], own[3])
            (nearHills, waterUp, waterDown, reeds) = (own[4], own[5], own[6], own[7])
            return
        }
        let light = art.light[sky.rawValue] ?? 1, dull = LakeRGB(art.dull[sky.rawValue] ?? "#A3B2BE")
        func grey(_ c: LakeRGB, _ much: Double) -> LakeRGB { c.mixed(with: dull, air.grey * much) }
        func tint(_ c: LakeRGB, _ season: LakeRGB, _ much: Double) -> LakeRGB { c.mixed(with: season.dimmed(light), much) }
        skyTop = grey(own[0], 0.75)
        skyLow = grey(own[1], 0.65)
        sunlight = grey(own[2], 0.5)
        farHills = grey(tint(own[3], land.far, 0.62), 0.45)
        nearHills = grey(tint(own[4], land.near, 0.68), 0.4)
        waterUp = grey(own[5], 0.5)
        waterDown = grey(own[6], 0.4)
        reeds = grey(tint(own[7], land.reed, 0.6), 0.15)
    }

    public var top: Color { skyTop.color }
    public var low: Color { skyLow.color }
    public var sun: Color { sunlight.color }
    public var far: Color { farHills.color }
    public var near: Color { nearHills.color }
    public var waterTop: Color { waterUp.color }
    public var waterLow: Color { waterDown.color }
    public var reed: Color { reeds.color }
}
