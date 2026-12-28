import Foundation

/// What the Home Screen widget and the Lock Screen card may say about focus and the morning.
/// Job titles, calendar lines and file names never go in here: a widget can be seen on a locked phone.
public struct LivingWorldSnapshot: Codable, Equatable, Sendable {
    public var phase: String
    public var remaining: Int
    public var clock: String
    public var mood: String
    public var briefing: String
    public var waiting: Int
    public var at: Date

    public init(phase: String, remaining: Int, clock: String, mood: String, briefing: String, waiting: Int, at: Date = .now) {
        (self.phase, self.remaining, self.clock, self.mood, self.briefing, self.waiting, self.at) =
            (phase, remaining, clock, mood, briefing, waiting, at)
    }

    public static let quiet = LivingWorldSnapshot(phase: "idle", remaining: 25 * 60, clock: "25:00", mood: "ready", briefing: "", waiting: 0)

    public var headline: String {
        switch phase {
        case "focusing": "Focus \(clock)"
        case "paused": "Paused \(clock)"
        case "breakTime": "Break \(clock)"
        case "finished": "Focus done"
        default: waiting > 0 ? (waiting == 1 ? "1 needs you" : "\(waiting) need you") : "Heron is here"
        }
    }
}

/// App Group JSON the widgets read. Same folder pattern as GlanceStore.
public struct LivingWorldStore: Sendable {
    private let folder: URL

    public init(folder: URL) { self.folder = folder }

    public init?(group: String? = Bundle.main.object(forInfoDictionaryKey: "HeronGroup") as? String) {
        guard let group, let shared = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) else { return nil }
        folder = shared.appending(path: "glance", directoryHint: .isDirectory)
    }

    private var file: URL { folder.appending(path: "living.json") }

    public func read() -> LivingWorldSnapshot? {
        (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(LivingWorldSnapshot.self, from: $0) }
    }

    @discardableResult
    public func write(_ snapshot: LivingWorldSnapshot) -> Bool {
        guard let data = try? JSONEncoder().encode(snapshot) else { return false }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return (try? data.write(to: file, options: .atomic)) != nil
    }
}

/// Content the Live Activity shows. Kept free of ActivityKit so Mac tests can read it.
public struct HeronLiveActivityState: Codable, Hashable, Sendable {
    public var headline: String
    public var clock: String
    public var mood: String
    public var phase: String
    public var remaining: Int
    public var at: Date

    public init(headline: String, clock: String, mood: String, phase: String = "idle", remaining: Int = 0, at: Date = .now) {
        (self.headline, self.clock, self.mood, self.phase, self.remaining, self.at) =
            (headline, clock, mood, phase, remaining, at)
    }

    public init(_ snapshot: LivingWorldSnapshot) {
        self.init(headline: snapshot.headline, clock: snapshot.clock, mood: snapshot.mood,
                  phase: snapshot.phase, remaining: snapshot.remaining, at: snapshot.at)
    }

    /// Absolute end of the current countdown, derived from the stored snapshot clock.
    public var endDate: Date { at.addingTimeInterval(TimeInterval(max(remaining, 0))) }

    public var countsDown: Bool { phase == "focusing" || phase == "breakTime" }
}

#if canImport(ActivityKit) && os(iOS)
import ActivityKit

/// Lock Screen and Dynamic Island attributes for a focus session.
public struct HeronLiveActivityAttributes: ActivityAttributes {
    public struct ContentState: Codable, Hashable, Sendable {
        public var headline: String
        public var clock: String
        public var mood: String
        public var phase: String
        public var remaining: Int
        public var at: Date

        public init(headline: String, clock: String, mood: String, phase: String = "idle", remaining: Int = 0, at: Date = .now) {
            (self.headline, self.clock, self.mood, self.phase, self.remaining, self.at) =
                (headline, clock, mood, phase, remaining, at)
        }

        public init(_ state: HeronLiveActivityState) {
            self.init(headline: state.headline, clock: state.clock, mood: state.mood,
                      phase: state.phase, remaining: state.remaining, at: state.at)
        }

        public var endDate: Date { at.addingTimeInterval(TimeInterval(max(remaining, 0))) }

        public var countsDown: Bool { phase == "focusing" || phase == "breakTime" }
    }

    public var startedAt: Date
    public init(startedAt: Date = .now) { self.startedAt = startedAt }
}

extension HeronLiveActivityState {
    public init(_ state: HeronLiveActivityAttributes.ContentState) {
        self.init(headline: state.headline, clock: state.clock, mood: state.mood,
                  phase: state.phase, remaining: state.remaining, at: state.at)
    }
}
#endif
