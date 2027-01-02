import Foundation
import Observation
import HeronLake
import HeronPlaces

@MainActor
@Observable
public final class FocusSessionStore {
    private let timer: FocusClock
    @ObservationIgnored private var sending = false

    public convenience init(defaults: UserDefaults = .standard) {
        let key = "focusSession"
        let wire = defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(FocusWire.self, from: $0) }
        self.init(restoring: wire, now: { .now }, automatic: true) { snapshot in
            if let data = try? JSONEncoder().encode(snapshot) { defaults.set(data, forKey: key) }
        }
    }

    init(restoring wire: FocusWire? = nil, now: @escaping () -> Date, automatic: Bool = false,
         save: @escaping (FocusWire) -> Void) {
        timer = FocusClock(now: now, automatic: automatic)
        var saved = wire?.checkpoint
        timer.onChange = { session, _ in
            let next = session.wire
            let checkpoint = next.checkpoint
            guard saved != checkpoint else { return }
            saved = checkpoint
            save(next)
        }
        timer.hear(wire)
    }

    public var session: FocusSession { timer.session }
    public var cue: FocusCue { session.cue }
    public var clock: String { session.clock }
    public var phase: FocusPhase { session.phase }
    public var wire: FocusWire { session.wire }

    public func start(duration: FocusDuration = .pomodoro) { timer.start(duration: duration) }
    public func pause() { timer.pause() }
    public func resume() { timer.resume() }
    public func reset() { timer.reset() }
    public func takeBreak() { timer.takeBreak() }
    public func hear(_ wire: FocusWire?) { timer.hear(wire) }
    public func hear(_ shared: SharedFocus) { timer.hear(shared) }
    public func refresh() { timer.refresh() }

    /// Keeps this timer and the lake's as one. The core holds it, so the phone and the browser show it too.
    func join(_ lake: LakeStore) {
        lake.onTimer = { [weak self] in if let now = SharedFocus($0) { self?.hear(now) } }
        timer.onAct = { [weak self, weak lake] _ in
            guard let self, let lake else { return }
            Task { await self.send(to: lake) }
        }
    }

    /// The core may still be starting, so what it hasn't heard is sent again the next time.
    func send(to lake: LakeStore) async {
        guard !sending else { return }
        sending = true
        defer { sending = false }
        while let mine = timer.unsent {
            guard await lake.share(LakeDay.Focus.Session(mine)) else { return }
            timer.sent(mine, lake.day?.focus.session.flatMap { SharedFocus($0) })
        }
    }
}

private extension SharedFocus {
    init?(_ now: LakeDay.Focus.Session) {
        guard let phase = FocusPhase(rawValue: now.phase) else { return nil }
        self.init(phase: phase, until: now.until, left: now.left, minutes: now.minutes, rest: now.rest, from: now.from.flatMap(FocusPhase.init(rawValue:)), at: now.at)
    }
}

private extension LakeDay.Focus.Session {
    init(_ mine: SharedFocus) {
        self.init(phase: mine.phase.rawValue, until: mine.until, left: mine.left, minutes: mine.minutes, rest: mine.rest, from: mine.from?.rawValue, at: mine.at)
    }
}

private extension FocusWire {
    var checkpoint: Self {
        guard deadline != nil else { return self }
        var copy = self
        copy.remaining = 0
        return copy
    }
}
