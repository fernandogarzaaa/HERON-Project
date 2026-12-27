#if os(iOS)
import HeronInspector
import SwiftUI

struct PhoneDebuggerView: View {
    let model: PhoneModel

    var body: some View {
        Group {
            if let store = model.debugger {
                DebuggerLists(store: store, computer: model.computerName, demo: model.isDemo)
                    .id(ObjectIdentifier(store))
            } else if case .notPaired(let reason) = model.status {
                ContentUnavailableView("Pair this computer again", systemImage: "macbook.and.iphone", description: Text(reason))
            } else {
                ContentUnavailableView("Pair a computer", systemImage: "macbook.and.iphone",
                                       description: Text("Choose a computer in Settings to inspect its runs."))
            }
        }
        .navigationTitle("Agent debugger")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct DebuggerLists: View {
    @Bindable var store: DebuggerStore
    let computer: String
    let demo: Bool
    @State private var opened = false

    var body: some View {
        List {
            Section {
                Picker("Section", selection: $store.tab) {
                    ForEach(DebuggerTab.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                if store.tab == .runs {
                    Picker("Status", selection: $store.statusFilter) {
                        Text("All statuses").tag("")
                        ForEach(store.runStatuses, id: \.self) { Text($0).tag($0) }
                    }
                } else if !demo {
                    NavigationLink {
                        InspectorPage(title: "Judge calibration") { DebuggerCalibrationView(store: store) }
                    } label: {
                        Label("Judge calibration", systemImage: "checklist")
                    }
                }
            } footer: {
                Text(demo ? "Pair a computer to inspect its runs or calibrate a judge." : "Recorded on \(computer). Replay reads saved records without running tools or calling a model.")
            }
            if store.loadState == .loaded {
                switch store.tab {
                case .runs: runs
                case .evals: evals
                }
            } else {
                InspectorStatus(state: store.loadState) { await store.load() }
            }
        }
        .searchable(text: $store.search, placement: .navigationBarDrawer(displayMode: .always),
                    prompt: Text(store.tab == .runs ? "Search runs" : "Search evals"))
        .toolbar {
            Button("Refresh", systemImage: "arrow.clockwise") { Task { await store.load() } }
                .disabled(store.loadState == .loading)
        }
        .refreshable { await store.load() }
        .onChange(of: store.runStatuses) { _, statuses in
            if !statuses.contains(store.statusFilter) { store.statusFilter = "" }
        }
        .task {
            guard !opened else { return }
            await store.load()
            opened = !Task.isCancelled
        }
    }

    private var runs: some View {
        Section("Recent runs") {
            if store.showsEmptyRuns {
                Text(store.runs.isEmpty ? "No recorded runs yet." : "No runs match these filters.").foregroundStyle(Look.ink2)
            }
            ForEach(store.filteredRuns) { run in
                NavigationLink {
                    PhoneRunInspector(store: store, id: run.id)
                } label: {
                    InspectorRunLabel(run: run)
                }
            }
        }
    }

    private var evals: some View {
        Section("Saved evals") {
            if store.showsEmptyEvals {
                Text(store.evals.isEmpty ? "No saved evals yet." : "No evals match this search.").foregroundStyle(Look.ink2)
            }
            ForEach(store.filteredEvals) { eval in
                NavigationLink {
                    PhoneEvalInspector(store: store, id: eval.id)
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(eval.name.isEmpty ? eval.id : eval.name).font(.headline)
                        Text("\(eval.passed) passed · \(eval.failed) failed · \(eval.errors) errors").foregroundStyle(Look.ink2)
                        Text(JobWords.moment(Double(eval.started))).foregroundStyle(Look.ink2)
                    }
                    .font(.footnote)
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }
}

struct InspectorRunLabel: View {
    let run: DebuggerRunSummary

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(run.title.isEmpty ? run.id : run.title).font(.headline)
            Text("\(run.status) · \(JobWords.moment(Double(run.startedMs) / 1000))")
                .foregroundStyle(run.status == "error" || run.status == "cancelled" ? Look.danger : Look.ink2)
            Text([run.latencyMs.map { "\($0) ms" }, "\(run.stepCount) steps", "\(run.spanCount) spans"]
                .compactMap { $0 }.joined(separator: " · "))
                .foregroundStyle(Look.ink2)
            Text("\(run.inputTokens) tokens in · \(run.outputTokens) out").foregroundStyle(Look.ink2)
        }
        .font(.footnote)
        .accessibilityElement(children: .combine)
    }
}

struct InspectorStatus: View {
    let state: DebuggerLoadState
    let retry: () async -> Void

    var body: some View {
        switch state {
        case .idle, .loading:
            ProgressView("Loading").frame(maxWidth: .infinity)
        case .failed(let error):
            Text(error).foregroundStyle(Look.danger)
            Button("Try again") { Task { await retry() } }
        case .loaded:
            EmptyView()
        }
    }
}

struct InspectorPage<Content: View>: View {
    let title: String
    @ViewBuilder var content: () -> Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16, content: content)
                .frame(maxWidth: .infinity, alignment: .leading).padding(20)
        }
        .background(Look.window)
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }
}
#endif
