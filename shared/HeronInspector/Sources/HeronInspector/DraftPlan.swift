#if os(macOS) || os(iOS)
import HeronText
import SwiftUI
import UniformTypeIdentifiers

private struct PlanDocument: FileDocument {
    static let readableContentTypes: [UTType] = [.plainText]
    let bytes: Data

    init(_ text: String) { bytes = Data(text.utf8) }

    init(configuration: ReadConfiguration) throws {
        guard let bytes = configuration.file.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
        self.bytes = bytes
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: bytes)
    }
}

struct DraftPlan: View {
    @Binding var drafts: [NoteDraft]
    @Binding var edited: Bool
    let highlight: (ScanRow) -> Void
    @State private var copy: PlanDocument?
    @State private var exporting = false
    @State private var notice: String?

    private var changes: Binding<[NoteDraft]> {
        Binding(get: { drafts }, set: { drafts = $0; edited = true; notice = nil })
    }

    var body: some View {
        if drafts.isEmpty {
            Text("No list items found. In Find on page, use the plus button beside any line to draft a step.")
                .foregroundStyle(.secondary)
        } else {
            Text("Compare each draft with the words read from the page. Choose dates yourself. Only reviewed steps go in the text file.")
                .font(HeronText.subheadline).foregroundStyle(.secondary)
            LazyVStack(alignment: .leading, spacing: 18) {
                ForEach(changes) { $draft in
                    DraftStep(draft: $draft, highlight: highlight)
                    Divider()
                }
            }
            let text = NoteDraft.plan(drafts)
            Button(words: "Save reviewed steps as text…") {
                if let text {
                    copy = PlanDocument(text)
                    exporting = true
                }
            }
            .buttonStyle(.borderedProminent)
            .disabled(text == nil)
            .fileExporter(isPresented: $exporting, document: copy,
                          contentType: .plainText, defaultFilename: "Reviewed notes") { result in
                copy = nil
                switch result {
                case .success:
                    notice = "Reviewed steps saved. No tasks were created."
                    if drafts.allSatisfy(\.included) { edited = false }
                case .failure:
                    notice = "The file was not saved. Check the destination and try again."
                }
            }
            .onChange(of: exporting) { if !exporting { copy = nil } }
            if let notice { Text(notice).font(HeronText.footnote).foregroundStyle(.secondary) }
            Text("This saves a file at the location you choose. It never starts tasks or sends messages.")
                .font(HeronText.footnote).foregroundStyle(.secondary)
        }
    }
}

private struct DraftStep: View {
    @Binding var draft: NoteDraft
    let highlight: (ScanRow) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button { highlight(draft.source) } label: {
                VStack(alignment: .leading, spacing: 4) {
                    Label("Source · Row \(draft.id)", systemImage: "scope").font(HeronText.caption.weight(.medium)).foregroundStyle(.tint)
                    Text(verbatim: draft.source.text).font(HeronText.subheadline).multilineTextAlignment(.leading)
                    if draft.source.uncertain {
                        Label("Check the original words", systemImage: "exclamationmark.triangle").font(HeronText.caption)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            TextField("Draft step", text: $draft.title, axis: .vertical)
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel("Draft for row \(draft.id)")
            if let date = draft.due {
                DatePicker("Due", selection: Binding(get: { date }, set: { draft.due = $0 }), displayedComponents: .date)
                Button(words: "Remove date") { draft.due = nil }
            } else {
                Button(words: "Add a date") { draft.due = .now }
            }
            Toggle("Reviewed · Include in plan", isOn: $draft.included)
                .disabled(draft.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }
}
#endif
