import Foundation

/// What a co-working focus session is doing.
public enum FocusPhase: String, Equatable, Sendable, Codable, CaseIterable {
    case idle, focusing, paused, breakTime, finished
}

/// How long a session lasts. Pomodoro is the default; custom is clamped to a working range.
public struct FocusDuration: Equatable, Sendable, Codable {
    public var workSeconds: Int
    public var breakSeconds: Int

    public static let pomodoro = FocusDuration(workSeconds: 25 * 60, breakSeconds: 5 * 60)
    public static let short = FocusDuration(workSeconds: 15 * 60, breakSeconds: 3 * 60)

    public init(workSeconds: Int, breakSeconds: Int) {
        self.workSeconds = min(90 * 60, max(60, workSeconds))
        self.breakSeconds = min(30 * 60, max(30, breakSeconds))
    }

    public static func custom(minutes: Int, breakMinutes: Int = 5) -> FocusDuration {
        FocusDuration(workSeconds: minutes * 60, breakSeconds: breakMinutes * 60)
    }
}

/// Companion posture and mood while a session runs. The 3D stage reads this; it never invents work.
public struct FocusCue: Equatable, Sendable {
    public var posture: String
    public var mood: String

    public init(posture: String, mood: String) {
        (self.posture, self.mood) = (posture, mood)
    }
}

/// Start, pause, resume and reset a shared Mac ↔ iOS focus session. Time is injected so tests do not wait.
public struct FocusSession: Equatable, Sendable, Codable {
    public var duration: FocusDuration
    public var phase: FocusPhase
    public var remaining: Int
    public var startedAt: Date?
    public var pausedAt: Date?
    /// The phase that pause left, so resume returns to work or to the break.
    public var pausedFrom: FocusPhase?

    public init(duration: FocusDuration = .pomodoro) {
        self.duration = duration
        phase = .idle
        remaining = duration.workSeconds
        startedAt = nil
        pausedAt = nil
        pausedFrom = nil
    }

    public var cue: FocusCue {
        switch phase {
        case .idle: FocusCue(posture: "stand", mood: "ready")
        case .focusing: FocusCue(posture: "desk", mood: "focused")
        case .paused: FocusCue(posture: "stand", mood: "waiting")
        case .breakTime: FocusCue(posture: "lounge", mood: "resting")
        case .finished: FocusCue(posture: "wave", mood: "done")
        }
    }

    public var clock: String {
        let seconds = max(0, remaining)
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    public mutating func start(at now: Date = .now) {
        phase = .focusing
        remaining = duration.workSeconds
        startedAt = now
        pausedAt = nil
        pausedFrom = nil
    }

    public mutating func pause(at now: Date = .now) {
        guard phase == .focusing || phase == .breakTime else { return }
        pausedFrom = phase
        phase = .paused
        pausedAt = now
    }

    public mutating func resume(at now: Date = .now) {
        guard phase == .paused else { return }
        phase = pausedFrom == .breakTime ? .breakTime : .focusing
        pausedAt = nil
        pausedFrom = nil
        startedAt = startedAt ?? now
    }

    public mutating func reset() {
        phase = .idle
        remaining = duration.workSeconds
        startedAt = nil
        pausedAt = nil
        pausedFrom = nil
    }

    /// Counts one second. Work runs into a break, and a finished break returns to idle.
    public mutating func tick() {
        switch phase {
        case .idle, .paused, .finished:
            return
        case .focusing:
            remaining -= 1
            if remaining <= 0 {
                remaining = duration.breakSeconds
                phase = .breakTime
            }
        case .breakTime:
            remaining -= 1
            if remaining <= 0 {
                remaining = 0
                phase = .finished
            }
        }
    }

    /// Snapshot written to the companion channel, or kept locally when the daemon is away.
    public var wire: FocusWire {
        FocusWire(phase: phase, remaining: remaining, workSeconds: duration.workSeconds, breakSeconds: duration.breakSeconds)
    }

    public mutating func apply(_ wire: FocusWire) {
        duration = FocusDuration(workSeconds: wire.workSeconds, breakSeconds: wire.breakSeconds)
        phase = wire.phase
        remaining = max(0, wire.remaining)
        if phase != .paused { pausedFrom = nil }
    }
}

/// The small record Mac and iPhone share for a focus session.
public struct FocusWire: Equatable, Sendable, Codable {
    public var phase: FocusPhase
    public var remaining: Int
    public var workSeconds: Int
    public var breakSeconds: Int

    public init(phase: FocusPhase, remaining: Int, workSeconds: Int, breakSeconds: Int) {
        (self.phase, self.remaining, self.workSeconds, self.breakSeconds) = (phase, remaining, workSeconds, breakSeconds)
    }
}
