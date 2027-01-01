import Foundation

public struct AwarenessStatus: Decodable, Equatable, Sendable {
    public let enabled: Bool
    public let settingsRevision: String?
    public let evidence: Evidence?

    public struct Evidence: Decodable, Equatable, Sendable {
        public let asOf: Int
        public let paused: Bool
        public let backgroundOwner: Bool
        public let backgroundEligible: Bool
        public let files: Retained
        public let chats: Retained
        public let scan: Scan
        public let reflectionEnabled: Bool
        public let reflectionAttemptedAt: Int?
        public let pendingMemories: Retained
        public let confirmedMemories: Int

        private enum CodingKeys: String, CodingKey {
            case asOf, paused, backgroundOwner, backgroundEligible, files, chats, scan
            case reflectionEnabled, reflectionAttemptedAt, pendingMemories, confirmedMemories
        }

        public init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            asOf = try fields.decode(Int.self, forKey: .asOf)
            paused = try fields.decode(Bool.self, forKey: .paused)
            backgroundOwner = try fields.decode(Bool.self, forKey: .backgroundOwner)
            backgroundEligible = try fields.decode(Bool.self, forKey: .backgroundEligible)
            files = try fields.decode(Retained.self, forKey: .files)
            chats = try fields.decode(Retained.self, forKey: .chats)
            scan = try fields.decode(Scan.self, forKey: .scan)
            reflectionEnabled = try fields.decode(Bool.self, forKey: .reflectionEnabled)
            reflectionAttemptedAt = try fields.decode(Int?.self, forKey: .reflectionAttemptedAt)
            pendingMemories = try fields.decode(Retained.self, forKey: .pendingMemories)
            confirmedMemories = try fields.decode(Int.self, forKey: .confirmedMemories)
        }
    }

    public struct Retained: Decodable, Equatable, Sendable {
        public let count: Int
        public let lastAt: Int?

        private enum CodingKeys: String, CodingKey { case count, lastAt }

        public init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            count = try fields.decode(Int.self, forKey: .count)
            lastAt = try fields.decode(Int?.self, forKey: .lastAt)
        }
    }

    public struct Scan: Decodable, Equatable, Sendable {
        public enum Result: String, Decodable, Sendable {
            case never, unknown, success, partial, error
        }

        public let result: Result
        public let attemptedAt: Int?
        public let recorded: Int?

        private enum CodingKeys: String, CodingKey { case result, attemptedAt, recorded }

        public init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            result = try fields.decode(Result.self, forKey: .result)
            attemptedAt = try fields.decode(Int?.self, forKey: .attemptedAt)
            recorded = try fields.decode(Int?.self, forKey: .recorded)
        }

        fileprivate var isConsistent: Bool {
            switch result {
            case .never: attemptedAt == nil && recorded == nil
            case .unknown, .error: attemptedAt != nil && recorded == nil
            case .success, .partial: attemptedAt != nil && (recorded ?? -1) >= 0
            }
        }
    }
}

extension CoreWire {
    public static func awarenessStatus(_ data: Data) throws -> AwarenessStatus {
        let status = try decode(AwarenessStatus.self, data)
        guard let e = status.evidence else { return status }
        let retained = [e.files, e.chats, e.pendingMemories]
        let times = retained.map(\.lastAt) + [e.scan.attemptedAt, e.reflectionAttemptedAt]
        guard e.asOf > 0, e.confirmedMemories >= 0,
              e.backgroundEligible == (status.enabled && !e.paused && e.backgroundOwner),
              e.scan.isConsistent,
              retained.allSatisfy({ $0.count >= 0 && ($0.count == 0) == ($0.lastAt == nil) }),
              times.compactMap({ $0 }).allSatisfy({ $0 > 0 && $0 <= e.asOf }) else {
            throw CoreError.failed("The core sent incomplete Awareness activity.")
        }
        return status
    }

    static func verifyAwarenessClear(_ data: Data) throws {
        struct Deleted: Decodable {
            let removed: Int
            let memoriesRemoved: Int
        }
        let result = try decode(Deleted.self, data)
        guard result.removed >= 0, result.memoriesRemoved >= 0 else {
            throw CoreError.failed("The core couldn't verify the deletion.")
        }
    }
}
