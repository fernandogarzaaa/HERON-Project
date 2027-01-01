import Foundation
import simd

/// Another agent who came along to a Mobile Office room or an outdoor floor.
public struct VisitGuest: Equatable, Sendable, Identifiable {
    public var id: String
    public var wardrobe: StageWardrobe
    /// It is really at work now, so it leans in.
    public var isBusy: Bool

    public init(id: String, wardrobe: StageWardrobe, isBusy: Bool = false) {
        (self.id, self.wardrobe, self.isBusy) = (id, StageWardrobe.clean(wardrobe), isBusy)
    }
}

/// Where the other agents stand around the main one. Two beside it, then two behind, seen over the shoulders.
public enum VisitCrowd {
    public struct Spot: Equatable, Sendable {
        public let at: SIMD3<Float>
        /// Which way it faces, turned a little toward the middle.
        public let turn: Float
    }

    /// Sculpted figures are heavy, so a room holds the main agent and four others. The rest are in the list of everyone.
    public static let most = 4

    public static func spots(_ kind: VisitPlace.Kind) -> [Spot] {
        switch kind {
        case .lake: []
        case .office: [
            Spot(at: SIMD3(-0.95, 0.020, 0.62), turn: 0.16), Spot(at: SIMD3(0.99, 0.020, 0.62), turn: -0.16),
            Spot(at: SIMD3(-0.50, 0.020, -1.25), turn: 0.06), Spot(at: SIMD3(0.54, 0.020, -1.25), turn: -0.06),
        ]
        case .outdoor: [
            Spot(at: SIMD3(-0.95, 0, -0.35), turn: 0.16), Spot(at: SIMD3(0.95, 0, -0.35), turn: -0.16),
            Spot(at: SIMD3(-0.50, 0, -1.72), turn: 0.06), Spot(at: SIMD3(0.50, 0, -1.72), turn: -0.06),
        ]
        }
    }

    /// Who stands where. Whoever is there keeps the spot, and a newcomer takes the first free one.
    public static func seats(_ ids: [String], kept: [String: Int]) -> [String: Int] {
        let coming = ids.prefix(most)
        var seats = kept.filter { coming.contains($0.key) && $0.value < most }
        for id in coming where seats[id] == nil {
            seats[id] = (0..<most).first { !seats.values.contains($0) }
        }
        return seats
    }
}
