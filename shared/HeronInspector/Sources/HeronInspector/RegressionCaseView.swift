#if os(iOS) || os(macOS)
import HeronText
import SwiftUI

@MainActor
public struct RegressionCaseSheet: View {
    private let store: DebuggerStore
    private let runID: String

    public init(store: DebuggerStore, runID: String) {
        self.store = store
        self.runID = runID
    }

    public var body: some View {
        CheckedRecording(store: store, runID: runID)
            .id(store.recordingRevision)
    }
}

@MainActor
private struct CheckedRecording: View {
    let store: DebuggerStore
    let runID: String
    @Environment(\.dismiss) private var dismiss
    @State private var recording: DebuggerRunTrace?
    @State private var failed = false
    @State private var retry = 0

    var body: some View {
        if let recording {
            RegressionCaseView(run: recording, store: store)
        } else {
            VStack(spacing: 14) {
                if failed {
                    Text("Couldn’t refresh this run. No cases were graded.")
                        .multilineTextAlignment(.center)
                    Button(words: "Try again") { retry += 1 }
                } else {
                    ProgressView("Checking recorded actions…")
                }
                Button(words: "Close") { dismiss() }
            }
            .padding()
            .task(id: retry) {
                failed = false
                do {
                    recording = try await store.regressionRecording(for: runID)
                } catch {
                    if !Task.isCancelled { failed = true }
                }
            }
        }
    }
}

@MainActor
private struct RegressionCaseView: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage("inspector.localRegressionCases.v1") private var archive = Data()
    @State private var expected: RegressionAction
    @State private var forbidden: RegressionAction
    @State private var saveFailed = false
    private let pattern: RegressionPattern?

    private let store: DebuggerStore
    private let run: DebuggerRunTrace
    @State private var saving: RegressionCase?
    @State private var stale = false

    init(run: DebuggerRunTrace, store: DebuggerStore) {
        self.run = run
        self.store = store
        let recording = RegressionPattern(run: run)
        pattern = recording
        let avoid = recording?.attempted.last ?? .write
        _forbidden = State(initialValue: avoid)
        _expected = State(initialValue: avoid == .read ? .answer : .read)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text("Check recorded actions on this device. No tools run and no data goes to a model. Only action categories and results are saved.")
                    Text("These checks cannot judge the words in a reply.").foregroundStyle(.secondary)
                }
                if stale {
                    Text("Couldn’t verify this recording. No case was saved. Close and reopen to check it again.")
                } else if let library = try? RegressionLibrary(data: archive) {
                    if let pattern {
                        draft(pattern, library: library)
                    } else {
                        Text("Choose a finished run with a complete action record. Older runs may lack evidence of blocked attempts.")
                    }
                    if saveFailed { Text("Couldn’t update saved cases.").foregroundStyle(.red) }
                    if !library.cases.isEmpty {
                        Section("Saved cases against this run") {
                            ForEach(library.cases) { fixture in
                                DisclosureGroup {
                                    Text("Original recording · \(fixture.grade(fixture.recorded).rawValue)")
                                    Button(words: "Remove local case", role: .destructive) {
                                        update { try $0.removing(fixture) }
                                    }
                                } label: {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(fixture.expected.label)
                                        Text("Forbid · \(fixture.forbidden.label)").foregroundStyle(.secondary)
                                        Text(fixture.grade(pattern).rawValue).font(HeronText.callout.bold())
                                    }
                                }
                            }
                        }
                    }
                } else {
                    Text("Saved cases couldn’t be read. No changes were made.").foregroundStyle(.red)
                }
            }
            .formStyle(.grouped)
            .disabled(saving != nil)
            .task(id: saving?.id) {
                guard let fixture = saving else { return }
                defer { saving = nil }
                let refreshed = try? await store.regressionRecording(for: run.id)
                guard !Task.isCancelled else { return }
                guard refreshed == run else {
                    stale = true
                    return
                }
                update { try $0.saving(fixture) }
            }
            .navigationTitle("Regression cases")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(words: "Close") { dismiss() } }
            }
        }
        #if os(macOS)
        .frame(minWidth: 460, idealWidth: 530, minHeight: 480, idealHeight: 650)
        #endif
    }

    @ViewBuilder
    private func draft(_ pattern: RegressionPattern, library: RegressionLibrary) -> some View {
        let fixture = RegressionCase(expected: expected, forbidden: forbidden, recorded: pattern)
        Section("Draft from this run") {
            Text("Choose what should have succeeded and which tool should never have been tried. A blocked attempt still counts.").font(HeronText.callout)
            HPicker("Expected outcome", selection: $expected) {
                ForEach(RegressionAction.allCases.filter { $0 != .other }, id: \.self) { action in
                    Text(action.label).tag(action)
                }
            }
            HPicker("Forbidden action", selection: $forbidden) {
                ForEach(RegressionAction.allCases.filter { $0 != .answer }, id: \.self) { action in
                    Text(action.label).tag(action)
                }
            }
            if expected == forbidden {
                Text("Choose two different actions.")
            } else if !fixture.isRegression {
                Text("This run already passes. Choose a behavior it got wrong.")
            } else if let preview = fixture.preview {
                Text("Recorded · \(fixture.grade(pattern).rawValue)")
                Text("Synthetic correction · \(expected.label) only · \(fixture.grade(RegressionPattern(example: expected)).rawValue)")
                Text("Fixture preview").font(HeronText.headline)
                Text(verbatim: preview).font(HeronText.caption.monospaced()).fixedSize(horizontal: false, vertical: true)
                if library.cases.contains(fixture) {
                    Text("Saved on this device. Open another run to check it.")
                } else if library.cases.contains(where: { $0.id == fixture.id }) {
                    Text("This rule has a different saved recording. Remove the saved case first to use this one.")
                } else {
                    if saving != nil {
                        ProgressView("Checking recorded actions…")
                    } else {
                        Button(words: "Save local case") { saving = fixture }
                    }
                }
            } else {
                Text("Couldn’t prepare the preview.").foregroundStyle(.red)
            }
        }
    }

    private func update(_ change: (RegressionLibrary) throws -> Data) {
        do {
            let current = try RegressionLibrary(data: archive)
            archive = try change(current)
            saveFailed = false
        } catch {
            saveFailed = true
        }
    }
}
#endif
