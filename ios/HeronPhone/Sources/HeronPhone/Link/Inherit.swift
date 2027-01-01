import Foundation

/// Sessions other AI tools keep on the paired computer: `/api/inherit`.
public struct InheritedSessions: Sendable, Equatable, Decodable {
    public enum OnLimit: String, Sendable, Decodable { case auto, ask }

    public struct Tool: Sendable, Equatable, Decodable, Identifiable {
        public var id: String
        public var name: String
        public var present: Bool
        public var readable: Bool
        public var partial: Bool?
    }

    public var enabled: Bool
    public var days: Int
    public var onLimit: OnLimit
    public var tools: [Tool]
    public var sessions: [InheritedSession]
}

public struct InheritedSession: Sendable, Equatable, Decodable, Identifiable {
    public struct Stop: Sendable, Equatable, Decodable {
        public var why: String
        public var resetsAt: Int?
        public var detail: String?
    }

    public var key: String
    public var sessionRef: String?
    public var tool: String
    public var title: String
    public var folder: String
    public var branch: String
    public var model: String
    public var stop: Stop
    public var lastActivity: Int

    public var id: String { key }
    public var canContinue: Bool { !["running", "refused"].contains(stop.why) }
}

public struct ContinuedSession: Sendable, Equatable, Decodable {
    public var sessionId: String
    public var account: String
}

public struct InheritSwitch: Sendable, Equatable, Decodable {
    public var enabled: Bool
    public var onLimit: InheritedSessions.OnLimit
}
