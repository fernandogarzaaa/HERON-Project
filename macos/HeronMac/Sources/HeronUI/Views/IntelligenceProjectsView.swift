import SwiftUI
import HeronText
import HeronCore

struct IntelligenceProjectsView: View {
    @Bindable var store: IntelligenceStore
    @Environment(\.dismiss) private var dismiss
    @State private var editingID: Int?
    @State private var name = ""
    @State private var summary = ""
    @State private var kind: ProjectContextEntry.Kind = .decision
    @State private var content = ""
    @State private var source = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("Projects").font(HeronFont.plain(.title2))
                Spacer()
                Button(words: "Done") { dismiss() }
            }
            Text("Keep decisions, constraints and references with a project. Confirmed global memories remain shared across every project.")
                .foregroundStyle(.secondary)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(store.projects) { project in
                        HStack {
                            Button(words: project.name + (project.archived ? " · Archived" : "")) {
                                editingID = project.id; name = project.name; summary = project.summary
                                Task { await store.loadContext(project: project.id) }
                            }.disabled(store.busy)
                            Spacer()
                            Button(words: project.archived ? "Restore" : "Archive") {
                                Task { await store.saveProject(id: project.id, name: project.name, summary: project.summary, archived: !project.archived) }
                            }.disabled(store.busy)
                        }
                    }
                    Divider()
                    Text(editingID == nil ? "New project" : "Edit project").font(HeronFont.headline)
                    TextField("Name", text: $name)
                    TextField("Purpose and background", text: $summary, axis: .vertical).lineLimit(2...5)
                    HStack {
                        Button(words: "Save project") { Task { await save() } }
                            .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || store.busy)
                        Button(words: "New project") { editingID = nil; name = ""; summary = "" }
                    }
                    if let id = editingID {
                        Divider()
                        Text("Project context").font(HeronFont.headline)
                        ForEach(store.context.filter { $0.project_id == id }) { entry in
                            VStack(alignment: .leading) {
                                Text(entry.kind.rawValue.replacingOccurrences(of: "_", with: " ").capitalized).font(HeronFont.caption)
                                Text(entry.content).textSelection(.enabled)
                                if let ref = entry.source_ref { Text(ref).font(HeronFont.caption).foregroundStyle(.secondary) }
                                Button(words: "Remove") { Task { await store.deleteContext(project: id, entry: entry.id) } }.disabled(store.busy)
                            }
                        }
                        HPicker("Kind", selection: $kind) {
                            ForEach(ProjectContextEntry.Kind.allCases, id: \.self) { Text($0.rawValue.replacingOccurrences(of: "_", with: " ").capitalized).tag($0) }
                        }
                        TextField("Decision, constraint, reference or question", text: $content, axis: .vertical).lineLimit(2...5)
                        TextField("Source reference (optional)", text: $source)
                        Button(words: "Add context") { Task { await addContext(to: id) } }
                            .disabled(content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || store.busy)
                    }
                }
            }
            if let error = store.error { Text(error).foregroundStyle(.red).textSelection(.enabled) }
            if store.busy { ProgressView().controlSize(.small) }
        }
        .textFieldStyle(.roundedBorder)
        .padding(24).frame(width: 600, height: 540)
        .task { await store.load() }
    }

    private func save() async {
        let project = editingID
        guard let saved = await store.saveProject(id: project, name: name, summary: summary), editingID == project else { return }
        editingID = saved
    }

    /// Clears only what was saved. Words typed meanwhile stay.
    private func addContext(to project: Int) async {
        let (words, reference) = (content, source)
        guard await store.addContext(project: project, kind: kind, content: words, source: reference.isEmpty ? nil : reference) else { return }
        if content == words { content = "" }
        if source == reference { source = "" }
    }
}
