import Foundation
import Observation
import HeronPlaces

/// Co-working focus timer shared by the Office page. The daemon is used when a companion snapshot is already
/// on this Mac; otherwise the session stays local, including in preview and offline.
@MainActor
@Observable
public final class FocusSessionStore {
    public private(set) var session = FocusSession()
    public private(set) var note: String?
    @ObservationIgnored private var ticking: Task<Void, Never>?
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let key = "focusSession"

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        restore()
    }

    public var cue: FocusCue { session.cue }
    public var clock: String { session.clock }
    public var phase: FocusPhase { session.phase }

    public func start(duration: FocusDuration = .pomodoro) {
        session.duration = duration
        session.start()
        note = nil
        persist()
        runClock()
    }

    public func pause() {
        session.pause()
        persist()
    }

    public func resume() {
        session.resume()
        persist()
        runClock()
    }

    public func reset() {
        ticking?.cancel()
        ticking = nil
        session.reset()
        persist()
    }

    public func takeBreak() {
        if session.phase == .idle { start() }
        if session.phase == .focusing {
            session.remaining = 0
            session.tick()
        }
        persist()
        runClock()
    }

    /// Takes a session the phone or another window wrote. A missing snapshot leaves the local one.
    public func hear(_ wire: FocusWire?) {
        guard let wire else { return }
        session.apply(wire)
        persist()
        if session.phase == .focusing || session.phase == .breakTime { runClock() }
    }

    public var wire: FocusWire { session.wire }

    private func runClock() {
        ticking?.cancel()
        ticking = Task { [weak self] in
            while let self, !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled else { return }
                self.session.tick()
                self.persist()
                if self.session.phase == .idle || self.session.phase == .paused || self.session.phase == .finished { return }
            }
        }
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(session.wire) {
            defaults.set(data, forKey: key)
        }
    }

    private func restore() {
        guard let data = defaults.data(forKey: key), let wire = try? JSONDecoder().decode(FocusWire.self, from: data) else { return }
        session.apply(wire)
        if session.phase == .focusing || session.phase == .breakTime { runClock() }
    }
}
