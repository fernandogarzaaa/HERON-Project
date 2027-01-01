import Foundation

/// A treat the owner can give Heron on the visit stage.
public enum VisitTreat: String, Codable, Equatable, Sendable, CaseIterable, Identifiable {
    case goldenFish = "golden-fish"
    case espressoBean = "espresso-bean"
    case berryTart = "berry-tart"
    case warmCroissant = "warm-croissant"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .goldenFish: "Golden Fish"
        case .espressoBean: "Espresso Bean"
        case .berryTart: "Berry Tart"
        case .warmCroissant: "Warm Croissant"
        }
    }

    public var symbol: String {
        switch self {
        case .goldenFish: "fish.fill"
        case .espressoBean: "cup.and.saucer.fill"
        case .berryTart: "birthday.cake.fill"
        case .warmCroissant: "fork.knife"
        }
    }
}

/// Feeding kept beside Travel: when Heron last ate, the favourite treat, and how many treats.
public struct VisitCare: Codable, Equatable, Sendable {
    public var lastFedAt: Double
    public var favoriteTreat: String
    public var fedCount: Int

    public init(lastFedAt: Double = 0, favoriteTreat: String = "", fedCount: Int = 0) {
        (self.lastFedAt, self.favoriteTreat, self.fedCount) = (lastFedAt, favoriteTreat, fedCount)
    }

    public static func clean(_ care: VisitCare) -> VisitCare {
        var next = care
        next.fedCount = min(Int(UInt32.max), max(0, next.fedCount))
        if next.lastFedAt < 0 || !next.lastFedAt.isFinite { next.lastFedAt = 0 }
        if !next.favoriteTreat.isEmpty, VisitTreat(rawValue: next.favoriteTreat) == nil { next.favoriteTreat = "" }
        return next
    }

    public func fed(_ treat: VisitTreat, at: Double) -> VisitCare {
        VisitCare.clean(VisitCare(lastFedAt: at, favoriteTreat: treat.rawValue, fedCount: VisitCare.clean(self).fedCount + 1))
    }
}

/// Travel, finish, and feeding as the computer keeps them. Looks stay on `/looks`.
public struct VisitRecord: Codable, Equatable, Sendable {
    public var visit: VisitPlace
    public var finish: PBRFinish
    public var lastFedAt: Double
    public var favoriteTreat: String
    public var fedCount: Int

    public init(visit: VisitPlace = .lake, finish: PBRFinish = .satin, care: VisitCare = VisitCare()) {
        self.visit = VisitCatalog.clean(visit)
        self.finish = finish
        let clean = VisitCare.clean(care)
        (lastFedAt, favoriteTreat, fedCount) = (clean.lastFedAt, clean.favoriteTreat, clean.fedCount)
    }

    public var care: VisitCare {
        get { VisitCare.clean(VisitCare(lastFedAt: lastFedAt, favoriteTreat: favoriteTreat, fedCount: fedCount)) }
        set {
            let clean = VisitCare.clean(newValue)
            (lastFedAt, favoriteTreat, fedCount) = (clean.lastFedAt, clean.favoriteTreat, clean.fedCount)
        }
    }

    public static func clean(_ record: VisitRecord) -> VisitRecord {
        VisitRecord(visit: record.visit, finish: record.finish, care: record.care)
    }

    private enum Key: String, CodingKey { case visit, finish, lastFedAt, favoriteTreat, fedCount }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        visit = VisitCatalog.clean(try c.decodeIfPresent(VisitPlace.self, forKey: .visit) ?? .lake)
        finish = try c.decodeIfPresent(PBRFinish.self, forKey: .finish) ?? .satin
        lastFedAt = try c.decodeIfPresent(Double.self, forKey: .lastFedAt) ?? 0
        favoriteTreat = try c.decodeIfPresent(String.self, forKey: .favoriteTreat) ?? ""
        fedCount = try c.decodeIfPresent(Int.self, forKey: .fedCount) ?? 0
        self = Self.clean(self)
    }
}

/// What feeding does on the visit stage. Reduce Motion still counts the treat and skips the hop.
public enum VisitFeedAct {
    public static func animation(still: Bool) -> (hop: Bool, peck: Bool, sparkle: Bool) {
        still ? (false, false, false) : (true, true, true)
    }
}
