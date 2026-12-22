import Foundation

/// Where the tasks Heron offers may come from (`agent.proactive_sources`).
public enum OfferSource: String, Sendable, Equatable, CaseIterable, Identifiable {
    case mail, calendar, tasks, code, sessions, activity
    public var id: String { rawValue }
}

/// The part of `GET /api/awareness` about offering work: whether it is on, from what, and what the last check found.
public struct ProactivitySettings: Sendable, Equatable {
    /// off | suggest | prepare | takeover
    public var level: String
    public var sources: [OfferSource]
    /// The last check's result, as one of the core's fixed words; nil before the first.
    public var lastStatus: String?
    public var lastCheck: Date?

    public init(level: String = "off", sources: [OfferSource] = [], lastStatus: String? = nil, lastCheck: Date? = nil) {
        self.level = level
        self.sources = sources
        self.lastStatus = lastStatus
        self.lastCheck = lastCheck
    }

    /// The core looks for work only with a level and at least one source.
    public var isOn: Bool { level != "off" && !sources.isEmpty }
}

extension CoreWire {
    public static func proactivity(_ data: Data) throws -> ProactivitySettings {
        struct Pass: Decodable { var ts: Int; var status: String }
        struct DTO: Decodable { var proactive: String; var sources: [String]?; var cardsLastPass: Pass? }
        let d = try decode(DTO.self, data)
        return ProactivitySettings(level: d.proactive, sources: (d.sources ?? []).compactMap(OfferSource.init(rawValue:)),
                                   lastStatus: d.cardsLastPass?.status, lastCheck: d.cardsLastPass.map { date($0.ts) })
    }
}
