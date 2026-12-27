import Foundation
import Observation
import HeronCore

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

/// Agent-run traces, OTel export, and stored evals. These routes stay on this Mac.
@MainActor
@Observable
public final class DebuggerStore {
    public private(set) var runs: [DebuggerRunSummary] = []
    public private(set) var evals: [DebuggerEvalSummary] = []
    public private(set) var selectedRun: DebuggerRunTrace?
    public private(set) var steps: [DebuggerStep] = []
    public private(set) var spans: [DebuggerSpan] = []
    public private(set) var selectedStep: DebuggerStep?
    public private(set) var replay: DebuggerReplay?
    public private(set) var snapshotJSON: String?
    public private(set) var otlpJSON: String?
    public private(set) var selectedEval: DebuggerEvalRun?
    public private(set) var evalDiff: DebuggerEvalDiff?
    public private(set) var loadState: LoadState = .idle
    public private(set) var loadError: String?
    public private(set) var detailError: String?
    public private(set) var exportNote: String = ""
    public var tab: DebuggerTab = .runs
    public var inspectorPane: DebuggerInspectorPane = .steps
    public var search: String = ""
    public var statusFilter: String = ""
    public var selectedRunId: String?
    public var selectedStepId: String?
    public var selectedEvalId: String?
    public var baselineEvalId: String = ""

    /// Refresh, search, status filter, and Runs / Evals stay on screen even when both lists are empty.
    public var toolbarVisible: Bool { true }
    public var hasLoaded: Bool { loadState == .loaded || loadState == .failed(loadError ?? "") || loadError != nil }
    public var showsEmptyRuns: Bool { loadError == nil && loadState == .loaded && tab == .runs && filteredRuns.isEmpty }
    public var showsEmptyEvals: Bool { loadError == nil && loadState == .loaded && tab == .evals && filteredEvals.isEmpty }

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

    private let fetch: @Sendable (DebuggerRequest) async throws -> Data

    public init(fetch: @escaping @Sendable (DebuggerRequest) async throws -> Data) {
        self.fetch = fetch
    }

    public convenience init(client: any CoreClientProtocol) {
        self.init(fetch: { try await client.debugger($0) })
    }

    public func load() async {
        if loadState != .loaded { loadState = .loading }
        loadError = nil
        do {
            runs = try DebuggerWire.runs(await fetch(.listRuns))
            evals = try DebuggerWire.evals(await fetch(.listEvals))
            loadState = .loaded
            if let selectedRunId, runs.contains(where: { $0.id == selectedRunId }) {
                await selectRun(selectedRunId)
            } else if selectedRunId != nil {
                clearRunDetail()
            }
            if let selectedEvalId, evals.contains(where: { $0.id == selectedEvalId }) {
                await selectEval(selectedEvalId)
            } else if selectedEvalId != nil {
                clearEvalDetail()
            }
        } catch {
            loadState = .failed(describe(error))
            loadError = describe(error)
        }
    }

    public func refresh() async { await load() }

    public func selectRun(_ id: String) async {
        selectedRunId = id
        detailError = nil
        exportNote = ""
        replay = nil
        snapshotJSON = nil
        otlpJSON = nil
        selectedStep = nil
        selectedStepId = nil
        inspectorPane = .steps
        do {
            let trace = try DebuggerWire.run(await fetch(.run(id)))
            selectedRun = trace
            do {
                steps = try DebuggerWire.steps(await fetch(.steps(id))).steps
            } catch {
                steps = trace.steps
                detailError = describe(error)
            }
            do {
                spans = try DebuggerWire.spans(await fetch(.spans(id))).spans
            } catch {
                spans = trace.spans
                if detailError == nil { detailError = describe(error) }
            }
        } catch {
            selectedRun = nil
            steps = []
            spans = []
            detailError = describe(error)
        }
    }

    public func selectStep(_ id: String) async {
        selectedStepId = id
        guard let runId = selectedRunId else { return }
        do {
            selectedStep = try DebuggerWire.step(await fetch(.step(runId: runId, stepId: id)))
        } catch {
            selectedStep = steps.first(where: { $0.id == id })
            detailError = describe(error)
        }
    }

    public func loadReplay() async {
        guard let id = selectedRunId else { return }
        inspectorPane = .replay
        detailError = nil
        do {
            replay = try DebuggerWire.replay(await fetch(.replay(id)))
        } catch {
            replay = nil
            detailError = describe(error)
        }
    }

    public func loadSnapshot() async throws -> String {
        guard let id = selectedRunId else { throw CoreError.failed("Select a run first.") }
        let data = try await fetch(.snapshot(id))
        _ = try DebuggerWire.snapshot(data)
        let text = try DebuggerWire.prettyJSON(data)
        snapshotJSON = text
        return text
    }

    public func loadOTLP() async throws -> String {
        guard let id = selectedRunId else { throw CoreError.failed("Select a run first.") }
        let data = try await fetch(.otlp(id))
        let text = try DebuggerWire.prettyJSON(data)
        otlpJSON = text
        return text
    }

    public func noteExport(_ text: String) { exportNote = text }

    public func failExport(_ error: Error) {
        detailError = describe(error)
        exportNote = ""
    }

    public func selectEval(_ id: String) async {
        selectedEvalId = id
        detailError = nil
        evalDiff = nil
        do {
            selectedEval = try DebuggerWire.eval(await fetch(.eval(id)))
        } catch {
            selectedEval = nil
            detailError = describe(error)
        }
    }

    public func loadEvalDiff() async {
        guard let id = selectedEvalId else { return }
        let baseline = baselineEvalId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !baseline.isEmpty else {
            detailError = "Choose a baseline eval to diff against."
            return
        }
        detailError = nil
        do {
            evalDiff = try DebuggerWire.evalDiff(await fetch(.evalDiff(id: id, baseline: baseline)))
        } catch {
            evalDiff = nil
            detailError = describe(error)
        }
    }

    private func clearRunDetail() {
        selectedRunId = nil
        selectedRun = nil
        steps = []
        spans = []
        selectedStep = nil
        selectedStepId = nil
        replay = nil
        snapshotJSON = nil
        otlpJSON = nil
    }

    private func clearEvalDetail() {
        selectedEvalId = nil
        selectedEval = nil
        evalDiff = nil
    }
}
