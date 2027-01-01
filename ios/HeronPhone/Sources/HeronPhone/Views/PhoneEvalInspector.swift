#if os(iOS)
import HeronInspector
import SwiftUI

struct PhoneEvalInspector: View {
    @Bindable var store: DebuggerStore
    let id: String

    var body: some View {
        List {
            if let eval = store.selectedEval, eval.id == id {
                Section {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(eval.name.isEmpty ? eval.id : eval.name).font(.headline)
                        Text("\(eval.passed) passed · \(eval.failed) failed · \(eval.errors) errors")
                        Text(JobWords.moment(Double(eval.started))).foregroundStyle(Look.ink2)
                        Text(eval.id).font(.footnote.monospaced()).foregroundStyle(Look.ink2).textSelection(.enabled)
                    }
                    NavigationLink {
                        InspectorPage(title: "Eval replay") { DebuggerEvalReplayView(store: store) }
                    } label: {
                        Label("Replay eval", systemImage: "play.circle")
                    }
                    NavigationLink {
                        InspectorPage(title: "Judge calibration") { DebuggerCalibrationView(store: store) }
                    } label: {
                        Label("Judge calibration", systemImage: "checklist")
                    }
                }
                comparison
                Section("Results") {
                    if eval.results.isEmpty { Text("No items recorded.").foregroundStyle(Look.ink2) }
                    ForEach(Array(eval.results.enumerated()), id: \.offset) { _, item in
                        EvalResult(item: item)
                    }
                }
            } else {
                InspectorStatus(state: store.evalState) { await store.selectEval(id) }
            }
        }
        .navigationTitle("Eval details")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: id) {
            if store.selectedEval?.id != id { await store.selectEval(id) }
        }
        .refreshable { await store.selectEval(id) }
    }

    private var comparison: some View {
        let others = store.evals.filter { $0.id != id }
        return Section("Compare evals") {
            if others.isEmpty {
                Text("Save another eval on your Mac to compare results.").foregroundStyle(Look.ink2)
            } else {
                Picker("Baseline", selection: $store.baselineEvalId) {
                    Text("Choose an eval").tag("")
                    ForEach(others) { other in
                        let date = JobWords.moment(Double(other.started))
                        Text(verbatim: "\(other.comparisonLabel(in: store.evals)) · \(date)")
                            .accessibilityLabel(Text(verbatim: "\(other.comparisonAccessibilityLabel), \(date)"))
                            .tag(other.id)
                    }
                }
                .pickerStyle(.navigationLink)
                Button("Compare") { Task { await store.loadEvalDiff() } }
                    .disabled(store.baselineEvalId.isEmpty || store.evalDiffState == .loading)
                if store.evalDiffState == .loading { ProgressView("Comparing") }
                if let error = store.evalDiffState.error { Text(error).foregroundStyle(Look.danger) }
                if let diff = store.evalDiff {
                    Text("\(diff.regressions.count) regressions · \(diff.improvements.count) improvements · \(diff.unchanged) unchanged")
                    ForEach(diff.coverageNotes, id: \.self) { note in
                        Text(verbatim: note).font(.footnote).foregroundStyle(Look.ink2)
                    }
                    ForEach(Array(diff.regressions.enumerated()), id: \.offset) { _, item in
                        Text("Now failing · \(item.itemId)").foregroundStyle(Look.danger)
                    }
                    ForEach(Array(diff.improvements.enumerated()), id: \.offset) { _, item in
                        Text("Now passing · \(item.itemId)").foregroundStyle(Look.ok)
                    }
                }
            }
        }
    }
}

private struct EvalResult: View {
    let item: DebuggerEvalItemResult

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(item.itemId).font(.headline)
            Text("\(item.error != nil ? "Error" : item.passed ? "Passed" : "Failed") · \(item.latencyText)")
                .foregroundStyle(item.passed && item.error == nil ? Look.ok : Look.danger)
            ForEach(Array(item.scores.enumerated()), id: \.offset) { _, score in
                Text("\(score.name) · \(score.value.formatted()) · \(score.passed ? "Passed" : "Failed")")
                if !score.reason.isEmpty { Text(score.reason).foregroundStyle(Look.ink2) }
            }
            if let error = item.error { Text(error).foregroundStyle(Look.danger) }
        }
        .font(.footnote)
        .textSelection(.enabled)
    }
}
#endif
