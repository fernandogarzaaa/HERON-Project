import Foundation

/// Local-clock lighting buckets for the sunlit lakeside loft. Golden hour is the locked showcase.
public enum PlaceHour: String, Equatable, Sendable, CaseIterable {
    case dawn, morning, golden, dusk, night

    /// Maps a 24-hour clock hour onto the loft's day. Unknown hours fall back to golden hour.
    public static func at(hour: Int) -> PlaceHour {
        switch hour {
        case 5..<8: .dawn
        case 8..<16: .morning
        case 16..<19: .golden
        case 19..<21: .dusk
        case 0..<5, 21..<24: .night
        default: .golden
        }
    }

    public static func now(_ date: Date = .now, calendar: Calendar = .current) -> PlaceHour {
        at(hour: calendar.component(.hour, from: date))
    }
}

/// Weather the 3D sky can show. Lake weather names fold into these four.
public enum PlaceWeather: String, Equatable, Sendable, CaseIterable {
    case clear, partlyCloudy, overcast, rain

    /// Lake and forecast names, including ones this loft does not draw on their own.
    public static func fromLake(_ name: String?) -> PlaceWeather {
        switch name?.lowercased() {
        case "clear", "rainbow", nil, "": .clear
        case "clouds", "partly", "partlycloudy", "partly_cloudy": .partlyCloudy
        case "fog", "overcast", "snow": .overcast
        case "rain", "rainy": .rain
        default: .clear
        }
    }
}

/// What floats or falls in the air of the loft.
public enum PlaceParticles: String, Equatable, Sendable {
    case none, goldenMotes, rain
}

/// One RGB colour in 0...1, kept free of AppKit and UIKit so both apps can share it.
public struct PlaceSwatch: Equatable, Sendable {
    public var r: Double
    public var g: Double
    public var b: Double

    public init(_ r: Double, _ g: Double, _ b: Double) {
        (self.r, self.g, self.b) = (r, g, b)
    }
}

/// Key, fill and rim light, the window sky, ambient warmth, and the air in the room.
public struct PlaceAtmosphere: Equatable, Sendable {
    public var hour: PlaceHour
    public var weather: PlaceWeather
    public var key: PlaceSwatch
    public var fill: PlaceSwatch
    public var rim: PlaceSwatch
    public var sky: PlaceSwatch
    public var keyIntensity: Double
    public var fillIntensity: Double
    public var rimIntensity: Double
    public var ambientWarmth: Double
    public var particles: PlaceParticles
    public var isNight: Bool

    /// Sun height for the visit key, in degrees above the horizon.
    public var sunElevation: Float {
        switch hour {
        case .dawn: 16
        case .morning: 48
        case .golden: 18
        case .dusk: 10
        case .night: 8
        }
    }

    /// How strongly the HDRI lights PBR materials. Night stays readable without a plastic wash.
    public var iblIntensity: Double {
        let weatherScale: Double = switch weather {
        case .clear: 1
        case .partlyCloudy: 0.94
        case .overcast: 0.78
        case .rain: 0.70
        }
        return min(1.15, max(0.42, ambientWarmth * weatherScale * (isNight ? 0.62 : 1)))
    }

    public init(hour: PlaceHour, weather: PlaceWeather, key: PlaceSwatch, fill: PlaceSwatch, rim: PlaceSwatch, sky: PlaceSwatch,
                keyIntensity: Double, fillIntensity: Double, rimIntensity: Double, ambientWarmth: Double, particles: PlaceParticles, isNight: Bool) {
        (self.hour, self.weather, self.key, self.fill, self.rim, self.sky) = (hour, weather, key, fill, rim, sky)
        (self.keyIntensity, self.fillIntensity, self.rimIntensity, self.ambientWarmth) = (keyIntensity, fillIntensity, rimIntensity, ambientWarmth)
        (self.particles, self.isNight) = (particles, isNight)
    }

    /// The locked golden-hour loft, used when the clock or the weather cannot be read.
    public static let goldenFallback = PlaceAtmosphere.make(hour: .golden, weather: .clear)

    /// Live local time of day plus weather. Never asks for location.
    public static func live(at date: Date = .now, weather lake: String? = nil, calendar: Calendar = .current) -> PlaceAtmosphere {
        make(hour: PlaceHour.now(date, calendar: calendar), weather: PlaceWeather.fromLake(lake))
    }

    public static func make(hour: PlaceHour, weather: PlaceWeather) -> PlaceAtmosphere {
        let base = palette(hour)
        return weather.paint(base)
    }

    private static func palette(_ hour: PlaceHour) -> PlaceAtmosphere {
        switch hour {
        case .dawn:
            PlaceAtmosphere(hour: hour, weather: .clear,
                            key: PlaceSwatch(1.00, 0.78, 0.58), fill: PlaceSwatch(0.72, 0.78, 0.92), rim: PlaceSwatch(1.00, 0.70, 0.48),
                            sky: PlaceSwatch(0.78, 0.62, 0.70),
                            keyIntensity: 2800, fillIntensity: 900, rimIntensity: 1400, ambientWarmth: 0.72,
                            particles: .goldenMotes, isNight: false)
        case .morning:
            PlaceAtmosphere(hour: hour, weather: .clear,
                            key: PlaceSwatch(1.00, 0.94, 0.82), fill: PlaceSwatch(0.86, 0.92, 0.98), rim: PlaceSwatch(1.00, 0.88, 0.62),
                            sky: PlaceSwatch(0.62, 0.78, 0.92),
                            keyIntensity: 4200, fillIntensity: 1500, rimIntensity: 1600, ambientWarmth: 0.84,
                            particles: .goldenMotes, isNight: false)
        case .golden:
            PlaceAtmosphere(hour: hour, weather: .clear,
                            key: PlaceSwatch(1.00, 0.82, 0.52), fill: PlaceSwatch(1.00, 0.90, 0.74), rim: PlaceSwatch(1.00, 0.78, 0.42),
                            sky: PlaceSwatch(0.92, 0.68, 0.42),
                            keyIntensity: 3800, fillIntensity: 1200, rimIntensity: 1800, ambientWarmth: 1.00,
                            particles: .goldenMotes, isNight: false)
        case .dusk:
            PlaceAtmosphere(hour: hour, weather: .clear,
                            key: PlaceSwatch(0.92, 0.62, 0.48), fill: PlaceSwatch(0.62, 0.58, 0.78), rim: PlaceSwatch(1.00, 0.70, 0.46),
                            sky: PlaceSwatch(0.42, 0.38, 0.58),
                            keyIntensity: 2200, fillIntensity: 800, rimIntensity: 1200, ambientWarmth: 0.78,
                            particles: .goldenMotes, isNight: false)
        case .night:
            PlaceAtmosphere(hour: hour, weather: .clear,
                            key: PlaceSwatch(0.72, 0.78, 0.96), fill: PlaceSwatch(0.42, 0.46, 0.62), rim: PlaceSwatch(1.00, 0.82, 0.52),
                            sky: PlaceSwatch(0.12, 0.16, 0.28),
                            keyIntensity: 1400, fillIntensity: 600, rimIntensity: 900, ambientWarmth: 0.55,
                            particles: .none, isNight: true)
        }
    }
}

private extension PlaceWeather {
    func paint(_ base: PlaceAtmosphere) -> PlaceAtmosphere {
        var next = base
        next.weather = self
        switch self {
        case .clear:
            return next
        case .partlyCloudy:
            next.keyIntensity *= 0.86
            next.fillIntensity *= 1.08
            next.sky = PlaceSwatch(base.sky.r * 0.92 + 0.06, base.sky.g * 0.92 + 0.06, base.sky.b * 0.94 + 0.04)
            next.ambientWarmth *= 0.94
            return next
        case .overcast:
            next.keyIntensity *= 0.62
            next.fillIntensity *= 1.18
            next.rimIntensity *= 0.7
            next.key = PlaceSwatch(0.82, 0.84, 0.88)
            next.sky = PlaceSwatch(0.58, 0.62, 0.68)
            next.ambientWarmth *= 0.7
            next.particles = base.isNight ? .none : .goldenMotes
            return next
        case .rain:
            next.keyIntensity *= 0.55
            next.fillIntensity *= 1.12
            next.rimIntensity *= 0.6
            next.key = PlaceSwatch(0.70, 0.76, 0.84)
            next.fill = PlaceSwatch(0.62, 0.68, 0.76)
            next.sky = PlaceSwatch(0.40, 0.46, 0.54)
            next.ambientWarmth *= 0.62
            next.particles = .rain
            return next
        }
    }
}
