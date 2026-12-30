import Foundation

/// Where the tasks Heron offers may come from (`agent.proactive_sources`).
public enum OfferSource: String, Sendable, Equatable, CaseIterable, Identifiable {
    case mail, calendar, tasks, code, sessions
    public var id: String { rawValue }
}

/// The part of `GET /api/awareness` about offering work: whether it is on, from what, and what the last check found.
public struct ProactivitySettings: Sendable, Equatable {
    /// off | suggest | prepare | takeover
    public var level: String
    public var sources: [OfferSource]
    public var awareness: Bool?
    public var sessionsEnabled: Bool?
    public var settingsRevision: String? {
        didSet {
            if settingsRevision != oldValue {
                lastStatus = nil
                lastCheck = nil
                lastSessionCheck = nil
            }
        }
    }
    var legacyWork: Bool?
    /// The last check's result, as one of the core's fixed words; nil before the first.
    public var lastStatus: String?
    public var lastCheck: Date?
    public struct SessionCheck: Sendable, Equatable {
        public let date: Date
        public let status: String
    }
    public var lastSessionCheck: SessionCheck?

    public init(level: String = "off", sources: [OfferSource] = [], lastStatus: String? = nil, lastCheck: Date? = nil) {
        self.level = level
        self.sources = sources
        self.lastStatus = lastStatus
        self.lastCheck = lastCheck
    }

    /// The core looks for work only with a level and at least one source.
    public var isOn: Bool {
        ["suggest", "prepare", "takeover"].contains(level) && (!sources.isEmpty || legacyWork != false)
    }

    public var usesLegacyWork: Bool { isOn && sources.isEmpty }
    public var selectedSources: [OfferSource] { isOn ? sources : [] }
}

extension CoreWire {
    public static func proactivity(_ data: Data) throws -> ProactivitySettings {
        struct Pass: Decodable {
            var ts: Int
            var status: String
            var settingsRevision: String?
        }
        struct DTO: Decodable {
            var proactive: String
            var sources: [String]?
            var enabled: Bool?
            var sessionsEnabled: Bool?
            var settingsRevision: String?
            var legacyWork: Bool?
            var proactiveStatus: String?
            var proactiveStatusAt: Int?
            var cardsLastPass: Pass?
            var sessionsLastPass: Pass?
        }
        let d = try decode(DTO.self, data)
        let names = d.sources ?? []
        var settings = ProactivitySettings(level: d.proactive, sources: names.compactMap(OfferSource.init(rawValue:)))
        settings.awareness = d.enabled
        settings.sessionsEnabled = d.sessionsEnabled
        settings.settingsRevision = d.settingsRevision
        settings.legacyWork = d.legacyWork ?? names.isEmpty
        func current(_ pass: Pass?) -> Pass? {
            guard let pass, pass.ts > 0, pass.ts <= 8_640_000_000_000 else { return nil }
            if let revision = d.settingsRevision {
                return !revision.isEmpty && revision == pass.settingsRevision ? pass : nil
            }
            return pass.settingsRevision == nil && !names.contains("sessions") ? pass : nil
        }
        if settings.usesLegacyWork {
            settings.lastStatus = d.proactiveStatus
            settings.lastCheck = d.proactiveStatusAt.flatMap { $0 > 0 ? date($0) : nil }
        } else if settings.selectedSources.contains(where: { $0 != .sessions }), let pass = current(d.cardsLastPass) {
            settings.lastStatus = pass.status
            settings.lastCheck = date(pass.ts)
        }
        if settings.selectedSources.contains(.sessions), d.sessionsEnabled == true, let pass = current(d.sessionsLastPass) {
            settings.lastSessionCheck = .init(date: date(pass.ts), status: pass.status)
        }
        return settings
    }
}
