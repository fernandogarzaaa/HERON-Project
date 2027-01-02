import SwiftUI
import AppKit
import HeronCore
import HeronText

/// The standard Settings scene: the settings tabs, 780 pt wide.
public struct SettingsView: View {
    @Bindable var model: AppModel

    public init(model: AppModel) { self.model = model }

    public var body: some View {
        HeronThemed(preferences: model.preferences) {
            TabView(selection: $model.settingsTab) {
                ForEach(SettingsTab.allCases) { tab in
                    SettingsTabContent(model: model, tab: tab)
                        .tabItem { Label(tab.title, systemImage: tab.symbol) }
                        .tag(tab)
                }
            }
            .frame(width: min(HeronText.room(780), 960), height: 600)
            .task { await model.settings.load(); await model.persona.load() }
        }
        .environment(\.heronURLOpener, model.urlOpener)
        .modifier(AsksBeforeOpeningLinks(opener: model.urlOpener))
        .environment(\.agentFaces, model.looks.shown)
    }
}

/// One settings tab inside the page's one scroll container (heron-v1.md item 41b).
struct SettingsTabContent: View {
    @Bindable var model: AppModel
    let tab: SettingsTab
    @Environment(\.heronTheme) private var theme

    var body: some View {
        HScroll {
            VStack(alignment: .leading, spacing: Spacing.s5) {
                if let problem = model.settings.error {
                    Text(problem).font(HeronFont.callout).foregroundStyle(theme.danger).fixedSize(horizontal: false, vertical: true)
                }
                if let problem = model.settings.loadState.failureText {
                    HStack(alignment: .firstTextBaseline, spacing: Spacing.s3) {
                        Text("Part of Settings couldn't be loaded. \(problem)").font(HeronFont.callout).foregroundStyle(theme.danger)
                            .fixedSize(horizontal: false, vertical: true)
                        Button("Try again") { Task { await model.settings.load() } }.buttonStyle(HButtonStyle(.link))
                    }
                }
                switch tab {
                case .general: GeneralTab(model: model)
                case .heron: PersonaTab(model: model)
                case .appearance: AppearanceTab(model: model)
                case .model: ModelTab(model: model)
                case .permissions: PermissionsTab(model: model)
                case .connections: ConnectionsTab(model: model)
                case .phone: PhoneTab(store: model.phones, telegram: model.telegram)
                case .usage: UsageTab(model: model)
                case .voice: VoiceTab(model: model)
                case .agentLink: AgentLinkTab(model: model)
                case .virtualMachine: VMSectionView(workspace: model.state?.workspace ?? "")
                }
            }
            .padding(Spacing.s6)
        }
        .background(theme.surface)
    }
}

extension AppModel {
    var sessionNavigationIssue: String? {
        if link.isLocked { return "Unlock this Mac before opening AI sessions." }
        if showsSetup { return "Finish setup before opening AI sessions." }
        if inherit.busy { return "Wait for the current session action to finish." }
        return TourLink.page(.sessions).unavailableReason(in: self)
    }
}

enum SettingsMainAction {
    case setup, sessions, questions, tour(Destination)

    @MainActor
    func perform(on model: AppModel, existing: @MainActor () -> NSWindow? = {
        NSApp.windows.first { $0.identifier?.rawValue == "main" && $0.isVisible }
    }, open: (String) -> Void) {
        switch self {
        case .setup:
            Task { await model.runSetupAgain() }
        case .sessions:
            guard model.sessionNavigationIssue == nil else { return }
            model.go(.sessions)
        case .tour(let page):
            if model.showsSetup {
                guard model.firstRun.step == .next else { return }
                Task { await model.finishFirstRun(opening: page) }
            } else {
                model.go(page)
            }
        case .questions:
            guard model.newChatDraftIssue == nil else { return }
            model.newConversation()
            model.chat.selectMainAgent()
            model.chat.composer = "Ask me a few questions so you can get to know me. One at a time, and remember what I tell you."
        }
        if let window = existing() {
            window.makeKeyAndOrderFront(nil)
        } else {
            open("main")
        }
    }
}

private struct GeneralTab: View {
    @Environment(\.openWindow) private var openWindow
    @Bindable var model: AppModel
    @Environment(\.heronTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s5) {
            HStack(spacing: Spacing.s3) {
                FeatureTourButton(model: model)
                Text("Find out what to turn on or leave off for the way you work.")
                    .font(HeronFont.callout).foregroundStyle(theme.ink2)
            }
            group("Updates") { updates }
            group("Working folder") {
                HStack {
                    Text(model.settings.workspace ?? model.state?.workspace ?? "~/Work").font(HeronFont.mono).foregroundStyle(theme.ink)
                    Spacer()
                    Button("Choose…") { chooseFolder() }.buttonStyle(HButtonStyle(.secondary)).disabled(model.settings.settings == nil)
                }
                if let waiting = model.settings.folderWaiting {
                    HStack(alignment: .firstTextBaseline, spacing: Spacing.s3) {
                        Text("Heron works in \(waiting) once its core has restarted.").font(HeronFont.callout).foregroundStyle(theme.ink)
                            .fixedSize(horizontal: false, vertical: true)
                        Button("Restart Heron's core") { model.restartCore?() }.buttonStyle(HButtonStyle(.secondary))
                    }
                }
                if let problem = model.settings.folderError {
                    Text(problem).font(HeronFont.callout).foregroundStyle(theme.danger).fixedSize(horizontal: false, vertical: true)
                }
                Text("Heron reads and writes here. Folders that hold secrets are refused in every mode.").font(HeronFont.callout).foregroundStyle(theme.ink2)
            }
            group("While you are away") {
                Toggle("Keep working while I'm away", isOn: Binding(get: { model.keepWorking.isOn }, set: { on in Task { await model.keepWorking.set(on) } }))
                Text("Your agents, bot teams and schedules go on after you close the window. The Mac stays awake while it is plugged in, and the screen can turn off.")
                    .font(HeronFont.callout).foregroundStyle(theme.ink2)
                Text("It can't work while the Mac sleeps: with a MacBook's lid closed (unless it is plugged in and uses an external display), or on battery. Teams pause then and go on when the Mac wakes. After a restart they go on once you sign in. Quitting Heron stops agents and teams. Schedules can go on: see Startup below.")
                    .font(HeronFont.callout).foregroundStyle(theme.ink2)
                if model.keepWorking.isOn { awayNotes }
                if let error = model.keepWorking.error {
                    Text(error).font(HeronFont.callout).foregroundStyle(theme.danger)
                }
            }
            group("Startup") {
                Toggle("Keep schedules running after I quit", isOn: Binding(get: { model.settings.launchAtLogin }, set: { on in Task { await model.settings.setLaunchAtLogin(on) } }))
                Text("A small helper without a window runs your schedules while Heron is closed, also after a restart. It can't show notifications or reach your iPhone: what it did is in your Inbox when you open Heron. A job that needs a subscription login still waits until you allow that.")
                    .font(HeronFont.callout).foregroundStyle(theme.ink2)
                if let error = model.settings.launchError {
                    Text(error).font(HeronFont.callout).foregroundStyle(theme.danger)
                }
                Toggle("Show Heron in the menu bar", isOn: Bindable(model.preferences).showMenuBarExtra)
                    .disabled(model.keepWorking.isOn)
                    .help(model.keepWorking.isOn ? "Shown while “Keep working while I'm away” is on." : "")
                Text("The menu bar item keeps Heron, and its schedules, running when you close the window.").font(HeronFont.callout).foregroundStyle(theme.ink2)
            }
            HeadsUpsSettings(store: model.headsUps)
            QuickSettings(quick: model.quick)
            group("While you were away") {
                Toggle("Open the recap when I come back", isOn: Bindable(model.preferences).opensRecap)
                Text("After half an hour away, Heron shows what ended and what waits for you. Switched off, it is a line on Today instead.")
                    .font(HeronFont.callout).foregroundStyle(theme.ink2)
            }
            group("Conversation memory") {
                let settings = model.settings
                if let current = settings.automaticMemory {
                    Toggle("Learn about me from conversations", isOn: Binding(
                        get: { current }, set: { value in Task { await settings.setAutomaticMemory(value) } }
                    ))
                    .disabled(settings.savingMemory)
                } else if settings.loadState == .loading || settings.savingMemory {
                    Text("Checking conversation memory…").foregroundStyle(theme.ink2)
                } else {
                    Button("Check conversation memory again") { Task { await settings.load() } }
                        .buttonStyle(HButtonStyle(.secondary))
                }
                Text("After a chat, your model can suggest facts for you to review in Memory. Provider charges may apply. Turning this off keeps existing memories and leaves folder activity settings alone.")
                    .font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
                if let issue = settings.memoryIssue {
                    Text(issue).font(HeronFont.callout).foregroundStyle(theme.danger)
                }
            }
            group("Conversations") {
                Picker("Delete old conversations", selection: Binding(get: { model.settings.conversationExpiryDays },
                                                                     set: { days in Task { await model.settings.chooseConversationExpiry(days: days) } })) {
                    ForEach(SettingsStore.expiryChoices, id: \.days) { Text($0.label).tag($0.days) }
                    if !SettingsStore.expiryChoices.contains(where: { $0.days == model.settings.conversationExpiryDays }) {
                        Text("After \(model.settings.conversationExpiryDays) days").tag(model.settings.conversationExpiryDays)
                    }
                }
                .confirmationDialog("Delete conversations older than \(model.settings.expiryAsk ?? 0) days?",
                                    isPresented: Binding(get: { model.settings.expiryAsk != nil }, set: { if !$0 { model.settings.expiryAsk = nil } }),
                                    titleVisibility: .visible, presenting: model.settings.expiryAsk) { days in
                    Button("Delete after \(days) days", role: .destructive) { Task { await model.settings.setConversationExpiry(days: days) } }
                    // Return cancels.
                    Button("Cancel", role: .cancel) {}.keyboardShortcut(.defaultAction)
                } message: { days in
                    Text("Within a day, Heron deletes the conversations you have not touched for \(days) days. You can't get them back. Pinned conversations and ones still replying are kept.")
                }
                .frame(maxWidth: 320)
                Text("Heron deletes conversations you have not touched for that long, once a day. Pinned conversations and ones still replying are kept.")
                    .font(HeronFont.callout).foregroundStyle(theme.ink2)
                if let error = model.settings.expiryError { Text(error).font(HeronFont.callout).foregroundStyle(theme.danger) }
            }
            group("Setup") {
                Button("Run setup again…") {
                    SettingsMainAction.setup.perform(on: model) { openWindow(id: $0) }
                }.buttonStyle(HButtonStyle(.secondary))
                Text("Goes through your name, the risk notice, your AI and a first job again. Nothing is reset: what Heron already knows stays.")
                    .font(HeronFont.callout).foregroundStyle(theme.ink2)
                Button("Import past AI sessions") {
                    SettingsMainAction.sessions.perform(on: model) { openWindow(id: $0) }
                }.buttonStyle(HButtonStyle(.secondary))
                .disabled(model.sessionNavigationIssue != nil)
                Text(model.sessionNavigationIssue ?? "Find sessions from other AI tools on this Mac and continue them here.")
                    .font(HeronFont.callout).foregroundStyle(theme.ink2)
            }
            MoveBackupView(store: model.moveBackup, restart: { model.restartCore?() })
            CrashReportsView(store: model.crashReports)
        }
        .task { model.updates.refresh(); await model.settings.refreshLaunchAtLogin(); await model.keepWorking.load() }
        .confirmationDialog("Change the working folder?", isPresented: Binding(get: { model.settings.folderChoice != nil }, set: { if !$0 { model.settings.cancelFolder() } }),
                            presenting: model.settings.folderChoice) { folder in
            Button("Change and restart the core") { Task { if await model.settings.confirmFolder(folder), model.settings.folderWaiting != nil { model.restartCore?() } } }
            // Return cancels.
            Button("Cancel", role: .cancel) { model.settings.cancelFolder() }.keyboardShortcut(.defaultAction)
        } message: { folder in
            Text("Heron will read and write in \(folder) instead of \(model.settings.workspace ?? "the folder it uses now"). Files stay where they are. Heron's core restarts, which stops a reply under way.")
        }
    }

    @ViewBuilder private var updates: some View {
        let store = model.updates
        HStack {
            Text(store.version.map { "Heron \($0)" } ?? "Heron, development build").foregroundStyle(theme.ink).textSelection(.enabled)
            Spacer()
            if store.isSetUp {
                Button("Check for Updates…") { store.check() }.buttonStyle(HButtonStyle(.secondary)).disabled(!store.canCheck)
            }
        }
        if store.isSetUp {
            Toggle("Check for updates automatically", isOn: Binding(get: { store.checksAutomatically }, set: { store.setChecksAutomatically($0) }))
            Text(store.automaticNote).font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
            if let last = store.lastCheck {
                Text("Last checked \(last.formatted(date: .abbreviated, time: .shortened)).").font(HeronFont.callout).foregroundStyle(theme.ink2)
            }
        } else {
            Text("Updates aren't set up in this build, so Heron can't look for new versions.")
                .font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
        }
    }

    /// What still stands in the way while the switch is on.
    @ViewBuilder private var awayNotes: some View {
        if !model.keepWorking.isPluggedIn {
            Label("On battery, so this Mac may sleep. Plug it in to keep it awake.", systemImage: "battery.50percent")
                .font(HeronFont.callout).foregroundStyle(theme.ink)
        }
        if !model.keepWorking.opensAtLogin {
            HStack(alignment: .firstTextBaseline) {
                Label("Heron won't open after a restart until you allow it in Login Items.", systemImage: "arrow.clockwise")
                    .font(HeronFont.callout).foregroundStyle(theme.ink)
                Button("Open Login Items…") { model.keepWorking.openLoginItems() }.buttonStyle(HButtonStyle(.link))
            }
        }
        if model.settings.settings?.allowSubscriptionUnattended == false {
            HStack(alignment: .firstTextBaseline) {
                Text("Schedules, and teams after a restart, wait for you when they use a subscription login.")
                    .font(HeronFont.callout).foregroundStyle(theme.ink2)
                Button("Allow in Model…") { model.openSettings(.model) }.buttonStyle(HButtonStyle(.link))
            }
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Choose"
        if let folder = model.settings.folderRefused ?? model.settings.workspace { panel.directoryURL = URL(fileURLWithPath: (folder as NSString).expandingTildeInPath) }
        if panel.runModal() == .OK, let folder = panel.url { model.settings.pickFolder(folder) }
    }

    private func group<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: Spacing.s2) { SectionLabel(title); content() }
    }
}

private struct PersonaTab: View {
    @Environment(\.openWindow) private var openWindow
    @Bindable var model: AppModel
    @Environment(\.heronTheme) private var theme
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let persona = model.persona
        VStack(alignment: .leading, spacing: Spacing.s4) {
            Text("Name and personality").font(HeronFont.title3).foregroundStyle(theme.ink)
            VStack(alignment: .leading, spacing: Spacing.s2) {
                SectionLabel("Name")
                TextField(model.agentName, text: Bindable(persona).draftName).textFieldStyle(.roundedBorder).frame(maxWidth: 320)
                    .accessibilityLabel("Agent name")
                    .disabled(persona.loadState.isLoading)
                if persona.isDirty, let problem = persona.nameProblem {
                    Text(problem).font(HeronFont.callout).foregroundStyle(theme.danger)
                }
            }
            VStack(alignment: .leading, spacing: Spacing.s2) {
                SectionLabel("Personality")
                TextEditor(text: Bindable(persona).draftText).font(HeronFont.body).frame(height: 140)
                    .scrollContentBackground(.hidden).padding(6)
                    .background(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).fill(theme.raised))
                    .accessibilityLabel("Personality")
                    .disabled(persona.loadState.isLoading)
                Text("\(persona.charactersLeft) characters left").font(HeronFont.sub).monospacedDigit()
                    .foregroundStyle(persona.charactersLeft < 0 ? theme.danger : theme.ink3)
            }
            HStack {
                Button("Save") { Task { await persona.save() } }.buttonStyle(HButtonStyle(.primary)).disabled(!persona.canSave)
                if persona.saved && !persona.isDirty { Label("Saved", systemImage: "checkmark").foregroundStyle(theme.ok) }
            }
            if let problem = persona.loadState.failureText {
                Text(problem).font(HeronFont.callout).foregroundStyle(theme.danger).fixedSize(horizontal: false, vertical: true)
            }
            Divider().overlay(theme.hairline)
            VStack(alignment: .leading, spacing: Spacing.s2) {
                SectionLabel("Getting to know you")
                Text("\(model.agentName) can ask a few questions about you and your work, then remember the answers. You confirm each one in Memory.")
                    .font(HeronFont.callout).foregroundStyle(theme.ink2)
                Button("Start the questions") {
                    SettingsMainAction.questions.perform(on: model) { openWindow(id: $0) }
                }.buttonStyle(HButtonStyle(.secondary))
                    .disabled(model.newChatDraftIssue != nil)
                if let issue = model.newChatDraftIssue {
                    Text(issue).font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}

private struct AppearanceTab: View {
    @Bindable var model: AppModel
    @Environment(\.heronTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s5) {
            AppearancePickers(preferences: model.preferences, agentName: model.agentName)
            if model.preferences.avatarStyle == .figure { HeronLookSection(model: model) }
            VStack(alignment: .leading, spacing: Spacing.s2) {
                SectionLabel("Light or dark")
                Picker("Light or dark", selection: Bindable(model.preferences).appearance) {
                    ForEach(AppearanceChoice.allCases) { Text($0.title).tag($0) }
                }.pickerStyle(.segmented).labelsHidden().frame(maxWidth: 280)
            }
            VStack(alignment: .leading, spacing: Spacing.s2) {
                SectionLabel("Text size")
                Picker("Text size", selection: Bindable(model.preferences).textSize) {
                    ForEach(TextSizeChoice.allCases) { Text($0.title).tag($0) }
                }.pickerStyle(.segmented).labelsHidden().frame(maxWidth: 280)
                Text("Changes the words on every page. Menus and some buttons keep the size macOS gives them. ⌘+ and ⌘− do it too.").font(HeronFont.callout).foregroundStyle(theme.ink2)
            }
        }
    }
}

private struct ModelTab: View {
    @Bindable var model: AppModel
    @Environment(\.heronTheme) private var theme

    var body: some View {
        let store = model.settings
        VStack(alignment: .leading, spacing: Spacing.s4) {
            LocalModelsSection(store: model.localModels) { await store.load(); await model.refreshState() }
            APIKeyModelSection(model: model)
            if let trouble = store.settings?.modelTrouble {
                Text("Your main model's provider \(trouble). \(store.settings?.switchAccounts == true ? "Another account you connected answers when it can." : "")")
                    .font(HeronFont.callout).foregroundStyle(theme.danger).fixedSize(horizontal: false, vertical: true)
            }
            RowGroup {
                ForEach(Array(store.providers.enumerated()), id: \.element.id) { i, p in
                    if i > 0 { RowDivider() }
                    VStack(alignment: .leading, spacing: Spacing.s2) {
                        HStack(alignment: .top, spacing: Spacing.s3) {
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: Spacing.s2) {
                                    Text(p.displayName).font(HeronFont.body.weight(.semibold)).foregroundStyle(theme.ink)
                                    switch p.rowState {
                                    case .signedIn: HTag("Signed in", tone: .ok, symbol: "checkmark")
                                    case .signedOut: HTag("Signed out", tone: .danger)
                                    case .untested: HTag("Untested version", tone: .waiting, symbol: "hand.raised")
                                    case .notInstalled: EmptyView()
                                    }
                                    if p.isActive { HTag("In use", tone: .accent) }
                                }
                                Text(rowLine(p)).font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer()
                            if p.rowState == .notInstalled { installControls(p, store: store) }
                            else if p.rowState == .signedOut && p.signsInHere { ProviderSignInButton(provider: p, store: store.signIn) }
                            else if p.rowState == .untested { Button("Use anyway…") { Task { await store.acceptVersion(p) } }.buttonStyle(HButtonStyle(.secondary)) }
                            else if p.isSelectable && !p.isActive { Button("Use") { Task { await store.select(provider: p) } }.buttonStyle(HButtonStyle(.secondary)) }
                        }
                        ProviderSignInSteps(provider: p, store: store.signIn)
                    }
                    .padding(.horizontal, Spacing.s4).padding(.vertical, 10)
                    .accessibilityElement(children: .contain)
                }
            }
            Text("Heron never stores your CLI password. It runs the app you're signed in to, inside the sandbox, with its own tools turned off.")
                .font(HeronFont.callout).foregroundStyle(theme.ink2)
            if let active = store.activeCLIProvider {
                CLIModelField(store: store, providerName: active.displayName).id(active.id)
            }
            if let on = store.settings?.switchAccounts {
                VStack(alignment: .leading, spacing: Spacing.s1) {
                    Toggle("Use another account when this one can't answer", isOn: Binding(get: { on }, set: { v in Task { await store.setSwitchAccounts(v) } }))
                    Text("Only accounts you connected under Agents. The one that answers gets the conversation, and it may charge by use.")
                        .font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
                }
            }
            VStack(alignment: .leading, spacing: Spacing.s1) {
                Toggle("Let schedules use a subscription login", isOn: Binding(get: { store.settings?.allowSubscriptionUnattended ?? false },
                                                                               set: { v in Task { await store.setUnattended(v) } }))
                Text("Off: scheduled runs wait until you open Heron. Check your provider's terms before turning this on.")
                    .font(HeronFont.callout).foregroundStyle(theme.ink2)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await store.installer.appBecameActive() }
        }
        .sheet(isPresented: Binding(get: { store.installer.phase != .idle }, set: { if !$0 { store.installer.close() } })) {
            InstallSheetView(store: store.installer, signIn: store.signIn)
        }
    }

    private func rowLine(_ p: ProviderStatus) -> String {
        switch p.rowState {
        case .signedIn:
            p.signedInLine
        default: p.detailText
        }
    }

    @ViewBuilder private func installControls(_ p: ProviderStatus, store: SettingsStore) -> some View {
        let installer = store.installer!
        switch p.install {
        case .command:
            Button("Install") { installer.begin(p) }.buttonStyle(HButtonStyle(.secondary))
                .disabled(installer.isRunning)
                .accessibilityLabel("Install \(p.displayName)")
        case .page:
            HStack(spacing: Spacing.s2) {
                if installer.waitingForPage == p.id {
                    Button("Check again") { Task { await installer.checkAgain() } }.buttonStyle(HButtonStyle(.secondary))
                }
                Button(installer.waitingForPage == p.id ? "Open page again" : "Install") { installer.begin(p) }
                    .buttonStyle(HButtonStyle(installer.waitingForPage == p.id ? .link : .secondary))
                    .accessibilityLabel("Open the install page for \(p.displayName)")
            }
        case .none:
            EmptyView()
        }
    }
}

/// `[llm] cli_model` for the CLI in use. Saved on Return or when the field loses focus.
private struct CLIModelField: View {
    let store: SettingsStore
    let providerName: String
    /// The names Heron knows for this app, if any. The app can't list its own.
    @State private var models: ModelMenuStore
    @State private var draft = ""
    @FocusState private var focused: Bool
    @Environment(\.heronTheme) private var theme

    init(store: SettingsStore, providerName: String) {
        self.store = store
        self.providerName = providerName
        _models = State(initialValue: ModelMenuStore(client: store.client))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s1) {
            SectionLabel("Model")
            if models.models.isEmpty {
                TextField("Let \(providerName) choose", text: $draft)
                    .textFieldStyle(.roundedBorder).frame(maxWidth: 360)
                    .focused($focused)
                    .onSubmit { save() }
                    .onChange(of: focused) { _, isFocused in if !isFocused { save() } }
                    .accessibilityLabel("Model for \(providerName)")
            } else {
                ModelMenu(selection: Binding(get: { draft }, set: { draft = $0; save() }), store: models, question: .known(models.models),
                          emptyTitle: "Let \(providerName) choose", label: "Model for \(providerName)")
            }
            Text("The model name as \(providerName) writes it, for example opencode/deepseek-v4.1-flash-free or anthropic/claude-sonnet-5-5. Leave it empty and \(providerName) uses its own default, which may be a paid model.")
                .font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
        }
        .onAppear { draft = store.settings?.cliModel ?? "" }
        .task { if models.models.isEmpty { await models.follow(.settings) } }
        .onChange(of: store.settings?.cliModel) { _, saved in if !focused { draft = saved ?? "" } }
    }

    private func save() { Task { await store.setCLIModel(draft) } }
}

private struct PermissionsTab: View {
    @Bindable var model: AppModel
    @Environment(\.heronTheme) private var theme

    var body: some View {
        let store = model.settings
        let sandboxed = store.sandboxOn && !store.unrestricted
        VStack(alignment: .leading, spacing: Spacing.s5) {
            VStack(alignment: .leading, spacing: Spacing.s2) {
                SectionLabel("Sandbox")
                HStack(alignment: .top, spacing: Spacing.s3) {
                    Image(systemName: sandboxed ? "lock.shield" : "exclamationmark.triangle")
                        .foregroundStyle(sandboxed ? theme.ok : theme.danger)
                    if store.sandboxOn && store.unrestricted {
                        Text("Off for commands in conversations you type here, because unrestricted mode is on. Everything else still runs in it.")
                    } else if store.sandboxOn {
                        Text("On (macOS sandbox). Commands and CLI models can read \(store.settings?.workspace ?? "~/Work") and the folders you allow below. Everything else asks first, and secrets are always refused.")
                    } else {
                        Text("Off. The macOS sandbox didn't start, so Heron won't run shell commands or CLI models. Chat with an API-key model still works.")
                    }
                }
                .foregroundStyle(theme.ink).fixedSize(horizontal: false, vertical: true)
                .padding(Spacing.s3).frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: Radius.card, style: .continuous).fill(sandboxed ? theme.okSoft : theme.dangerSoft))
                .accessibilityElement(children: .combine)
            }
            VStack(alignment: .leading, spacing: Spacing.s2) {
                SectionLabel("Permission mode")
                // None is selected in unrestricted mode, so that choosing any of them ends it.
                Picker("Permission mode", selection: Binding<PermissionMode?>(get: { store.unrestricted ? nil : store.mode },
                                                                              set: { m in if let m { Task { await store.setMode(m); await model.refreshState() } } })) {
                    ForEach(PermissionMode.allCases, id: \.self) { Text($0.title).tag(Optional($0)) }
                }.pickerStyle(.segmented).labelsHidden().frame(maxWidth: 420)
                Text(store.unrestricted ? UnrestrictedCopy.underneath(store.mode.title) : store.mode.sentence).font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
            }
            UnrestrictedSection(model: model)
            SavedLoginsSection(store: model.savedLogins)
            VStack(alignment: .leading, spacing: Spacing.s2) {
                SectionLabel("What you've allowed")
                if store.grants.isEmpty {
                    Text("Nothing yet. When Heron asks, press “Always allow” and it stops asking for that kind of action.").foregroundStyle(theme.ink2)
                } else {
                    RowGroup {
                        ForEach(Array(store.grants.enumerated()), id: \.element.id) { i, g in
                            if i > 0 { RowDivider() }
                            HStack {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(g.text.isEmpty ? (g.kind == "read" ? "Read files in" : "Allowed") : g.text).foregroundStyle(theme.ink)
                                        .fixedSize(horizontal: false, vertical: true)
                                    Text(GrantCopy.dates(g)).font(HeronFont.callout).foregroundStyle(theme.ink2)
                                        .fixedSize(horizontal: false, vertical: true)
                                    Text(g.rule).font(HeronFont.mono).foregroundStyle(theme.ink2)
                                }
                                Spacer()
                                Button("Remove") { Task { await store.revoke(g) } }.buttonStyle(HButtonStyle(.secondary))
                                    .accessibilityLabel("Remove \(g.text.isEmpty ? g.rule : g.text)")
                            }.padding(.horizontal, Spacing.s4).padding(.vertical, 10)
                        }
                    }
                }
            }
            NeverSection(store: store).id(NeverSection.scrollID)
            if !store.ruleNotices.isEmpty {
                VStack(alignment: .leading, spacing: Spacing.s2) {
                    SectionLabel("Older rules")
                    RowGroup {
                        ForEach(Array(store.ruleNotices.enumerated()), id: \.element.id) { i, n in
                            if i > 0 { RowDivider() }
                            VStack(alignment: .leading, spacing: Spacing.s1) {
                                HStack { Text(n.rule).font(HeronFont.mono).foregroundStyle(theme.ink); HTag("No longer applies", tone: .waiting) }
                                Text(n.notice).font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
                            }.padding(.horizontal, Spacing.s4).padding(.vertical, 10)
                        }
                    }
                }
            }
            SandboxSection(store: store)
        }
    }
}

private struct ConnectionsTab: View {
    @Bindable var model: AppModel

    var body: some View {
        let store = model.settings
        VStack(alignment: .leading, spacing: Spacing.s4) {
            AppConnections(model: model)
            ConnectionsPanel(store: store)
            LibrarySection(model: model)
            OffersSettings(model: model)
            WatchSettingsView(watch: model.watch)
            AwarenessPanel(model: model)
        }
    }
}

private struct UsageTab: View {
    @Bindable var model: AppModel
    @Environment(\.heronTheme) private var theme

    var body: some View {
        let usage = model.settings.usage
        VStack(alignment: .leading, spacing: Spacing.s4) {
            if let usage {
                Text("This month: \(usage.monthTokens.formatted()) tokens").font(HeronFont.title3).foregroundStyle(theme.ink).monospacedDigit()
                RowGroup {
                    ForEach(Array(usage.days.enumerated()), id: \.element.id) { i, d in
                        if i > 0 { RowDivider() }
                        HStack {
                            Text(d.day).monospacedDigit().foregroundStyle(theme.ink)
                            Text(d.model).foregroundStyle(theme.ink2)
                            Spacer()
                            Text("\(Fmt.tokens(d.promptTokens)) in · \(Fmt.tokens(d.completionTokens)) out").font(HeronFont.callout).monospacedDigit().foregroundStyle(theme.ink2)
                        }.padding(.horizontal, Spacing.s4).padding(.vertical, 10)
                    }
                }
                if let spending = usage.spending { SpendingSection(store: model.settings, spending: spending) }
                if let axiom = usage.axiom { tokenSaver(axiom) }
            } else if model.settings.loadState.failureText == nil {
                SkeletonRows(count: 3)
            }
        }
    }

    private func tokenSaver(_ axiom: TokenSaver) -> some View {
        VStack(alignment: .leading, spacing: Spacing.s1) {
            Toggle("Use AXIOM to send fewer tokens", isOn: Binding(get: { axiom.enabled }, set: { on in Task { await model.settings.setAxiom(on) } }))
            Text("Works with every model provider. Heron describes rarely used tools only when they are needed, and does not send the same tool output twice. Everything left out can still be read back.")
                .font(HeronFont.callout).foregroundStyle(theme.ink2)
            if axiom.enabled || axiom.savedMonth > 0 {
                Text("Saved about \(Fmt.tokens(max(0, axiom.savedMonth))) tokens this month, \(Fmt.tokens(max(0, axiom.savedToday))) today (estimate)")
                    .font(HeronFont.callout).foregroundStyle(theme.ink).monospacedDigit()
            }
            if let error = model.settings.axiomError {
                Text(error).font(HeronFont.callout).foregroundStyle(theme.danger)
            }
        }
    }
}

/// Saved logins: each one is typed only on its https site, from the Keychain or 1Password, after an approval at this Mac.
private struct SavedLoginsSection: View {
    @Bindable var store: SavedLoginsStore
    @Environment(\.heronTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            SectionLabel("Saved logins")
            Text(SavedLoginCopy.intro).font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
            if store.logins.isEmpty {
                Text("None yet. Without one, Heron hands you the browser to sign in yourself.").foregroundStyle(theme.ink2)
            } else {
                RowGroup {
                    ForEach(Array(store.logins.enumerated()), id: \.element.id) { i, login in
                        if i > 0 { RowDivider() }
                        HStack {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(login.label).foregroundStyle(theme.ink)
                                Text(SavedLoginCopy.row(login)).font(HeronFont.callout).foregroundStyle(theme.ink2)
                            }
                            Spacer()
                            Button("Remove") { store.askToRemove(login) }.buttonStyle(HButtonStyle(.secondary))
                                .accessibilityLabel("Remove \(login.label)")
                        }
                    }
                }
            }
            if let pending = store.pendingRemoval {
                HStack(spacing: Spacing.s3) {
                    Text(SavedLoginCopy.removalSentence(pending)).foregroundStyle(theme.ink).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Button("Cancel") { store.cancelRemoval() }.buttonStyle(HButtonStyle(.secondary))
                    Button("Remove") { Task { await store.confirmRemoval() } }.buttonStyle(HButtonStyle(.danger))
                }
            }
            VStack(alignment: .leading, spacing: Spacing.s2) {
                HStack(spacing: Spacing.s2) {
                    TextField("Name, such as Work GitHub", text: $store.draftLabel).textFieldStyle(.roundedBorder)
                    TextField("id, such as work-github", text: $store.draftID).textFieldStyle(.roundedBorder).frame(maxWidth: 180)
                }
                TextField("https://github.com", text: $store.draftSite).textFieldStyle(.roundedBorder)
                HStack(spacing: Spacing.s2) {
                    Picker("Kept in", selection: $store.draftUsesOnePassword) {
                        Text("Keychain").tag(false)
                        Text("1Password").tag(true)
                    }.pickerStyle(.segmented).fixedSize()
                    TextField(store.draftUsesOnePassword ? "1Password item" : "Keychain item name", text: $store.draftItem).textFieldStyle(.roundedBorder)
                    TextField(store.draftUsesOnePassword ? "Vault (optional)" : "Account (optional)", text: $store.draftAccount).textFieldStyle(.roundedBorder).frame(maxWidth: 160)
                }
                HStack {
                    Spacer()
                    Button("Add login") { Task { await store.add() } }.buttonStyle(HButtonStyle(.primary)).disabled(store.isSaving)
                }
                if let error = store.error {
                    Text(error).font(HeronFont.callout).foregroundStyle(theme.danger).fixedSize(horizontal: false, vertical: true)
                }
            }
            VStack(alignment: .leading, spacing: Spacing.s2) {
                SectionLabel("Forget a site in Heron's browser")
                HStack(spacing: Spacing.s2) {
                    TextField("https://github.com", text: $store.forgetSite).textFieldStyle(.roundedBorder)
                    Button("Forget site") { Task { await store.forget() } }.buttonStyle(HButtonStyle(.secondary))
                }
                if let note = store.forgetNote {
                    Text(note).font(HeronFont.callout).foregroundStyle(theme.ink2)
                }
            }
        }
        .task { await store.load() }
    }
}

/// The words under a permission in "What you've allowed".
enum GrantCopy {
    /// When it was allowed and last used. Only recent activity is looked at, so this never says "never used".
    static func dates(_ g: Grant) -> String {
        let used = g.lastUsed.map { "Last used \(Fmt.format("d MMM yyyy", $0))" } ?? "Not used lately"
        guard let given = g.given else { return used }
        return "Allowed on \(Fmt.format("d MMM yyyy", given)) · \(used)"
    }
}
