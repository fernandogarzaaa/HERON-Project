import AppKit
import HeronCore
import HeronInspector
import SwiftUI
import UniformTypeIdentifiers

struct RunHandoffSheet: View {
    let run: DebuggerRunTrace
    let client: any CoreClientProtocol
    @Environment(\.dismiss) private var dismiss
    @State private var handoff: RunHandoff?
    @State private var expected = ""
    @State private var decisions = ""
    @State private var redacted = false
    @State private var busy = false
    @State private var message = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Run handoff").font(HeronFont.title2.bold())
                Spacer()
                Button("Refresh") { Task { await refresh() } }.disabled(busy)
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction).disabled(busy)
            }
            Text("Reads checks on the linked pull request. Only the redacted preview can be saved. It keeps short commit IDs and counts, and leaves out names, notes and trace contents.")
                .foregroundStyle(.secondary)
            if !redacted {
                Group {
                    TextField("Expected check names, one per line", text: $expected, axis: .vertical)
                    TextField("Other open decisions, one per line", text: $decisions, axis: .vertical)
                }
                .lineLimit(2...4)
                .textFieldStyle(.roundedBorder)
                .disabled(busy)
            }
            Picker("Preview", selection: $redacted) {
                Text("Local note").tag(false)
                Text("Redacted copy").tag(true)
            }.pickerStyle(.segmented).disabled(busy)
            ScrollView {
                if let handoff {
                    Text(verbatim: handoff.note(expected: expected, decisions: decisions, redacted: redacted))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                }
            }
            HStack {
                if busy { ProgressView().controlSize(.small) }
                Text(message).font(HeronFont.callout)
                Spacer()
                if redacted, let handoff {
                    Button("Save redacted copy…") { save(handoff) }.disabled(busy)
                }
            }
        }
        .padding(24)
        .frame(minWidth: 580, minHeight: 540)
        .interactiveDismissDisabled(busy)
        .task { await refresh() }
    }

    private func save(_ preview: RunHandoff) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.plainText]
        panel.nameFieldStringValue = "Run handoff.txt"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { await refresh(export: (preview, url)) }
    }

    private func refresh(export: (RunHandoff, URL)? = nil) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        message = "Checking the run and current commit…"
        handoff = nil
        guard let fresh = try? await RunHandoff.load(run, client: client), !Task.isCancelled else {
            message = "The run could not be verified. Nothing was saved."
            return
        }
        handoff = fresh
        message = ""
        if let (preview, url) = export {
            do {
                switch try fresh.saveRedacted(matching: preview, expected: expected, decisions: decisions, to: url) {
                case .saved: message = "Saved the redacted copy."
                case .changed: message = "Evidence changed. Review the updated copy before saving."
                case .cancelled: message = "Nothing was saved."
                }
            } catch {
                message = "Could not save the redacted copy."
            }
        }
    }
}
