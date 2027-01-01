import Foundation

/// One link in a persistent run's session chain.
public struct HandoffLink: Equatable, Sendable, Identifiable {
    public var generation: Int
    public var fromSession: String
    public var toSession: String
    public var reason: String
    public var tainted: Bool

    public var id: Int { generation }

    public init(generation: Int, fromSession: String, toSession: String, reason: String, tainted: Bool) {
        self.generation = generation
        self.fromSession = fromSession
        self.toSession = toSession
        self.reason = reason
        self.tainted = tainted
    }
}

/// What the continuity bar is showing. A value type so tests can step it without a window.
public struct OrganismContinuity: Equatable, Sendable {
    public var runID: String?
    public var status: String
    public var iteration: Int
    public var verdict: String
    public var utilization: Double
    public var threshold: Double
    public var estimatedTokens: Int
    public var contextLimit: Int
    public var handoffs: [HandoffLink]
    public var currentSessionID: String?
    public var lastReason: String
    public var expanded: Bool
    /// The conversation on screen when the event arrived. A handoff follows only when it is this one.
    public var openSessionID: String?

    public init(runID: String? = nil, status: String = "", iteration: Int = 0, verdict: String = "",
                utilization: Double = 0, threshold: Double = 0.82, estimatedTokens: Int = 0, contextLimit: Int = 0,
                handoffs: [HandoffLink] = [], currentSessionID: String? = nil, lastReason: String = "",
                expanded: Bool = false, openSessionID: String? = nil) {
        self.runID = runID
        self.status = status
        self.iteration = iteration
        self.verdict = verdict
        self.utilization = utilization
        self.threshold = threshold
        self.estimatedTokens = estimatedTokens
        self.contextLimit = contextLimit
        self.handoffs = handoffs
        self.currentSessionID = currentSessionID
        self.lastReason = lastReason
        self.expanded = expanded
        self.openSessionID = openSessionID
    }

    public static let idle = OrganismContinuity()

    public var isVisible: Bool { runID != nil }

    public func isVisible(in sessionID: String?) -> Bool {
        isVisible && sessionID != nil && sessionID == currentSessionID
    }

    public var canChangeStatus: Bool { status == "active" || isPaused }

    public var isPaused: Bool { status == "paused" }

    /// `Session 1 → Session 2 → Session 3`, from the handoff generations.
    public var chainLabel: String {
        guard let first = handoffs.first else { return "" }
        var parts = ["Session \(first.generation)"]
        for link in handoffs {
            parts.append("Session \(link.generation + 1)")
        }
        return parts.joined(separator: " → ")
    }

    public var pressureLabel: String {
        let percent = Int((utilization * 100).rounded())
        return "\(percent)% of context"
    }

    /// Follow when nobody has a conversation open, or the open one is the session being left.
    public static func shouldFollow(openSession: String?, from: String) -> Bool {
        guard !from.isEmpty else { return false }
        return openSession == nil || openSession == from
    }

    /// Applies one bus event. The returned session id is the one the open conversation should switch to.
    @discardableResult
    public mutating func apply(_ event: CoreEvent) -> String? {
        switch event.kind {
        case .feedbackTick, .contextPressure, .sessionHandoff:
            guard let id = event.runID, !id.isEmpty else { return nil }
            if runID != id {
                self = Self(runID: id, currentSessionID: event.sessionID, openSessionID: openSessionID)
            } else if currentSessionID == nil {
                currentSessionID = event.sessionID
            }
        default:
            return nil
        }
        switch event.kind {
        case .feedbackTick(let iteration, let verdict, let status):
            self.iteration = iteration
            self.verdict = verdict
            self.status = status
            return nil
        case .contextPressure(let utilization, let threshold, let estimated, let limit):
            self.utilization = utilization
            self.threshold = threshold
            self.estimatedTokens = estimated
            self.contextLimit = limit
            return nil
        case .sessionHandoff(let from, let to, let generation, let reason, let tainted):
            if !handoffs.contains(where: { $0.generation == generation && $0.toSession == to }) {
                handoffs.append(HandoffLink(generation: generation, fromSession: from, toSession: to, reason: reason, tainted: tainted))
                handoffs.sort { $0.generation < $1.generation }
            }
            currentSessionID = to
            lastReason = reason
            expanded = false
            return Self.shouldFollow(openSession: openSessionID, from: from) ? to : nil
        default:
            return nil
        }
    }
}

public enum OrganismCommand: Equatable, Sendable {
    case pause(String)
    case resume(String)
}
