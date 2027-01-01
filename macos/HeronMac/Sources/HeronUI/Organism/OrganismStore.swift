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
    public var onCommand: (@MainActor (OrganismCommand) async throws -> Void)?
    public private(set) var isChanging = false
    public private(set) var commandError: String?

    public init() {}

    public func apply(_ event: CoreEvent, openSession: String?) {
        let previous = continuity.runID
        continuity.openSessionID = openSession
        let target = continuity.apply(event)
        if previous != continuity.runID || !continuity.canChangeStatus { commandError = nil }
        if let target { onFollow?(target) }
    }

    public func toggleCapsule() {
        continuity.expanded.toggle()
    }

    public func pause() async {
        guard let id = continuity.runID, continuity.status == "active" else { return }
        await change(.pause(id), id: id, to: "paused")
    }

    public func resume() async {
        guard let id = continuity.runID, continuity.isPaused else { return }
        await change(.resume(id), id: id, to: "active")
    }

    private func change(_ command: OrganismCommand, id: String, to status: String) async {
        guard !isChanging, let onCommand else { return }
        let previousStatus = continuity.status
        isChanging = true
        commandError = nil
        defer { isChanging = false }
        do {
            try await onCommand(command)
            guard continuity.runID == id, continuity.status == previousStatus else { return }
            continuity.status = status
        } catch {
            guard continuity.runID == id, continuity.status == previousStatus else { return }
            commandError = status == "paused" ? "Couldn’t confirm pause. Try again." : "Couldn’t confirm resume. Try again."
        }
    }
}
