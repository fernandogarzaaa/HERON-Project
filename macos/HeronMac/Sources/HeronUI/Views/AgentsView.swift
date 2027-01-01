import SwiftUI
import HeronCore

/// The Agents page: a box that starts work, a card for each agent, recent group work and the AI accounts in one line.
/// A card opens the agent's profile, where everything about it is.
struct AgentsView: View {
    @Bindable var model: AppModel
    @Environment(\.heronTheme) private var theme
    @State private var pendingArchive: NamedAgent?
    @State private var pendingDelete: ArchivedAgent?
    @State private var showsArchived = false
    @State private var showsAllGroupWork = false

    private var store: AgentsStore { model.agents }
    private var desk: AgentDeskStore { model.desk }

    var body: some View {
        page
            .sheet(item: Binding(get: { desk.sheet }, set: { desk.sheet = $0 })) { sheetContent($0) }
            .modifier(SharingSheets(store: model.jobs))
            .confirmationDialog("Archive \(pendingArchive?.name ?? "this agent")?",
                                isPresented: Binding(get: { pendingArchive != nil }, set: { if !$0 { pendingArchive = nil } }), titleVisibility: .visible) {
                Button("Archive", role: .destructive) {
                    if let agent = pendingArchive { Task { await store.archive(agent) } }
                    pendingArchive = nil
                }
                Button("Cancel", role: .cancel) { pendingArchive = nil }
            } message: {
                Text("You can bring it back from Archived agents. Conversations you already had stay.")
            }
            .confirmationDialog("Delete \(pendingDelete?.name ?? "this agent") for good?",
                                isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }), titleVisibility: .visible) {
                Button("Delete for good", role: .destructive) {
                    if let agent = pendingDelete { Task { await desk.deleteForGood(agent) } }
                    pendingDelete = nil
                }
                Button("Cancel", role: .cancel) { pendingDelete = nil }
            } message: {
                Text("It can't be brought back. Conversations you already had stay.")
            }
    }

    /// The page with what keeps it current.
    private var page: some View {
        screen
            .task(id: store.agents.map(\.id)) {
                // An agent that was just added has a look of its own.
                await model.looks.load()
                await desk.loadArchived()
            }
            .task {
                await store.load()
                await model.teams.load()
                await model.opinions.load()
                await model.chat.loadSessions()
                if model.settings.voiceListing == nil { await model.settings.loadVoice() }
            }
            // What each agent is doing comes from the office. Some states only pass with time.
            .task {
                while !Task.isCancelled {
                    await model.office.load()
                    try? await Task.sleep(for: .seconds(5))
                }
            }
            .onChange(of: model.approvals.live) { _, _ in Task { await model.office.load() } }
    }

    private var screen: some View {
        ScreenScaffold(loading: store.loadState.isLoading, failure: nil, isEmpty: store.agents.isEmpty,
                       empty: EmptyStateView(title: "Couldn't load your agents", text: store.loadState.failureText ?? "Try loading the list again.",
                                             actionTitle: "Try again") { Task { await store.load() } }) {
            VStack(alignment: .leading, spacing: Spacing.s6) {
                AgentStartBox(model: model)
                yourAgents
                groupWork
                accountsLine
            }
            .frame(maxWidth: Spacing.chatColumn, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
    }

    @ViewBuilder private func sheetContent(_ sheet: AgentDeskStore.Sheet) -> some View {
        switch sheet {
        case .profile(let id): AgentProfileView(model: model, agentID: id)
        case .add: AddAgentSheet(model: model)
        case .accounts: AgentAccountsSheet(model: model)
        }
    }

    // MARK: Your agents

    private var yourAgents: some View {
        VStack(alignment: .leading, spacing: Spacing.s3) {
            SectionLabel("Your agents")
            problems
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 240), spacing: Spacing.s3, alignment: .top)], spacing: Spacing.s3) {
                ForEach(byUrgency) { card($0) }
                addTile
            }
            if !desk.archived.isEmpty || desk.archiveError != nil { archivedList }
        }
    }

    @ViewBuilder private var problems: some View {
        if let error = store.loadState.failureText {
            problem("Couldn't refresh your agents. \(error)")
            Button("Reload agents") { Task { await store.load() } }.buttonStyle(HButtonStyle(.secondary))
        }
        if let error = store.saveError, desk.sheet == nil { problem(error) }
        if let error = model.jobs.error, model.jobs.outgoing == nil { problem(error) }
        if let note = model.jobs.note { Text(note).foregroundStyle(theme.ink).fixedSize(horizontal: false, vertical: true) }
    }

    private var byUrgency: [NamedAgent] {
        let ranked = store.agents.enumerated().map { (place: $0.offset, rank: status($0.element).kind.rawValue, agent: $0.element) }
        return ranked.sorted { ($0.rank, $0.place) < ($1.rank, $1.place) }.map(\.agent)
    }

    private func status(_ agent: NamedAgent) -> AgentDeskStore.Status {
        AgentDeskStore.status(of: agent, office: model.office.now, voices: store.voices, sessions: model.chat.sessions, accounts: model.teams.accounts.accounts)
    }

    private func card(_ agent: NamedAgent) -> some View {
        AgentCard(agent: agent, look: model.looks.look(of: agent.id) ?? (agent.isDefault ? model.looks.shown.heron : AgentLook()),
                  status: status(agent), callDisabled: model.call.isOn || model.call.isConnecting,
                  onOpen: { desk.openProfile(agent.id) },
                  onCall: { Task { await model.startCall(with: agent) } },
                  onChat: { model.openChat(with: agent) },
                  onShare: { Task { await model.share(agent) } },
                  onArchive: { pendingArchive = agent },
                  onReview: { session in Task { await model.reviewWaiting(session) } })
    }

    private var addTile: some View {
        Button { desk.sheet = .add } label: {
            Label("Add an agent", systemImage: "plus")
                .foregroundStyle(theme.ink2)
                .frame(maxWidth: .infinity, minHeight: 100)
                .overlay(RoundedRectangle(cornerRadius: Radius.card, style: .continuous).stroke(theme.ink3, style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Add an agent")
    }

    private var archivedList: some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            Button { showsArchived.toggle() } label: {
                Label("Archived agents (\(desk.archived.count))", systemImage: showsArchived ? "chevron.down" : "chevron.right")
            }
            .buttonStyle(HButtonStyle(.link))
            .accessibilityValue(showsArchived ? "Shown" : "Hidden")
            if let error = desk.archiveError { problem(error) }
            if showsArchived && !desk.archived.isEmpty {
                RowGroup {
                    ForEach(Array(desk.archived.enumerated()), id: \.element.id) { index, agent in
                        if index > 0 { RowDivider() }
                        archivedRow(agent)
                    }
                }
            }
        }
    }

    private func archivedRow(_ agent: ArchivedAgent) -> some View {
        HStack(spacing: Spacing.s3) {
            AgentPortrait(look: agent.look ?? AgentLook(), size: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text(agent.name).font(HeronFont.body.weight(.semibold)).foregroundStyle(theme.ink)
                if !agent.title.isEmpty { Text(agent.title).font(HeronFont.callout).foregroundStyle(theme.ink2) }
            }
            Spacer(minLength: Spacing.s2)
            Button("Bring back") { Task { await desk.bringBack(agent) } }
                .buttonStyle(HButtonStyle(.secondary))
                .accessibilityLabel("Bring back \(agent.name)")
            Button("Delete for good") { pendingDelete = agent }
                .buttonStyle(HButtonStyle(.secondary))
                .accessibilityLabel("Delete \(agent.name) for good")
        }
        .padding(.horizontal, Spacing.s4)
        .padding(.vertical, 10)
    }

    // MARK: Recent group work

    private struct GroupItem: Identifiable {
        var id: String
        var at: Double
        var title: String
        var meta: String
        var isWaiting: Bool
        var team: String?
        var opinion: String?
    }

    private var groupItems: [GroupItem] {
        let teams = model.teams.teams.map { team in
            GroupItem(id: "team " + team.id, at: model.chat.sessions.first { $0.id == team.id }?.updatedAt.timeIntervalSince1970 ?? 0,
                      title: team.title ?? "Team", meta: "\(team.members.map(\.name).joined(separator: ", ")) · \(team.statusTitle)",
                      isWaiting: team.status == "waiting", team: team.id)
        }
        let opinions = model.opinions.list.map { item in
            GroupItem(id: "opinion " + item.id, at: Double(item.at ?? 0), title: item.question, meta: item.line, isWaiting: false, opinion: item.id)
        }
        return (teams + opinions).sorted { $0.at > $1.at }
    }

    @ViewBuilder private var groupWork: some View {
        let items = groupItems
        if !items.isEmpty || model.opinions.listError != nil {
            VStack(alignment: .leading, spacing: Spacing.s3) {
                SectionLabel("Recent group work")
                if let error = model.opinions.listError { problem("Second opinions could not be read. \(error)") }
                if !items.isEmpty {
                    let shown = showsAllGroupWork ? items : Array(items.prefix(5))
                    RowGroup {
                        ForEach(Array(shown.enumerated()), id: \.element.id) { index, item in
                            if index > 0 { RowDivider() }
                            groupRow(item)
                        }
                    }
                }
                if items.count > 5 {
                    Button(showsAllGroupWork ? "Show fewer" : "Show all \(items.count)") { showsAllGroupWork.toggle() }.buttonStyle(HButtonStyle(.link))
                }
            }
        }
    }

    private func groupRow(_ item: GroupItem) -> some View {
        Button { open(item) } label: {
            HStack(spacing: Spacing.s3) {
                Text(item.title).foregroundStyle(theme.ink).lineLimit(2)
                Spacer(minLength: Spacing.s2)
                Text(item.meta).font(HeronFont.callout).foregroundStyle(item.isWaiting ? theme.waiting : theme.ink2).lineLimit(2)
                Image(systemName: "chevron.right").font(HeronFont.sub).foregroundStyle(theme.ink3).accessibilityHidden(true)
            }
            .padding(.horizontal, Spacing.s4)
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Open \(item.title), \(item.meta)")
    }

    private func open(_ item: GroupItem) {
        if let team = item.team { Task { await model.openTeam(team) } }
        if let opinion = item.opinion { model.opinions.show(opinion) }
    }

    // MARK: AI accounts

    private var accountsLine: some View {
        let line = AgentDeskStore.accountsLine(model.teams.accounts.accounts, mainName: model.agentName)
        return HStack(alignment: .firstTextBaseline, spacing: Spacing.s2) {
            if let error = model.teams.loadError {
                Text("Couldn't read your AI accounts. \(error)").font(HeronFont.callout).foregroundStyle(theme.danger)
            } else {
                if line.isFine { Image(systemName: "checkmark").foregroundStyle(theme.ok).accessibilityHidden(true) }
                Text(line.words).font(HeronFont.callout).foregroundStyle(theme.ink2)
            }
            Button("Manage") { desk.sheet = .accounts }
                .buttonStyle(HButtonStyle(.link))
                .accessibilityLabel("Manage AI accounts")
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func problem(_ text: String) -> some View {
        Text(text).font(HeronFont.callout).foregroundStyle(theme.danger).fixedSize(horizontal: false, vertical: true)
    }
}

extension AppModel {
    /// A new conversation with that agent picked.
    func openChat(with agent: NamedAgent) {
        newConversation()
        chat.select(agent)
    }

    /// The jobs are loaded first, so some can go with it.
    func share(_ agent: NamedAgent) async {
        await jobs.load()
        await jobs.share(bot: agent.id)
    }

    /// Goes where the question waits: the Inbox for one that is listed there, or else its conversation.
    func reviewWaiting(_ session: String) async {
        if chat.currentSessionID == session && chat.liveApproval != nil {
            await openConversation(session)
        } else if let request = approvals.live.first(where: { $0.sessionID == session }) {
            review(live: request)
        } else if let parked = approvals.parked.first(where: { $0.sessionID == session }) {
            review(parked: parked.id)
        } else {
            await openConversation(session)
        }
    }
}

/// An agent's state: a dot and words. Gold is only for an agent that waits for the owner.
struct AgentStatusLine: View {
    let status: AgentDeskStore.Status
    @Environment(\.heronTheme) private var theme

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Spacing.s2) {
            Circle().fill(mark).frame(width: 7, height: 7).accessibilityHidden(true)
            Text(status.words)
                .font(status.kind == .ready || status.kind == .unknown ? HeronFont.callout : HeronFont.callout.weight(.semibold))
                .foregroundStyle(words)
                .lineLimit(2)
        }
        .accessibilityElement(children: .combine)
    }

    private var mark: Color {
        switch status.kind {
        case .ready, .finished: theme.ok
        case .unknown: theme.ink3
        case .working: theme.accent
        case .waiting: theme.waitingMark
        case .stopped: theme.danger
        }
    }

    private var words: Color {
        switch status.kind {
        case .ready, .finished, .unknown: theme.ink2
        case .working: theme.ink
        case .waiting: theme.waiting
        case .stopped: theme.danger
        }
    }
}

/// One agent on the page. The whole card opens its profile.
private struct AgentCard: View {
    let agent: NamedAgent
    let look: AgentLook
    let status: AgentDeskStore.Status
    let callDisabled: Bool
    let onOpen: () -> Void
    let onCall: () -> Void
    let onChat: () -> Void
    let onShare: () -> Void
    let onArchive: () -> Void
    let onReview: (String) -> Void
    @Environment(\.heronTheme) private var theme

    private var title: String {
        if agent.isDefault { return "Your main agent" }
        return agent.identity.title.isEmpty ? "No job title yet" : agent.identity.title
    }

    private var reviewSession: String? { status.kind == .waiting ? status.session : nil }

    var body: some View {
        Button(action: onOpen) { face }
            .buttonStyle(.plain)
            .accessibilityLabel("\(agent.name), \(title), \(status.words)")
            .accessibilityHint("Opens the profile")
            .overlay(alignment: .topTrailing) { menu.padding(Spacing.s3) }
            .overlay(alignment: .bottomTrailing) {
                if let session = reviewSession {
                    Button("Review") { onReview(session) }
                        .buttonStyle(HButtonStyle(.secondary))
                        .accessibilityLabel("Review what \(agent.name) asks")
                        .padding(Spacing.s3)
                }
            }
            .background(RoundedRectangle(cornerRadius: Radius.card, style: .continuous).fill(theme.surface))
            .overlay(RoundedRectangle(cornerRadius: Radius.card, style: .continuous)
                .stroke(status.kind == .waiting ? theme.waitingMark : theme.cardBorder, lineWidth: theme.cardBorderWidth))
    }

    private var face: some View {
        HStack(alignment: .top, spacing: Spacing.s3) {
            AgentPortrait(look: look, size: 56)
            VStack(alignment: .leading, spacing: Spacing.s1) {
                Text(agent.name).font(HeronFont.body.weight(.semibold)).foregroundStyle(theme.ink).lineLimit(1)
                Text(title).font(HeronFont.callout).foregroundStyle(theme.ink2).lineLimit(1)
                if agent.borrowed { FromOtherTag() }
                AgentStatusLine(status: status)
            }
            Spacer(minLength: 0)
        }
        .padding(Spacing.s4)
        .padding(.bottom, reviewSession == nil ? 0 : Spacing.s8)
        .frame(maxWidth: .infinity, minHeight: 100, alignment: .topLeading)
        .contentShape(Rectangle())
    }

    private var menu: some View {
        Menu {
            Button("Call", action: onCall).disabled(callDisabled)
            Button("Open chat", action: onChat)
            if !agent.isDefault {
                Button("Share…", action: onShare)
                Button("Archive…", action: onArchive)
            }
        } label: {
            Image(systemName: "ellipsis")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("More for \(agent.name)")
        .accessibilityLabel("More for \(agent.name)")
    }
}
