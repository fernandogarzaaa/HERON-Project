import Foundation
import HeronInspector

public struct JobModelReview: Decodable, Equatable, Sendable {
    public struct Destination: Decodable, Equatable, Sendable {
        public var name: String
        public var model: String?
        public var retention: String
        public var localOnly: Bool
        public var zeroRetention: Bool
        public var change: ModelChange?

        public func allows(_ policy: JobModelPolicy) -> Bool {
            switch policy {
            case .configured: return true
            case .localOnly: return localOnly
            case .zeroRetention: return zeroRetention
            case .unavailable: return false
            }
        }

        public var retentionText: String {
            retention == "offline" ? "No live provider" : "Retention unverified"
        }
    }

    public var policy: JobModelPolicy
    public var inherited: JobModelPolicy
    public var destinations: [Destination]
}

public extension CoreClientProtocol {
    func jobModelReview(schedule: Int?) async throws -> JobModelReview {
        try CoreWire.decode(JobModelReview.self, try await shared(.modelReview(schedule: schedule)))
    }

    func setJobModelPolicy(schedule: Int, expected: JobModelPolicy, policy: JobModelPolicy) async throws {
        guard policy != .unavailable else { throw CoreError.failed("Choose a valid AI privacy setting.") }
        let reply = try await shared(.setModelPolicy(schedule: schedule, expected: expected, policy: policy))
        guard try CoreWire.decode(SavedPolicy.self, reply).policy == policy else {
            throw CoreError.failed("The Mac did not confirm the new setting. Check this job again.")
        }
    }
}

private struct SavedPolicy: Decodable {
    let policy: JobModelPolicy
}
