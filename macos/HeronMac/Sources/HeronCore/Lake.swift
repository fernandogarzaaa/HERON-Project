import Foundation
// The lake and its day. Whoever imports HeronCore has them too.
@_exported import HeronLake

/// The lake on Today (`/api/lake`). Every answer is the whole lake as it is then (`LakeDay`).
public enum LakeRequest: Sendable, Equatable {
    case now
    /// Which seasons the lake has. nil: from the time zone.
    case place(String?)
    /// No rain, clouds or fog, however full the day is.
    case cheerful(Bool)
    /// Whether free agents chat in the office.
    case smallTalk(Bool)
    /// Heron fishes while the owner works for this many minutes.
    case focus(minutes: Int)
    case stopFocus

    var wire: (method: String, path: String, body: IntelligenceJSON?) {
        switch self {
        case .now: ("GET", "/lake", nil)
        case let .place(place): ("POST", "/lake", .object(["place": place.map { IntelligenceJSON.string($0) } ?? .null]))
        case let .cheerful(on): ("POST", "/lake", .object(["cheerful": .bool(on)]))
        case let .smallTalk(on): ("POST", "/lake", .object(["small_talk": .bool(on)]))
        case let .focus(minutes): ("POST", "/lake/focus", .object(["minutes": .number(Double(minutes))]))
        case .stopFocus: ("DELETE", "/lake/focus", nil)
        }
    }
}
