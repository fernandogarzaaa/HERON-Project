import Foundation

public enum MemoryChange: Equatable, Sendable {
    case validThrough(Date)
    case noEndDate
    case forget

    static func localDay(_ day: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let parts = calendar.dateComponents([.year, .month, .day], from: day)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }
}

public enum MemoryRequest: Sendable {
    case expired
    case impact(Int)
    case change(Int, String, MemoryChange)
    case inspect(String, Int?, String)
    case omit(String, String, Int)
}

public struct MemoryImpact: Decodable, Sendable {
    public struct Reference: Decodable, Identifiable, Sendable {
        public let id: Int
        public let source: String
    }

    public struct Proposal: Decodable, Identifiable, Sendable {
        public let id: String
        public let kind: String
        public let status: String
        public let members: [Int]
    }

    public let id: Int
    public let revision: String
    public let content: String
    public let source: String
    public let confirmed: Bool
    public let expired: Bool
    public let validUntil: Int?
    public let history: [Reference]
    public let independent: [Reference]
    public let proposals: [Proposal]
    public let corrections: [Int]
    public let answerReferences: Int
    public let signalReferences: Int

    public var validThrough: Date? { validUntil.map { CoreWire.date($0).addingTimeInterval(-1) } }
}

public struct AnswerContext: Decodable, Sendable {
    public struct Fact: Decodable, Identifiable, Sendable {
        public let id: Int
        public let snippet: String
        public let validUntil: Int?

        public var expires: Date? { validUntil.map(CoreWire.date) }
    }

    public let supplied: [Fact]
    public let ticket: String?

    public var earliestExpiry: Date? { supplied.compactMap(\.expires).min() }
}

struct SavedMemoryChange: Decodable {
    let confirmed: Bool?
    let id: Int?
    let deleted: Bool?
    let validUntil: Int?
}

private struct AlternateAnswer: Decodable {
    let omitted: Int
    let answer: String
}

public extension CoreClientProtocol {
    func memoryRequest(_ request: MemoryRequest) async throws -> Data {
        throw CoreError.failed("This version of the core doesn’t support memory controls.")
    }

    func expiredMemories() async throws -> [Memory] {
        try CoreWire.memories(try await memoryRequest(.expired))
    }

    func impact(of memory: Memory) async throws -> MemoryImpact {
        let impact = try CoreWire.decode(MemoryImpact.self, try await memoryRequest(.impact(memory.id)))
        guard impact.id == memory.id, impact.content == memory.content, impact.confirmed == memory.confirmed,
              impact.source == memory.source, impact.validUntil.map(CoreWire.date) == memory.validUntil,
              impact.expired == memory.hasExpired, !impact.revision.isEmpty else {
            throw CoreError.failed("The memory changed. Refresh the list and open it again.")
        }
        return impact
    }

    func apply(_ change: MemoryChange, to memory: MemoryImpact) async throws {
        let result = try CoreWire.decode(SavedMemoryChange.self, try await memoryRequest(.change(memory.id, memory.revision, change)))
        let accepted: Bool
        switch change {
        case .forget:
            accepted = result.deleted == true
        case .validThrough:
            accepted = result.id == memory.id && result.validUntil != nil
        case .noEndDate:
            accepted = result.id == memory.id && result.validUntil == nil
        }
        guard accepted else { throw CoreError.failed("Couldn’t verify this change. Reload the memory.") }
    }

    func answerContext(session: String, position: Int?, answer: String) async throws -> AnswerContext {
        try CoreWire.decode(AnswerContext.self, try await memoryRequest(.inspect(session, position, answer)))
    }

    func alternateAnswer(session: String, context: AnswerContext, omitting id: Int) async throws -> String {
        guard let ticket = context.ticket, !ticket.isEmpty, context.supplied.contains(where: { $0.id == id }),
              context.earliestExpiry.map({ $0 > Date() }) ?? true else {
            throw CoreError.failed("Refresh the memory list before asking again.")
        }
        let reply = try CoreWire.decode(AlternateAnswer.self, try await memoryRequest(.omit(session, ticket, id)))
        guard reply.omitted == id, !reply.answer.isEmpty else {
            throw CoreError.failed("Couldn’t verify this answer. The original is still in your chat.")
        }
        return reply.answer
    }
}
