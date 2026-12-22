import Foundation

/// A ready-made identity an agent can start from. The owner changes any of it before saving.
public struct AgentStarter: Sendable, Equatable, Decodable, Identifiable {
    public var id: String
    public var title: String
    public var personality: String
    public var expertise: [String]
    public var instructions: String
}
