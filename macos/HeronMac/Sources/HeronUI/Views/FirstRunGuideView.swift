import AppKit
import HeronAvatar
import HeronCore
import SwiftUI

/// The guide from an app just opened to a first finished job: hello, the risks, an AI, a job, and then what can wait.
/// Heron stands on its lake at the left and the steps are in a panel at the right.
public struct FirstRunView: View {
    @Bindable var model: AppModel
    /// The optional step that is open, once the first job is done or skipped.
    @State private var opened: NextStep?
    @State private var savingHello = false
    @Environment(\.heronTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(model: AppModel) { self.model = model }

    init(model: AppModel, opened: NextStep?) {
        self.model = model
        _opened = State(initialValue: opened)
    }

    private var store: FirstRunStore { model.firstRun }
    private var job: FirstJobStore { model.firstJob }

    public var body: some View {
        ZStack(alignment: .trailing) {
            GuideLakeView(scene: scene, look: model.looks.shown.heron, covered: panelWidth + Spacing.s5 * 2, agentName: store.botNameShown)
            VStack(spacing: 0) {
                if store.step == .risks, let notice = store.notice {
                    // It has its own step bar and buttons, and its own box to scroll in.
                    RiskNoticeScreen(notice: notice, sandboxOn: store.sandboxOn, noticeUpdated: store.noticeUpdated, problem: store.error,
                                     accepted: Bindable(store).accepted, avatarStyle: model.preferences.avatarStyle,
                                     onAccept: { Task { await store.accept() } },
                                     onQuit: { NSApp.terminate(nil) }, onClose: closeAction)
                } else {
                    FirstRunStepBar(current: store.step, onClose: closeAction)
                    page.padding(Spacing.s6)
                }
            }
            .frame(width: panelWidth)
            .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(theme.window))
            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(theme.cardBorder, lineWidth: theme.cardBorderWidth))
            .shadow(color: .black.opacity(0.18), radius: 18, y: 8)
            .padding(Spacing.s5)
        }
        .animation(Motion.animation(Motion.slow, reduceMotion: reduceMotion), value: store.step)
        .animation(Motion.animation(Motion.slow, reduceMotion: reduceMotion), value: job.phase)
        .animation(Motion.animation(Motion.slow, reduceMotion: reduceMotion), value: opened)
        .task { await model.looks.load() }
        .task(id: job.needsSettling) { await job.settle() }
        // The same question, in the same sheet, as everywhere else in the app.
        .sheet(item: Binding(get: { model.chat.liveApproval }, set: { _ in })) { request in
            ApprovalSheetView(request: request, avatarStyle: model.preferences.avatarStyle, agentName: model.agentName, passwords: model.passwords, problem: model.chat.answerProblem) { decision in
                Task { await job.answer(decision) }
            }
            .interactiveDismissDisabled(true)
        }
        .onChange(of: model.chat.needsRiskNotice) { _, needs in
            guard needs else { return }
            model.chat.clearRiskNoticeRequest()
            store.accepted = false
            store.step = .risks
            Task { await store.load() }
        }
    }

    /// Only a re-run can be closed: a first run has nothing to go back to.
    private var closeAction: (() -> Void)? { model.isRerunningSetup ? { model.cancelSetupAgain() } : nil }

    private var panelWidth: CGFloat {
        switch store.step {
        case .hello, .job: 440
        case .risks: 580
        case .model: 540
        case .next: opened == nil ? 440 : 600
        }
    }

    // MARK: Heron

    private var scene: GuideScene {
        var s = GuideScene(mood: .idle, line: "", progress: Double(store.step.rawValue) / Double(FirstRunStore.Step.allCases.count - 1))
        switch store.step {
        case .hello:
            s.line = "Hello! I'm \(store.botNameShown)."
            s.mood = .speaking
        case .risks:
            s.line = "Read this first, please."
        case .model:
            s.line = store.wantsAPIKey ? "One key opens the door." : "I need an AI to think with."
            s.mood = .thinking
        case .job:
            switch job.phase {
            case .choosing: s.line = "What shall I do first?"
            case .telling: (s.line, s.mood) = ("I'm listening.", .listening)
            case .working:
                s.waiting = model.chat.liveApproval != nil
                (s.line, s.mood) = s.waiting ? ("Now I need you.", .waiting) : ("On it!", .thinking)
            case .caught: (s.line, s.mood, s.hasCatch) = ("Got it!", .done, true)
            case .answered: (s.line, s.mood) = ("There you go.", .done)
            case .refused: s.line = "Then I leave it."
            case .parked: s.line = "It can wait."
            case .failed: (s.line, s.mood) = ("That didn't work.", .error)
            }
        case .next:
            s.line = opened == .look ? "What shall I wear?" : ""
            s.hasCatch = job.phase == .caught
        }
        return s
    }

    // MARK: Pages

    @ViewBuilder private var page: some View {
        switch store.step {
        case .hello: hello
        case .risks: loadingRisks
        case .model: connect
        case .job: jobPage
        case .next: next
        }
    }

    private func heading(_ title: String, _ text: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            Text(title).font(HeronFont.large).foregroundStyle(theme.ink).fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
            if let text { Text(text).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func problem(_ text: String) -> some View {
        Text(text).font(HeronFont.callout).foregroundStyle(theme.danger).fixedSize(horizontal: false, vertical: true)
    }

    private var hello: some View {
        VStack(alignment: .leading, spacing: Spacing.s5) {
            heading("Nice to meet you", "I can help with jobs on this Mac. After setup, you can try your first one.")
            VStack(alignment: .leading, spacing: Spacing.s2) {
                SectionLabel("What should I call you?")
                TextField("Your first name", text: Bindable(store).ownerName).textFieldStyle(.roundedBorder).controlSize(.large)
                    .accessibilityLabel("Your name")
            }
            VStack(alignment: .leading, spacing: Spacing.s2) {
                SectionLabel("And what would you like to call me?")
                TextField(store.savedBotName, text: Bindable(store).botName).textFieldStyle(.roundedBorder).controlSize(.large)
                    .accessibilityLabel("Your main bot's name")
                    .accessibilityHint("Leave it as it is to keep \(store.savedBotName)")
                HStack(spacing: Spacing.s2) {
                    ForEach(FirstRunStore.botNameIdeas, id: \.self) { idea in
                        let picked = store.botNameShown == idea
                        Button(idea) { store.botName = idea }
                            .buttonStyle(HButtonStyle(.secondary))
                            .accessibilityLabel("Call me \(idea)")
                            .accessibilityAddTraits(picked ? .isSelected : [])
                    }
                }
                Text("The app is still called Heron. You can change my name later in Settings › Heron.")
                    .font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
                if let problem = store.botNameValidation ?? store.botNameProblem { self.problem(problem) }
            }
            HStack {
                Spacer()
                Button(savingHello ? "Saving…" : "Continue") {
                    savingHello = true
                    Task {
                        let kept = await model.keepBotName()
                        savingHello = false
                        if kept {
                            model.keepOwnerName()
                            store.continueFromHello()
                        }
                    }
                }
                .buttonStyle(HButtonStyle(.primary)).keyboardShortcut(.defaultAction)
            }
        }
        .disabled(savingHello)
        .onChange(of: store.botName) { _, _ in store.noteBotNameProblem(nil) }
    }

    private var loadingRisks: some View {
        VStack(alignment: .leading, spacing: Spacing.s4) {
            if let failure = store.loadState.failureText {
                heading("Heron couldn't start", failure)
                Button("Try again") { Task { await store.load() } }.buttonStyle(HButtonStyle(.primary)).keyboardShortcut(.defaultAction)
            } else {
                heading("Starting Heron…", "This usually takes a second or two.")
            }
        }
    }

    // MARK: Connect an AI

    private var connect: some View {
        VStack(alignment: .leading, spacing: Spacing.s4) {
            if store.wantsAPIKey { apiKey } else { aiApps }
            if let error = store.error { problem(error) }
        }
        .task { await model.settings.load() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            // Back from a sign-in or an install page: what changed shows without a press.
            Task {
                await model.settings.installer.appBecameActive()
                await store.checkAgain()
            }
        }
        .onChange(of: model.settings.installer.phase) { _, phase in
            if phase == .idle { Task { await store.checkAgain() } }
        }
        .onChange(of: model.settings.signIn.isOpen) { _, open in
            if !open { Task { await store.checkAgain() } }
        }
        .sheet(isPresented: Binding(get: { model.settings.installer.phase != .idle }, set: { if !$0 { model.settings.installer.close() } })) {
            InstallSheetView(store: model.settings.installer, signIn: model.settings.signIn)
        }
    }

    @ViewBuilder private var aiApps: some View {
        heading(store.recommendedID == nil ? "Which AI do you have?" : "Found one on this Mac",
                "Heron thinks with an AI app on this Mac that you're signed in to. You sign in on the company's own page and never type a password here. AI use runs on your own account there. Heron includes no AI credits.")
        HScroll(maxHeight: 380) {
            ProviderRows(providers: store.providers, recommendedID: store.recommendedID, selection: Bindable(store).selectedProviderID,
                         onAcceptUntested: { p in Task { await model.settings.acceptVersion(p); await store.checkAgain() } },
                         installer: model.settings.installer, signIn: model.settings.signIn)
        }
        LocalModelsSection(store: model.localModels, saysHow: false) {
            store.useModelOnThisMac()
            await model.settings.load()
            await model.refreshState()
        }
        HStack {
            Button("Use an API key instead") { store.useAPIKeyInstead() }.buttonStyle(HButtonStyle(.link))
            Button("Check again") { Task { await store.checkAgain() } }.buttonStyle(HButtonStyle(.link))
            Spacer()
            if !store.canContinueFromModel {
                Button("Set up later") { Task { await store.continueToNext() } }.buttonStyle(HButtonStyle(.link))
            }
            Button("Continue") { Task { await store.continueFromModel() } }
                .buttonStyle(HButtonStyle(.primary)).disabled(!store.canContinueFromModel).keyboardShortcut(.defaultAction)
        }
    }

    @ViewBuilder private var apiKey: some View {
        heading("Use an API key", "Paste a key from the company's own page. I check it and pick a good model. You pay that company for what Heron uses. Heron includes no AI credits.")
        if let failure = model.teams.loadError { problem(failure) }
        KeyConnectForm(store: model.teams, mainModelChanged: {
            await model.settings.load()
            await model.refreshState()
        }, titled: false)
        .task { await model.teams.load() }
        if model.hasWorkingKey {
            Text("You can limit what Heron spends in Settings › Usage.").font(HeronFont.callout).foregroundStyle(theme.ink2)
                .fixedSize(horizontal: false, vertical: true)
        }
        HStack {
            Button("Back") { store.useAnAppInstead() }.buttonStyle(HButtonStyle(.secondary))
            Spacer()
            Button("Continue") { store.continueWithKey() }.buttonStyle(HButtonStyle(.primary)).disabled(!model.hasWorkingKey)
        }
    }

    // MARK: The first job

    @ViewBuilder private var jobPage: some View {
        switch job.phase {
        case .choosing: chooseJob
        case .telling: tellJob
        case .working: working
        case .caught: caught
        case .answered:
            ended("Here is what I found", job.answerText, again: "Another job") { job.chooseAgain() }
        case .refused:
            ended("Nothing was saved", "You said no, so I stopped there. Tell me what to do differently, or pick another job.", again: "Change it") { job.changeWords() }
        case .parked:
            ended("It waits in your Inbox", "I had a question and no answer came, so I put it in your Inbox. Answer it there when you like.", again: "Another job") { job.chooseAgain() }
        case .failed(let card):
            ended(card.title, card.text, again: "Try again") { job.changeWords() }
        }
    }

    private var skip: some View {
        Button("Skip for now") { Task { await store.continueToNext() } }.buttonStyle(HButtonStyle(.link))
    }

    private var chooseJob: some View {
        VStack(alignment: .leading, spacing: Spacing.s4) {
            heading("Your first job", "Pick one, or say it in your own words. Each takes a minute or two.")
            VStack(spacing: Spacing.s2) {
                ForEach(FirstJobIdea.offered) { idea in
                    GuideRow(symbol: idea.symbol, title: idea.title, about: idea.about) { job.pick(idea) }
                }
            }
            VStack(alignment: .leading, spacing: Spacing.s2) {
                SectionLabel("Something else")
                TextField("Give \(model.agentName) a job", text: Bindable(job).words).textFieldStyle(.roundedBorder).controlSize(.large)
                    .onSubmit { Task { await job.startOwn() } }
                    .accessibilityLabel("A job in your own words")
            }
            HStack {
                skip
                Spacer()
                Button("Start") { Task { await job.startOwn() } }.buttonStyle(HButtonStyle(.primary)).disabled(!job.canStart)
            }
        }
    }

    private var tellJob: some View {
        VStack(alignment: .leading, spacing: Spacing.s4) {
            heading(job.idea?.title ?? "")
            VStack(alignment: .leading, spacing: Spacing.s2) {
                SectionLabel(job.idea?.question ?? "")
                if job.idea?.picksFolder == true {
                    HStack(spacing: Spacing.s3) {
                        if let folder = job.folder { Label(folder.lastPathComponent, systemImage: "folder").foregroundStyle(theme.ink).lineLimit(1) }
                        Button(job.folder == nil ? "Choose a folder…" : "Change…") { chooseFolder() }.buttonStyle(HButtonStyle(.secondary))
                    }
                    Text("The file names go to the AI you connected. I ask before I look outside my own folder.")
                        .font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
                } else {
                    TextField(job.idea?.example ?? "", text: Bindable(job).words, axis: .vertical)
                        .lineLimit(3...6).textFieldStyle(.roundedBorder).controlSize(.large)
                        .accessibilityLabel(job.idea?.question ?? "")
                }
            }
            HStack {
                Button("Back") { job.chooseAgain() }.buttonStyle(HButtonStyle(.secondary))
                Spacer()
                Button("Start") { Task { await job.start() } }.buttonStyle(HButtonStyle(.primary)).disabled(!job.canStart)
                    .keyboardShortcut(.defaultAction)
            }
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "Choose"
        panel.directoryURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        if panel.runModal() == .OK { job.folder = panel.url }
    }

    private var working: some View {
        VStack(alignment: .leading, spacing: Spacing.s4) {
            heading(job.idea?.title ?? "Your first job", model.chat.liveApproval == nil ? "I'm working on it. You can watch." : "I have a question for you.")
            VStack(alignment: .leading, spacing: Spacing.s3) {
                if job.steps.isEmpty {
                    HStack(spacing: Spacing.s3) { ProgressView().controlSize(.small); Text("Thinking about it").foregroundStyle(theme.ink) }
                }
                ForEach(job.steps.suffix(6)) { GuideStepRow(step: $0) }
            }
            HStack {
                Button("Stop") { Task { await job.stop() } }.buttonStyle(HButtonStyle(.secondary)).disabled(!model.chat.isRunning || model.chat.isStopping)
                Spacer()
            }
        }
    }

    private var caught: some View {
        VStack(alignment: .leading, spacing: Spacing.s4) {
            heading(store.ownerName.isEmpty ? "Your first catch!" : "Your first catch, \(store.ownerName)!", job.answerText)
            if let file = job.files.first {
                CaughtFile(file: file)
                HStack {
                    Text("Saved as \(file.path) in your Heron folder.").font(HeronFont.callout).foregroundStyle(theme.ink2)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([place(of: file)]) }.buttonStyle(HButtonStyle(.link))
                }
            }
            HStack {
                Button("Another job") { job.chooseAgain() }.buttonStyle(HButtonStyle(.link))
                Spacer()
                Button("Continue") { Task { await store.continueToNext() } }.buttonStyle(HButtonStyle(.primary)).keyboardShortcut(.defaultAction)
            }
        }
    }

    private func place(of file: RunFileDiff) -> URL {
        let home = URL(fileURLWithPath: ((model.state?.workspace ?? "~") as NSString).expandingTildeInPath, isDirectory: true)
        return URL(fileURLWithPath: file.path, relativeTo: home).absoluteURL
    }

    private func ended(_ title: String, _ text: String, again: String, action: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: Spacing.s4) {
            heading(title)
            HScroll(maxHeight: 300) { MarkdownText(markdown: text) }
            HStack {
                Button(again, action: action).buttonStyle(HButtonStyle(.secondary))
                Spacer()
                Button("Continue") { Task { await store.continueToNext() } }.buttonStyle(HButtonStyle(.primary)).keyboardShortcut(.defaultAction)
            }
        }
    }

    // MARK: What can wait

    @ViewBuilder private var next: some View {
        if let opened { nextPage(opened) } else {
            VStack(alignment: .leading, spacing: Spacing.s4) {
                if store.error != nil {
                    heading("Finish setup", "Choose Go to Heron to try saving again.")
                } else {
                    heading(store.ownerName.isEmpty ? "You're all set" : "You're all set, \(store.ownerName)",
                            "Talk to \(model.agentName) whenever you like. These steps stay on Today until you want them.")
                }
                VStack(spacing: Spacing.s2) {
                    GuideRow(symbol: "rectangle.stack", title: "Import past AI sessions", about: "Continue work from Claude Code, Codex, Cursor and other tools") {
                        Task { await model.finishFirstRun(opening: .sessions) }
                    }
                    ForEach(NextStep.allCases) { step in
                        GuideRow(symbol: step.symbol, title: step.title(for: model.agentName), about: step.about(model.agentName), done: model.isDone(step)) {
                            if step == .team { Task { await model.finishFirstRun(opening: .agents) } } else { opened = step }
                        }
                    }
                }
                if let error = store.error { problem(error) }
                HStack {
                    FeatureTourButton(model: model)
                    Spacer()
                    Button("Go to Heron") { Task { await model.finishFirstRun() } }.buttonStyle(HButtonStyle(.primary)).keyboardShortcut(.defaultAction)
                }
            }
            .task {
                async let connections: Bool = model.settings.reloadConnections()
                async let phones: Void = model.phones.load()
                async let agents: Void = model.agents.load()
                _ = await (connections, phones, agents)
            }
        }
    }

    private func nextPage(_ step: NextStep) -> some View {
        VStack(alignment: .leading, spacing: Spacing.s4) {
            heading(step.title(for: model.agentName))
            HScroll {
                switch step {
                case .sources: ConnectionsPanel(store: model.settings)
                case .phone: PhoneTab(store: model.phones)
                case .look: HeronLookSection(model: model)
                case .team: EmptyView()
                }
            }
            HStack {
                Spacer()
                Button("Done") { opened = nil }.buttonStyle(HButtonStyle(.primary)).keyboardShortcut(.defaultAction)
            }
        }
    }
}

// MARK: Parts

/// A large row to press: a job, or something to set up. One that is done says so and can still be opened.
struct GuideRow: View {
    let symbol: String
    let title: String
    let about: String
    var done = false
    let action: () -> Void
    @Environment(\.heronTheme) private var theme
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: Spacing.s3) {
                Image(systemName: done ? "checkmark.circle" : symbol).font(HeronFont.plain(.title2)).foregroundStyle(done ? theme.ok : theme.accent).frame(width: 30)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(HeronFont.body.weight(.semibold)).foregroundStyle(theme.ink)
                    Text(about).font(HeronFont.callout).foregroundStyle(theme.ink2)
                }
                Spacer(minLength: 0)
                if done { Text("Done").font(HeronFont.callout).foregroundStyle(theme.ok) }
            }
            .padding(.horizontal, Spacing.s4).padding(.vertical, Spacing.s3)
            .background(RoundedRectangle(cornerRadius: Radius.sheet, style: .continuous).fill(theme.surface))
            .overlay(RoundedRectangle(cornerRadius: Radius.sheet, style: .continuous)
                .stroke(hovering ? theme.accent : theme.cardBorder, lineWidth: hovering ? 1.5 : theme.cardBorderWidth))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityElement(children: .combine)
    }
}

/// One thing Heron did, in words. The names of tools are left to the conversation.
private struct GuideStepRow: View {
    let step: ChatStep
    @Environment(\.heronTheme) private var theme

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Spacing.s3) {
            switch step.status {
            case .running: ProgressView().controlSize(.small)
            case .waiting: Circle().fill(theme.waitingMark).frame(width: 10, height: 10)
            case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(theme.ok)
            case .failed: Image(systemName: "xmark.circle").foregroundStyle(theme.ink3)
            case .movedToInbox: Image(systemName: "tray").foregroundStyle(theme.ink2)
            }
            Text(step.sentence).foregroundStyle(step.status == .waiting ? theme.waiting : theme.ink).lineLimit(2)
        }
        .accessibilityElement(children: .combine)
    }
}

/// The page Heron caught: the start of the file as it was saved.
struct CaughtFile: View {
    let file: RunFileDiff

    /// The lines the job added, without the marks of a diff.
    static func text(of file: RunFileDiff) -> String {
        file.lines.filter { $0.hasPrefix("+") && !$0.hasPrefix("+++") }.map { String($0.dropFirst()) }.joined(separator: "\n")
    }

    var body: some View {
        let text = Self.text(of: file)
        if !text.isEmpty {
            HScroll(maxHeight: 240) { MarkdownText(markdown: text).padding(Spacing.s4) }
                .environment(\.heronTheme, Self.paper)
                .background(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).fill(Color(hex: 0xFFFDF8)))
                .shadow(color: .black.opacity(0.16), radius: 8, y: 3)
                .accessibilityLabel("The start of \(file.path)")
        }
    }

    /// Paper is light in dark mode too, so its ink is dark.
    private static let paper = HeronTheme.resolve(theme: .dusk, accent: .slate, isDark: false)
}

/// On Today: the guide's optional steps that are still open, until they are done or put away.
struct SetupLeftoversPanel: View {
    @Bindable var model: AppModel
    @Environment(\.heronTheme) private var theme
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        let left = model.preferences.setupLeftovers
        if !left.isEmpty {
            VStack(alignment: .leading, spacing: Spacing.s2) {
                HStack {
                    SectionLabel("When you have time")
                    Spacer()
                    Button("Put away") { model.preferences.setupLeftovers = [] }.buttonStyle(HButtonStyle(.link))
                        .accessibilityLabel("Put away the setup steps")
                }
                HStack(alignment: .top, spacing: Spacing.s3) {
                    ForEach(left) { step in
                        Button { start(step) } label: {
                            Label(step.title(for: model.agentName), systemImage: step.symbol).lineLimit(2).frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
                        }
                        .buttonStyle(HButtonStyle(.secondary)).help(step.about(model.agentName))
                    }
                }
            }
        }
    }

    private func start(_ step: NextStep) {
        model.preferences.setupLeftovers.removeAll { $0 == step }
        switch step {
        case .sources: model.openSettings(.connections)
        case .phone: model.openSettings(.phone)
        case .look: model.openSettings(.appearance)
        case .team: model.selection = .agents; return
        }
        openSettings()
    }
}
