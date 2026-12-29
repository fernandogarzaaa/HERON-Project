import Foundation

/// Read-only phone routes for the Evolution and Memory timeline. Mutations stay on the Mac.
enum PhoneEvolutionRead: String, CaseIterable, Sendable {
    case evolutionTimeline = "/evolution/timeline"
    case memoryTimeline = "/memory/timeline"
    case proposals = "/evolution/proposals"
    case revisions = "/evolution/revisions"
    case scorecards = "/evolution/scorecards"

    var method: String { "GET" }
}

public struct EvolutionTimelineItem: Decodable, Identifiable, Equatable, Sendable {
    public var id: String
    public var kind: String
    public var at: Int64
    public var title: String
    public var status: String
    public var tainted: Bool
    public var validUntil: Int64?

    public var isMemory: Bool { kind == "memory" || kind == "memory_proposal" }
    public var isEvolution: Bool { kind == "evolution_signal" || kind == "evolution_candidate" || kind == "skill_proposal" }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? ""
        kind = try c.decodeIfPresent(String.self, forKey: .kind) ?? ""
        at = try c.decodeIfPresent(Int64.self, forKey: .at) ?? 0
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        status = try c.decodeIfPresent(String.self, forKey: .status) ?? ""
        tainted = try c.decodeIfPresent(Bool.self, forKey: .tainted) ?? false
        validUntil = try c.decodeIfPresent(Int64.self, forKey: .validUntil)
    }

    private enum CodingKeys: String, CodingKey { case id, kind, at, title, status, tainted, validUntil }
}

public struct MemoryProposalMember: Decodable, Identifiable, Equatable, Sendable {
    public var id: Int64
    public var content: String
    public var source: String
    public var confirmed: Bool
    public var outside: Bool

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(Int64.self, forKey: .id) ?? 0
        content = try c.decodeIfPresent(String.self, forKey: .content) ?? ""
        source = try c.decodeIfPresent(String.self, forKey: .source) ?? ""
        confirmed = try c.decodeIfPresent(Bool.self, forKey: .confirmed) ?? false
        outside = try c.decodeIfPresent(Bool.self, forKey: .outside) ?? false
    }

    private enum CodingKeys: String, CodingKey { case id, content, source, confirmed, outside }
}

public struct MemoryEvolutionProposal: Decodable, Identifiable, Equatable, Sendable {
    public var id: String
    public var kind: String
    public var status: String
    public var validUntil: Int64?
    public var memoryIds: [Int64]
    public var summary: String
    public var keepId: Int64?
    public var members: [MemoryProposalMember]
    public var originTainted: Bool
    public var outside: Bool
    public var createdAt: Int64
    public var decidedAt: Int64

    public var isPending: Bool { status == "pending" }

    func disposition(of member: MemoryProposalMember) -> String? {
        guard let keepId, members.contains(where: { $0.id == keepId }) else { return nil }
        switch status {
        case "pending": return member.id == keepId ? "Suggested to keep" : "Would retire"
        case "approved": return member.id == keepId ? "Kept" : "Retired"
        default: return nil
        }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? ""
        kind = try c.decodeIfPresent(String.self, forKey: .kind) ?? ""
        status = try c.decodeIfPresent(String.self, forKey: .status) ?? ""
        validUntil = try c.decodeIfPresent(Int64.self, forKey: .validUntil)
        memoryIds = try c.decodeIfPresent([Int64].self, forKey: .memoryIds) ?? []
        summary = try c.decodeIfPresent(String.self, forKey: .summary) ?? ""
        originTainted = try c.decodeIfPresent(Bool.self, forKey: .originTainted) ?? false
        outside = try c.decodeIfPresent(Bool.self, forKey: .outside) ?? false
        createdAt = try c.decodeIfPresent(Int64.self, forKey: .createdAt) ?? 0
        decidedAt = try c.decodeIfPresent(Int64.self, forKey: .decidedAt) ?? 0
        let detail = try c.decodeIfPresent(Detail.self, forKey: .detail)
        keepId = detail?.keepId
        members = detail?.members ?? []
    }

    private enum CodingKeys: String, CodingKey {
        case id, kind, status, memoryIds, summary, detail, originTainted, outside, createdAt, decidedAt, validUntil
    }

    private struct Detail: Decodable {
        var keepId: Int64?
        var members: [MemoryProposalMember]?
    }
}

public struct SkillEvolutionProposal: Decodable, Identifiable, Equatable, Sendable {
    public var id: String
    public var kind: String
    public var status: String
    public var name: String
    public var title: String
    public var body: String
    public var diff: String
    public var originTainted: Bool
    public var createdAt: Int64
    public var decidedAt: Int64

    public var isPending: Bool { status == "pending" }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? ""
        kind = try c.decodeIfPresent(String.self, forKey: .kind) ?? ""
        status = try c.decodeIfPresent(String.self, forKey: .status) ?? ""
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        body = try c.decodeIfPresent(String.self, forKey: .body) ?? ""
        diff = try c.decodeIfPresent(String.self, forKey: .diff) ?? ""
        originTainted = try c.decodeIfPresent(Bool.self, forKey: .originTainted) ?? false
        createdAt = try c.decodeIfPresent(Int64.self, forKey: .createdAt) ?? 0
        decidedAt = try c.decodeIfPresent(Int64.self, forKey: .decidedAt) ?? 0
    }

    private enum CodingKeys: String, CodingKey {
        case id, kind, status, name, title, body, diff, originTainted, createdAt, decidedAt
    }
}

public struct EvolutionProposalList: Decodable, Equatable, Sendable {
    public var memory: [MemoryEvolutionProposal]
    public var skills: [SkillEvolutionProposal]

    public init(memory: [MemoryEvolutionProposal] = [], skills: [SkillEvolutionProposal] = []) {
        self.memory = memory
        self.skills = skills
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        memory = try c.decodeIfPresent([MemoryEvolutionProposal].self, forKey: .memory) ?? []
        skills = try c.decodeIfPresent([SkillEvolutionProposal].self, forKey: .skills) ?? []
    }

    private enum CodingKeys: String, CodingKey { case memory, skills }
}

public struct SkillEvolutionRevision: Decodable, Identifiable, Equatable, Sendable {
    public var id: String
    public var proposalId: String
    public var name: String
    public var diff: String
    public var appliedAt: Int64
    public var rolledBackAt: Int64

    public var isRolledBack: Bool { rolledBackAt != 0 }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? ""
        proposalId = try c.decodeIfPresent(String.self, forKey: .proposalId) ?? ""
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        diff = try c.decodeIfPresent(String.self, forKey: .diff) ?? ""
        appliedAt = try c.decodeIfPresent(Int64.self, forKey: .appliedAt) ?? 0
        rolledBackAt = try c.decodeIfPresent(Int64.self, forKey: .rolledBackAt) ?? 0
    }

    private enum CodingKeys: String, CodingKey { case id, proposalId, name, diff, appliedAt, rolledBackAt }
}

public struct SkillEvolutionScorecard: Decodable, Identifiable, Equatable, Sendable {
    public var name: String
    public var uses: Int64
    public var successes: Int64
    public var failures: Int64
    public var doneCheckPass: Int64
    public var doneCheckFail: Int64
    public var undoCount: Int64
    public var updatedAt: Int64
    public var doneCheckPassRate: Double

    public var id: String { name }

    var checkSummary: String {
        guard doneCheckPass > 0 || doneCheckFail > 0 else { return "No checks yet." }
        return String(format: "Done-check pass rate %.0f%%", doneCheckPassRate * 100)
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        uses = try c.decodeIfPresent(Int64.self, forKey: .uses) ?? 0
        successes = try c.decodeIfPresent(Int64.self, forKey: .successes) ?? 0
        failures = try c.decodeIfPresent(Int64.self, forKey: .failures) ?? 0
        doneCheckPass = try c.decodeIfPresent(Int64.self, forKey: .doneCheckPass) ?? 0
        doneCheckFail = try c.decodeIfPresent(Int64.self, forKey: .doneCheckFail) ?? 0
        undoCount = try c.decodeIfPresent(Int64.self, forKey: .undoCount) ?? 0
        updatedAt = try c.decodeIfPresent(Int64.self, forKey: .updatedAt) ?? 0
        let checks = Double(doneCheckPass) + Double(doneCheckFail)
        let rate = checks > 0 ? Double(doneCheckPass) / checks : 0
        doneCheckPassRate = try c.decodeIfPresent(Double.self, forKey: .doneCheckPassRate) ?? rate
    }

    private enum CodingKeys: String, CodingKey {
        case name, uses, successes, failures, doneCheckPass, doneCheckFail, undoCount, updatedAt, doneCheckPassRate
    }
}

enum EvolutionStudioWire {
    static func timeline(_ data: Data) throws -> [EvolutionTimelineItem] {
        try Wire.decode(TimelineEnvelope.self, data).items ?? []
    }

    static func proposals(_ data: Data) throws -> EvolutionProposalList {
        try Wire.decode(EvolutionProposalList.self, data)
    }

    static func revisions(_ data: Data) throws -> [SkillEvolutionRevision] {
        try Wire.decode(RevisionsEnvelope.self, data).revisions ?? []
    }

    static func scorecards(_ data: Data) throws -> [SkillEvolutionScorecard] {
        try Wire.decode(ScorecardsEnvelope.self, data).scorecards ?? []
    }

    private struct TimelineEnvelope: Decodable { var items: [EvolutionTimelineItem]? }
    private struct RevisionsEnvelope: Decodable { var revisions: [SkillEvolutionRevision]? }
    private struct ScorecardsEnvelope: Decodable { var scorecards: [SkillEvolutionScorecard]? }
}
