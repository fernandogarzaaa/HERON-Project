#if os(iOS)
import HeronInspector
import SwiftUI
import UniformTypeIdentifiers

struct PhoneRunInspector: View {
    @Bindable var store: DebuggerStore
    let id: String
    @State private var caseRun: DebuggerRunTrace?
    @State private var openedRun: String?

    var body: some View {
        List {
            if openedRun == id, let run = store.selectedRun, run.id == id {
                Section {
                    InspectorRunLabel(run: run.summary)
                    ModelBillView(run: run)
                    LabeledContent("Verification", value: run.verification ?? "Not recorded")
                    DisclosureGroup("Identifiers") {
                        identifiers(run).font(.footnote.monospaced()).textSelection(.enabled)
                    }
                }
                Section {
                    NavigationLink {
                        InspectorPage(title: "Compare runs") { DebuggerComparisonView(store: store) }
                    } label: {
                        Label("Compare runs", systemImage: "rectangle.split.2x1")
                    }
                    Button { caseRun = run } label: {
                        Label("Regression cases", systemImage: "checklist")
                    }
                    .sheet(item: $caseRun) { selected in
                        RegressionCaseSheet(store: store, runID: selected.id)
                    }
                    RunExports(store: store)
                }
                Section {
                    Picker("Inspector", selection: $store.inspectorPane) {
                        ForEach(DebuggerInspectorPane.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    switch store.inspectorPane {
                    case .steps: steps
                    case .spans: spans
                    case .replay: replay
                    }
                }
            } else {
                InspectorStatus(state: store.runState) { await store.selectRun(id) }
            }
        }
        .navigationTitle("Run details")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: id) {
            guard openedRun != id || store.selectedRun?.id != id else { return }
            await store.selectRun(id)
            if !Task.isCancelled { openedRun = id }
        }
        .refreshable { await store.selectRun(id) }
    }

    @ViewBuilder
    private func identifiers(_ run: DebuggerRunTrace) -> some View {
        Text("Run \(run.id)")
        if !run.sessionId.isEmpty { Text("Session \(run.sessionId)") }
        Text("Trace \(run.otelTraceId)")
    }

    @ViewBuilder private var steps: some View {
        if store.steps.isEmpty { Text("No steps recorded.").foregroundStyle(Look.ink2) }
        ForEach(store.orderedSteps) { step in
            NavigationLink {
                StepDetails(store: store, id: step.id)
            } label: {
                StepLabel(step: step)
            }
        }
    }

    @ViewBuilder private var spans: some View {
        let longest = store.spans.compactMap(\.latencyMs).max() ?? 0
        if store.spans.isEmpty { Text("No spans recorded.").foregroundStyle(Look.ink2) }
        ForEach(store.spanNodes) { node in
            let span = node.span
            VStack(alignment: .leading, spacing: 6) {
                EventLabel(title: span.name, kind: "\(span.kind) · \(span.operation)", status: span.status,
                           latency: span.latencyMs, tainted: span.tainted, decision: span.decision)
                if let latency = span.latencyMs, longest > 0 {
                    ProgressView(value: Double(max(latency, 0)), total: Double(longest)).accessibilityHidden(true)
                }
                UsageLabel(model: span.model, provider: span.provider, usage: span.usage)
                if let preview = span.preview, !preview.isEmpty { Text(preview).font(.footnote).foregroundStyle(Look.ink2) }
                if let error = span.error, !error.isEmpty { Text(error).font(.footnote).foregroundStyle(Look.danger) }
            }
            .padding(.leading, CGFloat(min(node.depth, 5)) * 10)
            .accessibilityElement(children: .combine)
            .accessibilityHint("Span depth \(node.depth)")
        }
    }

    @ViewBuilder private var replay: some View {
        Text("Replay reads the saved steps in order without running tools or calling a model.")
            .font(.footnote).foregroundStyle(Look.ink2)
        if let replay = store.replay {
            Text("\(replay.steps.count) recorded steps").font(.headline)
            ForEach(replay.steps) { step in
                EventLabel(title: step.name, kind: "#\(step.seq) · \(step.kind)", status: step.status,
                           latency: step.latencyMs, tainted: step.tainted, decision: step.decision)
            }
        } else if store.replayState == .idle {
            Button("Load replay") { Task { await store.loadReplay() } }
        } else {
            InspectorStatus(state: store.replayState) { await store.loadReplay() }
        }
    }
}

private struct StepLabel: View {
    let step: DebuggerStep

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            EventLabel(title: step.name, kind: "#\(step.seq) · \(step.kind)", status: step.status,
                       latency: step.latencyMs, tainted: step.tainted, decision: step.decision)
            UsageLabel(model: step.model, provider: step.provider, usage: step.usage)
        }
        .accessibilityElement(children: .combine)
    }
}

private struct EventLabel: View {
    let title: String
    let kind: String
    let status: String
    let latency: Int64?
    let tainted: Bool
    let decision: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.headline)
            Text([kind, status, latency.map { "\($0) ms" }].compactMap { $0 }.joined(separator: " · "))
                .foregroundStyle(status == "error" ? Look.danger : Look.ink2)
            if tainted { Label("Outside content", systemImage: "exclamationmark.shield").foregroundStyle(Look.outside) }
            if let value = DebuggerBadge.decisionLabel(decision) { Text("Decision · \(value)") }
        }
        .font(.footnote)
    }
}

private struct UsageLabel: View {
    let model: String?
    let provider: String?
    let usage: DebuggerUsage?

    var body: some View {
        let route = [provider, model].compactMap { $0 }.joined(separator: " · ")
        Group {
            if !route.isEmpty { Text(route) }
            if let usage {
                Text("\(usage.promptTokens) tokens in · \(usage.completionTokens) out")
                if usage.cacheReadTokens > 0 || usage.cacheCreationTokens > 0 {
                    Text("Cache · \(usage.cacheReadTokens) read · \(usage.cacheCreationTokens) written")
                }
            }
        }
        .font(.footnote).foregroundStyle(Look.ink2)
    }
}

private struct StepDetails: View {
    let store: DebuggerStore
    let id: String

    var body: some View {
        InspectorPage(title: "Step details") {
            InspectorStatus(state: store.stepState) { await store.selectStep(id) }
            if let step = store.selectedStep, step.id == id {
                if store.stepState.error != nil { Text("Showing the step saved with the run.").font(.footnote) }
                StepLabel(step: step)
                if let error = step.error, !error.isEmpty {
                    Text(error).foregroundStyle(Look.danger).textSelection(.enabled)
                }
                Text("Input").font(.headline)
                CodeBox(text: step.input?.pretty ?? "None recorded", wraps: true).textSelection(.enabled)
                Text("Output").font(.headline)
                CodeBox(text: step.output?.pretty ?? "None recorded", wraps: true).textSelection(.enabled)
            }
        }
        .task(id: id) { await store.selectStep(id) }
    }
}

private struct RunExports: View {
    let store: DebuggerStore
    @State private var preparing: Task<Void, Never>?
    @State private var file: DebuggerExport?
    @State private var saving = false

    private var currentFile: DebuggerExport? {
        guard let file, store.isCurrent(file) else { return nil }
        return file
    }

    var body: some View {
        Menu {
            Button("Save snapshot") { prepare(.snapshot) }
            Button("Save OTLP") { prepare(.otlp) }
            Button("Copy snapshot") { prepare(.snapshot, copy: true) }
            Button("Copy OTLP") { prepare(.otlp, copy: true) }
        } label: {
            Label("Export JSON", systemImage: "square.and.arrow.up")
        }
        .disabled(preparing != nil || saving)
        .fileExporter(isPresented: $saving, document: currentFile.map { DebuggerJSONDocument(text: $0.text) },
                      contentType: .json, defaultFilename: currentFile?.filename) { result in
            defer { file = nil }
            guard let currentFile else { return }
            switch result {
            case .success: store.noteExport("Saved \(currentFile.filename).")
            case .failure(let error): store.failExport(error)
            }
        }
        .onChange(of: currentFile?.id) {
            if currentFile == nil { saving = false; file = nil }
        }
        .onDisappear { preparing?.cancel() }
        if preparing != nil { ProgressView("Preparing export") }
        if let error = store.exportError { Text(error).foregroundStyle(Look.danger) }
        if !store.exportNote.isEmpty { Text(store.exportNote).foregroundStyle(Look.ok) }
    }

    private func prepare(_ kind: DebuggerExportKind, copy: Bool = false) {
        preparing = Task {
            defer { preparing = nil }
            do {
                let export = try await store.export(kind)
                guard !Task.isCancelled, store.isCurrent(export) else { return }
                if copy {
                    UIPasteboard.general.setItems([[UTType.utf8PlainText.identifier: export.text]], options: [.localOnly: true])
                    store.noteExport(kind == .otlp ? "Copied OTLP JSON." : "Copied snapshot JSON.")
                } else {
                    file = export
                    saving = true
                }
            } catch { store.failExport(error) }
        }
    }
}
#endif
