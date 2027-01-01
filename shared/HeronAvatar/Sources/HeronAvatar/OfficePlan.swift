import Foundation

/// The office as its owner arranged it. `OfficePlanner` knows what fits where; this only holds the choices.
///
/// The keys are those of `Characters/room.js` and of `/api/office/room`.
public struct OfficePlan: Codable, Equatable, Sendable {
    /// Where a desk, the team's table or the mat was moved to.
    public struct Place: Codable, Equatable, Sendable {
        public var x: Double
        public var z: Double
        /// Quarter turns.
        public var turn: Int
        /// "front" when `z` counts from where the desks stop, so a new row of desks pushes it along.
        public var end: String?
    }

    /// One piece of furniture, on the floor or on a wall.
    public struct Thing: Codable, Equatable, Sendable, Identifiable {
        public var id: String
        public var kind: String
        public var x: Double
        public var z: Double
        public var turn: Int
        public var end: String?
        /// "left" or "back" when it hangs on a wall, `y` metres up.
        public var wall: String?
        public var y: Double?
        /// nil is the colour the piece has in this room.
        public var color: String?
        public var size: Double?
        public var art: String?
    }

    public var style: String
    public var big: Bool
    public var wall: String
    public var wallColor: String
    public var floor: String
    public var floorColor: String
    public var wood: String
    public var cloth: String
    public var accent: String
    public var view: String
    public var moved: [String: Place]
    public var things: [Thing]
}

/// What can be chosen, in the order it is shown. It comes from `room.js`, so every app offers the same.
public struct OfficeChoices: Decodable, Sendable {
    public struct Choice: Decodable, Sendable, Identifiable {
        public var key: String
        public var name: String
        public var id: String { key }
    }

    /// A whole room, with four of its colours as `#rrggbb` for a small picture.
    public struct Style: Decodable, Sendable, Identifiable {
        public var key: String
        public var name: String
        public var wall: String
        public var floor: String
        public var cloth: String
        public var accent: String
        public var id: String { key }
    }

    /// A kind of furniture.
    public struct Kind: Decodable, Sendable, Identifiable {
        public var key: String
        public var name: String
        /// nil for what is always there: desks, the team's table and the mat.
        public var group: String?
        public var colored: Bool
        public var sized: Bool
        public var pictured: Bool
        public var hangs: Bool
        public var flat: Bool
        public var id: String { key }
        public var stays: Bool { group == nil }
    }

    public var styles: [Style]
    public var walls: [Choice]
    public var floors: [Choice]
    public var views: [Choice]
    public var arts: [Choice]
    public var kinds: [Kind]
    public var sizes: [Double]
    /// Why something can't be done, in a sentence.
    public var why: [String: String]

    public func kind(_ key: String) -> Kind? { kinds.first { $0.key == key } }

    /// The groups of furniture, in order.
    public var groups: [String] {
        kinds.compactMap(\.group).reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
    }
}

/// A shape: its kind, one colour, and its numbers in the order `room.js` gives them.
public struct OfficePart: Decodable, Sendable {
    public let kind: String
    public let color: OfficeColor
    public let numbers: [Float]

    public init(from decoder: Decoder) throws {
        var row = try decoder.unkeyedContainer()
        kind = try row.decode(String.self)
        var color = OfficeColor.white, numbers: [Float] = []
        while !row.isAtEnd {
            if let number = try? row.decode(Float.self) { numbers.append(number) } else { color = OfficeColor(css: try row.decode(String.self)) }
        }
        self.color = color
        self.numbers = numbers
    }
}

/// Something in a piece that moves or glows: water, steam, a clock's hands, a lamp, a flame, a picture.
public struct OfficeLive: Decodable, Sendable {
    public let kind: String
    public let x: Float?, y: Float?, z: Float?
    public let w: Float?, h: Float?, d: Float?
    public let r: Float?, rx: Float?
    public let reach: Float?
    public let color: String?
    public let art: String?

    var at: SIMD3<Float> { v3(x ?? 0, y ?? 0, z ?? 0) }
}

/// One stroke of a flat drawing: `fade`, `disc`, `poly` or `line`.
public struct OfficeStroke: Decodable, Sendable {
    let kind: String
    let colors: [String]
    let numbers: [Double]
    let points: [Double]

    public init(from decoder: Decoder) throws {
        var row = try decoder.unkeyedContainer()
        kind = try row.decode(String.self)
        var colors: [String] = [], numbers: [Double] = [], points: [Double] = []
        while !row.isAtEnd {
            if let number = try? row.decode(Double.self) { numbers.append(number) }
            else if let list = try? row.decode([Double].self) { points = list }
            else { colors.append(try row.decode(String.self)) }
        }
        self.colors = colors
        self.numbers = numbers
        self.points = points
    }
}

/// The shapes of one piece, standing at 0 and facing +z.
public struct OfficeModel: Decodable, Sendable {
    public let parts: [OfficePart]
    public let live: [OfficeLive]
}

/// A whole room, worked out by `room.js`: every shape, the spots agents use, and where nobody can walk.
public struct OfficeBuilt: Decodable, Sendable {
    public struct Bounds: Decodable, Sendable { public let x0: Float, x1: Float, z0: Float, z1: Float, h: Float }
    /// A flat picture facing +z.
    public struct Sheet: Decodable, Sendable { public let x: Float, y: Float, z: Float, w: Float, h: Float }
    public struct Point: Decodable, Sendable { public let x: Float, z: Float }

    public struct Spot: Decodable, Sendable {
        public let x: Float, z: Float, yaw: Float, sit: Bool
        /// Where one stands before sitting down here.
        public let from: [Float]
        /// What one does here while free, as in `OfficePose`.
        public let how: String?
        /// The piece it belongs to.
        public let piece: String
        /// The same for the same place after the room changed.
        public let key: String
    }

    public struct Desk: Decodable, Sendable {
        public let x: Float, z: Float, yaw: Float, sit: Bool
        public let from: [Float]
        public let piece: String
        public let key: String
        /// Where its owner's own thing stands, where the light of the screen is, and which way the desk faces.
        public let item: [Float], lid: [Float], turn: Float
    }

    public struct Piece: Decodable, Sendable {
        public let id: String, kind: String
        public let x: Float, y: Float, z: Float, yaw: Float, scale: Float
        public let wall: String?
        public let parts: [OfficePart]
        public let live: [OfficeLive]
    }

    /// The floor in squares of 25 cm, row by row from the back left: 1 where nobody can walk.
    public struct Grid: Decodable, Sendable {
        public let w: Int, h: Int, x0: Float, z0: Float
        public let shut: [Int]
    }

    /// Where a piece stands, before it is drawn.
    public struct Standing: Codable, Equatable, Sendable, Identifiable {
        public var id: String
        public var kind: String
        public var x: Double
        public var z: Double
        public var turn: Int?
        public var wall: String?
        public var y: Double?
        public var size: Double?
        public var art: String?
        public var color: String?
    }

    /// Where the floor stops being desks, and the part in front of them begins.
    public let front: Float
    public let bounds: Bounds
    public let board: Sheet
    public let sky: Sheet
    public let view: [OfficeStroke]
    public let shell: OfficeModel
    public let pieces: [Piece]
    public let desks: [Desk]
    public let seats: [Spot]
    public let waits: [Spot]
    public let idle: [Spot]
    /// Two facing spots for a chat at the coffee bar, the pond or the lounge. A place whose furniture is gone is missing.
    public let chats: [String: [Spot]]
    public let mat: Point
    public let grid: Grid
    public let standing: [Standing]
}
