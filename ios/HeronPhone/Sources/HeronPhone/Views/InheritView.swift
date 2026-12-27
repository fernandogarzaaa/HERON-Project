#if os(iOS)
import SwiftUI

/// Discover sessions from other AI tools on the paired computer, and continue them here.
struct InheritView: View {
    let model: PhoneModel
    let read: (String) -> Void
    @State private var store: PhoneInheritStore
    @Environment(\.dismiss) private var dismiss

    init(model: PhoneModel, read: @escaping (String) -> Void) {
        self.model = model
        self.read = read
        _store = State(initialValue: PhoneInheritStore(model: model))
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text("Find work you started in Claude Code, Codex, Cursor, OpenCode, Kilo or Cline, then continue it here.")
                        .foregroundStyle(Look.ink2)
                    Toggle("Find my sessions from other AI tools", isOn: Binding(get: { store.isOn }, set: { on in Task { await store.setOn(on) } }))
                }
                if let error = store.error {
                    Section {
                        Text(error).foregroundStyle(Look.danger)
                        Button("Try again") { Task { await store.load(); await store.discover() } }
                    }
                }
                if let summary = store.summary {
                    Section { Text(summary) }
                }
                if store.loading && store.found == nil {
                    Section { HStack { ProgressView(); Text("Looking for sessions") } }
                } else if store.found == nil && store.error == nil {
                    Section { Text("Looking for the AI tools on your computer.") }
                } else if store.isOn {
                    sources
                    sessions
                } else if store.found != nil {
                    Section { Text("Turn this on to see sessions from other AI tools.") }
                }
            }
            .navigationTitle("Import past AI sessions")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .refreshable { await store.load(); await store.discover() }
            .confirmationDialog("Let Heron read your sessions from other AI tools?", isPresented: Bindable(store).isAsking, titleVisibility: .visible) {
                Button("Turn on") { Task { await store.confirm() } }
                Button("Cancel", role: .cancel) { store.isAsking = false }
            } message: {
                Text(PhoneInheritStore.consent.joined(separator: " "))
            }
        }
        .modifier(Around(model: model))
        .task {
            await store.load()
            await store.discover()
        }
    }

    private var sources: some View {
        Section("Sources on your computer") {
            if store.sources.isEmpty {
                Text("No sessions of other AI tools are on your computer.").foregroundStyle(Look.ink2)
            } else {
                ForEach(store.sources) { source in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(source.name).fontWeight(.semibold)
                        Text(source.readable ? "\(source.count) session\(source.count == 1 ? "" : "s")" : "Heron can see this tool, and can't read its sessions yet.")
                            .font(.subheadline).foregroundStyle(Look.ink2)
                        if let preview = source.preview {
                            Text(preview.title).font(.subheadline).foregroundStyle(Look.ink2).lineLimit(1)
                        }
                        if source.readable {
                            Button(store.importing == source.name ? "Importing…" : "Import") {
                                Task { await store.importSessions(from: source.name) }
                            }
                            .disabled(store.importing != nil || store.importable(from: source.name).isEmpty)
                        }
                    }
                    .padding(.vertical, 4)
                }
                Button(store.importing == "*" ? "Importing…" : "Import every source") {
                    Task { await store.importSessions() }
                }
                .disabled(store.importing != nil || store.importable(from: nil).isEmpty)
            }
        }
    }

    private var sessions: some View {
        Section(store.showsFinished ? "Recent sessions" : "Unfinished sessions") {
            Toggle("Show finished sessions too", isOn: Binding(get: { store.showsFinished }, set: { shows in Task { await store.setShowsFinished(shows) } }))
            if store.sessions.isEmpty {
                Text(store.showsFinished ? "There are no sessions from the last \(store.found?.days ?? 0) days." : "Nothing was left unfinished in the last \(store.found?.days ?? 0) days.")
                    .foregroundStyle(Look.ink2)
            } else {
                ForEach(store.sessions) { session in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(session.title).fontWeight(.semibold)
                        Text([session.tool, PhoneInheritStore.reason(session)].joined(separator: " · "))
                            .font(.subheadline).foregroundStyle(Look.ink2)
                        if store.continuing == session.key {
                            ProgressView()
                        } else if session.canContinue {
                            Button("Continue") {
                                Task {
                                    if let id = await store.resume(session) { read(id) }
                                }
                            }
                            .disabled(store.continuing != nil || store.importing != nil)
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
        }
    }
}
#endif
