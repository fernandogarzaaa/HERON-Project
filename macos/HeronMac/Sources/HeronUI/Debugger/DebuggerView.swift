import SwiftUI
import HeronInspector
import AppKit
import HeronCore

/// Local agent-run debugger: recorded runs, step timeline, span waterfall, replay, OTLP export, and eval inspection.
struct DebuggerView: View {
    @Bindable var model: AppModel
    @State private var comparingModels = false
    @State private var caseRun: DebuggerRunTrace?
    @State private var handoffRun: DebuggerRunTrace?
    @Environment(\.heronTheme) private var theme

    private var store: DebuggerStore { model.debugger }

    var body: some View {
        ScreenScaffold(loading: false,
                       failure: nil,
                       isEmpty: false,
                       empty: EmptyView()) {
            VStack(alignment: .leading, spacing: Spacing.s5) {
                toolbar
                banners
                switch store.tab {
                case .runs: runsPane
                case .evals: evalsPane
                }
            }
        }
    }

    private var toolbar: some View {
        DebuggerToolbar(store: store)
    }

    @ViewBuilder private var banners: some View {
        if let error = store.loadError {
            DebuggerErrorBanner(text: error)
        }
        if let error = store.detailError {
            DebuggerErrorBanner(text: error)
        }
        if !store.exportNote.isEmpty {
            Text(store.exportNote).font(HeronFont.callout).foregroundStyle(theme.ok)
        }
    }

    @ViewBuilder private var runsPane: some View {
        if store.showsEmptyRuns {
            Text(store.runs.isEmpty ? "No recorded runs yet. When \(model.agentName) finishes a turn, its trace will appear here." : "No runs match these filters.")
                .font(HeronFont.callout).foregroundStyle(theme.ink3)
        }
        HSplit(leading: { runList }, trailing: { runInspector })
    }

    private var runList: some View {
        VStack(alignment: .leading, spacing: Spacing.s3) {
            Text("Runs").font(HeronFont.title3).foregroundStyle(theme.ink)
            ForEach(store.filteredRuns) { run in
                DebuggerRunRow(run: run, selected: store.selectedRunId == run.id) {
                    Task { await store.selectRun(run.id) }
                }
            }
        }
        .frame(minWidth: 260, maxWidth: 360, alignment: .topLeading)
    }

    @ViewBuilder private var runInspector: some View {
        if let run = store.selectedRun {
            VStack(alignment: .leading, spacing: Spacing.s4) {
                DebuggerRunHeader(run: run)
                ModelBillView(run: run)
                HStack {
                    Button("Regression cases…") { caseRun = run }
                    Button("Prepare handoff…") { handoffRun = run }
                }
                .sheet(item: $caseRun) { selected in
                    RegressionCaseSheet(store: store, runID: selected.id)
                }
                .sheet(item: $handoffRun) { selected in
                    RunHandoffSheet(run: selected, client: model.client).id(selected.id)
                }
                DebuggerExportBar(store: store)
                DebuggerComparisonView(store: store)
                Picker("Inspector", selection: Bindable(store).inspectorPane) {
                    ForEach(DebuggerInspectorPane.allCases) { pane in
                        Text(pane.title).tag(pane)
                    }
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 360)
                switch store.inspectorPane {
                case .steps: DebuggerStepsTimeline(store: store)
                case .spans: DebuggerSpanWaterfall(store: store)
                case .replay: DebuggerReplayPane(store: store)
                }
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)
        } else if store.runState == .loading {
            ProgressView("Opening run…")
        } else if store.selectedRunId != nil {
            Text("This run could not be opened.").font(HeronFont.callout).foregroundStyle(theme.ink3)
        } else if !store.filteredRuns.isEmpty {
            Text("Select a run to inspect its steps, spans, and replay.").font(HeronFont.callout).foregroundStyle(theme.ink3)
        }
    }

    @ViewBuilder private var evalsPane: some View {
        if store.showsEmptyEvals {
            Text(store.evals.isEmpty ? "No eval runs yet. Score a spec with heron eval --spec, then inspect the report here." : "No evals match this search.")
                .font(HeronFont.callout).foregroundStyle(theme.ink3)
        }
        HSplit(leading: { evalList }, trailing: {
            VStack(alignment: .leading, spacing: Spacing.s4) {
                Button("Compare models…") { comparingModels = true }
                    .sheet(isPresented: $comparingModels) { ModelTrialSheet(client: model.client) }
                DebuggerCalibrationView(store: store)
                evalInspector
            }
        })
    }

    private var evalList: some View {
        VStack(alignment: .leading, spacing: Spacing.s3) {
            Text("Evals").font(HeronFont.title3).foregroundStyle(theme.ink)
            ForEach(store.filteredEvals) { eval in
                DebuggerEvalRow(eval: eval, label: eval.comparisonLabel(in: store.evals), selected: store.selectedEvalId == eval.id) {
                    Task { await store.selectEval(eval.id) }
                }
            }
        }
        .frame(minWidth: 260, maxWidth: 360, alignment: .topLeading)
    }

    @ViewBuilder private var evalInspector: some View {
        if let eval = store.selectedEval {
            DebuggerEvalInspector(store: store, eval: eval)
        } else if store.evalState == .loading {
            ProgressView("Opening eval…")
        } else if !store.filteredEvals.isEmpty {
            Text("Select an eval to inspect scores and diff it against a baseline.")
                .font(HeronFont.callout).foregroundStyle(theme.ink3)
        }
    }
}

private struct HSplit<Leading: View, Trailing: View>: View {
    @ViewBuilder var leading: Leading
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(alignment: .top, spacing: Spacing.s5) {
            leading
            trailing
        }
    }
}

struct DebuggerToolbar: View {
    @Bindable var store: DebuggerStore
    @Environment(\.heronTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s3) {
            HStack(spacing: Spacing.s2) {
                Picker("Section", selection: $store.tab) {
                    ForEach(DebuggerTab.allCases) { tab in
                        Text(tab.title).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 220)
                Spacer()
                Button("Refresh") { Task { await store.refresh() } }
                    .buttonStyle(HButtonStyle(.secondary))
            }
            HStack(spacing: Spacing.s2) {
                TextField(store.tab == .runs ? "Search runs" : "Search evals", text: $store.search)
                    .textFieldStyle(.roundedBorder)
                if store.tab == .runs {
                    Picker("Status", selection: $store.statusFilter) {
                        Text("All statuses").tag("")
                        ForEach(store.runStatuses, id: \.self) { status in
                            Text(status).tag(status)
                        }
                    }
                    .frame(maxWidth: 180)
                }
            }
            Text("Runs are saved on this Mac. Paired phones can inspect them. Automatic export requires a configured collector.")
                .font(HeronFont.sub).foregroundStyle(theme.ink3)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Debugger toolbar")
    }
}

struct DebuggerErrorBanner: View {
    let text: String
    @Environment(\.heronTheme) private var theme

    var body: some View {
        Text(text).font(HeronFont.callout).foregroundStyle(theme.danger)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityLabel("Debugger error: \(text)")
    }
}

struct DebuggerRunRow: View {
    let run: DebuggerRunSummary
    let selected: Bool
    let action: () -> Void
    @Environment(\.heronTheme) private var theme

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: Spacing.s1) {
                HStack {
                    Text(run.title.isEmpty ? run.id : run.title).foregroundStyle(theme.ink).lineLimit(2)
                    Spacer(minLength: Spacing.s2)
                    DebuggerStatusBadge(status: run.status)
                }
                Text(run.sessionId.isEmpty ? "No session" : run.sessionId)
                    .font(HeronFont.sub).foregroundStyle(theme.ink3)
                Text(meta).font(HeronFont.sub).foregroundStyle(theme.ink3)
                Text(run.otelTraceId).font(HeronFont.foot.monospaced()).foregroundStyle(theme.ink3).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .heronCard()
            .overlay {
                if selected {
                    RoundedRectangle(cornerRadius: Radius.card, style: .continuous).stroke(theme.accent, lineWidth: 2)
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibility)
    }

    private var meta: String {
        let latency = run.latencyMs.map { "\($0) ms" } ?? "running"
        return "\(latency) · in \(run.inputTokens) · out \(run.outputTokens) · \(run.spanCount) spans · \(run.stepCount) steps"
    }

    private var accessibility: String {
        "\(run.title.isEmpty ? run.id : run.title), \(run.status), session \(run.sessionId)"
    }
}

struct DebuggerEvalRow: View {
    let eval: DebuggerEvalSummary
    let label: String
    let selected: Bool
    let action: () -> Void
    @Environment(\.heronTheme) private var theme

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: Spacing.s1) {
                Text(verbatim: label).foregroundStyle(theme.ink)
                    .accessibilityLabel(Text(verbatim: eval.comparisonAccessibilityLabel))
                Text("passed \(eval.passed) · failed \(eval.failed) · errors \(eval.errors) · \(eval.items) items")
                    .font(HeronFont.sub).foregroundStyle(theme.ink3)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .heronCard()
            .overlay {
                if selected {
                    RoundedRectangle(cornerRadius: Radius.card, style: .continuous).stroke(theme.accent, lineWidth: 2)
                }
            }
        }
        .buttonStyle(.plain)
    }
}

struct DebuggerRunHeader: View {
    let run: DebuggerRunTrace
    @Environment(\.heronTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s1) {
            HStack {
                Text(run.title.isEmpty ? run.id : run.title).font(HeronFont.title3).foregroundStyle(theme.ink)
                Spacer()
                DebuggerStatusBadge(status: run.status)
            }
            Text("Verification · \(run.verification?.replacingOccurrences(of: "_", with: " ").capitalized ?? "Not recorded")")
                .font(HeronFont.sub).foregroundStyle(theme.ink3)
            Text("Session \(run.sessionId.isEmpty ? "—" : run.sessionId) · \(run.inputTokens) in · \(run.outputTokens) out")
                .font(HeronFont.sub).foregroundStyle(theme.ink3)
            Text("Trace \(run.otelTraceId)").font(HeronFont.foot.monospaced()).foregroundStyle(theme.ink3).textSelection(.enabled)
        }
    }
}

struct DebuggerExportBar: View {
    @Bindable var store: DebuggerStore
    @State private var pending: Task<Void, Never>?

    var body: some View {
        HStack(spacing: Spacing.s2) {
            Button("Replay") { Task { await store.loadReplay() } }
                .buttonStyle(HButtonStyle(.secondary))
            exportMenu("Snapshot", .snapshot)
            exportMenu("OTLP", .otlp)
        }
        .onDisappear { pending?.cancel() }
    }

    private func exportMenu(_ title: String, _ kind: DebuggerExportKind) -> some View {
        Menu(title) {
            Button("Copy JSON") { startExport(kind, save: false) }
            Button("Save JSON…") { startExport(kind, save: true) }
        }
        .fixedSize()
    }

    private func startExport(_ kind: DebuggerExportKind, save: Bool) {
        pending?.cancel()
        pending = Task { await export(kind, save: save) }
    }

    @MainActor
    private func export(_ kind: DebuggerExportKind, save: Bool) async {
        do {
            let file = try await store.export(kind)
            guard store.isCurrent(file) else { return }
            if save {
                let panel = NSSavePanel()
                panel.nameFieldStringValue = file.filename
                guard panel.runModal() == .OK, let url = panel.url, store.isCurrent(file) else { return }
                try Data(file.text.utf8).write(to: url, options: .atomic)
                store.noteExport("Saved \(url.lastPathComponent).")
            } else {
                let pasteboard = NSPasteboard.general
                pasteboard.clearContents()
                guard pasteboard.setString(file.text, forType: .string) else {
                    throw CoreError.failed("Could not copy the JSON. Try saving it instead.")
                }
                store.noteExport("Copied \(file.filename).")
            }
        } catch {
            store.failExport(error)
        }
    }
}

struct DebuggerStepsTimeline: View {
    @Bindable var store: DebuggerStore
    @Environment(\.heronTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s3) {
            Text("Steps timeline").font(HeronFont.title3).foregroundStyle(theme.ink)
            if store.orderedSteps.isEmpty {
                Text("No steps recorded for this run.").font(HeronFont.callout).foregroundStyle(theme.ink3)
            }
            ForEach(store.orderedSteps) { step in
                DebuggerStepRow(step: step, selected: store.selectedStepId == step.id) {
                    Task { await store.selectStep(step.id) }
                }
            }
            if let step = store.selectedStep {
                DebuggerStepDetail(step: step)
            }
        }
    }
}

struct DebuggerStepRow: View {
    let step: DebuggerStep
    let selected: Bool
    let action: () -> Void
    @Environment(\.heronTheme) private var theme

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: Spacing.s1) {
                HStack {
                    Text("#\(step.seq) · \(step.kind)").font(HeronFont.subLabel).foregroundStyle(theme.ink)
                    Spacer()
                    DebuggerStatusBadge(status: step.status)
                }
                Text(step.name).foregroundStyle(theme.ink)
                Text(meta).font(HeronFont.sub).foregroundStyle(theme.ink3)
                HStack(spacing: Spacing.s2) {
                    if let label = DebuggerBadge.taintLabel(tainted: step.tainted) {
                        DebuggerTaintBadge(text: label)
                    }
                    if let decision = DebuggerBadge.decisionLabel(step.decision) {
                        DebuggerDecisionBadge(text: decision)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .heronCard()
            .overlay {
                if selected {
                    RoundedRectangle(cornerRadius: Radius.card, style: .continuous).stroke(theme.accent, lineWidth: 2)
                }
            }
        }
        .buttonStyle(.plain)
    }

    private var meta: String {
        var parts: [String] = []
        if let latency = step.latencyMs { parts.append("\(latency) ms") }
        if let model = step.model { parts.append(model) }
        if let provider = step.provider { parts.append(provider) }
        if let usage = step.usage {
            parts.append("in \(usage.promptTokens) · out \(usage.completionTokens)")
        }
        return parts.isEmpty ? step.status : parts.joined(separator: " · ")
    }
}

struct DebuggerStepDetail: View {
    let step: DebuggerStep
    @Environment(\.heronTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            Text("Step detail").font(HeronFont.subLabel).foregroundStyle(theme.ink)
            jsonBlock("Input", step.input)
            jsonBlock("Output", step.output)
            if let error = step.error, !error.isEmpty {
                Text("Error").font(HeronFont.subLabel).foregroundStyle(theme.danger)
                Text(error).font(HeronFont.foot.monospaced()).foregroundStyle(theme.danger).textSelection(.enabled)
            }
        }
        .heronCard()
    }

    @ViewBuilder private func jsonBlock(_ title: String, _ value: DebuggerJSON?) -> some View {
        Text(title).font(HeronFont.subLabel).foregroundStyle(theme.ink)
        Text(value?.pretty ?? "None recorded")
            .font(HeronFont.foot.monospaced())
            .foregroundStyle(theme.ink2)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct DebuggerSpanWaterfall: View {
    @Bindable var store: DebuggerStore
    @Environment(\.heronTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s3) {
            Text("Spans").font(HeronFont.title3).foregroundStyle(theme.ink)
            if store.spanNodes.isEmpty {
                Text("No spans recorded for this run.").font(HeronFont.callout).foregroundStyle(theme.ink3)
            }
            let slowest = store.spans.max { ($0.latencyMs ?? 0) < ($1.latencyMs ?? 0) }.map { [$0] } ?? []
            ForEach(store.spanNodes) { node in
                DebuggerSpanRow(node: node, fraction: DebuggerSpanTree.latencyFraction(node.span, among: slowest))
            }
        }
    }
}

struct DebuggerSpanRow: View {
    let node: DebuggerSpanNode
    let fraction: Double
    @Environment(\.heronTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s1) {
            HStack {
                Text(node.span.name).foregroundStyle(theme.ink)
                Spacer()
                DebuggerStatusBadge(status: node.span.status)
            }
            Text("\(node.span.kind) · \(node.span.operation)")
                .font(HeronFont.sub).foregroundStyle(theme.ink3)
            latencyBar
            if let latency = node.span.latencyMs {
                Text("\(latency) ms").font(HeronFont.sub).monospacedDigit().foregroundStyle(theme.ink3)
            }
            HStack(spacing: Spacing.s2) {
                if let label = DebuggerBadge.taintLabel(tainted: node.span.tainted) {
                    DebuggerTaintBadge(text: label)
                }
                if let decision = DebuggerBadge.decisionLabel(node.span.decision) {
                    DebuggerDecisionBadge(text: decision)
                }
            }
            if let preview = node.span.preview, !preview.isEmpty {
                Text(preview).font(HeronFont.sub).foregroundStyle(theme.ink2).lineLimit(4)
            }
            if let error = node.span.error, !error.isEmpty {
                Text(error).font(HeronFont.sub).foregroundStyle(theme.danger)
            }
        }
        .padding(.leading, CGFloat(node.depth) * 16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .heronCard()
    }

    private var latencyBar: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(theme.raised)
                Capsule().fill(theme.accent.opacity(0.7)).frame(width: max(4, geo.size.width * CGFloat(fraction)))
            }
        }
        .frame(height: 8)
        .accessibilityLabel("Latency bar")
    }
}

struct DebuggerReplayPane: View {
    @Bindable var store: DebuggerStore
    @Environment(\.heronTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s3) {
            Text("Replay").font(HeronFont.title3).foregroundStyle(theme.ink)
            if store.replay == nil {
                Button("Load replay") { Task { await store.loadReplay() } }
                    .buttonStyle(HButtonStyle(.secondary))
                Text("Replay walks the stored steps in order. Tools are not run again.")
                    .font(HeronFont.callout).foregroundStyle(theme.ink3)
            }
            if let replay = store.replay {
                Text(replay.replayed ? "Walked \(replay.steps.count) recorded steps." : "Replay did not finish.")
                    .font(HeronFont.callout).foregroundStyle(theme.ink2)
                ForEach(replay.steps) { step in
                    DebuggerReplayRow(step: step)
                }
            }
        }
    }
}

struct DebuggerReplayRow: View {
    let step: DebuggerReplayStep
    @Environment(\.heronTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s1) {
            HStack {
                Text("#\(step.seq) · \(step.kind) · \(step.name)").foregroundStyle(theme.ink)
                Spacer()
                DebuggerStatusBadge(status: step.status)
            }
            if let latency = step.latencyMs {
                Text("\(latency) ms").font(HeronFont.sub).foregroundStyle(theme.ink3)
            }
            HStack(spacing: Spacing.s2) {
                if let label = DebuggerBadge.taintLabel(tainted: step.tainted) {
                    DebuggerTaintBadge(text: label)
                }
                if let decision = DebuggerBadge.decisionLabel(step.decision) {
                    DebuggerDecisionBadge(text: decision)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .heronCard()
    }
}

struct DebuggerEvalInspector: View {
    @Bindable var store: DebuggerStore
    let eval: DebuggerEvalRun
    @Environment(\.heronTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s4) {
            Text(eval.name.isEmpty ? eval.id : eval.name).font(HeronFont.title3).foregroundStyle(theme.ink)
            if !eval.name.isEmpty {
                Text(verbatim: eval.id).font(HeronFont.foot.monospaced()).foregroundStyle(theme.ink3).textSelection(.enabled)
            }
            Text("passed \(eval.passed) · failed \(eval.failed) · errors \(eval.errors)")
                .font(HeronFont.sub).foregroundStyle(theme.ink3)
            DebuggerEvalReplayView(store: store)
            ForEach(Array(eval.results.enumerated()), id: \.offset) { _, item in
                DebuggerEvalItemRow(item: item)
            }
            diffControls
            if let diff = store.evalDiff {
                DebuggerEvalDiffView(diff: diff)
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    private var diffControls: some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            Text("Diff against baseline").font(HeronFont.subLabel).foregroundStyle(theme.ink)
            Picker("Baseline", selection: $store.baselineEvalId) {
                Text("Choose a baseline").tag("")
                ForEach(store.evals.filter { $0.id != eval.id }) { other in
                    Text(verbatim: other.comparisonLabel(in: store.evals))
                        .accessibilityLabel(Text(verbatim: other.comparisonAccessibilityLabel))
                        .tag(other.id)
                }
            }
            Button("Diff") { Task { await store.loadEvalDiff() } }
                .buttonStyle(HButtonStyle(.secondary))
                .disabled(store.baselineEvalId.isEmpty)
        }
    }
}

struct DebuggerEvalItemRow: View {
    let item: DebuggerEvalItemResult
    @Environment(\.heronTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s1) {
            HStack {
                Text(item.itemId).foregroundStyle(theme.ink)
                Spacer()
                Text(item.error != nil ? "Error" : item.passed ? "Passed" : "Failed")
                    .foregroundStyle(item.error == nil && item.passed ? theme.ok : theme.danger)
            }
            Text(verbatim: item.latencyText).font(HeronFont.sub).foregroundStyle(theme.ink3)
            ForEach(Array(item.scores.enumerated()), id: \.offset) { _, score in
                Text("\(score.name): \(score.reason)").font(HeronFont.sub).foregroundStyle(theme.ink3)
            }
            if let error = item.error {
                Text(error).font(HeronFont.sub).foregroundStyle(theme.danger)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .heronCard()
    }
}

struct DebuggerEvalDiffView: View {
    let diff: DebuggerEvalDiff
    @Environment(\.heronTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            Text("Regressions \(diff.regressions.count) · improvements \(diff.improvements.count) · unchanged \(diff.unchanged)")
                .font(HeronFont.callout).foregroundStyle(theme.ink)
            ForEach(diff.coverageNotes, id: \.self) { note in
                Text(verbatim: note).font(HeronFont.sub).foregroundStyle(theme.ink3)
            }
            ForEach(Array(diff.regressions.enumerated()), id: \.offset) { _, item in
                Text("Regression \(item.itemId)").foregroundStyle(theme.danger)
            }
            ForEach(Array(diff.improvements.enumerated()), id: \.offset) { _, item in
                Text("Improvement \(item.itemId)").foregroundStyle(theme.ok)
            }
        }
        .heronCard()
    }
}

struct DebuggerStatusBadge: View {
    let status: String
    @Environment(\.heronTheme) private var theme

    var body: some View {
        Text(status).font(HeronFont.subLabel).foregroundStyle(color)
            .padding(.horizontal, 8).padding(.vertical, 2)
            .background(Capsule().fill(soft))
    }

    private var color: Color {
        switch status {
        case "error", "cancelled": theme.danger
        case "running": theme.waiting
        case "ok", "done": theme.ok
        default: theme.ink2
        }
    }

    private var soft: Color {
        switch status {
        case "error", "cancelled": theme.dangerSoft
        case "running": theme.waitingSoft
        case "ok", "done": theme.okSoft
        default: theme.raised
        }
    }
}

struct DebuggerTaintBadge: View {
    let text: String
    @Environment(\.heronTheme) private var theme

    var body: some View {
        Text(text).font(HeronFont.subLabel).foregroundStyle(theme.outside)
            .padding(.horizontal, 8).padding(.vertical, 2)
            .background(Capsule().fill(theme.outsideSoft))
            .accessibilityLabel(text)
    }
}

struct DebuggerDecisionBadge: View {
    let text: String
    @Environment(\.heronTheme) private var theme

    var body: some View {
        Text(text).font(HeronFont.subLabel).foregroundStyle(theme.ink)
            .padding(.horizontal, 8).padding(.vertical, 2)
            .background(Capsule().fill(theme.raised))
            .accessibilityLabel("Decision \(text)")
    }
}
