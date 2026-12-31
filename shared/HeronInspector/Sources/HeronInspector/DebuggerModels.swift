import Foundation

/// Arbitrary JSON from a debugger step's redacted `input` or `output`. Nested keys stay as the core sent them.
public enum DebuggerJSON: Equatable, Sendable {
    case null
    case bool(Bool)
    /// Whole numbers as they came: a Double doesn't hold every one of them.
    case integer(Int64), unsigned(UInt64)
    case number(Double)
    case string(String)
    case array([DebuggerJSON])
    case object([String: DebuggerJSON])

    public var pretty: String {
        switch self {
        case .null: return "null"
        case .bool(let value): return value ? "true" : "false"
        case .integer(let value): return String(value)
        case .unsigned(let value): return String(value)
        case .number(let value):
            if value.rounded() == value, let exact = Int64(exactly: value) { return String(exact) }
            return String(value)
        case .string(let value):
            if let data = try? JSONEncoder().encode(value), let text = String(data: data, encoding: .utf8) { return text }
            return "\"\(value)\""
        case .array(let items):
            if items.isEmpty { return "[]" }
            return "[\n" + items.map { indent($0.pretty) }.joined(separator: ",\n") + "\n]"
        case .object(let fields):
            if fields.isEmpty { return "{}" }
            let lines = fields.keys.sorted().map { key in
                "  \(DebuggerJSON.string(key).pretty): \(indentValue(fields[key]!.pretty))"
            }
            return "{\n" + lines.joined(separator: ",\n") + "\n}"
        }
    }

    private func indent(_ text: String) -> String {
        text.split(separator: "\n", omittingEmptySubsequences: false).map { "  \($0)" }.joined(separator: "\n")
    }

    private func indentValue(_ text: String) -> String {
        let parts = text.split(separator: "\n", omittingEmptySubsequences: false)
        guard parts.count > 1 else { return text }
        return parts.enumerated().map { index, line in index == 0 ? String(line) : "  \(line)" }.joined(separator: "\n")
    }
}

extension DebuggerJSON: Codable {
    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() { self = .null }
        else if let value = try? container.decode(Bool.self) { self = .bool(value) }
        else if let value = try? container.decode(Int64.self) { self = .integer(value) }
        else if let value = try? container.decode(UInt64.self) { self = .unsigned(value) }
        else if let value = try? container.decode(Double.self) { self = .number(value) }
        else if let value = try? container.decode(String.self) { self = .string(value) }
        else if let value = try? container.decode([DebuggerJSON].self) { self = .array(value) }
        else { self = .object(try container.decode([String: DebuggerJSON].self)) }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case .bool(let value): try container.encode(value)
        case .integer(let value): try container.encode(value)
        case .unsigned(let value): try container.encode(value)
        case .number(let value): try container.encode(value)
        case .string(let value): try container.encode(value)
        case .array(let value): try container.encode(value)
        case .object(let value): try container.encode(value)
        }
    }
}

/// Token counts as the debugger and OTel export show them (`UsageView` in `src/trace/mod.rs`).
public struct DebuggerUsage: Codable, Equatable, Sendable {
    public var promptTokens: UInt64
    public var completionTokens: UInt64
    public var cacheReadTokens: UInt64
    public var cacheCreationTokens: UInt64

    enum CodingKeys: String, CodingKey {
        case promptTokens = "prompt_tokens"
        case completionTokens = "completion_tokens"
        case cacheReadTokens = "cache_read_tokens"
        case cacheCreationTokens = "cache_creation_tokens"
    }
}

/// One row of `GET /api/debug/runs` (`RunTrace::summary`).
public struct DebuggerRunSummary: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var sessionId: String
    public var title: String
    public var status: String
    public var startedMs: Int64
    public var endedMs: Int64?
    public var inputTokens: UInt64
    public var outputTokens: UInt64
    public var spanCount: Int
    public var stepCount: Int
    public var otelTraceId: String
    public var verification: String?

    enum CodingKeys: String, CodingKey {
        case id
        case sessionId = "session_id"
        case title
        case status, verification
        case startedMs = "started_ms"
        case endedMs = "ended_ms"
        case inputTokens = "input_tokens"
        case outputTokens = "output_tokens"
        case spanCount = "span_count"
        case stepCount = "step_count"
        case otelTraceId = "otel_trace_id"
    }

    public var latencyMs: Int64? {
        guard let endedMs else { return nil }
        return endedMs - startedMs
    }
}

/// One OpenTelemetry-aligned span (`Span` in `src/trace/mod.rs`).
public struct DebuggerSpan: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var otelSpanId: String
    public var parentId: String?
    public var parentOtelSpanId: String?
    public var name: String
    public var kind: String
    public var operation: String
    public var status: String
    public var startedMs: Int64
    public var endedMs: Int64?
    public var model: String?
    public var provider: String?
    public var tool: String?
    public var usage: DebuggerUsage?
    public var decision: String?
    public var tainted: Bool
    public var preview: String?
    public var error: String?
    public var latencyMs: Int64?

    enum CodingKeys: String, CodingKey {
        case id
        case otelSpanId = "otel_span_id"
        case parentId = "parent_id"
        case parentOtelSpanId = "parent_otel_span_id"
        case name, kind, operation, status
        case startedMs = "started_ms"
        case endedMs = "ended_ms"
        case model, provider, tool, usage, decision, tainted, preview, error
        case latencyMs = "latency_ms"
    }
}

/// One debugger step (`Step` in `src/trace/mod.rs`).
public struct DebuggerStep: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var seq: UInt64
    public var kind: String
    public var name: String
    public var startedMs: Int64
    public var endedMs: Int64?
    public var latencyMs: Int64?
    public var status: String
    public var tainted: Bool
    public var decision: String?
    public var model: String?
    public var provider: String?
    public var usage: DebuggerUsage?
    public var input: DebuggerJSON?
    public var output: DebuggerJSON?
    public var spanId: String?
    public var error: String?
    public var actions: DebuggerActions?

    enum CodingKeys: String, CodingKey {
        case id, seq, kind, name
        case startedMs = "started_ms"
        case endedMs = "ended_ms"
        case latencyMs = "latency_ms"
        case status, tainted, decision, model, provider, usage, input, output
        case spanId = "span_id"
        case error, actions
    }
}

public struct DebuggerActions: Codable, Equatable, Sendable {
    public let replies: Int
    public let attempted: [String]
    public let answered: Bool
}

/// Full run record from `GET /api/debug/runs/{id}` (`RunTrace`).
public struct DebuggerRunTrace: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var otelTraceId: String
    public var sessionId: String
    public var title: String
    public var status: String
    public var startedMs: Int64
    public var endedMs: Int64?
    public var inputTokens: UInt64
    public var outputTokens: UInt64
    public var spanCount: Int
    public var stepCount: Int
    public var verification: String?
    public var spans: [DebuggerSpan]
    public var steps: [DebuggerStep]
    public var modelAttempts: [DebuggerModelAttempt]?
    public var approvalSessionId: String?

    enum CodingKeys: String, CodingKey {
        case modelAttempts = "model_attempts"
        case approvalSessionId = "approval_session_id"
        case id
        case otelTraceId = "otel_trace_id"
        case sessionId = "session_id"
        case title, status
        case startedMs = "started_ms"
        case endedMs = "ended_ms"
        case inputTokens = "input_tokens"
        case outputTokens = "output_tokens"
        case spanCount = "span_count"
        case stepCount = "step_count"
        case verification, spans, steps
    }

    public var summary: DebuggerRunSummary {
        DebuggerRunSummary(id: id, sessionId: sessionId, title: title, status: status, startedMs: startedMs,
                           endedMs: endedMs, inputTokens: inputTokens, outputTokens: outputTokens,
                           spanCount: spanCount, stepCount: stepCount, otelTraceId: otelTraceId,
                           verification: verification)
    }
}

/// `GET /api/debug/runs/{id}/spans`.
public struct DebuggerSpanTreePayload: Codable, Equatable, Sendable {
    public var id: String
    public var otelTraceId: String
    public var status: String
    public var spans: [DebuggerSpan]

    enum CodingKeys: String, CodingKey {
        case id
        case otelTraceId = "otel_trace_id"
        case status, spans
    }
}

/// `GET /api/debug/runs/{id}/steps`.
public struct DebuggerStepListPayload: Codable, Equatable, Sendable {
    public var id: String
    public var steps: [DebuggerStep]
}

/// Replayable snapshot from `GET /api/debug/runs/{id}/snapshot`. No title, otel id, or counts.
public struct DebuggerSnapshot: Codable, Equatable, Sendable {
    public var schema: Int
    public var id: String
    public var sessionId: String
    public var status: String
    public var startedMs: Int64
    public var endedMs: Int64?
    public var inputTokens: UInt64
    public var outputTokens: UInt64
    public var steps: [DebuggerStep]
    public var spans: [DebuggerSpan]
    public var verification: String?

    enum CodingKeys: String, CodingKey {
        case schema, id, verification
        case sessionId = "session_id"
        case status
        case startedMs = "started_ms"
        case endedMs = "ended_ms"
        case inputTokens = "input_tokens"
        case outputTokens = "output_tokens"
        case steps, spans
    }
}

/// One walked step from `GET /api/debug/runs/{id}/replay`.
public struct DebuggerReplayStep: Codable, Equatable, Sendable, Identifiable {
    public var seq: UInt64
    public var kind: String
    public var name: String
    public var status: String
    public var latencyMs: Int64?
    public var tainted: Bool
    public var decision: String?

    public var id: String { "\(seq):\(kind):\(name)" }

    enum CodingKeys: String, CodingKey {
        case seq, kind, name, status
        case latencyMs = "latency_ms"
        case tainted, decision
    }
}

/// `GET /api/debug/runs/{id}/replay`.
public struct DebuggerReplay: Codable, Equatable, Sendable {
    public var id: String
    public var steps: [DebuggerReplayStep]
    public var replayed: Bool
}

/// One row of `GET /api/evals` (`EvalRun::summary`). `started`/`ended` are unix seconds.
public struct DebuggerEvalSummary: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var started: Int64
    public var ended: Int64
    public var passed: Int
    public var failed: Int
    public var errors: Int
    public var items: Int

    public func comparisonLabel(in evals: [Self]) -> String {
        guard !name.isEmpty else { return id }
        var width = 8
        while width < id.count && evals.contains(where: { $0.id != id && $0.id.suffix(width) == id.suffix(width) }) {
            width += 1
        }
        return "\(id.suffix(width)) · \(name)"
    }

    public var comparisonAccessibilityLabel: String {
        name.isEmpty ? id : "\(name), \(id)"
    }
}

public struct DebuggerEvalScore: Codable, Equatable, Sendable {
    public var name: String
    public var value: Double
    public var passed: Bool
    public var reason: String
}

public struct DebuggerEvalItemResult: Codable, Equatable, Sendable, Identifiable {
    public var itemId: String
    public var passed: Bool
    public var scores: [DebuggerEvalScore]
    public var latencyMs: UInt64
    public var latencyRecorded: Bool?
    public var error: String?

    public var latencyText: String {
        let recorded = latencyRecorded ?? (latencyMs > 0)
        return recorded ? "\(latencyMs) ms" : "Time unavailable"
    }

    public var id: String { itemId }

    enum CodingKeys: String, CodingKey {
        case itemId = "item_id"
        case passed, scores
        case latencyMs = "latency_ms"
        case latencyRecorded = "latency_recorded"
        case error
    }
}

/// Full eval run from `GET /api/evals/{id}`.
public struct DebuggerEvalRun: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var started: Int64
    public var ended: Int64
    public var passed: Int
    public var failed: Int
    public var errors: Int
    public var results: [DebuggerEvalItemResult]
}

public struct DebuggerEvalItemDelta: Codable, Equatable, Sendable, Identifiable {
    public var itemId: String
    public var baselinePassed: Bool
    public var candidatePassed: Bool

    public var id: String { itemId }

    enum CodingKeys: String, CodingKey {
        case itemId = "item_id"
        case baselinePassed = "baseline_passed"
        case candidatePassed = "candidate_passed"
    }
}

/// `GET /api/evals/{id}/diff?baseline=`.
public struct DebuggerEvalDiff: Codable, Equatable, Sendable {
    public var baselineId: String
    public var candidateId: String
    public var regressions: [DebuggerEvalItemDelta]
    public var improvements: [DebuggerEvalItemDelta]
    public var unchanged: Int
    public var baselineOnly: [String]?
    public var candidateOnly: [String]?
    public var unscored: [String]?

    public var coverageNotes: [String] {
        guard let baselineOnly, let candidateOnly, let unscored else {
            return ["This comparison has no coverage details."]
        }
        var notes = [String]()
        for (label, ids) in [("only in baseline", baselineOnly), ("only in candidate", candidateOnly), ("without both verdicts", unscored)] where !ids.isEmpty {
            let names = ids.prefix(3).joined(separator: ", ")
            notes.append("\(ids.count) \(label) · \(names)\(ids.count > 3 ? "…" : "")")
        }
        return notes
    }

    enum CodingKeys: String, CodingKey {
        case baselineId = "baseline_id"
        case candidateId = "candidate_id"
        case regressions, improvements, unchanged, unscored
        case baselineOnly = "baseline_only"
        case candidateOnly = "candidate_only"
    }
}

public struct DebuggerRunDiff: Codable, Equatable, Sendable {
    public let baseline: DebuggerRunSide
    public let candidate: DebuggerRunSide
}

public struct DebuggerRunSide: Codable, Equatable, Sendable {
    public let id: String
    public let status: String
    public let latencyMs: Int64?
    public let verification: String?
    public let calls: [DebuggerCall]

    enum CodingKeys: String, CodingKey {
        case id, status, verification, calls
        case latencyMs = "latency_ms"
    }
}

public struct DebuggerCall: Codable, Equatable, Sendable, Identifiable {
    public let seq: UInt64
    public let kind: String
    public let name: String
    public let requestedModel: String?
    public let requestedProvider: String?
    public let model: String?
    public let provider: String?
    public let decision: String?
    public let status: String
    public let latencyMs: Int64?
    public let tainted: Bool
    public var id: UInt64 { seq }

    enum CodingKeys: String, CodingKey {
        case seq, kind, name, model, provider, decision, status, tainted
        case requestedModel = "requested_model"
        case requestedProvider = "requested_provider"
        case latencyMs = "latency_ms"
    }
}

public struct DebuggerEvalReplay: Codable, Equatable, Sendable {
    public let id: String
    public let replayed: Bool
    public let results: [DebuggerEvalItemResult]
}

public struct DebuggerCalibration: Codable, Equatable, Sendable {
    public struct Confusion: Codable, Equatable, Sendable {
        public let tp, tn, fp, fn: Int
    }

    public struct Disagreement: Codable, Equatable, Sendable {
        public let itemId: String
        public let human: Bool
        public let judge: Bool

        enum CodingKeys: String, CodingKey {
            case itemId = "item_id"
            case human, judge
        }
    }

    public let n: Int
    public let agreement: Double
    public let precision: Double?
    public let recall: Double?
    public let truePositiveRate: Double?
    public let trueNegativeRate: Double?
    public let kappa: Double?
    public let confusion: Confusion
    public let disagreements: [Disagreement]
    public let advice: [String]

    enum CodingKeys: String, CodingKey {
        case n, agreement, precision, recall, kappa, confusion, disagreements, advice
        case truePositiveRate = "true_positive_rate"
        case trueNegativeRate = "true_negative_rate"
    }
}

/// Nested span row for the waterfall. Depth 0 is a root (`parent_id` missing or unknown).
public struct DebuggerSpanNode: Equatable, Sendable, Identifiable {
    public var span: DebuggerSpan
    public var depth: Int
    public var id: String { span.id }
}

public enum DebuggerSpanTree {
    /// Parents before children. Siblings sort by `started_ms`, then `id`. A span whose parent is missing is a root.
    public static func flatten(_ spans: [DebuggerSpan]) -> [DebuggerSpanNode] {
        let ids = Set(spans.map(\.id))
        var children: [String: [DebuggerSpan]] = [:]
        var roots: [DebuggerSpan] = []
        for span in spans {
            if let parent = span.parentId, ids.contains(parent) {
                children[parent, default: []].append(span)
            } else {
                roots.append(span)
            }
        }
        func ordered(_ items: [DebuggerSpan]) -> [DebuggerSpan] {
            items.sorted { left, right in
                if left.startedMs != right.startedMs { return left.startedMs < right.startedMs }
                return left.id < right.id
            }
        }
        var nodes: [DebuggerSpanNode] = []
        func walk(_ span: DebuggerSpan, depth: Int) {
            nodes.append(DebuggerSpanNode(span: span, depth: depth))
            for child in ordered(children[span.id] ?? []) {
                walk(child, depth: depth + 1)
            }
        }
        for root in ordered(roots) {
            walk(root, depth: 0)
        }
        return nodes
    }

    /// Width of the latency bar, 0...1, against the longest span in the tree.
    public static func latencyFraction(_ span: DebuggerSpan, among spans: [DebuggerSpan]) -> Double {
        let peak = spans.compactMap(\.latencyMs).max() ?? 0
        guard peak > 0, let latency = span.latencyMs, latency > 0 else { return 0 }
        return min(1, Double(latency) / Double(peak))
    }
}

public enum DebuggerBadge {
    public static func taintLabel(tainted: Bool) -> String? { tainted ? "Tainted" : nil }

    public static func decisionLabel(_ decision: String?) -> String? {
        guard let decision else { return nil }
        let trimmed = decision.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

/// Paths contain encoded segments. Each transport encodes the query values once.
public enum DebuggerRequest: Sendable, Equatable {
    case listRuns
    case run(String)
    case spans(String)
    case steps(String)
    case step(runId: String, stepId: String)
    case snapshot(String)
    case replay(String)
    case runDiff(id: String, baseline: String)
    case otlp(String)
    case listEvals
    case sharedTrial
    case eval(String)
    case evalDiff(id: String, baseline: String)
    case evalReplay(String)
    case calibrate(Data)

    public var body: Data? {
        if case .calibrate(let labels) = self { return labels }
        return nil
    }

    public var wire: (method: String, path: String, query: [URLQueryItem]) {
        switch self {
        case .listRuns: return ("GET", "/debug/runs", [])
        case .run(let id): return ("GET", "/debug/runs/\(segment(id))", [])
        case .spans(let id): return ("GET", "/debug/runs/\(segment(id))/spans", [])
        case .steps(let id): return ("GET", "/debug/runs/\(segment(id))/steps", [])
        case .step(let runId, let stepId):
            return ("GET", "/debug/runs/\(segment(runId))/steps/\(segment(stepId))", [])
        case .snapshot(let id): return ("GET", "/debug/runs/\(segment(id))/snapshot", [])
        case .replay(let id): return ("GET", "/debug/runs/\(segment(id))/replay", [])
        case .runDiff(let id, let baseline):
            return ("GET", "/debug/runs/\(segment(id))/diff", [URLQueryItem(name: "baseline", value: baseline)])
        case .otlp(let id): return ("GET", "/traces/\(segment(id))/otlp", [])
        case .sharedTrial: return ("GET", "/evals/model-trial/latest", [])
        case .listEvals: return ("GET", "/evals", [])
        case .eval(let id): return ("GET", "/evals/\(segment(id))", [])
        case .evalReplay(let id): return ("GET", "/evals/\(segment(id))/replay", [])
        case .calibrate: return ("POST", "/evals/calibrate", [])
        case .evalDiff(let id, let baseline):
            return ("GET", "/evals/\(segment(id))/diff", [URLQueryItem(name: "baseline", value: baseline)])
        }
    }

    private func segment(_ value: String) -> String {
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~:")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
    }
}

public enum DebuggerWire {
    public static func decoder() -> JSONDecoder { JSONDecoder() }

    public static func runs(_ data: Data) throws -> [DebuggerRunSummary] {
        try decoder().decode(RunList.self, from: data).runs
    }

    public static func run(_ data: Data) throws -> DebuggerRunTrace {
        try decoder().decode(DebuggerRunTrace.self, from: data)
    }

    public static func spans(_ data: Data) throws -> DebuggerSpanTreePayload {
        try decoder().decode(DebuggerSpanTreePayload.self, from: data)
    }

    public static func steps(_ data: Data) throws -> DebuggerStepListPayload {
        try decoder().decode(DebuggerStepListPayload.self, from: data)
    }

    public static func step(_ data: Data) throws -> DebuggerStep {
        try decoder().decode(DebuggerStep.self, from: data)
    }

    public static func snapshot(_ data: Data) throws -> DebuggerSnapshot {
        try decoder().decode(DebuggerSnapshot.self, from: data)
    }

    public static func replay(_ data: Data) throws -> DebuggerReplay {
        try decoder().decode(DebuggerReplay.self, from: data)
    }

    public static func evals(_ data: Data) throws -> [DebuggerEvalSummary] {
        try decoder().decode(EvalList.self, from: data).evals
    }

    public static func eval(_ data: Data) throws -> DebuggerEvalRun {
        try decoder().decode(DebuggerEvalRun.self, from: data)
    }

    public static func evalDiff(_ data: Data) throws -> DebuggerEvalDiff {
        try decoder().decode(DebuggerEvalDiff.self, from: data)
    }

    public static func runDiff(_ data: Data) throws -> DebuggerRunDiff {
        try decoder().decode(DebuggerRunDiff.self, from: data)
    }

    public static func evalReplay(_ data: Data) throws -> DebuggerEvalReplay {
        try decoder().decode(DebuggerEvalReplay.self, from: data)
    }

    public static func calibration(_ data: Data) throws -> DebuggerCalibration {
        try decoder().decode(DebuggerCalibration.self, from: data)
    }

    public static func prettyJSON(_ data: Data) throws -> String {
        let object = try JSONSerialization.jsonObject(with: data)
        let pretty = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])
        guard let text = String(data: pretty, encoding: .utf8) else {
            throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "OTLP or snapshot JSON was not UTF-8"))
        }
        return text
    }

    private struct RunList: Decodable { var runs: [DebuggerRunSummary] }
    private struct EvalList: Decodable { var evals: [DebuggerEvalSummary] }
}
