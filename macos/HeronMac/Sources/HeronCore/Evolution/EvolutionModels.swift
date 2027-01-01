import Foundation

/// A limitation Heron sensed. `originTainted` means the turn that produced it had outside content.
public struct LimitationSignal: Decodable, Identifiable, Sendable, Equatable {
    public var id: String
    public var kind: String
    public var location: String
    public var summary: String
    public var count: Int
    public var originTainted: Bool
    public var version: String
    public var commit: String
}

/// A page or note the organism read before drafting. Research is always outside content.
public struct ResearchReference: Decodable, Identifiable, Sendable, Equatable {
    public var id: String
    public var title: String
    public var url: String
    public var sourceKind: String
    public var summary: String
    public var researchTainted: Bool
}

/// What the running fence decided. Only owner review and a fenced review can be accepted, and neither applies itself.
public enum FenceBadge: String, Sendable, Equatable {
    case ownerReview = "owner_review"
    case fenced
    case denyTainted = "deny_tainted"
    case denyPolicy = "deny_policy"
    case deny

    public var allowsAccept: Bool { self == .ownerReview || self == .fenced }

    public var title: String {
        switch self {
        case .ownerReview: "Owner review"
        case .fenced: "Fenced"
        case .denyTainted: "Tainted"
        case .denyPolicy: "Policy"
        case .deny: "Refused"
        }
    }
}

public struct EvolutionCandidate: Decodable, Identifiable, Sendable, Equatable {
    public var id: String
    public var title: String
    public var diagnosis: String
    public var proposedPlan: String
    public var diffPatch: String
    public var fenceVerdict: String
    public var status: String
    public var approvalNonce: String
    public var approvalDiffHash: String
    public var approvalExpiresAt: Int
    public var originTainted: Bool
    public var researchTainted: Bool
    public var regressionTestSummary: String
    public var references: [ResearchReference]
    public var rollbackReason: String

    public var fence: FenceBadge { FenceBadge(rawValue: fenceVerdict) ?? .deny }
    public var isReady: Bool { status == "ReadyForReview" && fence.allowsAccept }
}

/// The banner and the sidebar badge for a candidate that finished research and verification.
public struct EvolutionReadyNotice: Equatable, Sendable {
    public var title: String
    public var body: String
    public var identifier: String

    public static func from(candidate: EvolutionCandidate) -> EvolutionReadyNotice? {
        guard candidate.status == "ReadyForReview" else { return nil }
        return EvolutionReadyNotice(
            title: "Evolution ready: \(candidate.title)",
            body: candidate.diagnosis,
            identifier: "heron.evolution.ready.\(candidate.id)")
    }
}

public struct EvolutionAccept: Sendable, Equatable {
    public var approvalId: String
    public var diffHash: String
    public var nonce: String
    public var timestamp: Int
    public init(candidate: EvolutionCandidate, now: Date = Date()) {
        approvalId = candidate.id
        diffHash = candidate.approvalDiffHash
        nonce = candidate.approvalNonce
        timestamp = Int(now.timeIntervalSince1970)
    }
}

public enum EvolutionRequest: Sendable {
    case signals
    case candidates
    case history
    case diagnose
    case accept(EvolutionAccept)
    case reject(String)
    /// `GET /api/evolution/timeline` → `{ "items": [...] }`
    case timeline
    /// `GET /api/memory/timeline` → `{ "items": [...] }`
    case memoryTimeline
    /// `GET /api/evolution/proposals` → `{ "memory": [...], "skills": [...] }`
    case proposals
    /// `POST /api/evolution/proposals/{id}/approve`. `keepId` is `keep_id` for a memory proposal.
    case approveProposal(id: String, keepId: Int64?)
    /// `POST /api/evolution/proposals/{id}/reject`
    case rejectProposal(String)
    /// `GET /api/evolution/revisions` → `{ "revisions": [...] }`
    case revisions
    /// `POST /api/evolution/revisions/{id}/rollback`
    case rollbackRevision(String)
    /// `GET /api/evolution/scorecards` → `{ "scorecards": [...] }`
    case scorecards
    /// `POST /api/evolution/idle-pass`
    case idlePass
    /// `POST /api/evolution/consolidate` → `{ "proposals": [MemoryProposal] }`
    case consolidate
    /// `POST /api/evolution/distill` → `{ "proposals": [SkillProposal] }`
    case distill
    /// `GET /api/organism/runs` → `{ "runs": [...] }`
    case organismRuns
    /// Only a fixed, local check of supplied text can be started in the studio.
    case createOrganismRun(EvolutionTextCheck)
    /// `GET /api/evolution/code` → `OwnCode`
    case ownCode
    /// `POST /api/evolution/code`. What is nil stays as it is, and an empty folder takes it away.
    case setOwnCode(folder: String?, openPullRequest: Bool?)

    public var wire: (method: String, path: String, body: Data?) {
        func segment(_ value: String) -> String {
            value.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
        }
        switch self {
        case .signals: return ("GET", "/evolution/signals", nil)
        case .candidates: return ("GET", "/evolution/candidates", nil)
        case .history: return ("GET", "/evolution/history", nil)
        case .diagnose: return ("POST", "/evolution/diagnose", Data("{}".utf8))
        case .accept(let body):
            let json: [String: Any] = ["approval_id": body.approvalId, "diff_hash": body.diffHash, "surface": "Desktop", "nonce": body.nonce, "timestamp": body.timestamp, "approval_tainted": false]
            return ("POST", "/evolution/candidates/\(segment(body.approvalId))/accept", try? JSONSerialization.data(withJSONObject: json))
        case .reject(let id):
            return ("POST", "/evolution/candidates/\(segment(id))/reject", Data("{}".utf8))
        case .timeline: return ("GET", "/evolution/timeline", nil)
        case .memoryTimeline: return ("GET", "/memory/timeline", nil)
        case .proposals: return ("GET", "/evolution/proposals", nil)
        case .approveProposal(let id, let keepId):
            var json: [String: Any] = [:]
            if let keepId { json["keep_id"] = keepId }
            return ("POST", "/evolution/proposals/\(segment(id))/approve", try? JSONSerialization.data(withJSONObject: json))
        case .rejectProposal(let id):
            return ("POST", "/evolution/proposals/\(segment(id))/reject", Data("{}".utf8))
        case .revisions: return ("GET", "/evolution/revisions", nil)
        case .rollbackRevision(let id):
            return ("POST", "/evolution/revisions/\(segment(id))/rollback", Data("{}".utf8))
        case .scorecards: return ("GET", "/evolution/scorecards", nil)
        case .idlePass: return ("POST", "/evolution/idle-pass", Data("{}".utf8))
        case .consolidate: return ("POST", "/evolution/consolidate", Data("{}".utf8))
        case .distill: return ("POST", "/evolution/distill", Data("{}".utf8))
        case .organismRuns: return ("GET", "/organism/runs", nil)
        case .ownCode: return ("GET", "/evolution/code", nil)
        case .setOwnCode(let folder, let opens):
            var json: [String: Any] = [:]
            if let folder { json["folder"] = folder }
            if let opens { json["open_pull_request"] = opens }
            return ("POST", "/evolution/code", try? JSONSerialization.data(withJSONObject: json))
        case .createOrganismRun(let plan):
            let step: [String: Any] = [
                "id": "sample", "tool": "check_text", "effect": "local_read",
                "summary": "Check supplied text", "output": plan.sample, "max_attempts": 1,
            ]
            let criterion: [String: Any] = [
                "id": "phrase", "description": "Sample contains the expected phrase",
                "check": ["kind": "output_contains", "step": "sample", "text": plan.phrase],
            ]
            let body: [String: Any] = [
                "goal": plan.goal, "tainted": true, "taint_sources": ["sample_text"],
                "steps": [step], "acceptance": [criterion],
            ]
            return ("POST", "/organism/runs", try? JSONSerialization.data(withJSONObject: body))
        }
    }
}

public enum EvolutionWire {
    public static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return decoder
    }

    public static func signals(_ data: Data) throws -> [LimitationSignal] {
        try decoder().decode(List<LimitationSignal>.self, from: data).signals ?? []
    }

    public static func candidates(_ data: Data) throws -> [EvolutionCandidate] {
        try decoder().decode(List<EvolutionCandidate>.self, from: data).candidates ?? []
    }

    public static func history(_ data: Data) throws -> [EvolutionCandidate] {
        try decoder().decode(History.self, from: data).history
    }

    private struct List<T: Decodable>: Decodable {
        var signals: [T]?
        var candidates: [T]?
    }

    private struct History: Decodable { var history: [EvolutionCandidate] }
}
