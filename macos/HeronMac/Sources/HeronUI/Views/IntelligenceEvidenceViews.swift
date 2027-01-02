import SwiftUI
import HeronText
import HeronCore

struct MemoryExplanationView: View {
    let client: any CoreClientProtocol
    let memoryID: Int
    let agentName: String
    @Environment(\.dismiss) private var dismiss
    @State private var explanation: IntelligenceJSON?
    @State private var error: String?
    /// The core's history is a list of earlier wordings as plain strings.
    static func historyText(_ item: IntelligenceJSON) -> String { item.text ?? item["content"].text ?? item.formatted }
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack { Text("Why \(agentName) remembers this").font(HeronFont.plain(.title2)); Spacer(); Button(words: "Done") { dismiss() } }
            if let explanation {
                Text(explanation["memory"]["content"].text ?? "Memory unavailable").textSelection(.enabled)
                LabeledContent("Basis", value: explanation["basis"].text?.replacingOccurrences(of: "_", with: " ").capitalized ?? "Unavailable")
                LabeledContent("Source label", value: explanation["memory"]["source"].text ?? "Unavailable")
                Text("A source label describes where a memory came from. It is not a link to supporting evidence.").font(HeronFont.caption).foregroundStyle(.secondary)
                Divider()
                Text("Evidence").font(HeronFont.headline)
                if explanation["evidence_refs"].values.isEmpty { Text("Supporting evidence unavailable").foregroundStyle(.secondary) }
                ForEach(Array(explanation["evidence_refs"].values.enumerated()), id: \.offset) { _, reference in Text(reference.text ?? reference.formatted).textSelection(.enabled) }
                Text("History").font(HeronFont.headline)
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        if explanation["history"].values.isEmpty { Text("No revision history is available.").foregroundStyle(.secondary) }
                        ForEach(Array(explanation["history"].values.enumerated()), id: \.offset) { _, item in
                            Text(Self.historyText(item)).textSelection(.enabled)
                        }
                    }
                }
                Text("Use Edit or Confirm on the memory to correct it. Editing does not silently confirm it.").font(HeronFont.caption)
            } else if let error { Text(error).foregroundStyle(.red) } else { ProgressView() }
        }
        .padding(24).frame(width: 580, height: 500)
        .task {
            do { explanation = try JSONDecoder().decode(IntelligenceJSON.self, from: await client.intelligence(.explanation(memoryID))) }
            catch { self.error = error.localizedDescription }
        }
    }
}

struct IntelligenceTriggerView: View {
    let client: any CoreClientProtocol
    let agentName: String
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var kind = "file"
    @State private var pattern = ""
    @State private var prompt = ""
    @State private var error: String?
    @State private var created = false
    @State private var busy = false
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack { Text("New event trigger").font(HeronFont.plain(.title2)); Spacer(); Button(words: "Done") { dismiss() } }
            Text("Prepare an automation for a matching event. It starts paused. Review its permissions and turn it on in Schedules.").foregroundStyle(.secondary)
            Form {
                TextField("Name", text: $name)
                HPicker("Event source", selection: $kind) { ForEach(["file", "email", "calendar", "message"], id: \.self) { Text($0.capitalized).tag($0) } }
                TextField("Matching pattern (optional)", text: $pattern)
                if kind == "file" {
                    Text("Leave the pattern blank to match any file in your working folder.").font(HeronFont.caption).foregroundStyle(.secondary)
                }
                TextField("What should \(agentName) do?", text: $prompt, axis: .vertical).lineLimit(3...6)
            }
            if let error { Text(error).foregroundStyle(.red) }
            if created { Label("Created paused. Enable it in Schedules when ready.", systemImage: "pause.circle") }
            Button(words: busy ? "Creating…" : "Create paused trigger") {
                busy = true; error = nil
                Task {
                    defer { busy = false }
                    do { _ = try await client.intelligence(.createTrigger(name: name, kind: kind, pattern: pattern, prompt: prompt)); created = true }
                    catch { self.error = error.localizedDescription }
                }
            }.disabled(!Self.canCreate(name: name, prompt: prompt, busy: busy, created: created))
        }.padding(24).frame(width: 580, height: 440)
    }
    static func canCreate(name: String, prompt: String, busy: Bool, created: Bool) -> Bool {
        !busy && !created && !name.isEmpty && !prompt.isEmpty
    }
}
