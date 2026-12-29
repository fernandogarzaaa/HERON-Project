import Foundation

/// One row of `GET /api/evolution/timeline` and `GET /api/memory/timeline`.
/// Both routes return `{ "items": [TimelineItem] }` with the same shape.
public struct EvolutionTimelineItem: Decodable, Identifiable, Sendable, Equatable {
    public var id: String
    public var kind: String
    public var at: Int64
    public var title: String
    public var status: String
    public var tainted: Bool
    public var validUntil: Int64?

    public init(id: String = "", kind: String = "", at: Int64 = 0, title: String = "", status: String = "", tainted: Bool = false) {
        self.id = id
        self.kind = kind
        self.at = at
        self.title = title
        self.status = status
        self.tainted = tainted
    }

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

    private enum CodingKeys: String, CodingKey {
        case id, kind, at, title, status, tainted, validUntil
    }

    public var isMemory: Bool { kind == "memory" || kind == "memory_proposal" }
    public var isEvolution: Bool { kind == "evolution_signal" || kind == "evolution_candidate" || kind == "skill_proposal" }
}

/// One memory named in a consolidation proposal's `detail.members`.
public struct MemoryProposalMember: Decodable, Identifiable, Sendable, Equatable {
    public var id: Int64
    public var content: String
    public var source: String
    public var confirmed: Bool?
    public var outside: Bool

    public init(id: Int64 = 0, content: String = "", source: String = "", confirmed: Bool? = nil, outside: Bool = false) {
        self.id = id
        self.content = content
        self.source = source
        self.confirmed = confirmed
        self.outside = outside
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(Int64.self, forKey: .id) ?? 0
        content = try c.decodeIfPresent(String.self, forKey: .content) ?? ""
        source = try c.decodeIfPresent(String.self, forKey: .source) ?? ""
        confirmed = try c.decodeIfPresent(Bool.self, forKey: .confirmed)
        outside = try c.decodeIfPresent(Bool.self, forKey: .outside) ?? false
    }

    public var visibleContent: String? {
        let visible = content.unicodeScalars.contains {
            !$0.properties.isDefaultIgnorableCodePoint && !$0.properties.isWhitespace && !CharacterSet.controlCharacters.contains($0)
        }
        return visible ? content : nil
    }

    private enum CodingKeys: String, CodingKey { case id, content, source, confirmed, outside }
}

/// A consolidation proposal from `GET /api/evolution/proposals` → `memory`.
public struct MemoryEvolutionProposal: Decodable, Identifiable, Sendable, Equatable {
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
    public var needsKeepChoice: Bool { members.count > 1 || kind == "contradiction" }

    public func canKeep(_ id: Int64?) -> Bool {
        guard isPending, let id, memoryIds.count > 1, memoryIds.count == members.count else { return false }
        let ids = Set(memoryIds)
        return ids.count == memoryIds.count && ids.contains(id) && ids == Set(members.map(\.id))
            && members.allSatisfy { $0.id > 0 && $0.confirmed == false && $0.visibleContent != nil }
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

/// A skill or preference proposal from `GET /api/evolution/proposals` → `skills`.
public struct SkillEvolutionProposal: Decodable, Identifiable, Sendable, Equatable {
    public var id: String
    public var kind: String
    public var status: String
    public var name: String
    public var title: String
    public var body: String
    public var diff: String
    public var previousBody: String
    public var signalIds: [String]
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
        previousBody = try c.decodeIfPresent(String.self, forKey: .previousBody) ?? ""
        signalIds = try c.decodeIfPresent([String].self, forKey: .signalIds) ?? []
        originTainted = try c.decodeIfPresent(Bool.self, forKey: .originTainted) ?? false
        createdAt = try c.decodeIfPresent(Int64.self, forKey: .createdAt) ?? 0
        decidedAt = try c.decodeIfPresent(Int64.self, forKey: .decidedAt) ?? 0
    }

    private enum CodingKeys: String, CodingKey {
        case id, kind, status, name, title, body, diff, previousBody, signalIds, originTainted, createdAt, decidedAt
    }
}

public struct EvolutionProposalList: Decodable, Sendable, Equatable {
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

/// One applied skill from `GET /api/evolution/revisions` → `revisions`.
public struct SkillEvolutionRevision: Decodable, Identifiable, Sendable, Equatable {
    public var id: String
    public var proposalId: String
    public var name: String
    public var previousBody: String
    public var newBody: String
    public var diff: String
    public var appliedAt: Int64
    public var rolledBackAt: Int64

    public var isRolledBack: Bool { rolledBackAt != 0 }

    public init(id: String = "", proposalId: String = "", name: String = "", previousBody: String = "", newBody: String = "", diff: String = "", appliedAt: Int64 = 0, rolledBackAt: Int64 = 0) {
        self.id = id
        self.proposalId = proposalId
        self.name = name
        self.previousBody = previousBody
        self.newBody = newBody
        self.diff = diff
        self.appliedAt = appliedAt
        self.rolledBackAt = rolledBackAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? ""
        proposalId = try c.decodeIfPresent(String.self, forKey: .proposalId) ?? ""
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        previousBody = try c.decodeIfPresent(String.self, forKey: .previousBody) ?? ""
        newBody = try c.decodeIfPresent(String.self, forKey: .newBody) ?? ""
        diff = try c.decodeIfPresent(String.self, forKey: .diff) ?? ""
        appliedAt = try c.decodeIfPresent(Int64.self, forKey: .appliedAt) ?? 0
        rolledBackAt = try c.decodeIfPresent(Int64.self, forKey: .rolledBackAt) ?? 0
    }

    private enum CodingKeys: String, CodingKey {
        case id, proposalId, name, previousBody, newBody, diff, appliedAt, rolledBackAt
    }
}

/// One skill scorecard from `GET /api/evolution/scorecards` → `scorecards`.
/// The list handler adds `done_check_pass_rate`.
public struct SkillEvolutionScorecard: Decodable, Identifiable, Sendable, Equatable {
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

    public var checkSummary: String {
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

/// `POST /api/evolution/idle-pass` → `{ memory_proposals, skill_proposals }`.
public struct IdlePassReport: Decodable, Sendable, Equatable {
    public var memoryProposals: [MemoryEvolutionProposal]
    public var skillProposals: [SkillEvolutionProposal]

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        memoryProposals = try c.decodeIfPresent([MemoryEvolutionProposal].self, forKey: .memoryProposals) ?? []
        skillProposals = try c.decodeIfPresent([SkillEvolutionProposal].self, forKey: .skillProposals) ?? []
    }

    private enum CodingKeys: String, CodingKey { case memoryProposals, skillProposals }
}

/// A named check on a supplied sample. It never runs a tool or proves that a job finished.
public struct EvolutionTextCheck: Sendable, Equatable {
    public let goal: String
    public let sample: String
    public let phrase: String

    public init?(goal: String, sample: String, phrase: String) {
        let name = goal.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !sample.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !phrase.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        self.goal = name
        self.sample = sample
        self.phrase = phrase
    }
}

/// A persistent run from `POST /api/organism/runs` or one entry of `GET /api/organism/runs`.
public struct StudioOrganismRun: Decodable, Identifiable, Sendable, Equatable {
    public var id: String
    public var goal: String
    public var status: String
    public var stopReason: String
    public var hold: String
    public var iteration: Int
    public var createdAt: Int64
    public var updatedAt: Int64
    public var textCheck: EvolutionTextCheck?
    private var observedStepStatus: String?

    public var statusText: String {
        switch status {
        case "active" where hold.hasPrefix("approval:"): return "Step blocked"
        case "active" where hold == "owner_confirmation": return "Waiting for confirmation"
        case "active" where !hold.isEmpty: return "On hold"
        case "completed" where iteration == 0: return "No steps ran"
        case "completed" where textCheck != nil: return observedStepStatus == "done" ? "Phrase found" : "Result unavailable"
        case "budget_exhausted" where textCheck != nil && observedStepStatus == "failed": return "Phrase not found"
        case "budget_exhausted": return "Stopped"
        case "active" where textCheck != nil: return "Check queued"
        case "": return "Status unavailable"
        default: return status.replacingOccurrences(of: "_", with: " ").capitalized
        }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? ""
        goal = try c.decodeIfPresent(String.self, forKey: .goal) ?? ""
        status = try c.decodeIfPresent(String.self, forKey: .status) ?? ""
        stopReason = try c.decodeIfPresent(String.self, forKey: .stopReason) ?? ""
        hold = try c.decodeIfPresent(String.self, forKey: .hold) ?? ""
        iteration = try c.decodeIfPresent(Int.self, forKey: .iteration) ?? 0
        createdAt = try c.decodeIfPresent(Int64.self, forKey: .createdAt) ?? 0
        updatedAt = try c.decodeIfPresent(Int64.self, forKey: .updatedAt) ?? 0
        let steps = try c.decodeIfPresent([Step].self, forKey: .steps)
        let criteria = try c.decodeIfPresent([Criterion].self, forKey: .acceptance)
        if steps?.count == 1, let step = steps?.first, step.tool == "check_text", step.effect == "local_read",
           step.id == "sample", let sample = step.output, criteria?.count == 1, let check = criteria?.first?.check,
           check.kind == "output_contains", check.step == step.id, let phrase = check.text {
            textCheck = EvolutionTextCheck(goal: goal, sample: sample, phrase: phrase)
            // An interrupted attempt can fail before the runtime observes any text.
            if try c.decodeIfPresent(Outputs.self, forKey: .outputs)?.sample == sample {
                observedStepStatus = step.status
            }
        }
    }

    private struct Outputs: Decodable { var sample: String? }

    private struct Step: Decodable {
        var id, tool, effect, output, status: String?
    }

    private struct Criterion: Decodable {
        struct Check: Decodable { var kind, step, text: String? }
        var check: Check?
    }

    private enum CodingKeys: String, CodingKey {
        case id, goal, status, stopReason, hold, iteration, createdAt, updatedAt, steps, acceptance, outputs
    }
}

public enum TimelineStudioFilter: String, CaseIterable, Sendable, Identifiable {
    case all, memory, evolution
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .all: "All"
        case .memory: "Memory"
        case .evolution: "Evolution"
        }
    }
}

/// Decode helpers for the v2 envelopes. Missing keys become empty lists.
public enum SelfEvolutionWire {
    public static func decoder() -> JSONDecoder { EvolutionWire.decoder() }

    public static func timeline(_ data: Data) throws -> [EvolutionTimelineItem] {
        try decoder().decode(TimelineEnvelope.self, from: data).items ?? []
    }

    public static func proposals(_ data: Data) throws -> EvolutionProposalList {
        try decoder().decode(EvolutionProposalList.self, from: data)
    }

    public static func revisions(_ data: Data) throws -> [SkillEvolutionRevision] {
        try decoder().decode(RevisionsEnvelope.self, from: data).revisions ?? []
    }

    public static func scorecards(_ data: Data) throws -> [SkillEvolutionScorecard] {
        try decoder().decode(ScorecardsEnvelope.self, from: data).scorecards ?? []
    }

    public static func idlePass(_ data: Data) throws -> IdlePassReport {
        try decoder().decode(IdlePassReport.self, from: data)
    }

    public static func memoryProposals(_ data: Data) throws -> [MemoryEvolutionProposal] {
        try decoder().decode(MemoryProposalsEnvelope.self, from: data).proposals ?? []
    }

    public static func skillProposals(_ data: Data) throws -> [SkillEvolutionProposal] {
        try decoder().decode(SkillProposalsEnvelope.self, from: data).proposals ?? []
    }

    public static func decidedProposal(_ data: Data) throws -> (kind: String, memory: MemoryEvolutionProposal?, skill: SkillEvolutionProposal?) {
        let envelope = try decoder().decode(DecidedEnvelope.self, from: data)
        return (envelope.kind ?? "", envelope.memory, envelope.skill)
    }

    public static func revision(_ data: Data) throws -> SkillEvolutionRevision {
        try decoder().decode(RevisionEnvelope.self, from: data).revision ?? SkillEvolutionRevision()
    }

    public static func organismRuns(_ data: Data) throws -> [StudioOrganismRun] {
        try decoder().decode(RunsEnvelope.self, from: data).runs ?? []
    }

    public static func organismRun(_ data: Data) throws -> StudioOrganismRun {
        try decoder().decode(StudioOrganismRun.self, from: data)
    }

    private struct TimelineEnvelope: Decodable { var items: [EvolutionTimelineItem]? }
    private struct RevisionsEnvelope: Decodable { var revisions: [SkillEvolutionRevision]? }
    private struct ScorecardsEnvelope: Decodable { var scorecards: [SkillEvolutionScorecard]? }
    private struct MemoryProposalsEnvelope: Decodable { var proposals: [MemoryEvolutionProposal]? }
    private struct SkillProposalsEnvelope: Decodable { var proposals: [SkillEvolutionProposal]? }
    private struct RunsEnvelope: Decodable { var runs: [StudioOrganismRun]? }
    private struct RevisionEnvelope: Decodable { var revision: SkillEvolutionRevision? }

    private struct DecidedEnvelope: Decodable {
        var kind: String?
        var memory: MemoryEvolutionProposal?
        var skill: SkillEvolutionProposal?

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            kind = try c.decodeIfPresent(String.self, forKey: .kind)
            switch kind {
            case "memory":
                memory = try c.decodeIfPresent(MemoryEvolutionProposal.self, forKey: .proposal)
                skill = nil
            case "skill":
                skill = try c.decodeIfPresent(SkillEvolutionProposal.self, forKey: .proposal)
                memory = nil
            default:
                memory = try? c.decodeIfPresent(MemoryEvolutionProposal.self, forKey: .proposal)
                skill = try? c.decodeIfPresent(SkillEvolutionProposal.self, forKey: .proposal)
            }
        }

        private enum CodingKeys: String, CodingKey { case kind, proposal }
    }
}
