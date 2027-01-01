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
    public var workSeconds: Int?
    public var breakSeconds: Int?
    public var pausedFrom: String?
    public var deadline: Date?

    public init(phase: String, remaining: Int, clock: String, mood: String, briefing: String, waiting: Int, at: Date = .now,
                workSeconds: Int? = nil, breakSeconds: Int? = nil, pausedFrom: String? = nil, deadline: Date? = nil) {
        (self.phase, self.remaining, self.clock, self.mood, self.briefing, self.waiting, self.at) =
            (phase, remaining, clock, mood, briefing, waiting, at)
        (self.workSeconds, self.breakSeconds, self.pausedFrom, self.deadline) =
            (workSeconds, breakSeconds, pausedFrom, deadline)
    }

    public static let quiet = LivingWorldSnapshot(phase: "idle", remaining: 25 * 60, clock: "25:00", mood: "ready", briefing: "", waiting: 0)

    /// Widgets and the Lock Screen can outlive the app that wrote the last checkpoint.
    public func display(at now: Date) -> Self {
        guard phase == "focusing" || phase == "breakTime" else { return self }
        var end = deadline ?? at.addingTimeInterval(Double(remaining))
        var result = self
        let seconds = breakSeconds ?? 5 * 60
        if phase == "focusing", now >= end, seconds > 0 {
            end = end.addingTimeInterval(Double(seconds))
            result.phase = "breakTime"
            result.mood = "resting"
            result.remaining = seconds
        }
        if now >= end {
            result.phase = "finished"
            result.mood = "done"
            result.remaining = 0
            result.deadline = nil
        } else {
            result.deadline = end
            result.remaining = Int(min(Double(result.remaining), end.timeIntervalSince(now).rounded(.up)))
        }
        result.clock = String(format: "%d:%02d", result.remaining / 60, result.remaining % 60)
        return result
    }

    public var headline: String {
        switch phase {
        case "focusing": "Focus \(clock)"
        case "paused": "Paused \(clock)"
        case "breakTime": "Break \(clock)"
        case "finished": "Focus done"
        default: waiting > 0 ? (waiting == 1 ? "1 needs you" : "\(waiting) need you") : "Focus timer"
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
    public var phase: String?
    public var remaining: Int?
    public var deadline: Date?
    public var breakSeconds: Int?
    public var at: Date?

    public init(headline: String, clock: String, mood: String, phase: String? = nil,
                remaining: Int? = nil, at: Date? = nil) {
        (self.headline, self.clock, self.mood) = (headline, clock, mood)
        (self.phase, self.remaining, self.at) = (phase, remaining, at)
    }

    public init(_ snapshot: LivingWorldSnapshot) {
        self.init(headline: snapshot.headline, clock: snapshot.clock, mood: snapshot.mood,
                  phase: snapshot.phase, remaining: snapshot.remaining, at: snapshot.at)
        deadline = snapshot.deadline
        breakSeconds = snapshot.breakSeconds
    }

    public var countsDown: Bool { phase == "focusing" || phase == "breakTime" }

    public var endDate: Date? {
        guard countsDown else { return nil }
        if let deadline { return deadline }
        guard let at, let remaining else { return nil }
        return at.addingTimeInterval(TimeInterval(max(remaining, 0)))
    }

    public func display(at now: Date) -> Self {
        guard let phase, let remaining, let endDate else { return self }
        let snapshot = LivingWorldSnapshot(phase: phase, remaining: remaining, clock: clock, mood: mood,
                                           briefing: "", waiting: 0, at: at ?? now, breakSeconds: breakSeconds, deadline: endDate)
        return Self(snapshot.display(at: now))
    }
}

#if canImport(ActivityKit) && os(iOS)
import ActivityKit

/// Lock Screen and Dynamic Island attributes for a focus session.
public struct HeronLiveActivityAttributes: ActivityAttributes {
    public typealias ContentState = HeronLiveActivityState

    public var startedAt: Date
    public init(startedAt: Date = .now) { self.startedAt = startedAt }
}
#endif
