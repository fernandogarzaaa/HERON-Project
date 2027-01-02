import Foundation
import Observation

/// What a co-working focus session is doing.
public enum FocusPhase: String, Equatable, Sendable, Codable, CaseIterable {
    case idle, focusing, paused, breakTime, finished

    public var words: String {
        switch self {
        case .idle: "Ready"
        case .focusing: "Focusing"
        case .paused: "Paused"
        case .breakTime: "On a break"
        case .finished: "Done"
        }
    }
}

/// How long a session lasts. Pomodoro is the default; custom is clamped to a working range.
public struct FocusDuration: Equatable, Sendable, Codable {
    public var workSeconds: Int
    public var breakSeconds: Int

    public static let pomodoro = FocusDuration(workSeconds: 25 * 60, breakSeconds: 5 * 60)
    public static let short = FocusDuration(workSeconds: 15 * 60, breakSeconds: 3 * 60)

    public init(workSeconds: Int, breakSeconds: Int) {
        self.workSeconds = min(180 * 60, max(60, workSeconds))
        self.breakSeconds = min(30 * 60, max(30, breakSeconds))
    }

    public static func custom(minutes: Int, breakMinutes: Int = 5) -> FocusDuration {
        FocusDuration(workSeconds: minutes * 60, breakSeconds: breakMinutes * 60)
    }
}

/// What the companion does while a session runs, for cards that other apps of Heron read. People read `FocusPhase.words`.
public struct FocusCue: Equatable, Sendable {
    public var posture: String
    public var mood: String

    public init(posture: String, mood: String) {
        (self.posture, self.mood) = (posture, mood)
    }
}

/// The display rounds up to whole seconds. The deadline stays fixed between ticks.
public struct FocusSession: Equatable, Sendable, Codable {
    public var duration: FocusDuration
    public var phase: FocusPhase
    public var remaining: Int
    public var startedAt: Date?
    public var pausedAt: Date?
    /// The phase that pause left, so resume returns to work or to the break.
    public var pausedFrom: FocusPhase?
    public private(set) var deadline: Date?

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
        case .focusing: FocusCue(posture: "book", mood: "focused")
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
        deadline = now.addingTimeInterval(Double(remaining))
    }

    public mutating func pause(at now: Date = .now) {
        advance(to: now)
        guard phase == .focusing || phase == .breakTime else { return }
        pausedFrom = phase
        phase = .paused
        pausedAt = now
        deadline = nil
    }

    public mutating func resume(at now: Date = .now) {
        guard phase == .paused else { return }
        phase = pausedFrom == .breakTime ? .breakTime : .focusing
        pausedAt = nil
        pausedFrom = nil
        startedAt = startedAt ?? now
        deadline = now.addingTimeInterval(Double(remaining))
    }

    public mutating func reset() {
        self = FocusSession(duration: duration)
    }

    public mutating func takeBreak(at now: Date = .now) {
        advance(to: now)
        if phase == .idle { start(at: now) }
        guard phase == .focusing else { return }
        phase = .breakTime
        remaining = duration.breakSeconds
        deadline = now.addingTimeInterval(Double(remaining))
    }

    /// A late wake may span both phases. The break starts when work ended, even during sleep.
    public mutating func advance(to now: Date) {
        guard phase == .focusing || phase == .breakTime else { return }
        var end = deadline ?? now.addingTimeInterval(Double(remaining))
        if phase == .focusing, end <= now {
            phase = .breakTime
            remaining = duration.breakSeconds
            end = end.addingTimeInterval(Double(remaining))
        }
        if end <= now {
            phase = .finished
            remaining = 0
            deadline = nil
        } else {
            deadline = end
            remaining = Int(min(Double(remaining), end.timeIntervalSince(now).rounded(.up)))
        }
    }

    /// Advance one simulated second without reading the system clock.
    public mutating func tick() {
        guard let deadline else { return }
        advance(to: deadline.addingTimeInterval(1 - Double(remaining)))
    }

    public var wire: FocusWire {
        FocusWire(phase: phase, remaining: remaining, workSeconds: duration.workSeconds,
                  breakSeconds: duration.breakSeconds, pausedFrom: pausedFrom, deadline: deadline)
    }

    public mutating func apply(_ wire: FocusWire, at now: Date = .now) {
        self = FocusSession(duration: FocusDuration(workSeconds: wire.workSeconds, breakSeconds: wire.breakSeconds))
        phase = wire.phase
        if phase == .paused { pausedFrom = wire.pausedFrom == .breakTime ? .breakTime : .focusing }
        let limit = (pausedFrom ?? phase) == .breakTime ? duration.breakSeconds : duration.workSeconds
        switch phase {
        case .finished:
            remaining = 0
        case .idle:
            break
        case .paused:
            remaining = min(limit, max(0, wire.remaining))
        case .focusing, .breakTime:
            remaining = min(limit, max(0, wire.remaining))
            let latest = now.addingTimeInterval(Double(remaining))
            deadline = min(wire.deadline ?? latest, latest)
            advance(to: now)
        }
    }
}

/// Older snapshots omit both the paused phase and the deadline.
public struct FocusWire: Equatable, Sendable, Codable {
    public var phase: FocusPhase
    public var remaining: Int
    public var workSeconds: Int
    public var breakSeconds: Int
    public var pausedFrom: FocusPhase?
    public var deadline: Date?

    public init(phase: FocusPhase, remaining: Int, workSeconds: Int, breakSeconds: Int,
                pausedFrom: FocusPhase? = nil, deadline: Date? = nil) {
        (self.phase, self.remaining, self.workSeconds, self.breakSeconds) = (phase, remaining, workSeconds, breakSeconds)
        self.pausedFrom = pausedFrom
        self.deadline = deadline
    }
}

/// The one timer that the computer, the Mac app and the phone share, as they send it to each other. The newest change wins.
public struct SharedFocus: Codable, Equatable, Sendable {
    public var phase: FocusPhase
    /// When this phase is over, in seconds since 1970. nil while it is paused or nothing runs.
    public var until: Int?
    public var left: Int
    public var minutes: Int
    /// The break, in seconds.
    public var rest: Int
    /// What a pause left.
    public var from: FocusPhase?
    /// When the owner last changed it.
    public var at: Double

    public init(phase: FocusPhase, until: Int? = nil, left: Int = 0, minutes: Int = 0, rest: Int = 0, from: FocusPhase? = nil, at: Double = 0) {
        (self.phase, self.until, self.left, self.minutes, self.rest, self.from, self.at) = (phase, until, left, minutes, rest, from, at)
    }

    public init(_ session: FocusSession, at time: Date) {
        self.init(phase: session.phase, until: session.deadline.map { Int($0.timeIntervalSince1970.rounded()) }, left: session.remaining,
                  minutes: session.duration.workSeconds / 60, rest: session.duration.breakSeconds, from: session.pausedFrom, at: time.timeIntervalSince1970)
    }

    /// Nothing is left to say when the device shows this already. The devices round the end differently, by a second at most.
    func says(_ session: FocusSession) -> Bool {
        switch phase {
        case .idle, .finished: session.phase == .idle || session.phase == .finished
        case .paused: session.phase == .paused && from == session.pausedFrom && abs(session.remaining - left) < 2
        case .focusing, .breakTime:
            session.phase == phase && abs((session.deadline?.timeIntervalSince1970 ?? 0) - Double(until ?? 0)) < 2
        }
    }

    func wire(at time: Date) -> FocusWire {
        let end = until.map { Date(timeIntervalSince1970: Double($0)) }
        return FocusWire(phase: phase, remaining: end.map { max(0, Int($0.timeIntervalSince(time).rounded(.up))) } ?? left,
                         workSeconds: minutes * 60, breakSeconds: rest, pausedFrom: from, deadline: end)
    }
}

@MainActor
@Observable
public final class FocusClock {
    public private(set) var session = FocusSession()
    @ObservationIgnored public var onChange: ((FocusSession, Date) -> Void)?
    /// What the owner did with the timer here that the computer hasn't heard yet.
    @ObservationIgnored public private(set) var unsent: SharedFocus?
    /// The owner did something with the timer on this device.
    @ObservationIgnored public var onAct: ((SharedFocus) -> Void)?
    @ObservationIgnored private var changedAt = 0.0
    @ObservationIgnored private var ticking: Task<Void, Never>?
    private let now: () -> Date
    private let automatic: Bool

    public init(now: @escaping () -> Date, automatic: Bool) {
        self.now = now
        self.automatic = automatic
    }

    deinit { ticking?.cancel() }

    public func start(duration: FocusDuration) {
        act { session, time in
            session.duration = duration
            session.start(at: time)
        }
    }

    public func pause() { act { $0.pause(at: $1) } }
    public func resume() { act { $0.resume(at: $1) } }
    public func takeBreak() { act { $0.takeBreak(at: $1) } }
    public func reset() { act { session, _ in session.reset() } }
    /// Back to nothing on this device alone, such as when another computer is chosen.
    public func forget() {
        (unsent, changedAt) = (nil, 0)
        update { session, _ in session.reset() }
    }
    public func refresh() { update { $0.advance(to: $1) } }
    public func step() { update { session, _ in session.tick() } }

    public func hear(_ wire: FocusWire?) {
        guard let wire else { return }
        update { $0.apply(wire, at: $1) }
    }

    /// What another device did, as the computer says it. Something done here that it hasn't heard yet is newer.
    public func hear(_ shared: SharedFocus) {
        guard unsent == nil, shared.at >= changedAt else { return }
        changedAt = shared.at
        update { session, time in
            guard !shared.says(session) else { return }
            if shared.phase == .idle || shared.phase == .finished { session.reset() } else { session.apply(shared.wire(at: time), at: time) }
        }
    }

    /// The computer took `sent`, and says what the timer is now.
    public func sent(_ sent: SharedFocus, _ now: SharedFocus?) {
        guard unsent == sent else { return }
        unsent = nil
        guard let now else { return }
        changedAt = now.at
        hear(now)
    }

    /// What an earlier run of the app could not send.
    public func restore(unsent: SharedFocus?) {
        self.unsent = unsent
        changedAt = unsent?.at ?? 0
    }

    private func act(_ change: (inout FocusSession, Date) -> Void) {
        let before = session
        update(change)
        guard session != before else { return }
        let mine = SharedFocus(session, at: now())
        (unsent, changedAt) = (mine, mine.at)
        onAct?(mine)
    }

    private func update(_ change: (inout FocusSession, Date) -> Void) {
        let time = now()
        var next = session
        change(&next, time)
        guard next != session else { return }
        let reschedule = next.deadline != session.deadline || next.phase != session.phase
        session = next
        if reschedule { schedule() }
        onChange?(next, time)
    }

    private func schedule() {
        ticking?.cancel()
        ticking = nil
        guard automatic, let end = session.deadline else { return }
        ticking = Task { [weak self] in
            while !Task.isCancelled, let left = self?.session.remaining, let time = self?.now() {
                let delay = end.timeIntervalSince(time) - Double(left - 1)
                do { try await Task.sleep(for: .seconds(min(1, max(0, delay)))) }
                catch { return }
                guard !Task.isCancelled else { return }
                self?.refresh()
            }
        }
    }
}
