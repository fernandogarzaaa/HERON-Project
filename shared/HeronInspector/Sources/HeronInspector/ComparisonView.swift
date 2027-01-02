#if os(iOS) || os(macOS)
import HeronText
import SwiftUI

struct InspectorSection<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content

    var body: some View {
        #if os(iOS)
        content
        #else
        DisclosureGroup(title) { content }
        #endif
    }
}

@MainActor
public struct DebuggerComparisonView: View {
    @Bindable private var store: DebuggerStore

    public init(store: DebuggerStore) { self.store = store }

    public var body: some View {
        InspectorSection(title: "Compare runs") {
            VStack(alignment: .leading, spacing: 12) {
                let options = store.runs.filter { $0.id != store.selectedRunId }
                if options.isEmpty {
                    Text("Record another run to compare routing, tool calls and verification.")
                        .foregroundStyle(.secondary)
                } else {
                    HPicker("Baseline", selection: $store.baselineRunId) {
                        Text("Choose a run").tag("")
                        ForEach(options) { run in
                            Text(run.title.isEmpty ? run.id : "\(run.title) · \(run.id)").tag(run.id)
                        }
                    }
                    .pickerStyle(.menu)
                    Button(words: "Compare with this run") { Task { await store.loadRunDiff() } }
                        .disabled(store.baselineRunId.isEmpty || store.runDiffState == .loading)
                    if store.runDiffState == .loading {
                        ProgressView("Comparing runs…")
                    }
                    if let error = store.runDiffState.error { Text(verbatim: error).foregroundStyle(.red) }
                    if let diff = store.runDiff {
                        comparison(diff)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 8)
        }
    }

    @ViewBuilder private func comparison(_ diff: DebuggerRunDiff) -> some View {
        let a = diff.baseline
        let b = diff.candidate
        pair("Run", a.id, b.id)
        pair("Status", a.status, b.status)
        pair("Verification", verdict(a.verification), verdict(b.verification))
        pair("Total time", duration(a.latencyMs), duration(b.latencyMs))
        if let first = a.latencyMs, let second = b.latencyMs, first != second {
            Text("Selected run took \(abs(second - first)) ms \(second > first ? "longer" : "less").")
                .font(HeronText.footnote).foregroundStyle(.secondary)
        }
        if a.calls.isEmpty && b.calls.isEmpty {
            Text("Neither run recorded a call.").foregroundStyle(.secondary)
        } else {
            Text("Calls in recorded order").font(HeronText.headline)
            ForEach(0..<max(a.calls.count, b.calls.count), id: \.self) { index in
                let left = a.calls.indices.contains(index) ? a.calls[index] : nil
                let right = b.calls.indices.contains(index) ? b.calls[index] : nil
                pair("Call \(index + 1)", description(left), description(right))
            }
        }
    }

    private func pair(_ title: String, _ left: String, _ right: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title).fontWeight(.medium)
                if left != right && title != "Run" {
                    Label("Changed", systemImage: "arrow.left.arrow.right")
                        .font(HeronText.caption).foregroundStyle(.secondary)
                }
            }
            HStack(alignment: .top, spacing: 12) {
                column("Baseline", left)
                column("Selected", right)
            }
        }
    }

    private func column(_ label: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(HeronText.caption).foregroundStyle(.secondary)
            Text(verbatim: text).font(HeronText.callout).monospacedDigit()
                .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func verdict(_ kind: String?) -> String {
        guard let kind else { return "Not recorded" }
        return kind == "ok" ? "Passed" : kind.replacingOccurrences(of: "_", with: " ").capitalized
    }

    private func duration(_ ms: Int64?) -> String { ms.map { "\($0) ms" } ?? "Not recorded" }

    private func description(_ call: DebuggerCall?) -> String {
        guard let call else { return "No call" }
        var parts: [String] = []
        if call.kind == "model" {
            let changedModel = call.requestedModel != nil && call.requestedModel != call.model
            let changedProvider = call.requestedProvider != nil && call.requestedProvider != call.provider
            if changedModel || changedProvider {
                let request = [call.requestedModel, call.requestedProvider].compactMap { $0 }.joined(separator: " · ")
                parts.append("Requested \(request)")
            }
            parts.append(call.model ?? "Model not recorded")
            if let provider = call.provider, !provider.isEmpty { parts.append(provider) }
            parts.append(call.decision ?? "Route not recorded")
        } else {
            parts.append("Tool · \(call.name)")
        }
        parts.append("\(call.status) · \(duration(call.latencyMs))")
        if call.tainted { parts.append("Tainted") }
        return parts.joined(separator: "\n")
    }
}

@MainActor
public struct DebuggerEvalReplayView: View {
    @Bindable private var store: DebuggerStore
    @State private var position = 0

    public init(store: DebuggerStore) { self.store = store }

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button(words: "Replay saved scores") {
                position = 0
                Task { await store.loadEvalReplay() }
            }
            .disabled(store.evalReplayState == .loading)
            Text("Walk through the recording. No model or tool runs.")
                .font(HeronText.footnote).foregroundStyle(.secondary)
            if store.evalReplayState == .loading { ProgressView("Loading scores…") }
            if let error = store.evalReplayState.error { Text(verbatim: error).foregroundStyle(.red) }
            if let replay = store.evalReplay {
                if replay.results.isEmpty {
                    Text("No items were scored.")
                } else if replay.results.indices.contains(position) {
                    let item = replay.results[position]
                    Text("Item \(position + 1) of \(replay.results.count)").font(HeronText.headline)
                    Text(verbatim: item.itemId).textSelection(.enabled)
                    Text("\(item.error == nil ? (item.passed ? "Passed" : "Failed") : "Error") · \(item.latencyText)")
                        .monospacedDigit()
                    if let error = item.error { Text(verbatim: error) }
                    ForEach(Array(item.scores.enumerated()), id: \.offset) { _, score in
                        Text("\(score.name) · \(score.value.formatted()) · \(score.passed ? "Passed" : "Failed")")
                        Text(verbatim: score.reason).foregroundStyle(.secondary)
                    }
                    HStack {
                        Button(words: "Previous") { position -= 1 }.disabled(position == 0)
                        Button(words: "Next") { position += 1 }.disabled(position + 1 == replay.results.count)
                    }
                }
            }
        }
        .onChange(of: store.selectedEvalId) { _, _ in position = 0 }
    }
}
#endif
