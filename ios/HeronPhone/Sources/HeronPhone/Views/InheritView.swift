#if os(iOS)
import SwiftUI

/// Discover sessions from other AI tools on the paired computer, and continue them here.
struct InheritView: View {
    let model: PhoneModel
    let read: (String) -> Void
    var body: some View {
        ComputerSessions(model: model, read: read).id(model.chosen)
    }
}

private struct ComputerSessions: View {
    let model: PhoneModel
    let read: (String) -> Void
    @State private var store: PhoneInheritStore
    @Environment(\.dismiss) private var dismiss

    init(model: PhoneModel, read: @escaping (String) -> Void) {
        self.model = model
        self.read = read
        _store = State(initialValue: PhoneInheritStore(model: model))
    }

    private var ready: Bool { model.isDemo || model.status == .awake }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text("Find work you started in Claude Code, Codex, Cursor, OpenCode, Kilo or Cline, then continue it here.")
                        .foregroundStyle(Look.ink2)
                    if let found = store.found {
                        if !ready {
                            Text("Waiting for your computer to confirm which AI providers it uses.")
                                .font(.subheadline).foregroundStyle(Look.ink2)
                        }
                        Toggle("Find my sessions from other AI tools", isOn: Binding(get: { store.isOn }, set: { on in Task { await store.setOn(on) } }))
                            .disabled(store.busy || (!ready && !found.enabled))
                        Toggle("Ask before work moves to another account", isOn: Binding(get: { store.found?.onLimit == .ask }, set: { asks in Task { await store.setAsksFirst(asks) } }))
                            .disabled(store.busy || (!ready && found.enabled && found.onLimit == .ask))
                        Text(found.onLimit == .ask ? "At a usage limit, \(model.mainName) asks before switching accounts." : "At a usage limit, \(model.mainName) switches accounts automatically and tells you.")
                            .font(.subheadline).foregroundStyle(Look.ink2)
                    }
                }
                if let error = store.error {
                    Section {
                        Text(error).foregroundStyle(Look.danger)
                        Button("Try again") { Task { await store.discover() } }.disabled(store.busy)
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
                    if store.discovered != nil {
                        sources
                        sessions
                    } else if store.error == nil {
                        Section { ProgressView("Looking for sessions") }
                    }
                } else if store.found != nil {
                    Section { Text("Turn this on to see sessions from other AI tools.") }
                }
            }
            .navigationTitle("Import past AI sessions")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .refreshable { await store.discover() }
            .confirmationDialog("Let Heron read your sessions from other AI tools?", isPresented: Bindable(store).isAsking, titleVisibility: .visible) {
                Button("Turn on") { Task { await store.confirm() } }.disabled(!ready)
                Button("Cancel", role: .cancel) { store.isAsking = false }
            } message: {
                Text(PhoneInheritStore.consent.joined(separator: " "))
            }
            .confirmationDialog("Continue \(store.importAsk?.count ?? 0) sessions?", isPresented: Binding(get: { store.importAsk != nil }, set: { if !$0 { store.importAsk = nil } }),
                                titleVisibility: .visible, presenting: store.importAsk) { ask in
                Button("Continue \(ask.count) sessions") { Task { await store.importSessions(from: ask.source) } }.disabled(!ready)
                Button("Cancel", role: .cancel) {}
            } message: { _ in
                Text("Each one starts now with your AI provider, finished ones too, and counts toward your usage.")
            }
        }
        .modifier(Around(model: model))
        .task { await store.discover() }
    }

    private var sources: some View {
        Section("Sources on your computer") {
            if store.sources.isEmpty {
                Text("No other AI tools detected on your computer.").foregroundStyle(Look.ink2)
            } else {
                if let days = store.discovered?.days {
                    Text("Showing sessions from the last \(days) days. Import continues eligible sessions with your AI provider, including finished sessions.")
                        .font(.subheadline).foregroundStyle(Look.ink2)
                }
                ForEach(store.sources) { source in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(source.name).fontWeight(.semibold)
                        Text(source.readable ? source.countLine : "\(model.mainName) can see this tool but can't read its sessions yet.")
                            .font(.subheadline).foregroundStyle(Look.ink2)
                        if let preview = source.preview {
                            Text(preview.title).font(.subheadline).foregroundStyle(Look.ink2).lineLimit(1)
                        }
                        if source.readable {
                            Button(store.importing == source.id ? "Importing…" : "Import") {
                                Task { await store.startImport(from: source.id) }
                            }
                            .disabled(!ready || store.busy || !source.sessions.contains(where: \.canContinue))
                        }
                    }
                    .padding(.vertical, 4)
                }
                Button(store.importing == "*" ? "Importing…" : "Import every source") {
                    Task { await store.startImport() }
                }
                .disabled(!ready || store.busy || store.importable(from: nil).isEmpty)
            }
        }
    }

    private var sessions: some View {
        Section(store.showsFinished ? "Recent sessions" : "Unfinished sessions") {
            Toggle("Show finished sessions too", isOn: Binding(get: { store.showsFinished }, set: { shows in Task { await store.setShowsFinished(shows) } }))
            if store.sessions.isEmpty {
                Text(store.emptySessionsLine)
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
                                    if let id = await store.resume(session), store.isCurrent { read(id) }
                                }
                            }
                            .disabled(!ready || store.busy)
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
        }
    }
}
#endif
