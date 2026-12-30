import Foundation

public enum HabitAnswer: String, Sendable {
    case confirm, dismiss
}

public struct HabitProposal: Decodable, Identifiable, Equatable, Sendable {
    public let id: String
    public let title: String
    public let prompt: String
    public let count: Int
    private let status: String
    private let scheduleId: Int?

    static func open(_ data: Data) throws -> [Self] {
        struct List: Decodable { let open: [HabitProposal] }
        let rows = try CoreWire.decode(List.self, data).open
        guard Set(rows.map(\.id)).count == rows.count, rows.allSatisfy({
            $0.status == "proposed" && $0.scheduleId == nil && !$0.prompt.isEmpty &&
                !$0.id.isEmpty && $0.id != "." && $0.id != ".."
        }) else { throw CoreError.failed("Check the latest schedule suggestions.") }
        return rows
    }

    func receipt(_ data: Data, for answer: HabitAnswer) throws -> Int? {
        let reply = try CoreWire.decode(Self.self, data)
        if reply.id == id && reply.prompt == prompt {
            switch answer {
            case .confirm:
                if reply.status == "confirmed", let job = reply.scheduleId, job > 0 { return job }
            case .dismiss:
                if reply.status == "dismissed", reply.scheduleId == nil { return nil }
            }
        }
        throw CoreError.failed("Couldn’t verify the answer to this schedule suggestion.")
    }
}
