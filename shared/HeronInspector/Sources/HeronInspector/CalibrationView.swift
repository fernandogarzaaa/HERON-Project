#if os(iOS) || os(macOS)
import HeronText
import SwiftUI
import UniformTypeIdentifiers

public struct DebuggerJSONDocument: FileDocument {
    public static let readableContentTypes: [UTType] = [.json]
    private let data: Data

    public init(text: String) { data = Data(text.utf8) }

    public init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else {
            throw CocoaError(.fileReadCorruptFile)
        }
        self.data = data
    }

    public func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

@MainActor
public struct DebuggerCalibrationView: View {
    @Bindable private var store: DebuggerStore
    @State private var file: DebuggerExport?
    @State private var saving = false
    @State private var fileError: String?

    public init(store: DebuggerStore) { self.store = store }

    public var body: some View {
        InspectorSection(title: "Judge calibration") {
            VStack(alignment: .leading, spacing: 12) {
                Text("Compare human labels with judge decisions. Your Mac computes the report without contacting a provider.")
                    .font(HeronText.footnote).foregroundStyle(.secondary)
                if let eval = store.selectedEval {
                    SavedLabels(store: store, eval: eval).id(eval.id)
                }
                Text("Labelled examples (JSON)").font(HeronText.headline)
                TextEditor(text: $store.calibrationInput)
                    .font(HeronText.callout.monospaced())
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    #endif
                    .frame(minHeight: 110, maxHeight: 180)
                    .accessibilityLabel("Labelled examples as JSON")
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(.secondary.opacity(0.4)))
                Text(verbatim: #"[{"item_id":"case-1","human":true,"judge":false}]"#)
                    .font(HeronText.caption.monospaced()).foregroundStyle(.secondary)
                    .textSelection(.enabled)
                Button("Calculate agreement") {
                    fileError = nil
                    Task { await store.calibrate() }
                }
                .disabled(store.calibrationInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || store.calibrationState == .loading)
                if store.calibrationState == .loading { ProgressView("Comparing labels…") }
                if let error = store.calibrationError { Text(verbatim: error).foregroundStyle(.red) }
                if let report = store.calibration {
                    CalibrationResults(report: report)
                    Button("Export report…") { Task { await prepareExport() } }
                    Text("The file includes metrics and disagreement labels. It omits model output and critiques.")
                        .font(HeronText.footnote).foregroundStyle(.secondary)
                }
                if let fileError { Text(verbatim: fileError).foregroundStyle(.red) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 8)
        }
        .fileExporter(isPresented: $saving, document: file.map { DebuggerJSONDocument(text: $0.text) },
                      contentType: .json, defaultFilename: file?.filename) { result in
            defer { file = nil }
            guard let file, store.isCurrent(file) else { return }
            if case let .failure(error) = result { fileError = error.localizedDescription }
        }
        .onChange(of: store.calibrationJSON) { _, _ in
            saving = false
            file = nil
            fileError = nil
        }
    }

    private func prepareExport() async {
        do {
            let result = try await store.export(.calibration)
            guard store.isCurrent(result) else { return }
            fileError = nil
            file = result
            saving = true
        } catch is CancellationError {
            return
        } catch {
            fileError = error.localizedDescription
        }
    }
}

@MainActor
private struct SavedLabels: View {
    @Bindable var store: DebuggerStore
    let eval: DebuggerEvalRun
    private var labels: [Int: Bool] { store.savedLabels(for: eval) }
    @State private var error: String?

    private struct Label: Encodable {
        let item_id: String
        let human: Bool
        let judge: Bool
    }

    var body: some View {
        DisclosureGroup("Label the selected eval") {
            VStack(alignment: .leading, spacing: 10) {
                Text("Use each saved pass or fail as the judge’s decision. Skip any item you haven’t reviewed.")
                    .font(HeronText.footnote).foregroundStyle(.secondary)
                ForEach(Array(eval.results.enumerated()), id: \.offset) { index, item in
                    VStack(alignment: .leading) {
                        Text(verbatim: item.itemId)
                        if let error = item.error {
                            Text(verbatim: error).foregroundStyle(.secondary)
                        } else {
                            Text(item.passed ? "Judge passed" : "Judge failed").font(HeronText.caption)
                            Picker("Your label", selection: Binding<Bool?>(
                                get: { labels[index] },
                                set: { store.setSavedLabel($0, at: index, in: eval) }
                            )) {
                                Text("Skip").tag(nil as Bool?)
                                Text("Pass").tag(true as Bool?)
                                Text("Fail").tag(false as Bool?)
                            }
                            .pickerStyle(.segmented)
                            .accessibilityLabel("Your label for \(item.itemId)")
                        }
                    }
                }
                Button(store.calibrationInput.isEmpty ? "Use these labels" : "Replace JSON with these labels") {
                    do {
                        let rows = eval.results.enumerated().compactMap { index, item -> Label? in
                            guard let human = labels[index], item.error == nil else { return nil }
                            return Label(item_id: item.itemId, human: human, judge: item.passed)
                        }
                        let encoder = JSONEncoder()
                        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
                        store.calibrationInput = String(decoding: try encoder.encode(rows), as: UTF8.self)
                        error = nil
                    } catch let problem {
                        error = problem.localizedDescription
                    }
                }
                .disabled(labels.isEmpty || store.evalState == .loading)
                if let error { Text(verbatim: error).foregroundStyle(.red) }
            }
            .padding(.vertical, 6)
        }
    }
}

private struct CalibrationResults: View {
    let report: DebuggerCalibration

    private func rate(_ value: Double?) -> String {
        value?.formatted(.percent.precision(.fractionLength(0...1))) ?? "Undefined"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("\(report.n) labelled examples").font(HeronText.headline)
            LabeledContent("Agreement", value: rate(report.agreement))
            LabeledContent("Precision", value: rate(report.precision))
            LabeledContent("Recall", value: rate(report.recall))
            LabeledContent("True negative rate", value: rate(report.trueNegativeRate))
            LabeledContent("Cohen’s κ", value: report.kappa?.formatted(.number.precision(.fractionLength(0...3))) ?? "Undefined")
            Divider()
            let c = report.confusion
            LabeledContent("Both passed", value: c.tp.formatted())
            LabeledContent("Both failed", value: c.tn.formatted())
            LabeledContent("False positives", value: c.fp.formatted())
            LabeledContent("False negatives", value: c.fn.formatted())
            ForEach(Array(report.disagreements.enumerated()), id: \.offset) { _, item in
                Text("\(item.itemId) · \(item.human ? "Human passed, judge failed" : "Human failed, judge passed")")
                    .font(HeronText.callout)
            }
            ForEach(report.advice, id: \.self) { advice in
                Text(verbatim: advice).font(HeronText.footnote).foregroundStyle(.secondary)
            }
        }
        .monospacedDigit()
        .textSelection(.enabled)
    }
}
#endif
