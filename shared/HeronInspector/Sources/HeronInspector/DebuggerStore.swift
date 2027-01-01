import Foundation
import CoreFoundation
import Observation

public enum DebuggerTab: String, CaseIterable, Identifiable, Sendable {
    case runs, evals
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .runs: "Runs"
        case .evals: "Evals"
        }
    }
}

public enum DebuggerInspectorPane: String, CaseIterable, Identifiable, Sendable {
    case steps, spans, replay
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .steps: "Steps"
        case .spans: "Spans"
        case .replay: "Replay"
        }
    }
}

public enum DebuggerLoadState: Equatable, Sendable {
    case idle, loading, loaded, failed(String)

    public var error: String? {
        if case .failed(let message) = self { return message }
        return nil
    }
}

public enum DebuggerExportKind: String, Sendable {
    case snapshot, otlp, calibration
}

public struct DebuggerExport: Identifiable, Sendable {
    public let id: UUID
    public let kind: DebuggerExportKind
    public let sourceId: String?
    public let text: String
    public let filename: String
}

private struct InspectorError: LocalizedError {
    let message: String
    var errorDescription: String? { message }

    static let mismatch = InspectorError(message: "The response belongs to a different selection. Refresh and try again.")
}

/// A second request for the same ID supersedes the first, even if the transport ignores cancellation.
@MainActor
@Observable
private final class InspectorLoad<Value> {
    enum Retention { case none, whileLoading, throughFailure }

    private(set) var ticket = UUID()
    private(set) var state: DebuggerLoadState = .idle
    private(set) var value: Value?

    func reset() {
        ticket = UUID()
        state = .idle
        value = nil
    }

    @discardableResult
    func load(retaining policy: Retention = .none, _ body: () async throws -> Value) async -> UUID? {
        let request = UUID()
        ticket = request
        state = .loading
        if policy == .none { value = nil }
        do {
            let result = try await body()
            guard ticket == request else { return nil }
            try Task.checkCancellation()
            value = result
            state = .loaded
            return request
        } catch {
            guard ticket == request else { return nil }
            if policy != .throughFailure { value = nil }
            state = error is CancellationError || Task.isCancelled ? .idle : .failed(error.localizedDescription)
            return nil
        }
    }
}

@MainActor
@Observable
public final class DebuggerStore {
    private let fetch: @Sendable (DebuggerRequest) async throws -> Data
    private var active = true
    private let lists = InspectorLoad<(runs: [DebuggerRunSummary], evals: [DebuggerEvalSummary])>()
    private let run = InspectorLoad<DebuggerRunTrace>()
    private let step = InspectorLoad<DebuggerStep>()
    private let runReplay = InspectorLoad<DebuggerReplay>()
    private let comparison = InspectorLoad<DebuggerRunDiff>()
    private let eval = InspectorLoad<DebuggerEvalRun>()
    private var labelDraft: (source: DebuggerEvalRun, answers: [Int: Bool])?
    private let evalComparison = InspectorLoad<DebuggerEvalDiff>()
    private let storedReplay = InspectorLoad<DebuggerEvalReplay>()
    private let report = InspectorLoad<(value: DebuggerCalibration, json: String)>()
    private var pendingExport: (id: UUID, kind: DebuggerExportKind)?
    public private(set) var exportError: String?

    public init(fetch: @escaping @Sendable (DebuggerRequest) async throws -> Data) {
        self.fetch = fetch
    }

    public var runs: [DebuggerRunSummary] { lists.value?.runs ?? [] }
    public var evals: [DebuggerEvalSummary] { lists.value?.evals ?? [] }
    public var selectedRun: DebuggerRunTrace? { run.value }
    public var steps: [DebuggerStep] { selectedRun?.steps ?? [] }
    public var spans: [DebuggerSpan] { selectedRun?.spans ?? [] }
    public var selectedStep: DebuggerStep? {
        if stepState.error != nil { return steps.first { $0.id == selectedStepId } }
        return step.value
    }
    public var replay: DebuggerReplay? { runReplay.value }
    public var runDiff: DebuggerRunDiff? { comparison.value }
    public var selectedEval: DebuggerEvalRun? { eval.value }
    public var evalDiff: DebuggerEvalDiff? { evalComparison.value }
    public var evalReplay: DebuggerEvalReplay? { storedReplay.value }
    public var calibration: DebuggerCalibration? { report.value?.value }
    public var calibrationJSON: String? { report.value?.json }

    public var loadState: DebuggerLoadState { lists.state }
    public var runState: DebuggerLoadState { run.state }
    public var stepState: DebuggerLoadState { step.state }
    public var replayState: DebuggerLoadState { runReplay.state }
    public var runDiffState: DebuggerLoadState { comparison.state }
    public var evalState: DebuggerLoadState { eval.state }
    public var evalDiffState: DebuggerLoadState { evalComparison.state }
    public var evalReplayState: DebuggerLoadState { storedReplay.state }
    public var calibrationState: DebuggerLoadState { report.state }
    public var loadError: String? { loadState.error }
    public var calibrationError: String? { calibrationState.error }
    public var detailError: String? {
        switch tab {
        case .runs: return runState.error ?? stepState.error ?? replayState.error ?? runDiffState.error ?? exportError
        case .evals: return evalState.error ?? evalDiffState.error ?? evalReplayState.error ?? exportError
        }
    }

    public private(set) var snapshotJSON: String?
    public private(set) var otlpJSON: String?
    public private(set) var exportNote = ""
    public private(set) var selectedRunId: String?
    public private(set) var selectedStepId: String?
    public private(set) var selectedEvalId: String?
    public var tab: DebuggerTab = .runs {
        didSet { if tab != oldValue { clearExport() } }
    }
    public var inspectorPane: DebuggerInspectorPane = .steps
    public var search = ""
    public var statusFilter = ""
    public var baselineRunId = "" {
        didSet { if baselineRunId != oldValue { comparison.reset() } }
    }
    public var baselineEvalId = "" {
        didSet { if baselineEvalId != oldValue { evalComparison.reset() } }
    }
    public var calibrationInput = "" {
        didSet { if calibrationInput != oldValue { clearCalibration() } }
    }

    public var hasLoaded: Bool { loadState == .loaded || loadError != nil }
    public var showsEmptyRuns: Bool { loadState == .loaded && tab == .runs && filteredRuns.isEmpty }
    public var showsEmptyEvals: Bool { loadState == .loaded && tab == .evals && filteredEvals.isEmpty }

    public var filteredRuns: [DebuggerRunSummary] {
        runs.filter { run in
            let statusOK = statusFilter.isEmpty || run.status == statusFilter
            let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
            guard statusOK else { return false }
            guard !query.isEmpty else { return true }
            let hay = [run.id, run.title, run.sessionId, run.otelTraceId, run.status].joined(separator: " ").lowercased()
            return hay.contains(query.lowercased())
        }
    }

    public var filteredEvals: [DebuggerEvalSummary] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return evals }
        return evals.filter { [$0.id, $0.name].joined(separator: " ").lowercased().contains(query) }
    }

    public var runStatuses: [String] {
        Array(Set(runs.map(\.status))).sorted()
    }

    public var orderedSteps: [DebuggerStep] {
        steps.sorted { $0.seq < $1.seq }
    }

    public var spanNodes: [DebuggerSpanNode] {
        DebuggerSpanTree.flatten(spans)
    }

    public func load() async {
        guard active else { return }
        let runTicket = run.ticket
        let evalTicket = eval.ticket
        let fetch = self.fetch
        let ticket = await lists.load(retaining: .throughFailure) {
            async let runs = fetch(.listRuns)
            async let evals = fetch(.listEvals)
            return try await (DebuggerWire.runs(runs), DebuggerWire.evals(evals))
        }
        guard let ticket, ticket == lists.ticket else { return }
        if !statusFilter.isEmpty, !runs.contains(where: { $0.status == statusFilter }) {
            statusFilter = ""
        }
        if let id = selectedRunId, runTicket == run.ticket {
            if runs.contains(where: { $0.id == id }) { await refreshRun(id) }
            else { clearRunDetail() }
        }
        guard ticket == lists.ticket else { return }
        if let id = selectedEvalId, evalTicket == eval.ticket {
            if evals.contains(where: { $0.id == id }) { await selectEval(id) }
            else { clearEvalDetail() }
        }
    }

    public func refresh() async { await load() }

    public func selectRun(_ id: String) async {
        guard active else { return }
        clearRunDetail()
        selectedRunId = id
        await run.load { try await fetchRun(id) }
    }

    /// Reads the open run again. What is open in it stays, except what was worked out from an earlier recording.
    private func refreshRun(_ id: String) async {
        if !runs.contains(where: { $0.id == baselineRunId }) { baselineRunId = "" }
        let before = selectedRun
        guard await run.load(retaining: .throughFailure, { try await fetchRun(id) }) != nil,
              let trace = selectedRun, trace != before else { return }
        recordingRevision = UUID()
        clearDerived()
        guard let open = selectedStepId else { return }
        if trace.steps.contains(where: { $0.id == open }) {
            await selectStep(open)
        } else {
            step.reset()
            selectedStepId = nil
        }
    }

    private func fetchRun(_ id: String) async throws -> DebuggerRunTrace {
        let trace = try DebuggerWire.run(await fetch(.run(id)))
        guard trace.id == id else { throw InspectorError.mismatch }
        return trace
    }

    /// Changes when another recording, or a different one of the same run, is open.
    private(set) var recordingRevision = UUID()

    func regressionRecording(for id: String) async throws -> DebuggerRunTrace {
        guard active, selectedRun?.id == id else { throw CancellationError() }
        let revision = recordingRevision
        let trace = try await fetchRun(id)
        try Task.checkCancellation()
        guard active, recordingRevision == revision, selectedRun?.id == id else { throw CancellationError() }
        return trace
    }

    public func selectStep(_ id: String) async {
        guard active, let runId = selectedRun?.id else { return }
        selectedStepId = id
        await step.load {
            let value = try DebuggerWire.step(await fetch(.step(runId: runId, stepId: id)))
            guard value.id == id else { throw InspectorError.mismatch }
            return value
        }
    }

    public func loadReplay() async {
        guard active, let id = selectedRun?.id else { return }
        inspectorPane = .replay
        await runReplay.load {
            let value = try DebuggerWire.replay(await fetch(.replay(id)))
            guard value.id == id, value.replayed else { throw InspectorError.mismatch }
            return value
        }
    }

    public func loadRunDiff() async {
        guard active, let id = selectedRun?.id else { return }
        let baseline = baselineRunId
        await comparison.load {
            guard !baseline.isEmpty, baseline != id else {
                throw InspectorError(message: "Choose a different run as the baseline.")
            }
            let diff = try DebuggerWire.runDiff(await fetch(.runDiff(id: id, baseline: baseline)))
            guard diff.candidate.id == id, diff.baseline.id == baseline else { throw InspectorError.mismatch }
            return diff
        }
    }

    public func selectEval(_ id: String) async {
        guard active else { return }
        clearEvalDetail(selecting: id)
        let ticket = await eval.load(retaining: .whileLoading) {
            let value = try DebuggerWire.eval(await fetch(.eval(id)))
            guard value.id == id else { throw InspectorError.mismatch }
            return value
        }
        guard let ticket, ticket == eval.ticket, let current = selectedEval else { return }
        reconcileLabels(with: current)
    }

    func savedLabels(for run: DebuggerEvalRun) -> [Int: Bool] {
        guard active, run == selectedEval, let draft = labelDraft, draft.source == run else { return [:] }
        return draft.answers
    }

    func setSavedLabel(_ answer: Bool?, at index: Int, in run: DebuggerEvalRun) {
        guard active, run == selectedEval, run.results.indices.contains(index), run.results[index].error == nil else { return }
        var labels = savedLabels(for: run)
        labels[index] = answer
        labelDraft = labels.isEmpty ? nil : (run, labels)
    }

    private func reconcileLabels(with run: DebuggerEvalRun) {
        guard let draft = labelDraft else { return }
        let old = draft.source
        guard old.id == run.id, old.started == run.started, old.ended == run.ended, old.name == run.name else {
            labelDraft = nil
            return
        }
        if old.results == run.results {
            labelDraft = (run, draft.answers)
            return
        }
        let before = Dictionary(grouping: old.results.indices, by: { old.results[$0].itemId })
        let after = Dictionary(grouping: run.results.indices, by: { run.results[$0].itemId })
        var kept: [Int: Bool] = [:]
        for (index, answer) in draft.answers {
            let item = old.results[index]
            guard before[item.itemId]?.count == 1, let matches = after[item.itemId], matches.count == 1,
                  let position = matches.first, run.results[position] == item else { continue }
            kept[position] = answer
        }
        labelDraft = kept.isEmpty ? nil : (run, kept)
    }

    public func loadEvalDiff() async {
        guard active, let id = selectedEval?.id else { return }
        let baseline = baselineEvalId
        await evalComparison.load {
            guard !baseline.isEmpty, baseline != id else {
                throw InspectorError(message: "Choose a different eval as the baseline.")
            }
            let diff = try DebuggerWire.evalDiff(await fetch(.evalDiff(id: id, baseline: baseline)))
            guard diff.candidateId == id, diff.baselineId == baseline else { throw InspectorError.mismatch }
            return diff
        }
    }

    public func loadEvalReplay() async {
        guard active, let id = selectedEval?.id else { return }
        await storedReplay.load {
            let replay = try DebuggerWire.evalReplay(await fetch(.evalReplay(id)))
            guard replay.id == id, replay.replayed else { throw InspectorError.mismatch }
            return replay
        }
    }

    public func calibrate() async {
        guard active else { return }
        let input = calibrationInput
        clearCalibration()
        await report.load {
            let labels = try Self.labels(from: input)
            let body = try JSONSerialization.data(withJSONObject: ["items": labels])
            let result = try DebuggerWire.calibration(await fetch(.calibrate(body)))
            guard result.n == labels.count else { throw InspectorError.mismatch }
            // Encode the report's fields only. A daemon may also return output, reasons or critiques.
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let json = String(decoding: try encoder.encode(result), as: UTF8.self)
            return (result, json)
        }
    }

    private static func labels(from input: String) throws -> [[String: Any]] {
        let invalid = InspectorError(message: "Enter a JSON array of items with human and judge labels.")
        guard let json = try? JSONSerialization.jsonObject(with: Data(input.utf8)) else { throw invalid }
        let items = (json as? [String: Any])?["items"] ?? json
        guard let rows = items as? [[String: Any]], !rows.isEmpty else { throw invalid }
        func boolean(_ value: Any?) -> Bool? {
            guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { return nil }
            return number.boolValue
        }
        func expected(_ value: Any?) -> Bool? {
            if let label = value as? String {
                switch label.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
                case "pass", "true", "yes", "ok", "1": return true
                case "fail", "false", "no", "0": return false
                default: return nil
                }
            }
            return boolean(value) ?? boolean((value as? [String: Any])?["pass"])
        }
        return try rows.enumerated().map { index, row in
            guard let human = boolean(row["human"]) ?? expected(row["expected"]),
                  let judge = boolean(row["judge"]) ?? boolean(row["judge_pass"]) else {
                throw InspectorError(message: "Check the human and judge labels on item \(index + 1).")
            }
            let id = row["item_id"] as? String ?? row["id"] as? String ?? "item-\(index)"
            return ["item_id": id, "human": human, "judge": judge]
        }
    }

    public func export(_ kind: DebuggerExportKind) async throws -> DebuggerExport {
        guard active else { throw CancellationError() }
        let ticket = UUID()
        pendingExport = (ticket, kind)
        exportNote = ""
        exportError = nil
        do {
            try Task.checkCancellation()
            let text: String
            let sourceId: String?
            let filename: String
            switch kind {
            case .calibration:
                guard let calibrationJSON else { throw InspectorError(message: "Calibrate the judge first.") }
                text = calibrationJSON
                sourceId = selectedEvalId
                filename = "heron-calibration.json"
            case .snapshot, .otlp:
                guard let trace = selectedRun else { throw InspectorError(message: "Select a run first.") }
                sourceId = trace.id
                let name = trace.id.prefix(80).map { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") ? $0 : "_" }
                filename = "heron-\(kind.rawValue)-\(String(name)).json"
                if kind == .snapshot { snapshotJSON = nil } else { otlpJSON = nil }
                let data = try await fetch(kind == .snapshot ? .snapshot(trace.id) : .otlp(trace.id))
                guard pendingExport?.id == ticket else { throw CancellationError() }
                try Task.checkCancellation()
                if kind == .snapshot {
                    guard try DebuggerWire.snapshot(data).id == trace.id else { throw InspectorError.mismatch }
                } else {
                    let otlp = try JSONDecoder().decode(OTLP.self, from: data)
                    let spans = otlp.resourceSpans.flatMap(\.scopeSpans).flatMap(\.spans)
                    guard !spans.isEmpty, spans.allSatisfy({ $0.traceId == trace.otelTraceId }) else {
                        throw InspectorError.mismatch
                    }
                }
                text = try DebuggerWire.prettyJSON(data)
                if kind == .snapshot { snapshotJSON = text } else { otlpJSON = text }
            }
            return DebuggerExport(id: ticket, kind: kind, sourceId: sourceId, text: text, filename: filename)
        } catch {
            guard pendingExport?.id == ticket, !Task.isCancelled else { throw CancellationError() }
            throw error
        }
    }

    public func isCurrent(_ export: DebuggerExport) -> Bool {
        active && !Task.isCancelled && pendingExport?.id == export.id
    }

    public var mayDisplayTrial: Bool { active }

    public func sharedTrial() async throws -> ModelTrialReport {
        guard active else { throw CancellationError() }
        try Task.checkCancellation()
        let report = try ModelTrialReport.decode(await fetch(.sharedTrial))
        try Task.checkCancellation()
        guard active, report.current == "Current", report.candidate == "Candidate",
              let remaining = report.remainingSeconds, (1...300).contains(remaining) else { throw InspectorError.mismatch }
        return report.anonymous()
    }

    public func loadSnapshot() async throws -> String { try await export(.snapshot).text }
    public func loadOTLP() async throws -> String { try await export(.otlp).text }

    public func noteExport(_ text: String) {
        guard active else { return }
        exportError = nil
        exportNote = text
    }

    public func failExport(_ error: Error) {
        guard active, !(error is CancellationError) else { return }
        exportError = error.localizedDescription
        exportNote = ""
    }

    public func invalidate() {
        active = false
        lists.reset()
        clearRunDetail()
        clearEvalDetail()
        search = ""
        statusFilter = ""
        tab = .runs
    }

    private func clearRunDetail() {
        run.reset()
        recordingRevision = UUID()
        selectedRunId = nil
        step.reset()
        selectedStepId = nil
        baselineRunId = ""
        inspectorPane = .steps
        clearDerived()
    }

    private func clearDerived() {
        runReplay.reset()
        comparison.reset()
        snapshotJSON = nil
        otlpJSON = nil
        if pendingExport?.kind != .calibration { clearExport() }
    }

    private func clearEvalDetail(selecting id: String? = nil) {
        if id == nil || id != selectedEvalId {
            calibrationInput = ""
            labelDraft = nil
            eval.reset()
        }
        selectedEvalId = id
        evalComparison.reset()
        baselineEvalId = ""
        storedReplay.reset()
        clearCalibration()
    }

    private func clearCalibration() {
        report.reset()
        if pendingExport?.kind == .calibration { clearExport() }
    }

    private func clearExport() {
        pendingExport = nil
        exportError = nil
        exportNote = ""
    }
}

private struct OTLP: Decodable {
    struct Resource: Decodable { let scopeSpans: [Scope] }
    struct Scope: Decodable { let spans: [Span] }
    struct Span: Decodable { let traceId: String }
    let resourceSpans: [Resource]
}
