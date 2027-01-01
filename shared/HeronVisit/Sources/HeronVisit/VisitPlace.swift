import Foundation
import HeronPlaces

/// What the stage stands on. Water keeps the lake. Indoor and outdoor floors never use the circular pool.
public enum StageGround: String, Codable, Equatable, Sendable {
    case water, indoor, outdoor

    public var usesWater: Bool { self == .water }
    public var usesCircularPool: Bool { false }
}

/// One furnished indoor room, named as the Mac office names its styles.
public struct OfficeVisit: Equatable, Hashable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var about: String

    public init(id: String, name: String, about: String) {
        (self.id, self.name, self.about) = (id, name, about)
    }
}

/// A clean outdoor floor that is not water.
public struct OutdoorFloor: Equatable, Hashable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var about: String
    /// `#rrggbb` of the floor.
    public var floor: String
    public var sky: String
    public var finish: PBRFinish

    public init(id: String, name: String, about: String, floor: String, sky: String, finish: PBRFinish) {
        (self.id, self.name, self.about, self.floor, self.sky, self.finish) = (id, name, about, floor, sky, finish)
    }
}

/// Where Heron is: the lake, one of the seven Mobile Office rooms, or an outdoor floor.
public struct VisitPlace: Codable, Equatable, Hashable, Sendable {
    public enum Kind: String, Codable, Sendable { case lake, office, outdoor }

    public var kind: Kind
    /// `lake`, an office style (`lakeside` …), or an outdoor floor id.
    public var id: String

    public init(kind: Kind = .lake, id: String = "lake") {
        (self.kind, self.id) = (kind, id)
    }

    public static let lake = VisitPlace()

    public var usesReality: Bool { kind != .lake }

    public var ground: StageGround {
        switch kind {
        case .lake: .water
        case .office: .indoor
        case .outdoor: .outdoor
        }
    }

    public var title: String {
        switch kind {
        case .lake: "Lake"
        case .office: VisitCatalog.office(id)?.name ?? id
        case .outdoor: VisitCatalog.outdoor(id)?.name ?? id
        }
    }
}

/// The seven Mac office styles and the outdoor floors Travel can take Heron to.
public enum VisitCatalog {
    public static let officeOrder = ["lakeside", "cabin", "loft", "garden", "seaside", "space", "snowday"]

    public static let offices: [OfficeVisit] = [
        OfficeVisit(id: "lakeside", name: "Lakeside", about: "Oak boards, pale walls and a quiet pond."),
        OfficeVisit(id: "cabin", name: "Cabin", about: "Log walls, a fireplace and warm wood."),
        OfficeVisit(id: "loft", name: "City loft", about: "Brick, stone and anodized fittings."),
        OfficeVisit(id: "garden", name: "Garden room", about: "Mint walls, grass and flower boxes."),
        OfficeVisit(id: "seaside", name: "Beach house", about: "Slatted walls and pale boards."),
        OfficeVisit(id: "space", name: "Space station", about: "Cool tiles, glass and metal."),
        OfficeVisit(id: "snowday", name: "Snow day", about: "Striped walls, a fire and a tree."),
    ]

    public static let outdoorOrder = ["terrace", "deck", "plaza", "lawn", "sand", "snowfield"]

    public static let outdoors: [OutdoorFloor] = [
        OutdoorFloor(id: "terrace", name: "Stone terrace", about: "Honed limestone under studio light.", floor: "#C8C2B6", sky: "#D7E4EE", finish: .ceramic),
        OutdoorFloor(id: "deck", name: "Oak deck", about: "Warm architectural boards.", floor: "#C4A574", sky: "#E4EEF4", finish: .wood),
        OutdoorFloor(id: "plaza", name: "Ceramic plaza", about: "Crisp pale ceramic with a soft reflection.", floor: "#E8E4DC", sky: "#EAF2F7", finish: .ceramic),
        OutdoorFloor(id: "lawn", name: "Lawn", about: "A quiet green floor, no water.", floor: "#6F9A62", sky: "#D5E8F2", finish: .matte),
        OutdoorFloor(id: "sand", name: "Sand court", about: "Fine sand, dry and even.", floor: "#D9C39A", sky: "#E7F0F6", finish: .matte),
        OutdoorFloor(id: "snowfield", name: "Snow field", about: "Packed snow with a cool sheen.", floor: "#E8EEF2", sky: "#D5E4F0", finish: .satin),
    ]

    public static func office(_ id: String) -> OfficeVisit? { offices.first { $0.id == id } }
    public static func outdoor(_ id: String) -> OutdoorFloor? { outdoors.first { $0.id == id } }

    /// Outdoor deck timber stays matte-satin so HDRI light does not turn the boards into wet gloss.
    public static let deckRoughness: Float = 0.82

    /// A saved visit, or the lake when the id is unknown.
    public static func clean(_ visit: VisitPlace) -> VisitPlace {
        switch visit.kind {
        case .lake: .lake
        case .office: office(visit.id) == nil ? .lake : visit
        case .outdoor: outdoor(visit.id) == nil ? .lake : visit
        }
    }

    /// The lake keeps water only when the chosen place is a water scene. Ground places stand on a dry floor.
    public static func ground(visit: VisitPlace, place: HeronPlace) -> StageGround {
        if visit.usesReality { return visit.ground }
        return PlaceBook.shared.scenes[place.scene]?.isWater == false ? .outdoor : .water
    }
}

/// Closing Travel keeps the place that was showing, including an outdoor floor or Mobile Office room.
public enum VisitTravel {
    public static func kept(saved: VisitPlace, tried: VisitPlace?) -> VisitPlace {
        VisitCatalog.clean(tried ?? saved)
    }
}
