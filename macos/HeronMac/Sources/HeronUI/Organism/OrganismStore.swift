import Foundation
import Observation
import HeronCore

/// The continuity bar's model: context pressure, the handoff chain, and the feedback loop.
@MainActor
@Observable
public final class OrganismStore {
    public private(set) var continuity = OrganismContinuity.idle
    /// The session a handoff says to open, when it is the conversation on screen.
    public var onFollow: ((String) -> Void)?
    /// Pause or resume, after the bar has already moved.
    public var onCommand: ((OrganismCommand) -> Void)?

    public init() {}

    public func apply(_ event: CoreEvent, openSession: String?) {
        continuity.openSessionID = openSession
        if let session = continuity.apply(event) {
            onFollow?(session)
        }
    }

    public func toggleCapsule() {
        continuity.expanded.toggle()
    }

    public func pause() {
        guard let id = continuity.runID, !continuity.isPaused else { return }
        continuity.status = "paused"
        onCommand?(.pause(id))
    }

    public func resume() {
        guard let id = continuity.runID, continuity.isPaused else { return }
        continuity.status = "active"
        onCommand?(.resume(id))
    }
}
