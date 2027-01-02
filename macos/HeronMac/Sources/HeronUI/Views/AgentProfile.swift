import SwiftUI
import HeronText
import HeronCore

/// Everything about one agent, Heron included: who it is, its AI provider and model, what to change about it,
/// its parts in rows that open, what it did lately, and sharing or archiving it.
struct AgentProfileView: View {
    @Bindable var model: AppModel
    let agentID: String
    @State private var models: ModelMenuStore
    @State private var showsAccounts = false
    @State private var confirmsArchive = false
    @Environment(\.heronTheme) private var theme

    /// `models` is a list that was loaded before; pictures pass one, because they are drawn at once.
    init(model: AppModel, agentID: String, models: ModelMenuStore? = nil) {
        self.model = model
        self.agentID = agentID
        _models = State(initialValue: models ?? ModelMenuStore(client: model.teams.client))
    }

    private var store: AgentsStore { model.agents }
    private var desk: AgentDeskStore { model.desk }
    private var agent: NamedAgent? { store.agents.first { $0.id == agentID } }
    private var desktop: PermissionMode { model.state?.mode ?? .ask }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s3) {
            HStack {
                Spacer()
                Button(words: "Close") { desk.sheet = nil }.keyboardShortcut(.cancelAction)
            }
            HScroll {
                VStack(alignment: .leading, spacing: Spacing.s5) {
                    if let agent {
                        content(agent)
                    } else {
                        Text("That agent is no longer here.").foregroundStyle(theme.ink2)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            // Outside the part that scrolls, so the sheet's edge never cuts them.
            if let agent, !agent.isDefault { actions(agent) }
        }
        .padding(Spacing.s6)
        .frame(width: 580, height: 660)
        .task(id: agentID) {
            if let agent { store.beginEdit(agent, desktop: desktop) }
            await store.work.load(.agent(agentID))
            await desk.loadRecent(agentID)
            await model.teams.load()
            if model.settings.voiceListing == nil { await model.settings.loadVoice() }
        }
        .onChange(of: desktop) { _, mode in store.draftCeiling = store.draftCeiling.clamped(to: mode) }
        .onDisappear { if store.editingID == agentID { store.cancelEdit() } }
        .sheet(isPresented: $showsAccounts) { AgentAccountsSheet(model: model) }
        .confirmationDialog("Archive \(agent?.name ?? "this agent")?", isPresented: $confirmsArchive, titleVisibility: .visible) {
            Button("Archive", role: .destructive) { archive() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("You can bring it back from Archived agents. Conversations you already had stay.")
        }
    }

    @ViewBuilder private func content(_ agent: NamedAgent) -> some View {
        header(agent)
        AgentAIPickers(model: model, agent: agent, models: models, onConnect: { showsAccounts = true })
        if !agent.isDefault { AgentChangeBox(model: model, agent: agent) }
        AgentProfileRows(model: model, agent: agent)
        recentWork
    }

    private func header(_ agent: NamedAgent) -> some View {
        let status = AgentDeskStore.status(of: agent, office: model.office.now, voices: store.voices,
                                           sessions: model.chat.sessions, accounts: model.teams.accounts.accounts)
        let title = agent.isDefault ? "Your main agent" : agent.identity.title.isEmpty ? "No job title yet" : agent.identity.title
        return VStack(alignment: .leading, spacing: Spacing.s3) {
            HStack(alignment: .center, spacing: Spacing.s4) {
                AgentPortrait(look: model.looks.look(of: agent.id) ?? (agent.isDefault ? model.looks.shown.heron : AgentLook()), size: 96)
                VStack(alignment: .leading, spacing: Spacing.s1) {
                    Text(agent.name).font(HeronFont.title2).foregroundStyle(theme.ink).accessibilityAddTraits(.isHeader)
                    Text(title).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
                    if agent.borrowed { FromOtherTag() }
                    AgentStatusLine(status: status)
                }
                Spacer(minLength: 0)
            }
            HStack(spacing: Spacing.s2) {
                Button { call(agent) } label: { Label("Call", systemImage: "phone") }
                    .buttonStyle(HButtonStyle(.secondary))
                    .disabled(model.call.isOn || model.call.isConnecting)
                    .help("Talk with \(agent.name) out loud")
                    .accessibilityLabel("Call \(agent.name)")
                Button("Open chat") { openChat(agent) }
                    .buttonStyle(HButtonStyle(.secondary))
                    .accessibilityLabel("Open chat with \(agent.name)")
                if status.kind == .waiting, let session = status.session {
                    Button("Review") { review(session) }
                        .buttonStyle(HButtonStyle(.primary))
                        .accessibilityLabel("Review what \(agent.name) asks")
                }
            }
        }
    }

    @ViewBuilder private var recentWork: some View {
        if let rows = desk.recent[agentID], !rows.isEmpty {
            VStack(alignment: .leading, spacing: Spacing.s2) {
                SectionLabel("Recent work")
                RowGroup {
                    ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                        if index > 0 { RowDivider() }
                        recentRow(row)
                    }
                }
            }
        }
    }

    private func recentRow(_ row: AgentRecent) -> some View {
        let title = row.title.isEmpty ? "Untitled" : row.title
        let when = row.busy ? "Working" : Date(timeIntervalSince1970: TimeInterval(row.at)).formatted(date: .abbreviated, time: .shortened)
        return Button {
            desk.sheet = nil
            Task { await model.openConversation(row.id) }
        } label: {
            HStack(spacing: Spacing.s3) {
                Text(title).foregroundStyle(theme.ink).lineLimit(1)
                Spacer(minLength: Spacing.s2)
                Text(when).font(HeronFont.callout).foregroundStyle(theme.ink2)
            }
            .padding(.horizontal, Spacing.s4)
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Open \(title), \(when)")
    }

    private func actions(_ agent: NamedAgent) -> some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            HStack(spacing: Spacing.s2) {
                Button("Share…") { share(agent) }
                    .buttonStyle(HButtonStyle(.secondary))
                    .disabled(model.jobs.isBusy)
                    .accessibilityLabel("Share \(agent.name)")
                Button("Archive…") { confirmsArchive = true }
                    .buttonStyle(HButtonStyle(.secondary))
                    .accessibilityLabel("Archive \(agent.name)")
            }
            if let error = store.saveError {
                Text(error).font(HeronFont.callout).foregroundStyle(theme.danger).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func call(_ agent: NamedAgent) {
        desk.sheet = nil
        Task { await model.startCall(with: agent) }
    }

    private func openChat(_ agent: NamedAgent) {
        desk.sheet = nil
        model.openChat(with: agent)
    }

    private func review(_ session: String) {
        desk.sheet = nil
        Task { await model.reviewWaiting(session) }
    }

    /// The profile closes first: the share sheet opens from the page.
    private func share(_ agent: NamedAgent) {
        desk.sheet = nil
        Task { await model.share(agent) }
    }

    private func archive() {
        guard let agent else { return }
        Task {
            await store.archive(agent)
            if store.saveError == nil { desk.sheet = nil }
        }
    }
}

/// The two pickers: where its AI comes from, and which model. Each choice is saved at once.
private struct AgentAIPickers: View {
    @Bindable var model: AppModel
    let agent: NamedAgent
    let models: ModelMenuStore
    let onConnect: () -> Void
    @Environment(\.heronTheme) private var theme

    private static let connect = "+"
    private var desk: AgentDeskStore { model.desk }
    private var accounts: [ModelAccount] { model.teams.accounts.accounts }

    private var account: String { agent.isDefault ? model.teams.accounts.main?.account ?? "" : agent.account ?? "" }
    private var chosenModel: String { agent.isDefault ? model.teams.accounts.main?.model ?? "" : agent.model ?? "" }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            HStack(alignment: .top, spacing: Spacing.s4) {
                VStack(alignment: .leading, spacing: Spacing.s1) {
                    Text("AI provider").font(HeronFont.subLabel).foregroundStyle(theme.ink3)
                    providerPicker
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                VStack(alignment: .leading, spacing: Spacing.s1) {
                    Text("Model").font(HeronFont.subLabel).foregroundStyle(theme.ink3)
                    ModelMenu(selection: Binding(get: { chosenModel }, set: { save(account, $0) }), store: models,
                              question: model.teams.question(for: account), emptyTitle: !agent.isDefault && account.isEmpty ? "Same as \(model.agentName)" : "Its usual model")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .disabled(desk.saving == .saving)
            notes
        }
    }

    private var providerPicker: some View {
        HPicker("AI provider", selection: Binding(get: { account }, set: { choose($0) })) {
            if !agent.isDefault {
                Text("Same as \(model.agentName)").tag("")
            } else if account.isEmpty {
                Text(model.teams.accounts.main.map { "\($0.name) (from Settings)" } ?? "From Settings").tag("")
            }
            ForEach(accounts) { Text($0.name).tag($0.id) }
            if !account.isEmpty && !accounts.contains(where: { $0.id == account }) {
                Text("A removed account").tag(account)
            }
            Divider()
            Text("Connect another…").tag(Self.connect)
        }
        .labelsHidden()
        .accessibilityLabel("AI provider")
    }

    @ViewBuilder private var notes: some View {
        if desk.savingFor == agent.id {
            switch desk.saving {
            case .idle: EmptyView()
            case .saving: note("Saving…", theme.ink2)
            case .saved: note("Saved", theme.ok)
            case .failed(let why): note("Not saved. \(why)", theme.danger)
            }
        }
        if let chosen = accounts.first(where: { $0.id == account }) {
            if let blocked = chosen.blocked { note(blocked, theme.danger) }
            if let trouble = chosen.trouble { note("\(chosen.name) \(trouble). Another account answers when it can.", theme.ink2) }
        }
        if let senses = AgentsStore.sensesLine(for: agent) { note(senses, theme.ink2) }
    }

    private func note(_ text: String, _ color: Color) -> some View {
        Text(text).font(HeronFont.callout).foregroundStyle(color).fixedSize(horizontal: false, vertical: true)
    }

    /// A new provider starts on its usual model.
    private func choose(_ next: String) {
        if next == Self.connect { return onConnect() }
        if next != account { save(next, "") }
    }

    private func save(_ account: String, _ name: String) {
        let app = model
        Task {
            await desk.chooseAI(account: account, model: name, for: agent.id) {
                await app.refreshState()
                await app.agents.refreshRoster()
            }
        }
    }
}

/// "Tell Heron what to change": shown in words first, saved only with "Use it".
private struct AgentChangeBox: View {
    @Bindable var model: AppModel
    let agent: NamedAgent
    @Environment(\.heronTheme) private var theme

    private var desk: AgentDeskStore { model.desk }
    private var desktop: PermissionMode { model.state?.mode ?? .ask }

    var body: some View {
        let label = "Tell \(model.agentName) what to change about \(agent.name)"
        VStack(alignment: .leading, spacing: Spacing.s2) {
            Text(label).font(HeronFont.subLabel).foregroundStyle(theme.ink3)
            HStack(spacing: Spacing.s2) {
                TextField("Such as Be stricter about tests", text: Bindable(desk).changeWords)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityLabel(label)
                    .onSubmit { preview() }
                Button(desk.isLooking ? "Looking…" : "Preview change") { preview() }
                    .buttonStyle(HButtonStyle(.secondary))
                    .disabled(desk.isLooking || desk.changeWords.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            if let error = desk.changeError {
                Text(error).font(HeronFont.callout).foregroundStyle(theme.danger).fixedSize(horizontal: false, vertical: true)
            }
            if let suggestion = desk.suggestion { card(suggestion) }
        }
    }

    private func card(_ suggestion: AgentSuggestion) -> some View {
        let lines = AgentDeskStore.changeLines(suggestion.change, for: agent)
        let newLook = suggestion.change.look
        return VStack(alignment: .leading, spacing: Spacing.s2) {
            ForEach(lines) { line in
                VStack(alignment: .leading, spacing: 2) {
                    Text(line.what).font(HeronFont.body.weight(.semibold)).foregroundStyle(theme.ink)
                    Text("Now: \(line.before)").foregroundStyle(theme.ink2)
                    Text("New: \(line.after)").foregroundStyle(theme.ink)
                }
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityElement(children: .combine)
            }
            if let newLook { lookChange(newLook) }
            if !suggestion.note.isEmpty {
                Text(suggestion.note).font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
            }
            if !lines.isEmpty || newLook != nil {
                HStack(spacing: Spacing.s2) {
                    Button("No, thanks") { desk.declineSuggestion() }.buttonStyle(HButtonStyle(.secondary))
                    Button("Use it") { use() }.buttonStyle(HButtonStyle(.primary))
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .heronCard()
    }

    private func lookChange(_ new: AgentLook) -> some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            Text("Its look changes.").foregroundStyle(theme.ink)
            HStack(spacing: Spacing.s3) {
                AgentPortrait(look: model.looks.look(of: agent.id) ?? AgentLook(), size: 56)
                Text("to").foregroundStyle(theme.ink2)
                AgentPortrait(look: new, size: 56)
            }
        }
    }

    private func preview() {
        Task { await desk.previewChange(for: agent, desktop: desktop) }
    }

    private func use() {
        Task {
            if await desk.useSuggestion(desktop: desktop) { await model.looks.load() }
        }
    }
}
