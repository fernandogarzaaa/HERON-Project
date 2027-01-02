import SwiftUI
import HeronCore
import HeronText

/// "What do you want done?": the words, who does it, and Start.
struct AgentStartBox: View {
    @Bindable var model: AppModel
    @Environment(\.heronTheme) private var theme

    private var desk: AgentDeskStore { model.desk }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s3) {
            // Grey and light, so it reads as a place to type and not as a heading.
            TextField("What do you want done?", text: Bindable(desk).goal,
                      prompt: Text("What do you want done?").foregroundStyle(theme.ink3), axis: .vertical)
                .textFieldStyle(.plain)
                .font(HeronFont.title3).fontWeight(.regular)
                .lineLimit(1...6)
                .accessibilityLabel("What do you want done?")
                .onSubmit { start() }
            if desk.who == .auto, let pick = desk.pick { pickLine(pick) }
            if desk.who == .team { TeamChoices(model: model) }
            HStack(spacing: Spacing.s3) {
                whoMenu
                Spacer(minLength: Spacing.s2)
                Button(desk.isStarting ? "Starting…" : "Start") { start() }
                    .buttonStyle(HButtonStyle(.primary))
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(desk.isStarting || (desk.who == .team && !(2...4).contains(model.teams.picks.count)))
            }
            if let error = desk.error {
                Text(error).font(HeronFont.callout).foregroundStyle(theme.danger).fixedSize(horizontal: false, vertical: true)
            }
        }
        .heronCard()
        .task(id: desk.goal) { await pause() }
        .task(id: desk.who) { await pause() }
        .onChange(of: model.agents.agents.map(\.id)) { _, ids in
            if case .agent(let id) = desk.who, !ids.contains(id) { desk.who = .auto }
        }
    }

    /// Asks who would do it once the typing pauses.
    private func pause() async {
        try? await Task.sleep(for: .milliseconds(500))
        if !Task.isCancelled { await desk.refreshPick() }
    }

    private func start() {
        Task { await desk.start(on: model) }
    }

    private var whoTitle: String {
        switch desk.who {
        case .auto: "\(model.agentName) picks who"
        case .team: "Choose the team yourself"
        case .ask: "Ask several AIs"
        case .agent(let id): model.agents.agents.first { $0.id == id }?.name ?? model.agentName
        }
    }

    private var whoMenu: some View {
        Menu {
            choice(.auto, "\(model.agentName) picks who", about: "One agent, or a team for bigger work")
            choice(.team, "Choose the team yourself", about: "Who is on it, who does what, and where they work")
            choice(.ask, "Ask several AIs", about: "They answer, argue, and show where they differ")
            Section("Or one agent") {
                ForEach(model.agents.agents) { agent in choice(.agent(agent.id), agent.name) }
            }
        } label: {
            Label(whoTitle, systemImage: "person.2").nativeWords()
        }
        .fixedSize()
        .accessibilityLabel("Who does it")
        .accessibilityValue(whoTitle)
    }

    private func choice(_ who: AgentDeskStore.Who, _ title: String, about: String? = nil) -> some View {
        Toggle(isOn: Binding(get: { desk.who == who }, set: { _ in desk.who = who })) {
            Text(title)
            if let about { Text(about) }
        }
    }

    private func pickLine(_ pick: AgentPick) -> some View {
        let faces = pick.kind == .main ? [NamedAgent.defaultID] : pick.members.map { $0.agent ?? NamedAgent.defaultID }
        return HStack(spacing: Spacing.s3) {
            HStack(spacing: -Spacing.s2) {
                ForEach(Array(faces.enumerated()), id: \.offset) { _, id in
                    AgentPortrait(look: model.looks.look(of: id) ?? model.looks.shown.heron, size: 32)
                }
            }
            Text(pick.line).foregroundStyle(theme.ink).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: Spacing.s2)
            Button("Change") { Task { await desk.changePick() } }
                .buttonStyle(HButtonStyle(.link))
                .accessibilityLabel("Change who does it")
        }
        .padding(Spacing.s3)
        .background(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).fill(theme.raised))
    }
}

/// Who is on the team, which role each bot gets and why, and whether they work in a copy.
private struct TeamChoices: View {
    @Bindable var model: AppModel
    @Environment(\.heronTheme) private var theme

    private var store: TeamsStore { model.teams }
    private var candidates: [TeamsStore.Candidate] { store.candidates(agents: model.agents.agents, heronModel: model.state?.model ?? "") }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            SectionLabel("Who is on the team")
            ForEach(candidates) { candidate in
                HCheckbox(isOn: Binding(get: { store.picks.contains(candidate.pick) }, set: { on in Task { await store.setPicked(candidate.pick, on) } }),
                          label: label(candidate))
                    .disabled(candidate.blocked != nil)
            }
            rolePickers
            CopyChoice(isOn: Bindable(store).startsInCopy, folder: Bindable(store).copyFolder, workspace: model.state?.workspace ?? "~/Work",
                       note: "Choose any folder of a git project. All the bots share the copy, and the project stays as it is until you bring the changes in.")
            if let error = store.teamError {
                Text(error).font(HeronFont.callout).foregroundStyle(theme.danger).fixedSize(horizontal: false, vertical: true)
            }
        }
        .task(id: candidates.map(\.pick)) { await store.keepPicks(among: candidates) }
    }

    /// A bot's name, with its model and provider when there is more to say than that it uses the usual ones.
    private func label(_ candidate: TeamsStore.Candidate) -> String {
        let said = candidate.blocked ?? candidate.note.components(separatedBy: " · ")
            .filter { $0 != "its default model" && !$0.hasSuffix("'s provider") }
            .joined(separator: " · ")
        return said.isEmpty ? candidate.name : "\(candidate.name) (\(said))"
    }

    @ViewBuilder private var rolePickers: some View {
        if let plan = store.plan, let roles = store.roles {
            // When nobody in any role has a score, that is said once under the roles.
            let unscored = TeamRole.allCases.allSatisfy { plan.reason(for: $0, at: roles[$0]).hasPrefix("No published score") }
            VStack(alignment: .leading, spacing: Spacing.s2) {
                ForEach(TeamRole.allCases, id: \.self) { role in
                    rolePicker(role, plan: plan, roles: roles, showsReason: !unscored)
                }
                if unscored {
                    Text("No published score for these models. Test the skills of an account to learn more.")
                        .font(HeronFont.callout).foregroundStyle(theme.ink3).fixedSize(horizontal: false, vertical: true)
                }
                Text("\(model.agentName) chose from published scores (read on \(plan.benchmarksRead)) and its own check, and keeps the reviewer apart from the builder. You can change any role.")
                    .font(HeronFont.callout).foregroundStyle(theme.ink3).fixedSize(horizontal: false, vertical: true)
            }
        } else if store.picks.count < 2 || store.picks.count > 4 {
            Text("Choose two to four bots. Add an account or an agent if you have only one.")
                .font(HeronFont.callout).foregroundStyle(theme.ink3)
        }
    }

    private func rolePicker(_ role: TeamRole, plan: TeamPlan, roles: TeamRoles, showsReason: Bool) -> some View {
        HStack(alignment: .top, spacing: Spacing.s3) {
            HPicker(role.title, selection: Binding(get: { roles[role] }, set: { store.roles?[role] = $0 })) {
                ForEach(Array(plan.members.enumerated()), id: \.offset) { index, bot in Text(bot.name).tag(index) }
            }
            .frame(width: HeronText.room(220))
            VStack(alignment: .leading, spacing: 2) {
                Text(role.sentence).foregroundStyle(theme.ink2)
                if showsReason { Text(plan.reason(for: role, at: roles[role])).foregroundStyle(theme.ink3) }
            }
            .font(HeronFont.callout)
            .fixedSize(horizontal: false, vertical: true)
        }
    }
}
