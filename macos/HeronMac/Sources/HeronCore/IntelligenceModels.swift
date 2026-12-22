import Foundation

public enum IntelligenceJSON: Codable, Equatable, Sendable {
    case null, bool(Bool), number(Double), string(String), array([IntelligenceJSON]), object([String: IntelligenceJSON])
    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let v = try? c.decode(Bool.self) { self = .bool(v) }
        else if let v = try? c.decode(Double.self) { self = .number(v) }
        else if let v = try? c.decode(String.self) { self = .string(v) }
        else if let v = try? c.decode([IntelligenceJSON].self) { self = .array(v) }
        else { self = .object(try c.decode([String: IntelligenceJSON].self)) }
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let v): try c.encode(v)
        case .number(let v): try c.encode(v)
        case .string(let v): try c.encode(v)
        case .array(let v): try c.encode(v)
        case .object(let v): try c.encode(v)
        }
    }
}

public struct IntelligenceProject: Codable, Equatable, Sendable, Identifiable {
    public var id: Int
    public var name: String
    public var summary: String
    public var archived: Bool
    public var revision: Int
    public var created_at: Int64
    public var updated_at: Int64
}

public struct ProjectContextEntry: Codable, Equatable, Sendable, Identifiable {
    public enum Kind: String, Codable, CaseIterable, Sendable { case decision, constraint, reference, open_question }
    public enum Provenance: String, Codable, Sendable { case owner, external, inference }
    public var id: Int
    public var project_id: Int
    public var kind: Kind
    public var content: String
    public var source_ref: String?
    public var provenance: Provenance
    public var created_at: Int64
}

public enum ExecutionPhase: String, Codable, Sendable {
    case draft, ready, running, waiting_approval, interrupted, verifying, verified, completed, needs_attention, failed, cancelled
    public var title: String {
        switch self {
        case .waiting_approval: "Waiting for approval"
        case .needs_attention: "Needs attention"
        default: rawValue.capitalized
        }
    }
    public var canEdit: Bool { self == .draft }
    public var isActive: Bool { self == .running || self == .verifying }
    /// Phases that change without the owner acting (a step finishes, an approval is answered elsewhere).
    public var isLive: Bool { isActive || self == .waiting_approval }
}

public struct ExecutionCriterion: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var description: String
    public var check: IntelligenceJSON
    public var requiresOwnerConfirmation: Bool {
        guard case .object(let fields) = check else { return false }
        return fields["kind"] == .string("owner_confirmation")
    }
}

public struct IntelligenceExecution: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var task_id: Int
    public var project_id: Int?
    public var schedule_id: Int?
    public var session_id: String
    public var phase: ExecutionPhase
    public var workflow: IntelligenceJSON
    public var inputs: IntelligenceJSON
    public var criteria: [ExecutionCriterion]
    public var definition_hash: String
    public var created_at: Int64
    public var updated_at: Int64
}

public struct ExecutionCheckpoint: Codable, Equatable, Sendable, Identifiable {
    public enum Phase: String, Codable, Sendable { case prepared, running, succeeded, failed, uncertain, waiting }
    public var address: String
    public var step_id: String
    public var phase: Phase
    public var output: String
    public var evidence_ref: String?
    public var updated_at: Int64
    public var id: String { address }
}

public struct ExecutionCheckResult: Codable, Equatable, Sendable, Identifiable {
    public enum Outcome: String, Codable, Sendable {
        case passed, failed, unverified, owner_confirmed
        public var title: String {
            switch self {
            case .owner_confirmed: "Confirmed by you"
            case .passed: "Check passed"
            case .failed: "Check failed"
            case .unverified: "Not verified"
            }
        }
    }
    public var criterion_id: String
    public var outcome: Outcome
    public var observed: String
    public var evidence_ref: String?
    public var checked_at: Int64
    public var id: String { criterion_id }
}

public struct IntelligenceExecutionDetail: Codable, Equatable, Sendable {
    public var execution: IntelligenceExecution
    public var steps: [ExecutionCheckpoint]
    public var checks: [ExecutionCheckResult]
    public var hasUncertainEffects: Bool { steps.contains { $0.phase == .uncertain } }
}

public extension IntelligenceJSON {
    subscript(_ key: String) -> IntelligenceJSON {
        guard case .object(let fields) = self else { return .null }
        return fields[key] ?? .null
    }
    var text: String? { if case .string(let value) = self { return value }; return nil }
    var values: [IntelligenceJSON] { if case .array(let values) = self { return values }; return [] }
    var formatted: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(self) else { return "Unavailable" }
        return String(decoding: data, as: UTF8.self)
    }
}

/// What `POST /api/tasks/{id}/plan` answers to a model proposal: the draft itself, or 202 when the model
/// outlasted the core's wait and the draft will show up in the task's executions later.
public enum PlanProposalOutcome: Equatable, Sendable {
    case draft(IntelligenceExecution)
    case drafting(task: Int, message: String)

    private struct Pending: Decodable { let status: String; let task_id: Int; let message: String? }

    public static func decode(_ data: Data) throws -> PlanProposalOutcome {
        if let pending = try? JSONDecoder().decode(Pending.self, from: data), pending.status == "proposing" {
            return .drafting(task: pending.task_id, message: pending.message ?? "")
        }
        return .draft(try JSONDecoder().decode(IntelligenceExecution.self, from: data))
    }
}
