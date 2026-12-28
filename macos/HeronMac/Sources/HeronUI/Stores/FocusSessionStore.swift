import Foundation
import Observation
import HeronPlaces

@MainActor
@Observable
public final class FocusSessionStore {
    private let timer: FocusClock
    public private(set) var note: String?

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
    public func refresh() { timer.refresh() }
}

private extension FocusWire {
    var checkpoint: Self {
        guard deadline != nil else { return self }
        var copy = self
        copy.remaining = 0
        return copy
    }
}
