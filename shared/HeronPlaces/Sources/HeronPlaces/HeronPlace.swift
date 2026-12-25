import Foundation

/// Where the characters live: one choice from each list, and two colours. The core checks it before it is saved.
public struct HeronPlace: Codable, Equatable, Hashable, Sendable {
    public static let lake = "lake"

    public var scene = HeronPlace.lake
    /// `clock` follows the time of day.
    public var hour = "clock"
    /// What falls or floats in the air. The lake has its own weather.
    public var air = "none"
    public var things: [String] = []
    /// `#rrggbb`, or nil for the scene's own. So is `water`.
    public var land: String?
    public var water: String?

    public init() {}

    private enum Key: String, CodingKey { case scene, hour, air, things, land, water }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        scene = try c.decodeIfPresent(String.self, forKey: .scene) ?? scene
        hour = try c.decodeIfPresent(String.self, forKey: .hour) ?? hour
        air = try c.decodeIfPresent(String.self, forKey: .air) ?? air
        things = try c.decodeIfPresent([String].self, forKey: .things) ?? things
        land = try c.decodeIfPresent(String.self, forKey: .land)
        water = try c.decodeIfPresent(String.self, forKey: .water)
        // A computer with a newer Heron may know places this app can't draw.
        let book = PlaceBook.shared
        if book.scenes[scene] == nil { self = HeronPlace() }
        if !book.hours.contains(hour) { hour = "clock" }
        if book.airs[air] == nil { air = "none" }
        things = Array(things.filter { book.things[$0] != nil }.prefix(book.most))
    }

    /// The lake as it always was, which has a drawing of its own.
    public var isPlainLake: Bool { scene == Self.lake && land == nil && water == nil }

    /// Go to another scene. It comes with its own air and colours.
    public func moved(to scene: String) -> HeronPlace {
        guard scene != self.scene, let new = PlaceBook.shared.scenes[scene] else { return self }
        var next = self
        (next.scene, next.air, next.land, next.water) = (scene, new.air ?? "none", nil, nil)
        return next
    }

    /// Put a thing there, or take it away. A full place stays as it is.
    public func toggled(_ thing: String) -> HeronPlace {
        var next = self
        if let i = next.things.firstIndex(of: thing) { next.things.remove(at: i) } else if next.things.count < PlaceBook.shared.most { next.things.append(thing) }
        return next
    }
}

/// Everything there is to choose from, and how it is drawn.
public struct PlaceBook: Decodable, Sendable {
    public struct Scene: Decodable, Sendable {
        public var name: String
        public var about: String
        public var floor: String
        public var homes: [String]
        public var clouds: Int
        public var ridges: [Ridge]
        public var front: Front
        /// Eight colours for each hour: sky top and low, sun, far and near ridge, floor far and near, plants in front.
        public var colors: [String: [String]]
        public var pool: String?
        public var rim: String?
        public var air: String?
        public var tiles: Bool?
        public var craters: Bool?
        public var stars: Bool?
        public var earth: Bool?
        public var dark: Bool?

        public var isWater: Bool { floor == "water" }
    }

    /// What stands at the horizon.
    public struct Ridge: Decodable, Sendable {
        public enum Plan: Sendable {
            /// Where a line of hills begins, or how many trees there are.
            case number(Double)
            /// For each one where it stands, how high and how wide it is.
            case list([[Double]])
        }

        public var kind: String
        public var color: Int
        public var tall: Double
        public var plan: Plan
        /// How much it slides when the camera moves sideways.
        public var slide: Double

        public init(from decoder: Decoder) throws {
            var c = try decoder.unkeyedContainer()
            kind = try c.decode(String.self)
            color = try c.decode(Int.self)
            tall = try c.decode(Double.self)
            if let list = try? c.decode([[Double]].self) { plan = .list(list) } else { plan = .number(try c.decode(Double.self)) }
            slide = try c.decode(Double.self)
        }
    }

    /// What grows close to the camera.
    public struct Front: Decodable, Sendable {
        public var kind: String
        public var count: Int

        public init(from decoder: Decoder) throws {
            var c = try decoder.unkeyedContainer()
            kind = try c.decode(String.self)
            count = try c.decode(Int.self)
        }
    }

    /// A simple solid. Sizes: a box's width, height, depth and corner; a cylinder's top, bottom and height; a ball's three
    /// radii; a cone's radius and height. Turns are in radians around x, y and z.
    public struct Shape: Decodable, Sendable {
        public enum Kind: String, Decodable, Sendable { case box, cyl, ball, cone }

        public var kind: Kind
        public var color: UInt32
        public var at: SIMD3<Float>
        public var size: [Float]
        public var turn: SIMD3<Float>

        public init(from decoder: Decoder) throws {
            var c = try decoder.unkeyedContainer()
            kind = try c.decode(Kind.self)
            let text = try c.decode(String.self), place = try c.decode([Float].self)
            size = try c.decode([Float].self)
            let turns = c.isAtEnd ? [0, 0, 0] : try c.decode([Float].self)
            let needed = switch kind { case .box: 4; case .cyl, .ball: 3; case .cone: 2 }
            guard let hex = PlaceColor.hex(text), place.count == 3, turns.count == 3, size.count == needed else {
                throw DecodingError.dataCorruptedError(in: c, debugDescription: "A shape has a colour, a place, its sizes and three turns.")
            }
            color = hex
            at = SIMD3(place[0], place[1], place[2])
            turn = SIMD3(turns[0], turns[1], turns[2])
        }
    }

    public struct Thing: Decodable, Sendable {
        public var name: String
        /// `side` on the ground, `sky` above it.
        public var spot: String
        public var shapes: [Shape]
    }

    public var hours: [String]
    public var airs: [String: String]
    /// How many things fit.
    public var most: Int
    /// How bright each hour is.
    public var light: [String: Double]
    public var scenes: [String: Scene]
    public var homes: [String: [Shape]]
    public var things: [String: Thing]

    /// The order in which the choices are shown. A dictionary has none.
    public static let sceneOrder = ["lake", "beach", "snow", "forest", "desert", "city", "garden", "space"]
    public static let airOrder = ["none", "snow", "rain", "petals", "leaves", "fireflies"]
    public static let thingOrder = ["palm", "pine", "cherry", "cactus", "mushrooms", "snowman", "campfire", "lighthouse", "windmill", "castle", "boat", "telescope", "rocket", "balloon", "saucer", "kite"]

    /// The file is part of the app and its tests read it, so it can't be wrong here.
    public static let shared: PlaceBook = {
        do { return try JSONDecoder().decode(PlaceBook.self, from: Data(PlaceFile.json.utf8)) } catch { fatalError("places.json: \(error)") }
    }()
}
