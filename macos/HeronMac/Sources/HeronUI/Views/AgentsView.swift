import SwiftUI
import HeronCore

/// Team chats, the named agents (a list, a way to add one, and an editor for instructions, provider, model and the
/// permission ceiling) and the model accounts they run on.
/// Heron is listed and has no Archive. The ceiling picker only offers modes at or below the desktop mode.
struct AgentsView: View {
    @Bindable var model: AppModel
    @Environment(\.heronTheme) private var theme
    @State private var pendingArchive: NamedAgent?
    @State private var showsHeronsWork = false
    /// Models to pick from for the provider chosen in the editor. Any other name can be typed.
    @State private var offeredModels: [String] = []

    private var store: AgentsStore { model.agents }
    private var desktop: PermissionMode { model.state?.mode ?? .ask }

    var body: some View {
        ScreenScaffold(loading: store.loadState.isLoading, failure: store.loadState.failureText, isEmpty: store.agents.isEmpty,
                       empty: EmptyStateView(title: "No agents yet", text: "Heron is always here. A named agent appears once you add one.")) {
            VStack(alignment: .leading, spacing: Spacing.s4) {
                TeamsSection(model: model)
                OpinionsSection(model: model)
                SectionLabel("Your agents")
                Text("A named agent has its own instructions and a permission ceiling. The ceiling can never be higher than the desktop mode (\(desktop.title)). Pick who you are talking to from the chip in the composer.")
                    .foregroundStyle(theme.ink2)
                    .fixedSize(horizontal: false, vertical: true)
                addRow
                if let error = store.saveError {
                    Text(error).font(HeronFont.callout).foregroundStyle(theme.danger).fixedSize(horizontal: false, vertical: true)
                }
                if let error = model.jobs.error, model.jobs.outgoing == nil {
                    Text(error).font(HeronFont.callout).foregroundStyle(theme.danger).fixedSize(horizontal: false, vertical: true)
                }
                if let note = model.jobs.note { Text(note).foregroundStyle(theme.ink).fixedSize(horizontal: false, vertical: true) }
                if store.editingID != nil { editor }
                RowGroup {
                    ForEach(Array(store.agents.enumerated()), id: \.element.id) { index, agent in
                        if index > 0 { RowDivider() }
                        row(agent)
                    }
                }
                ModelAccountsSection(store: model.teams, mainModelChanged: { await model.refreshState() })
            }
        }
        // An agent that was just added has a look of its own.
        .task(id: store.agents.map(\.id)) { await model.looks.load() }
        .task {
            await store.load()
            await model.teams.load()
            if model.settings.voiceListing == nil { await model.settings.loadVoice() }
        }
        .modifier(SharingSheets(store: model.jobs))
        .sheet(isPresented: $showsHeronsWork) { WorkSheet(title: "How Heron works", client: store.client, target: .agent(NamedAgent.defaultID)) }
        .confirmationDialog(archiveTitle, isPresented: Binding(get: { pendingArchive != nil }, set: { if !$0 { pendingArchive = nil } }),
                            titleVisibility: .visible) {
            Button("Archive", role: .destructive) {
                if let agent = pendingArchive { Task { await store.archive(agent) } }
                pendingArchive = nil
            }
            Button("Cancel", role: .cancel) { pendingArchive = nil }
        } message: {
            Text("An archived agent leaves this list and the composer. Conversations you already had stay.")
        }
    }

    private var archiveTitle: String {
        pendingArchive.map { "Archive \($0.name)?" } ?? "Archive this agent?"
    }

    private var addRow: some View {
        VStack(alignment: .leading, spacing: Spacing.s3) {
            if !store.starters.isEmpty {
                HStack(spacing: Spacing.s2) {
                    Text("Start from a template").font(HeronFont.subLabel).foregroundStyle(theme.ink3)
                    Spacer(minLength: Spacing.s2)
                    if store.selectedStarter != nil {
                        Button("Clear") { store.clearStarter() }
                            .buttonStyle(HButtonStyle(.secondary))
                            .accessibilityLabel("Clear template")
                    }
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .top, spacing: Spacing.s2) {
                        ForEach(store.starters) { starter in
                            starterChip(starter, selected: store.selectedStarter?.id == starter.id) {
                                if store.selectedStarter?.id == starter.id {
                                    store.clearStarter()
                                } else {
                                    store.choose(starter)
                                }
                            }
                        }
                    }
                    .padding(.vertical, 2)
                }
                if let starter = store.selectedStarter {
                    starterPreview(starter)
                }
            }
            HStack(spacing: Spacing.s2) {
                TextField("Name a new agent", text: Binding(get: { store.newName }, set: { store.noteNameTyped($0) }))
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { Task { await store.add(desktop: desktop) } }
                    .accessibilityLabel("New agent name")
                Button("Add agent") { Task { await store.add(desktop: desktop) } }
                    .buttonStyle(HButtonStyle(.primary))
                    .disabled(store.newName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
    }

    private func starterChip(_ starter: AgentStarter, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: Spacing.s1) {
                AgentPortrait(look: starter.look ?? AgentLook(), size: 40)
                Text(starter.title)
                    .font(HeronFont.callout)
                    .foregroundStyle(selected ? theme.ink : theme.ink2)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .frame(width: 88)
            }
            .padding(Spacing.s2)
            .background(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).fill(selected ? theme.raised : Color.clear))
            .overlay(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).stroke(selected ? theme.accent : theme.hairline, lineWidth: selected ? 1.5 : 1))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(starter.title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func starterPreview(_ starter: AgentStarter) -> some View {
        VStack(alignment: .leading, spacing: Spacing.s1) {
            if !starter.skills.isEmpty {
                Text("Skills: \(starter.skills.joined(separator: ", "))")
                    .font(HeronFont.callout).foregroundStyle(theme.ink2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let ceiling = starter.safeSuggestedCeiling {
                Text("Ceiling: \(ceiling.title)")
                    .font(HeronFont.callout).foregroundStyle(theme.ink2)
            }
            if let harness = starter.suggestedHarness, !harness.isEmpty {
                Text("Suggested harness (preview): \(harness)")
                    .font(HeronFont.callout).foregroundStyle(theme.ink2)
            }
            if let room = starter.roomStyle?.trimmingCharacters(in: .whitespacesAndNewlines), !room.isEmpty {
                Text("Office room: \(room.capitalized)")
                    .font(HeronFont.callout).foregroundStyle(theme.ink2)
            }
            if !starter.suggestedRules.isEmpty {
                Text("Suggested rules (preview): \(starter.suggestedRules.map(\.line).joined(separator: ", "))")
                    .font(HeronFont.callout).foregroundStyle(theme.ink2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !starter.suggestedApps.isEmpty {
                Text("Suggested apps — connect later: \(starter.suggestedApps.joined(separator: ", "))")
                    .font(HeronFont.callout).foregroundStyle(theme.ink2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }

    /// The agent being edited, as it is saved.
    private var editedAgent: NamedAgent? { store.agents.first { $0.id == store.editingID } }

    private var previewAction: ((AgentVoice) -> Void)? {
        guard let agent = editedAgent else { return nil }
        return { voice in Task { await model.audio.preview(agentName: agent.name, agent: agent.id, voice: voice) } }
    }

    private var modelNote: String {
        if store.draftOwnModel { return "Used on the provider above. It does not change what this agent may do." }
        return store.draftAccount.isEmpty ? "Runs on whichever model Heron uses." : "Runs on the model saved with the account."
    }

    /// Who the agent is. It goes with the agent into every conversation and team.
    private var identityFields: some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            HStack(spacing: Spacing.s2) {
                Text("Who it is").font(HeronFont.subLabel).foregroundStyle(theme.ink3)
                Spacer(minLength: Spacing.s2)
                if !store.starters.isEmpty {
                    Menu("Start from") { ForEach(store.starters) { starter in Button(starter.title) { store.start(from: starter); store.draftCeiling = store.draftCeiling.clamped(to: desktop) } } }
                        .fixedSize()
                }
            }
            if let starter = store.editorStarter {
                starterPreview(starter)
            }
            TextField("Such as Careful code reviewer", text: Bindable(store).draftTitle)
                .textFieldStyle(.roundedBorder).accessibilityLabel("Who it is")
            Text("Personality").font(HeronFont.subLabel).foregroundStyle(theme.ink3)
            TextField("Such as Sceptical but kind", text: Bindable(store).draftPersonality, axis: .vertical)
                .lineLimit(2...4).textFieldStyle(.roundedBorder).accessibilityLabel("Personality")
            Text("Good at").font(HeronFont.subLabel).foregroundStyle(theme.ink3)
            TextField("Such as code review, security", text: Bindable(store).draftExpertise)
                .textFieldStyle(.roundedBorder).accessibilityLabel("Good at, with commas between")
        }
    }

    private var editor: some View {
        VStack(alignment: .leading, spacing: Spacing.s3) {
            identityFields
            Text("How it works").font(HeronFont.subLabel).foregroundStyle(theme.ink3)
            TextEditor(text: Bindable(store).draftInstructions)
                .font(HeronFont.body)
                .frame(minHeight: 88, maxHeight: 160)
                .padding(6)
                .background(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).fill(theme.raised))
                .accessibilityLabel("How it works")
            VStack(alignment: .leading, spacing: Spacing.s1) {
                Text("Permission ceiling").font(HeronFont.subLabel).foregroundStyle(theme.ink3)
                Picker("Permission ceiling", selection: Bindable(store).draftCeiling) {
                    ForEach(desktop.ceilingChoices, id: \.self) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                Text(store.draftCeiling.sentence).font(HeronFont.callout).foregroundStyle(theme.ink2)
            }
            VStack(alignment: .leading, spacing: Spacing.s1) {
                Text("AI provider").font(HeronFont.subLabel).foregroundStyle(theme.ink3)
                Picker("AI provider", selection: Bindable(store).draftAccount) {
                    Text("Same as Heron (default)").tag("")
                    ForEach(model.teams.accounts.accounts) { Text($0.name).tag($0.id) }
                }
                .labelsHidden()
                .fixedSize()
            }
            VStack(alignment: .leading, spacing: Spacing.s1) {
                Text("Model").font(HeronFont.subLabel).foregroundStyle(theme.ink3)
                Picker("Model", selection: Bindable(store).draftOwnModel) {
                    Text(store.draftAccount.isEmpty ? "Same as Heron (default)" : "The account's own model").tag(false)
                    Text("A specific model").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                if store.draftOwnModel {
                    HStack(spacing: Spacing.s2) {
                        TextField("Model name, such as claude-haiku", text: Bindable(store).draftModel)
                            .textFieldStyle(.roundedBorder)
                            .accessibilityLabel("Model name")
                        if !offeredModels.isEmpty {
                            Menu("Choose") { ForEach(offeredModels, id: \.self) { name in Button(name) { store.draftModel = name } } }
                                .fixedSize()
                        }
                    }
                }
                Text(modelNote)
                    .font(HeronFont.callout).foregroundStyle(theme.ink2)
            }
            WorkFields(store: store.work)
            VoicePickers(voice: Bindable(store).draftVoice,
                         options: VoiceOptions(listing: model.settings.voiceListing),
                         onPreview: previewAction,
                         isSpeaking: model.audio.isSpeaking,
                         packs: model.settings.voicePacks)
            HStack(spacing: Spacing.s2) {
                Button("Save") { Task { await store.saveEdit(desktop: desktop) } }.buttonStyle(HButtonStyle(.primary))
                Button("Cancel") { store.cancelEdit() }.buttonStyle(HButtonStyle(.secondary))
            }
        }
        .task(id: store.editingID) { if let id = store.editingID { await store.work.load(.agent(id)) } }
        .task(id: store.draftAccount) { offeredModels = await model.teams.models(for: store.draftAccount) }
        .onChange(of: desktop) { _, mode in store.draftCeiling = store.draftCeiling.clamped(to: mode) }
        .heronCard()
    }

    private func row(_ agent: NamedAgent) -> some View {
        HStack(alignment: .top, spacing: Spacing.s3) {
            if let look = model.looks.look(of: agent.id) { AgentPortrait(look: look, size: 40) }
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: Spacing.s2) {
                    Text(agent.name).font(HeronFont.body.weight(.semibold)).foregroundStyle(theme.ink)
                    if agent.borrowed { FromOtherTag() }
                    if let voice = store.voices[agent.id] {
                        Label(voice == .speaking ? "Speaking" : "Listening", systemImage: voice == .speaking ? "waveform" : "ear")
                            .font(HeronFont.sub).foregroundStyle(theme.accent)
                    }
                }
                if !agent.identity.title.isEmpty {
                    Text(agent.identity.title).font(HeronFont.callout).foregroundStyle(theme.ink)
                }
                Text(detail(agent)).font(HeronFont.callout).foregroundStyle(theme.ink2)
                if !agent.isDefault {
                    Text(modelLine(agent)).font(HeronFont.callout).foregroundStyle(theme.ink2)
                }
                if let senses = AgentsStore.sensesLine(for: agent) {
                    Text(senses).font(HeronFont.callout).foregroundStyle(theme.ink2)
                }
                if !agent.instructions.isEmpty {
                    Text(agent.instructions).font(HeronFont.callout).foregroundStyle(theme.ink3).lineLimit(2)
                }
            }
            Spacer(minLength: Spacing.s2)
            Button { Task { await model.startCall(with: agent) } } label: { Label("Call", systemImage: "phone") }
                .buttonStyle(HButtonStyle(.secondary))
                .disabled(model.call.isOn || model.call.isConnecting)
                .help("Talk with \(agent.name) out loud")
                .accessibilityLabel("Call \(agent.name)")
            if agent.isDefault {
                Button("Work…") { showsHeronsWork = true }
                    .buttonStyle(HButtonStyle(.secondary))
                    .help("Who leads \(agent.name)'s work, and when it counts as done")
            } else {
                VStack(alignment: .trailing, spacing: Spacing.s2) {
                    Button("Edit") { store.beginEdit(agent, desktop: desktop) }.buttonStyle(HButtonStyle(.secondary))
                    Button("Share…") { Task { await share(agent) } }.buttonStyle(HButtonStyle(.secondary)).disabled(model.jobs.isBusy)
                    Button("Archive") { pendingArchive = agent }.buttonStyle(HButtonStyle(.secondary))
                }
            }
        }
        .padding(.horizontal, Spacing.s4)
        .padding(.vertical, 10)
        .accessibilityElement(children: .contain)
    }

    /// The jobs are loaded first, so some can go with it.
    private func share(_ agent: NamedAgent) async {
        await model.jobs.load()
        await model.jobs.share(bot: agent.id)
    }

    private func modelLine(_ agent: NamedAgent) -> String {
        guard let id = agent.account else { return AgentsStore.modelLine(for: agent) }
        let account = model.teams.accounts.accounts.first { $0.id == id }?.name ?? "a removed account"
        return agent.model.map { "Model: \($0) on \(account)" } ?? "Model: \(account)"
    }

    private func detail(_ agent: NamedAgent) -> String {
        let ceiling = agent.modeCeiling.clamped(to: desktop).title
        if agent.isDefault { return "The default agent · \(ceiling)" }
        let calls = agent.callNames.filter { $0.caseInsensitiveCompare(agent.name) != .orderedSame }
        if calls.isEmpty { return ceiling }
        return "\(ceiling) · \(calls.joined(separator: ", "))"
    }
}
