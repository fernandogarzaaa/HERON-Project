import SwiftUI
import HeronCore

/// The bots at work in the open team chat: who they are, what each one is doing, and the tasks they share.
struct TeamBar: View {
    let team: TeamInfo
    /// A bot's action waits for the owner.
    let waiting: Bool
    @State private var showsTasks = false
    @Environment(\.heronTheme) private var theme
    @Environment(\.agentFaces) private var faces

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: Spacing.s2) {
                    ForEach(Array(team.members.enumerated()), id: \.element.id) { index, member in
                        chip(member, state: state(at: index))
                    }
                }
            }
            if !team.tasks.isEmpty {
                Button { showsTasks.toggle() } label: {
                    Label(team.openTasks == 0 ? "All \(team.tasks.count) tasks settled" : "\(team.openTasks) of \(team.tasks.count) tasks to go",
                          systemImage: showsTasks ? "chevron.down" : "chevron.right")
                }
                .buttonStyle(.plain).font(HeronFont.callout).foregroundStyle(theme.ink2)
                if showsTasks { ForEach(team.tasks) { taskLine($0) } }
            }
        }
        .frame(maxWidth: Spacing.chatColumn, alignment: .leading)
        .padding(.vertical, Spacing.s2)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("The team")
    }

    private enum BotState { case working, waiting, idle, stopped }

    private func state(at index: Int) -> BotState {
        if team.busy && team.turn == index { return waiting ? .waiting : .working }
        return team.status == "stopped" ? .stopped : .idle
    }

    private func chip(_ member: TeamInfo.Member, state: BotState) -> some View {
        HStack(spacing: Spacing.s2) {
            if let look = faces.look(named: member.name) { AgentPortrait(look: look, size: 36) }
            VStack(alignment: .leading, spacing: 2) {
                Text(member.name).font(HeronFont.body.weight(.semibold)).foregroundStyle(theme.ink)
                Text(member.line).font(HeronFont.callout).foregroundStyle(theme.ink2)
                switch state {
                case .working: Text("Working").font(HeronFont.callout.weight(.semibold)).foregroundStyle(theme.accent)
                case .waiting: Text("Waiting for you").font(HeronFont.callout.weight(.semibold)).foregroundStyle(theme.waiting)
                case .idle: Text("Idle").font(HeronFont.callout).foregroundStyle(theme.ink3)
                case .stopped: Text("Stopped").font(HeronFont.callout).foregroundStyle(theme.ink3)
                }
            }
        }
        .padding(.horizontal, Spacing.s3).padding(.vertical, Spacing.s2)
        .background(RoundedRectangle(cornerRadius: Radius.card, style: .continuous).fill(theme.surface))
        .overlay(RoundedRectangle(cornerRadius: Radius.card, style: .continuous)
            .stroke(state == .waiting ? theme.waitingMark : state == .working ? theme.accent : theme.cardBorder, lineWidth: theme.cardBorderWidth))
        .accessibilityElement(children: .combine)
    }

    private func taskLine(_ item: TeamInfo.Item) -> some View {
        let detail = switch item.state {
        case "review": "\(item.owner), in review"
        case "dropped": "\(item.owner), dropped"
        case "done": "\(item.owner), done"
        default: item.owner
        }
        return Label("\(item.title) (\(detail))", systemImage: item.state == "done" ? "checkmark.circle" : "circle")
            .font(HeronFont.callout)
            .foregroundStyle(item.state == "done" || item.state == "dropped" ? theme.ink3 : theme.ink)
    }
}

/// The team chats, and starting a new one: the goal, who is on it, and which role each bot gets and why.
struct TeamsSection: View {
    @Bindable var model: AppModel
    @Environment(\.heronTheme) private var theme

    private var store: TeamsStore { model.teams }
    private var candidates: [TeamsStore.Candidate] { store.candidates(agents: model.agents.agents, heronModel: model.state?.model ?? "") }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s3) {
            SectionLabel("Team chats")
            Text("Put two to four bots, each on its own AI provider and model, on one task. They work it out in a chat you can read and join.")
                .foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
            if let error = store.loadError { problem(error) }
            if !store.teams.isEmpty {
                RowGroup {
                    ForEach(Array(store.teams.enumerated()), id: \.element.id) { index, team in
                        if index > 0 { RowDivider() }
                        row(team)
                    }
                }
            }
            TextField("What should the team do?", text: Bindable(store).goal, axis: .vertical)
                .lineLimit(2...6)
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel("What should the team do?")
            ForEach(candidates) { candidate in
                HCheckbox(isOn: Binding(get: { store.picks.contains(candidate.pick) }, set: { on in Task { await store.setPicked(candidate.pick, on) } }),
                          label: "\(candidate.name) (\(candidate.blocked ?? candidate.note))")
                    .disabled(candidate.blocked != nil)
            }
            rolePickers
            CopyChoice(isOn: Bindable(store).startsInCopy, folder: Bindable(store).copyFolder, workspace: model.state?.workspace ?? "~/Work",
                       note: "Choose any folder of a git project. All the bots share the copy, and the project stays as it is until you bring the changes in.")
            if let error = store.teamError { problem(error) }
            Button("Start the team") {
                Task { if let chat = await store.start() { await model.openTeam(chat) } }
            }
            .buttonStyle(HButtonStyle(.primary))
            .disabled(!store.canStart)
        }
        .task(id: candidates.map(\.pick)) { await store.keepPicks(among: candidates) }
    }

    @ViewBuilder private var rolePickers: some View {
        if let plan = store.plan, let roles = store.roles {
            VStack(alignment: .leading, spacing: Spacing.s2) {
                ForEach(TeamRole.allCases, id: \.self) { role in
                    HStack(alignment: .top, spacing: Spacing.s3) {
                        Picker(role.title, selection: Binding(get: { roles[role] }, set: { store.roles?[role] = $0 })) {
                            ForEach(Array(plan.members.enumerated()), id: \.offset) { index, bot in Text(bot.name).tag(index) }
                        }
                        .frame(width: 260)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(role.sentence).foregroundStyle(theme.ink2)
                            Text(plan.reason(for: role, at: roles[role])).foregroundStyle(theme.ink3)
                        }
                        .font(HeronFont.callout)
                        .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Text("Heron chose from published scores (read on \(plan.benchmarksRead)) and its own check, and keeps the reviewer apart from the builder. You can change any role.")
                    .font(HeronFont.callout).foregroundStyle(theme.ink3).fixedSize(horizontal: false, vertical: true)
            }
        } else if store.picks.count < 2 || store.picks.count > 4 {
            Text("Choose two to four bots. Add an account or an agent below if you have only one.")
                .font(HeronFont.callout).foregroundStyle(theme.ink3)
        }
    }

    private func row(_ team: TeamInfo) -> some View {
        HStack(spacing: Spacing.s3) {
            VStack(alignment: .leading, spacing: 2) {
                Text(team.title ?? "Team").font(HeronFont.body.weight(.semibold)).foregroundStyle(theme.ink)
                Text("\(team.statusTitle) · \(team.members.map(\.name).joined(separator: ", "))").font(HeronFont.callout)
                    .foregroundStyle(team.status == "waiting" ? theme.waiting : theme.ink2)
            }
            Spacer(minLength: Spacing.s2)
            Button("Open") { Task { await model.openTeam(team.id) } }.buttonStyle(HButtonStyle(.secondary))
        }
        .padding(.horizontal, Spacing.s4)
        .padding(.vertical, 10)
    }

    private func problem(_ text: String) -> some View {
        Text(text).font(HeronFont.callout).foregroundStyle(theme.danger).fixedSize(horizontal: false, vertical: true)
    }
}

/// One field for an API key: Heron checks it, picks a model and says when it works. On Agents and in the guide.
struct KeyConnectForm: View {
    @Bindable var store: TeamsStore
    /// Heron had no model, and uses the account just connected.
    let mainModelChanged: () async -> Void
    /// Off where the page around it already says what the form is for.
    var titled = true
    @Environment(\.heronTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            if titled {
                Text("Connect with an API key").font(HeronFont.subLabel).foregroundStyle(theme.ink3)
                Text("Paste a key. Heron checks it, uses the model you choose or picks a good one, and tells you when it works. You pay that company for what Heron uses.")
                    .font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: Spacing.s3) {
                Picker("Provider", selection: $store.keyProvider) {
                    ForEach(store.keyPresets) { Text($0.name).tag($0.id) }
                }
                .fixedSize()
                if let page = store.keyPresets.first(where: { $0.id == store.keyProvider }).flatMap({ URL(string: $0.keyPage) }) { Link("Get a key", destination: page) }
            }
            SecureField("API key", text: $store.key).textFieldStyle(.roundedBorder).accessibilityLabel("API key to connect")
            ModelMenu(selection: $store.keyModel, store: store.keyMenu, question: store.keyQuestion, emptyTitle: "Let Heron pick a good model", loads: store.keyLoadsModels,
                      hint: "Paste a key to see the models it can use.")
            if let error = store.keyError {
                Text(error).font(HeronFont.callout).foregroundStyle(theme.danger).fixedSize(horizontal: false, vertical: true)
            }
            if let note = store.keyNote { Text(note).font(HeronFont.callout).foregroundStyle(theme.ink2) }
            Button(store.isConnectingKey ? "Checking the key…" : "Connect") {
                Task { if await store.connectKey() { await mainModelChanged() } }
            }
            .buttonStyle(HButtonStyle(.primary)).disabled(store.key.isEmpty || store.isConnectingKey)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .heronCard()
    }
}

/// The subscription logins and API keys that agents and teams run on.
struct ModelAccountsSection: View {
    @Bindable var store: TeamsStore
    /// Heron had no model, and uses the account just connected.
    let mainModelChanged: () async -> Void
    @State private var pendingRemoval: ModelAccount?
    @Environment(\.heronTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s3) {
            SectionLabel("Model accounts")
            Text("A subscription you sign in to, or an API key. Heron keeps keys in the Keychain and never shows them again.")
                .foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
            if !store.accounts.accounts.isEmpty {
                RowGroup {
                    ForEach(Array(store.accounts.accounts.enumerated()), id: \.element.id) { index, account in
                        if index > 0 { RowDivider() }
                        row(account)
                    }
                }
            }
            if !store.keyPresets.isEmpty { KeyConnectForm(store: store, mainModelChanged: mainModelChanged) }
            if !store.accounts.clis.isEmpty || !store.accounts.presets.isEmpty { addForm }
        }
        .confirmationDialog("Remove \(pendingRemoval?.name ?? "this account")?",
                            isPresented: Binding(get: { pendingRemoval != nil }, set: { if !$0 { pendingRemoval = nil } }), titleVisibility: .visible) {
            Button("Remove", role: .destructive) {
                if let account = pendingRemoval { Task { await store.removeAccount(account) } }
                pendingRemoval = nil
            }
            Button("Cancel", role: .cancel) { pendingRemoval = nil }
        } message: {
            Text("Its saved key goes with it.")
        }
    }

    private func row(_ account: ModelAccount) -> some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            Text(account.name).font(HeronFont.body.weight(.semibold)).foregroundStyle(theme.ink)
            Text("\(account.providerName) · \(account.model.isEmpty ? "default model" : account.model)").font(HeronFont.callout).foregroundStyle(theme.ink2)
            if let blocked = account.blocked { Text(blocked).font(HeronFont.callout).foregroundStyle(theme.danger) }
            if let until = account.limitedUntil {
                Text("At its limit until \(Fmt.time(Date(timeIntervalSince1970: TimeInterval(until)))). Another account stands in for it.")
                    .font(HeronFont.callout).foregroundStyle(theme.ink2)
            }
            if let trouble = account.trouble {
                Text("\(account.name) \(trouble). Another account answers when it can.")
                    .font(HeronFont.callout).foregroundStyle(theme.ink2)
            }
            HStack(spacing: Spacing.s2) {
                let methods = store.accounts.clis.first { account.cli && $0.id == account.provider }?.signIn ?? []
                if !methods.isEmpty {
                    Menu("Sign in") { ForEach(methods) { method in Button(method.label) { Task { await store.signIn(to: account, method: method) } } } }
                        .fixedSize()
                }
                Button("Check connection") { Task { await store.check(account) } }
                Button("Test its skills") { Task { await store.testSkills(account) } }
                    .help("Asks this account eight short questions. It uses the account a little.")
                Button("Remove") { pendingRemoval = account }
            }
            .buttonStyle(HButtonStyle(.secondary))
            .disabled(store.busyAccounts.contains(account.id))
            if let signIn = store.signIn, signIn.account == account.id { signInSteps(signIn) }
            if let note = store.notes[account.id] {
                Text(note).font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, Spacing.s4)
        .padding(.vertical, 10)
    }

    @ViewBuilder private func signInSteps(_ signIn: ModelSignIn) -> some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            if signIn.phase == "checking" {
                Text("Checking the sign-in…")
            } else if let page = signIn.url.flatMap(URL.init(string:)) {
                Link("Open the sign-in page", destination: page)
            } else {
                Text("Starting the sign-in…")
            }
            if let code = signIn.code { Text("Enter this code there: \(code)").textSelection(.enabled) }
            if signIn.takesCode {
                HStack(spacing: Spacing.s2) {
                    TextField("Paste the code you were given", text: $store.signInCode).textFieldStyle(.roundedBorder)
                    Button("Continue") { Task { await store.sendSignInCode() } }
                        .disabled(store.signInCode.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            Button("Cancel sign-in") { Task { await store.cancelSignIn() } }
        }
        .buttonStyle(HButtonStyle(.secondary))
        .foregroundStyle(theme.ink)
    }

    private var addForm: some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            Text("Add an account").font(HeronFont.subLabel).foregroundStyle(theme.ink3)
            Picker("Provider", selection: $store.draftKind) {
                Section("Subscription") {
                    ForEach(store.accounts.clis) { Text($0.installed ? $0.name : "\($0.name) (not installed)").tag("cli:" + $0.id) }
                }
                Section("API key") {
                    ForEach(store.accounts.presets) { Text($0.name).tag("key:" + $0.id) }
                    Text("Another provider (OpenAI-compatible)").tag("key:other")
                }
            }
            .fixedSize()
            TextField("Name, such as Work Claude", text: $store.draftName).textFieldStyle(.roundedBorder).accessibilityLabel("Account name")
            if store.draftNeedsURL {
                TextField("Address", text: $store.draftURL).textFieldStyle(.roundedBorder).accessibilityLabel("Address")
            }
            if let cli = store.draftCLI {
                if cli.separateLogin {
                    HCheckbox(isOn: $store.draftSeparateLogin, label: "Use a separate sign-in, for a second account with the same provider")
                }
            } else {
                SecureField("API key", text: $store.draftKey).textFieldStyle(.roundedBorder).accessibilityLabel("API key")
                if let page = store.draftPreset.flatMap({ $0.keyPage.isEmpty ? nil : URL(string: $0.keyPage) }) { Link("Get a key", destination: page) }
            }
            // After the key, which it needs for its list. An address being typed is asked only on request.
            ModelMenu(selection: $store.draftModel, store: store.draftMenu, question: store.draftQuestion,
                      emptyTitle: store.draftCLI == nil ? nil : "Its default model", loads: store.draftLoadsModels,
                      hint: store.draftNeedsURL ? "Enter the address to see its models." : "Enter a key to see the models it can use.")
            if let error = store.accountError { Text(error).font(HeronFont.callout).foregroundStyle(theme.danger) }
            Button("Add account") { Task { await store.addAccount() } }.buttonStyle(HButtonStyle(.primary))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .heronCard()
    }
}
