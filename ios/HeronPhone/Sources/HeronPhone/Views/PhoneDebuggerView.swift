import HeronInspector

struct SharedTrialWindow {
    let report: ModelTrialReport
    let hideAt: ContinuousClock.Instant

    init?(_ report: ModelTrialReport, started: ContinuousClock.Instant, now: ContinuousClock.Instant) {
        guard let seconds = report.remainingSeconds, (1...300).contains(seconds) else { return nil }
        let deadline = started.advanced(by: .seconds(min(seconds, 20)))
        guard deadline > now else { return nil }
        self.report = report
        hideAt = deadline
    }
}

#if os(iOS)
import SwiftUI

struct PhoneDebuggerView: View {
    let model: PhoneModel

    var body: some View {
        Group {
            if let store = model.debugger {
                DebuggerLists(store: store, model: model)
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

struct SharedTrialView: View {
    let store: DebuggerStore
    @Environment(\.scenePhase) private var phase
    @State private var window: SharedTrialWindow?
    @State private var loading = true
    @State private var attempt = 0

    var body: some View {
        ScrollView {
            if let window, phase == .active, store.mayDisplayTrial, window.hideAt > .now {
                ModelTrialResults(report: window.report).padding()
            } else if loading && phase == .active && store.mayDisplayTrial {
                ProgressView("Checking for a shared comparison…")
            } else {
                Text("No shared comparison available. Check the connection and the sharing choice on your Mac.").padding()
                if phase == .active, store.mayDisplayTrial {
                    Button("Check again") { attempt += 1 }
                        .buttonStyle(.bordered)
                }
            }
        }
        .navigationTitle("Model comparison")
        .task(id: phase == .active && store.mayDisplayTrial ? attempt : nil) {
            window = nil
            guard phase == .active, store.mayDisplayTrial else { return }
            loading = true
            while !Task.isCancelled {
                let started = ContinuousClock.now
                let fresh = try? await store.sharedTrial()
                guard !Task.isCancelled else { return }
                loading = false
                guard let fresh, store.mayDisplayTrial,
                      let next = SharedTrialWindow(fresh, started: started, now: .now) else {
                    window = nil
                    return
                }
                window = next
                let check = started.advanced(by: .seconds(15))
                guard check < next.hideAt else { return }
                do { try await ContinuousClock().sleep(until: check) } catch { return }
            }
        }
        .task(id: window?.hideAt) {
            guard let end = window?.hideAt else { return }
            do { try await ContinuousClock().sleep(until: end) } catch { return }
            guard !Task.isCancelled, window?.hideAt == end else { return }
            window = nil
        }
        .onDisappear { window = nil }
    }
}

private struct DebuggerLists: View {
    @Bindable var store: DebuggerStore
    let model: PhoneModel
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
                } else if !model.isDemo {
                    NavigationLink {
                        if model.status == .awake, model.debugger === store {
                            SharedTrialView(store: store)
                        } else {
                            ContentUnavailableView("Comparison unavailable", systemImage: "macbook.and.iphone",
                                                   description: Text("Reconnect to the paired Mac to check its shared comparison."))
                        }
                    } label: {
                        Label("Model comparison", systemImage: "rectangle.split.2x1")
                    }
                    NavigationLink {
                        InspectorPage(title: "Judge calibration") { DebuggerCalibrationView(store: store) }
                    } label: {
                        Label("Judge calibration", systemImage: "checklist")
                    }
                }
            } footer: {
                Text(model.isDemo ? "Pair a computer to inspect its runs or calibrate a judge." : "Recorded on \(model.computerName). Replay reads saved records without running tools or calling a model.")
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
                        Text(verbatim: eval.comparisonLabel(in: store.evals)).font(.headline)
                            .accessibilityLabel(Text(verbatim: eval.comparisonAccessibilityLabel))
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
