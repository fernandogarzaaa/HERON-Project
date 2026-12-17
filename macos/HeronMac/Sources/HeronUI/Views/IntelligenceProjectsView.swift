import SwiftUI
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
                Text("Projects").font(.title2)
                Spacer()
                Button("Done") { dismiss() }
            }
            Text("Keep decisions, constraints and references with a project. Confirmed global memories remain shared across every project.")
                .foregroundStyle(.secondary)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(store.projects) { project in
                        HStack {
                            Button(project.name + (project.archived ? " · Archived" : "")) {
                                editingID = project.id; name = project.name; summary = project.summary
                                Task { await store.loadContext(project: project.id) }
                            }
                            Spacer()
                            Button(project.archived ? "Restore" : "Archive") {
                                Task { await store.saveProject(id: project.id, name: project.name, summary: project.summary, archived: !project.archived) }
                            }
                        }
                    }
                    Divider()
                    Text(editingID == nil ? "New project" : "Edit project").font(.headline)
                    TextField("Name", text: $name)
                    TextField("Purpose and background", text: $summary, axis: .vertical).lineLimit(2...5)
                    HStack {
                        Button("Save project") { Task { await store.saveProject(id: editingID, name: name, summary: summary); if store.error == nil { editingID = store.selectedProject } } }
                            .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        Button("New project") { editingID = nil; name = ""; summary = "" }
                    }
                    if let id = editingID {
                        Divider()
                        Text("Project context").font(.headline)
                        ForEach(store.context.filter { $0.project_id == id }) { entry in
                            VStack(alignment: .leading) {
                                Text(entry.kind.rawValue.replacingOccurrences(of: "_", with: " ").capitalized).font(.caption)
                                Text(entry.content).textSelection(.enabled)
                                if let ref = entry.source_ref { Text(ref).font(.caption).foregroundStyle(.secondary) }
                                Button("Remove") { Task { await store.deleteContext(project: id, entry: entry.id) } }
                            }
                        }
                        Picker("Kind", selection: $kind) {
                            ForEach(ProjectContextEntry.Kind.allCases, id: \.self) { Text($0.rawValue.replacingOccurrences(of: "_", with: " ").capitalized).tag($0) }
                        }
                        TextField("Decision, constraint, reference or question", text: $content, axis: .vertical).lineLimit(2...5)
                        TextField("Source reference (optional)", text: $source)
                        Button("Add context") { Task { await store.addContext(project: id, kind: kind, content: content, source: source.isEmpty ? nil : source); if store.error == nil { content = ""; source = "" } } }
                            .disabled(content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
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
}
