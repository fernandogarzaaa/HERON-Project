import SwiftUI
import HeronText
import HeronCore

/// "AI accounts": the connected ones, the apps found on this Mac, a key to paste and, closed, every other choice.
struct AgentAccountsSheet: View {
    @Bindable var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.heronTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s4) {
            HStack(alignment: .firstTextBaseline) {
                Text("AI accounts").font(HeronFont.title2).foregroundStyle(theme.ink).accessibilityAddTraits(.isHeader)
                Spacer()
                Button(words: "Close") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            HScroll {
                ModelAccountsSection(store: model.teams, mainModelChanged: { await model.refreshState() })
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(Spacing.s6)
        .frame(width: 560, height: 620)
        .task { await model.teams.load() }
        // A key that was typed does not stay behind in a closed sheet.
        .onDisappear {
            model.teams.key = ""
            model.teams.draftKey = ""
        }
    }
}

/// The subscription logins and API keys that agents and teams run on.
struct ModelAccountsSection: View {
    @Bindable var store: TeamsStore
    /// Heron had no model, and uses the account just connected.
    let mainModelChanged: () async -> Void
    @State private var pendingRemoval: ModelAccount?
    @State private var showsMore: Bool
    @Environment(\.heronTheme) private var theme

    init(store: TeamsStore, mainModelChanged: @escaping () async -> Void, showsMore: Bool = false) {
        self.store = store
        self.mainModelChanged = mainModelChanged
        _showsMore = State(initialValue: showsMore)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s3) {
            Text("A subscription you sign in to, or an API key. Heron keeps keys in the Keychain and never shows them again.")
                .foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
            if let error = store.loadError { problem(error) }
            connected
            found
            if !store.keyPresets.isEmpty {
                SectionLabel("Or paste an API key")
                KeyConnectForm(store: store, mainModelChanged: mainModelChanged, titled: false)
            }
            more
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

    @ViewBuilder private var connected: some View {
        if store.accounts.accounts.isEmpty {
            Text("No accounts yet.").font(HeronFont.callout).foregroundStyle(theme.ink3)
        } else {
            RowGroup {
                ForEach(Array(store.accounts.accounts.enumerated()), id: \.element.id) { index, account in
                    if index > 0 { RowDivider() }
                    row(account)
                }
            }
        }
    }

    /// Subscription apps on this Mac that are not accounts yet.
    @ViewBuilder private var found: some View {
        if !store.foundCLIs.isEmpty {
            SectionLabel("Found on this Mac")
            RowGroup {
                ForEach(Array(store.foundCLIs.enumerated()), id: \.element.id) { index, cli in
                    if index > 0 { RowDivider() }
                    foundRow(cli)
                }
            }
            if !showsMore, let error = store.accountError { problem(error) }
        }
    }

    private func foundRow(_ cli: ModelAccounts.CLI) -> some View {
        let name = TeamsStore.shortName(cli)
        return HStack(spacing: Spacing.s3) {
            VStack(alignment: .leading, spacing: 2) {
                Text(name).font(HeronFont.body.weight(.semibold)).foregroundStyle(theme.ink)
                Text("Installed, so your subscription can be used").font(HeronFont.callout).foregroundStyle(theme.ink2)
            }
            Spacer(minLength: Spacing.s2)
            Button("Use it") { Task { await store.connect(cli) } }
                .buttonStyle(HButtonStyle(.primary))
                .accessibilityLabel("Use \(name)")
        }
        .padding(.horizontal, Spacing.s4)
        .padding(.vertical, 10)
    }

    @ViewBuilder private var more: some View {
        if !store.accounts.clis.isEmpty || !store.accounts.presets.isEmpty {
            Button { showsMore.toggle() } label: {
                Label("More choices: another provider, a second account, a certain model", systemImage: showsMore ? "chevron.down" : "chevron.right")
            }
            .buttonStyle(HButtonStyle(.link))
            .accessibilityValue(showsMore ? "Open" : "Closed")
            if showsMore { addForm }
        }
    }

    private func row(_ account: ModelAccount) -> some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            HStack(spacing: Spacing.s3) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(account.name).font(HeronFont.body.weight(.semibold)).foregroundStyle(theme.ink)
                    Text("\(account.providerName) · \(account.model.isEmpty ? "default model" : account.model)").font(HeronFont.callout).foregroundStyle(theme.ink2)
                }
                Spacer(minLength: Spacing.s2)
                if store.busyAccounts.contains(account.id) { ProgressView().controlSize(.small).accessibilityLabel("Working") }
                state(account)
                menu(account)
            }
            if let blocked = account.blocked { problem(blocked) }
            if let until = account.limitedUntil {
                Text("At its limit until \(Fmt.time(Date(timeIntervalSince1970: TimeInterval(until)))). Another account stands in for it.")
                    .font(HeronFont.callout).foregroundStyle(theme.ink2)
            }
            if let trouble = account.trouble {
                Text("\(account.name) \(trouble). Another account answers when it can.")
                    .font(HeronFont.callout).foregroundStyle(theme.ink2)
            }
            if let signIn = store.signIn, signIn.account == account.id { signInSteps(signIn) }
            if let note = store.notes[account.id] {
                Text(note).font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, Spacing.s4)
        .padding(.vertical, 10)
    }

    private func state(_ account: ModelAccount) -> some View {
        let words = account.blocked != nil ? "Can't be used" : account.limitedUntil != nil ? "At its limit" : account.trouble != nil ? "Having trouble" : "Connected"
        return Text(words).font(HeronFont.subLabel).foregroundStyle(words == "Connected" ? theme.ok : theme.danger)
    }

    private func menu(_ account: ModelAccount) -> some View {
        let methods = store.accounts.clis.first { account.cli && $0.id == account.provider }?.signIn ?? []
        return Menu {
            ForEach(methods) { method in
                Button("Sign in with \(method.label)") { Task { await store.signIn(to: account, method: method) } }
            }
            Button("Check connection") { Task { await store.check(account) } }
            Button("Test its skills") { Task { await store.testSkills(account) } }
                .help("Asks this account eight short questions. It uses the account a little.")
            Button("Remove…") { pendingRemoval = account }
        } label: {
            Image(systemName: "ellipsis")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .disabled(store.busyAccounts.contains(account.id))
        .accessibilityLabel("More for \(account.name)")
    }

    private func problem(_ text: String) -> some View {
        Text(text).font(HeronFont.callout).foregroundStyle(theme.danger).fixedSize(horizontal: false, vertical: true)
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
            HPicker("Provider", selection: $store.draftKind) {
                if store.draftKind.isEmpty {
                    Text("Choose a provider").tag("")
                }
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
