import SwiftUI
import AppKit
import HeronAvatar
import HeronCore
import HeronText

/// The smallest sizes the app's windows allow: the `minWidth` and `minHeight` it sets. The overflow snapshots
/// (heron-v1.md item 41b) render at these, so the layouts are checked where space is tightest.
enum WindowMinimum {
    /// The main window.
    static let main = CGSize(width: 900, height: 600)
    /// The sidebar's least width; the page beside it gets the rest.
    static let sidebarWidth: CGFloat = 220
    /// The first-run window.
    static let firstRun = CGSize(width: 900, height: 700)
    /// The Settings window is a fixed 720 × 560 pt; its tab bar takes the top of that, so a tab's page is a little
    /// shorter than the window.
    static let settingsPage = CGSize(width: 720, height: 500)
    /// The page beside the sidebar in the smallest main window.
    static var page: CGSize { CGSize(width: main.width - sidebarWidth, height: main.height) }
}

/// The app's root: first run, or the main window. It applies the theme, text size and accent.
public struct RootView: View {
    @Bindable var model: AppModel

    public init(model: AppModel) { self.model = model }

    public var body: some View {
        HeronThemed(preferences: model.preferences) {
            RootContent(model: model)
        }
        .environment(\.heronURLOpener, model.urlOpener)
        .modifier(AsksBeforeOpeningLinks(opener: model.urlOpener))
        .environment(\.agentFaces, model.looks.shown)
    }
}

struct RootContent: View {
    @Bindable var model: AppModel
    @Environment(\.heronTheme) private var theme

    var body: some View {
        Group {
            if !model.hasBootstrapped {
                StartingView(avatarStyle: model.preferences.avatarStyle, status: model.coreStatus, restart: { model.restartCore?() })
            } else if model.showsSetup {
                FirstRunView(model: model).frame(minWidth: WindowMinimum.firstRun.width, minHeight: WindowMinimum.firstRun.height)
            } else {
                MainView(model: model)
            }
        }
        .background(theme.window)
        .task { await model.bootstrap() }
    }
}

/// "Starting Heron…": nothing for the first 2 seconds, then the thinking avatar.
struct StartingView: View {
    let avatarStyle: AvatarStyle
    var status: CoreStatus = .starting
    var restart: (() -> Void)?
    @Environment(\.heronTheme) private var theme
    @State private var visible = false

    /// The core has taken long enough that it is probably updating what it keeps.
    var offersRestart: Bool { status == .upgrading && restart != nil }
    var line: String { status == .upgrading ? "This can take a while after an update." : "This usually takes a second or two." }

    var body: some View {
        VStack(spacing: Spacing.s3) {
            AvatarView(style: avatarStyle, state: .thinking, size: 56)
            Text("Starting Heron…").font(HeronFont.title3).foregroundStyle(theme.ink)
            Text(line).foregroundStyle(theme.ink2)
            if offersRestart {
                HStack(spacing: Spacing.s2) {
                    Button("Restart") { restart?() }.buttonStyle(HButtonStyle(.secondary))
                    Button("Quit") { NSApp.terminate(nil) }.buttonStyle(HButtonStyle(.secondary))
                }
            }
        }
        .opacity(visible ? 1 : 0)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .frame(minWidth: 600, minHeight: 400)
        .task { try? await Task.sleep(for: .seconds(2)); withAnimation(Motion.std) { visible = true } }
    }
}

// MARK: Main window

struct MainView: View {
    @Bindable var model: AppModel
    @Environment(\.heronTheme) private var theme
    @Environment(\.heronURLOpener) private var opener
    @Environment(\.openSettings) private var openSettings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showsLearnMore = false
    @State private var tourAfterGuide = false

    var body: some View {
        NavigationSplitView {
            SidebarView(model: model)
                .navigationSplitViewColumnWidth(min: WindowMinimum.sidebarWidth, ideal: HeronText.room(240), max: HeronText.room(300))
        } detail: {
            VStack(spacing: 0) {
                if model.call.isOn && model.call.isMinimized { CallBar(model: model) }
                banners
                DestinationView(model: model)
                    .modifier(Arriving())
                    .id(model.selection)
            }
            .background(theme.surface)
            .navigationTitle(title)
            .navigationSubtitle("Research preview")
            .toolbar { toolbar }
        }
        .frame(minWidth: WindowMinimum.main.width, minHeight: WindowMinimum.main.height)
        .onDisappear { model.inherit.focusLibraryResult(nil) }
        .disabled(model.practice.isActive)
        .accessibilityHidden(model.practice.isActive)
        // The page and the sidebar stay under what covers the window, but their scenes stop: one scene is drawn at a time.
        .environment(\.scenesRest, isCovered)
        .overlay {
            if model.practice.isActive {
                PracticeView(model: model)
                    .onDisappear { model.practice.suspend() }
            } else if showsCall {
                CallView(model: model).transition(.opacity)
            }
        }
        .overlay {
            if model.recap.isOpen && !model.practice.isActive { RecapView(model: model).transition(.opacity) }
        }
        .animation(reduceMotion ? Motion.crossfade : Motion.std, value: showsCall)
        .animation(reduceMotion ? Motion.crossfade : Motion.std, value: model.recap.isOpen)
        .modifier(RecapPresence(model: model))
        .sheet(item: Binding(get: { model.chat.liveApproval }, set: { _ in })) { request in
            ApprovalSheetView(request: request, avatarStyle: model.preferences.avatarStyle, agentName: model.agentName, passwords: model.passwords, problem: model.chat.answerProblem) { decision in
                Task { await model.chat.answer(decision) }
            }
            .interactiveDismissDisabled(true)
        }
        .sheet(isPresented: $model.showsRiskNoticeSheet) { riskNoticeSheet }
        .opinionSheet(model)
        .sheet(isPresented: $model.showsWayAround, onDismiss: {
            defer { tourAfterGuide = false }
            if tourAfterGuide && model.canShowHelp { model.showsFeatureTour = true }
        }) {
            WayAroundView(agentName: model.agentName, onStart: { model.showsWayAround = false; model.newConversation() },
                          onClose: { model.showsWayAround = false }, onTour: {
                              tourAfterGuide = true
                              model.showsWayAround = false
                          })
        }
        .modifier(FeatureTourSheet(model: model, showing: $model.showsFeatureTour))
        // A question that waits for an answer is never kept behind the tour.
        .onChange(of: model.chat.liveApproval != nil) { _, asks in if asks { model.showsWayAround = false } }
        .onChange(of: model.chat.needsRiskNotice) { _, needs in
            if needs { model.showsRiskNoticeSheet = true; model.chat.clearRiskNoticeRequest() }
        }
    }

    private var showsCall: Bool { model.call.isConnecting || (model.call.isOn && !model.call.isMinimized) }

    /// A call, a rehearsal or the recap lies over the whole window.
    private var isCovered: Bool { model.practice.isActive || showsCall || model.recap.isOpen }

    private var title: String {
        model.selection == .chat ? model.chat.title : model.selection.title
    }

    // MARK: Banners

    @ViewBuilder private var banners: some View {
        VStack(spacing: 0) {
            if model.showsAnotherHeronBanner {
                BannerView(kind: .info,
                           text: "Another Heron is running your schedules and phone connection. This window still works as usual.",
                           actionTitle: "Learn more", action: { showsLearnMore = true },
                           onDismiss: { model.dismissedAnotherHeronBanner = true })
                    .popover(isPresented: $showsLearnMore, arrowEdge: .bottom) {
                        Text("Schedules and the phone connection can run in only one place at a time, and the other Heron already holds them. This window starts its own core for everything you see, and never stops the other one.")
                            .padding(Spacing.s4).frame(width: 320)
                    }
            }
            // No dismiss button: it stays for as long as the mode does.
            if UnrestrictedCopy.showsBanner(unrestricted: model.state?.unrestricted) {
                let status = UnrestrictedCopy.status(UnrestrictedCopy.banner, window: model.state?.unrestrictedMode)
                BannerView(kind: .error, text: model.unrestrictedCheckFailed ? "\(status) \(UnrestrictedCopy.unconfirmed)" : status,
                           actionTitle: "Turn off", action: { Task { await model.endUnrestricted() } },
                           secondaryTitle: model.unrestrictedCheckFailed ? "Retry" : "Settings",
                           secondaryAction: {
                               if model.unrestrictedCheckFailed {
                                   Task { await model.refreshState() }
                               } else {
                                   model.openSettings(.permissions)
                                   openSettings()
                               }
                           })
            } else if model.unrestrictedCheckFailed {
                BannerView(kind: .warning, text: "Couldn’t check whether unrestricted mode is on.",
                           actionTitle: "Retry", action: { Task { await model.refreshState() } })
            }
            if let block = model.voice.block {
                BannerView(kind: .warning, text: block.message, actionTitle: block.actionTitle, action: {
                    if let url = block.settingsURL { opener.open(url) }
                }, onDismiss: { model.voice.dismissBlock() })
            }
            if let ringing = model.incoming.ringing {
                BannerView(kind: .info, text: "\(ringing.name) is calling. \(ringing.why).",
                           actionTitle: "Answer", action: { Task { await model.incoming.answer() } },
                           secondaryTitle: "Decline", secondaryAction: { Task { await model.incoming.decline() } })
            } else if let missed = model.incoming.missed {
                BannerView(kind: .info, text: "You missed a call from \(missed.name). \(missed.why).",
                           actionTitle: "Call back", action: { Task { await model.incoming.answer() } },
                           onDismiss: { model.incoming.dismissMissed() })
            }
            if let note = model.call.endedNote {
                BannerView(kind: .info, text: note, onDismiss: { model.call.dismissEndedNote() })
            }
            if let waiting = model.browserHandoff.waiting {
                BannerView(kind: .warning,
                           text: "\(BrowserHandoffCopy.title). \(BrowserHandoffCopy.body(waiting))"
                               + (model.browserHandoff.error.map { " \($0)" } ?? ""),
                           actionTitle: model.browserHandoff.isHandingBack ? nil : BrowserHandoffCopy.handBack,
                           action: { Task { await model.browserHandoff.handBack() } })
                    .accessibilityIdentifier("browser-handoff-card")
            }
            if model.asksAboutPractice {
                BannerView(kind: .info, text: "Did this practice run do what you wanted?",
                           actionTitle: "It worked, save it", action: { Task { await model.saveShown() } },
                           secondaryTitle: "Change the steps", secondaryAction: { model.go(.shown) })
            }
            if model.paused {
                BannerView(kind: .warning,
                           text: "Heron is paused. It starts nothing on its own until you resume it. You can still ask it for things.",
                           actionTitle: "Resume", action: { Task { await model.setPaused(false) } })
            }
            if let problem = model.actionError {
                BannerView(kind: .warning, text: problem, onDismiss: { model.dismissActionError() })
            }
            if model.coreStatus == .upgrading {
                BannerView(kind: .info, text: "Starting Heron… (this can take a while after an update)",
                           actionTitle: "Restart", action: { model.restartCore?() },
                           secondaryTitle: "Quit", secondaryAction: { NSApp.terminate(nil) })
            }
            if model.coreStatus == .restarted && !model.dismissedRestartBanner {
                BannerView(kind: .info, text: "Heron restarted its core. If a reply was cut off, send it again.",
                           onDismiss: { model.dismissedRestartBanner = true })
            }
            if case .stopped(let details) = model.coreStatus {
                CoreStoppedCard(details: details) { model.restartCore?() }
            }
        }
        .animation(reduceMotion ? Motion.crossfade : Motion.std, value: model.paused)
    }

    // MARK: Toolbar

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            if model.selection == .chat && model.chat.isOutsideContent && model.state?.unrestricted != true {
                HTag("Outside content", tone: .outside, symbol: "globe")
                    .help("This conversation has read outside content, so Heron asks before it writes, sends or reads outside your folder.")
                    .accessibilityLabel("Outside content. This conversation has read outside content, so Heron asks before it writes, sends or reads outside your folder.")
            }
            Menu {
                ForEach(PermissionMode.allCases, id: \.self) { mode in
                    Button { Task { await model.setMode(mode) } } label: {
                        if model.state?.mode == mode && model.state?.unrestricted != true { Label(mode.title, systemImage: "checkmark") } else { Text(mode.title) }
                    }
                }
            } label: {
                if model.state?.unrestricted == true {
                    Label(UnrestrictedCopy.title, systemImage: "exclamationmark.shield.fill").foregroundStyle(theme.danger)
                } else {
                    Label(model.state?.mode.title ?? "Ask first", systemImage: "hand.raised")
                }
            }
                .help("Permission mode: \(model.state?.unrestricted == true ? UnrestrictedCopy.off : model.state?.mode.sentence ?? "")")
                .accessibilityLabel("Permission mode")
            Button { Task { await model.setPaused(!model.paused) } } label: {
                Label(model.paused ? "Resume Heron" : "Pause Heron", systemImage: "pause.circle")
            }
            .help(model.paused ? "Resume Heron" : "Pause Heron")
            if model.voice.microphoneIsOn {
                Label("Microphone on", systemImage: "mic.fill")
                    .foregroundStyle(theme.danger)
                    .help(["Talk is on. Audio stays in memory and is not saved.", model.voice.outsideLine, model.voice.echoLine].compactMap { $0 }.joined(separator: " "))
                    .accessibilityLabel(["Microphone on.", model.voice.outsideLine, model.voice.echoLine].compactMap { $0 }.joined(separator: " "))
                // The chat shows the whole line under its composer. Elsewhere (Talk started with the hotkey) this says it.
                if model.selection != .chat, let line = model.voice.outsideLine {
                    HTag("Heard as outside content", tone: .outside, symbol: "globe")
                        .help(line)
                        .accessibilityLabel(line)
                }
            }
            Button { model.newConversation() } label: { Label("New conversation", systemImage: "square.and.pencil") }
                .help("New conversation (⌘N)")
        }
    }

    private var riskNoticeSheet: some View {
        Group {
            switch model.firstRun.noticeState {
            case .ready(let notice):
                RiskNoticeScreen(notice: notice, sandboxOn: model.state?.sandboxOn ?? true, noticeUpdated: model.firstRun.noticeUpdated, problem: model.firstRun.error,
                                 accepted: Bindable(model.firstRun).accepted, style: .sheet, avatarStyle: model.preferences.avatarStyle,
                                 onAccept: { Task { await model.acceptUpdatedRiskNotice() } },
                                 onQuit: { NSApp.terminate(nil) })
            case .loading:
                StartingView(avatarStyle: model.preferences.avatarStyle)
            case .failed(let reason):
                VStack(spacing: Spacing.s3) {
                    Text("Heron couldn't load the risk notice").font(HeronFont.title3).foregroundStyle(theme.ink)
                    Text(reason).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Button("Quit Heron") { NSApp.terminate(nil) }.buttonStyle(HButtonStyle(.secondary))
                        Button("Try again") { Task { await model.firstRun.load() } }.buttonStyle(HButtonStyle(.primary)).keyboardShortcut(.defaultAction)
                    }
                }
                .padding(Spacing.s8).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(width: 760, height: 700)
        .interactiveDismissDisabled(true)
        .task { await model.firstRun.load() }
    }
}

/// Shown when `CoreProcess` gave up after two exits within a minute.
struct CoreStoppedCard: View {
    let details: String
    let onRestart: () -> Void
    @Environment(\.heronTheme) private var theme
    @Environment(\.heronURLOpener) private var opener
    @State private var folderProblem: String?

    var body: some View {
        let recovery = CoreStoppedRecovery.parse(details: details)
        VStack(alignment: .leading, spacing: Spacing.s2) {
            Label("Heron's core stopped", systemImage: "exclamationmark.triangle").font(HeronFont.title3).foregroundStyle(theme.danger)
            Text("It stopped again within a minute of restarting, so Heron isn't trying again on its own. Your conversations and settings are safe.")
                .foregroundStyle(theme.ink)
            if let command = recovery?.restoreCommand {
                Text(command).font(HeronFont.body.monospaced()).foregroundStyle(theme.ink).textSelection(.enabled)
            } else if recovery != nil {
                Text("Open the backups folder and restore a heron-before-upgrade copy with heron restore and that file's path.")
                    .foregroundStyle(theme.ink).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button("Restart Heron's core", action: onRestart).buttonStyle(HButtonStyle(.primary))
                Button("Copy details") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(details, forType: .string)
                }.buttonStyle(HButtonStyle(.secondary))
                if let command = recovery?.restoreCommand {
                    Button("Copy restore command") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(command, forType: .string)
                    }.buttonStyle(HButtonStyle(.secondary))
                }
                if let recovery {
                    Button("Open Backups Folder") {
                        folderProblem = openBackups(recovery.backupsFolder)
                    }.buttonStyle(HButtonStyle(.secondary))
                }
            }
            if let folderProblem {
                Text(folderProblem).foregroundStyle(theme.danger).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(Spacing.s4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(theme.dangerSoft)
    }

    /// Opens the backups folder, or Heron's data folder when that folder is not there yet. Nil when one of them opened.
    private func openBackups(_ folder: URL) -> String? {
        let files = FileManager.default
        if files.fileExists(atPath: folder.path), opener.open(folder) { return nil }
        let home = folder.deletingLastPathComponent()
        if files.fileExists(atPath: home.path), opener.open(home) { return nil }
        return "The backups folder could not be opened. It is at \(folder.path)."
    }
}

struct DestinationView: View {
    @Bindable var model: AppModel

    var body: some View {
        switch model.selection {
        case .today: TodayView(model: model)
        case .chat: ChatView(model: model)
        case .projects: ProjectsView(model: model)
        case .artifacts: ArtifactsView(model: model)
        case .inbox: InboxView(model: model)
        case .memory: MemoryView(model: model)
        case .tasks: TasksView(model: model)
        case .schedules: SchedulesView(model: model)
        case .followUps: FollowUpsView(model: model)
        case .bills: BillsView(model: model)
        case .activity: ActivityView(model: model)
        case .agents: AgentsView(model: model)
        case .office: OfficeView(model: model)
        case .sessions: InheritView(model: model)
        case .shown: ShowView(model: model)
        case .jobs: JobsView(model: model)
        case .runs: RunsView(model: model)
        case .evolution: EvolutionView(model: model)
        case .debugger: DebuggerView(model: model)
        case .calls: CallsView(model: model)
        case .practice:
            if !model.practice.isActive { PracticeView(model: model) }
        case .passwords: PasswordsView(model: model)
        case .plugins: PluginsView(model: model)
        }
    }
}

/// A page fades in and settles as it opens. Under Reduce Motion it only fades.
private struct Arriving: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.heronSnapshotMode) private var snapshotMode
    @State private var arrived = false

    func body(content: Content) -> some View {
        let shown = arrived || snapshotMode
        content
            .opacity(shown ? 1 : 0)
            .offset(y: shown || reduceMotion ? 0 : 8)
            .onAppear { withAnimation(Motion.animation(Motion.spring, reduceMotion: reduceMotion)) { arrived = true } }
    }
}

// MARK: Sidebar

struct SidebarView: View {
    @Bindable var model: AppModel
    @Environment(\.heronTheme) private var theme
    @Environment(\.openSettings) private var openSettings
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var renaming: SessionSummary?
    @State private var renameDraft = ""
    @State private var deleting: SessionSummary?
    @State private var confirmingBulkDelete = false
    /// The folded headings, by name with commas between.
    @AppStorage("sidebar.folded") private var folded = Destination.Group.foldedAtFirst

    /// The name on top, the list, the status lines below. They are stacked, so a row never shows through a bar.
    var body: some View {
        VStack(spacing: 0) {
            header
            list
            if model.chat.isSelecting { BulkDeleteBar(chat: model.chat, confirming: $confirmingBulkDelete) }
            footer
        }
        .background(reduceTransparency ? AnyShapeStyle(theme.sidebar) : AnyShapeStyle(theme.sidebar.opacity(0.88)))
    }

    private var list: some View {
        List(selection: Binding(get: { Optional(model.selection) }, set: { if let d = $0 { model.go(d) } })) {
            ForEach(Destination.Group.allCases) { group in
                if let title = group.title(agent: model.agentName) {
                    Section { ForEach(group.rows(folded: folded, selection: model.selection)) { destinationRow($0) } } header: { groupHeader(group, title) }
                } else {
                    Section { ForEach(group.pages) { destinationRow($0) } }
                }
            }
            PinnedArtifacts(model: model)
            if model.chat.showsConversations {
                Section {
                    ForEach(model.chat.sidebarConversations) { s in conversationRow(s) }
                    showAllRow(model.chat.conversations.count, isOn: model.chat.showsAllConversations) { model.chat.showsAllConversations.toggle() }
                    Button { Task { await model.chat.toggleArchived() } } label: {
                        Label(model.chat.showsArchived ? "Hide archived" : "Archived",
                              systemImage: model.chat.showsArchived ? "chevron.down" : "chevron.right")
                            .font(HeronFont.sub).foregroundStyle(theme.ink3)
                    }
                    .buttonStyle(.plain)
                    if model.chat.showsArchived {
                        if model.chat.archivedSessions.isEmpty {
                            Text("Nothing archived").font(HeronFont.sub).foregroundStyle(theme.ink3)
                        }
                        ForEach(model.chat.archivedSessions) { s in conversationRow(s) }
                    }
                    if let error = model.chat.sessionActionError ?? model.chat.sessionsError {
                        Text(error).font(HeronFont.sub).foregroundStyle(theme.danger).fixedSize(horizontal: false, vertical: true)
                    }
                    if let summary = model.chat.bulkDeleteSummary {
                        Text(summary).font(HeronFont.sub).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
                    }
                } header: {
                    HStack {
                        SectionLabel("Conversations")
                        Spacer()
                        Button(model.chat.isSelecting ? "Done" : "Select") {
                            confirmingBulkDelete = false
                            if model.chat.isSelecting { model.chat.endSelecting() } else { model.chat.beginSelecting() }
                        }
                        .buttonStyle(.plain).font(HeronFont.sub).foregroundStyle(theme.accent)
                        .help("Choose several conversations to delete. ⌘-click or Shift-click a row does the same.")
                    }
                }
            }
            // Talk and hands-free sessions are outside content. They sit apart so they never read as the owner's own work.
            if !model.chat.heardAtDesk.isEmpty {
                Section {
                    ForEach(model.chat.sidebarDeskConversations) { s in conversationRow(s) }
                    showAllRow(model.chat.heardAtDesk.count, isOn: model.chat.showsAllDesk) { model.chat.showsAllDesk.toggle() }
                } header: { SectionLabel(Self.heardAtDeskTitle) }
            }
        }
        .alert("Rename conversation", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $renameDraft)
            Button("Rename") {
                if let s = renaming { Task { await model.chat.rename(s.id, to: renameDraft) } }
                renaming = nil
            }
            Button("Cancel", role: .cancel) { renaming = nil }
        }
        .confirmationDialog(deleting.map { "Delete “\(Self.title($0))”?" } ?? "Delete conversation?",
                            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                if let s = deleting { Task { await model.chat.delete(s.id) } }
                deleting = nil
            }
            Button("Cancel", role: .cancel) { deleting = nil }
        } message: {
            Text("This deletes the conversation and everything in it. It can't be undone.")
        }
        .listStyle(.sidebar)
        .scrollContentBackground(.hidden)
    }

    /// "Show all (12)" under a list that is cut short. Select mode already lists everything.
    @ViewBuilder private func showAllRow(_ count: Int, isOn: Bool, toggle: @escaping () -> Void) -> some View {
        if !model.chat.isSelecting, count > ChatStore.sidebarLimit {
            Button(action: toggle) {
                Label(isOn ? "Show fewer" : "Show all (\(count))", systemImage: isOn ? "chevron.down" : "chevron.right")
                    .font(HeronFont.sub).foregroundStyle(theme.ink3)
            }
            .buttonStyle(.plain)
        }
    }

    static func title(_ s: SessionSummary) -> String { s.title.isEmpty ? "New conversation" : s.title }

    /// A heading that folds its pages away. Folded, it shows how many things in it wait.
    private func groupHeader(_ group: Destination.Group, _ title: String) -> some View {
        let isFolded = Destination.Group.isFolded(group, in: folded)
        let waiting = isFolded ? group.pages.filter { $0 != model.selection }.reduce(0) { $0 + attention($1) } : 0
        return Button {
            withAnimation(Motion.animation(Motion.spring, reduceMotion: reduceMotion)) { folded = Destination.Group.toggled(group, in: folded) }
        } label: {
            HStack(spacing: Spacing.s1) {
                SectionLabel(title)
                Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(theme.ink3)
                    .rotationEffect(.degrees(isFolded ? 0 : 90)).accessibilityHidden(true)
                Spacer()
                if waiting > 0 { plain(waiting) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityValue(isFolded ? (waiting > 0 ? "Folded, \(waiting) waiting" : "Folded") : "Open")
        .accessibilityHint(isFolded ? "Shows its pages" : "Hides its pages")
        .help(isFolded ? "Show \(group.pages.map(\.title).joined(separator: ", "))" : "Hide these pages")
    }

    /// How many things on a page wait for the owner.
    private func attention(_ d: Destination) -> Int {
        switch d {
        case .inbox: model.waitingCount
        case .tasks: model.tasks.openCount
        case .evolution: model.evolution.readyCount + model.evolution.pendingProposalCount
        default: 0
        }
    }

    /// One page: its icon, name and count.
    private func destinationRow(_ d: Destination) -> some View {
        HStack(spacing: Spacing.s2) {
            // A sidebar's list sets a size on its rows, so the words themselves name theirs.
            Image(systemName: d.symbol).font(HeronFont.body).foregroundStyle(theme.accent).frame(width: HeronText.room(20))
            Text(d.title).font(HeronFont.body).foregroundStyle(theme.ink)
            Spacer()
            count(for: d)
        }
        .tag(d)
        .listRowBackground(model.selection == d
            ? RoundedRectangle(cornerRadius: Radius.control, style: .continuous).fill(theme.accentSoft).padding(.horizontal, 6) : nil)
        .accessibilityLabel(d.title + countLabel(d))
    }

    /// The sidebar group for what Talk and the desk microphone heard.
    static let heardAtDeskTitle = "Heard at the desk"

    /// One conversation: click opens it, right-click offers Pin, Rename, Archive and Delete.
    private func conversationRow(_ s: SessionSummary) -> some View {
        let selected = model.chat.selectedIDs.contains(s.id)
        return Button { rowClicked(s) } label: {
            HStack(spacing: Spacing.s1) {
                if model.chat.isSelecting {
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(selected ? theme.accent : theme.ink3).accessibilityHidden(true)
                }
                if s.isScheduledRun { Image(systemName: "clock").font(HeronFont.sub).foregroundStyle(theme.ink3).accessibilityLabel("Scheduled run") }
                if s.pinned { Image(systemName: "pin.fill").font(HeronFont.sub).foregroundStyle(theme.ink3).accessibilityLabel("Pinned") }
                Text(Self.title(s)).font(HeronFont.body).lineLimit(1).foregroundStyle(s.archived ? theme.ink3 : theme.ink2)
            }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .listRowBackground(selected ? RoundedRectangle(cornerRadius: Radius.control, style: .continuous).fill(theme.accentSoft).padding(.horizontal, 6) : nil)
        .contextMenu {
            Button(s.pinned ? "Unpin" : "Pin") { Task { await model.chat.setPinned(s.id, !s.pinned) } }
            Button("Rename…") { renameDraft = s.title; renaming = s }
            Button(s.archived ? "Unarchive" : "Archive") { Task { await model.chat.setArchived(s.id, !s.archived) } }
            Divider()
            Button("Delete…", role: .destructive) { deleting = s }
        }
    }

    /// A plain click opens. In Select mode it toggles. ⌘-click toggles and Shift-click extends from the last click, in either mode.
    private func rowClicked(_ s: SessionSummary) {
        let flags = NSEvent.modifierFlags
        if flags.contains(.shift) { model.chat.select(s.id, extend: .range) }
        else if flags.contains(.command) || model.chat.isSelecting { model.chat.select(s.id, extend: .toggle) }
        else { Task { await model.openConversation(s.id) } }
    }

    private var header: some View {
        Button {
            model.openSettings(.heron)
            openSettings()
        } label: {
            HStack(spacing: Spacing.s3) {
                AvatarView(style: model.preferences.avatarStyle, state: model.avatar.state, name: model.agentName, size: 36,
                           image: model.preferences.avatarStyle == .image ? DisplayPreferences.avatarImage() : nil)
                VStack(alignment: .leading, spacing: 1) {
                    Text(model.agentName).font(HeronFont.title3).foregroundStyle(theme.ink)
                    Text(model.statusLine).font(HeronFont.sub).foregroundStyle(model.avatar.state == .awaitingApproval ? theme.waiting : theme.ink2).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, Spacing.s4).padding(.vertical, Spacing.s3)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(AvatarLook.accessibilityLabel(name: model.agentName, state: model.avatar.state))
        .accessibilityHint("Opens Settings for \(model.agentName)")
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: Spacing.s2) {
                Circle().fill(model.isModelConnected ? theme.ok : theme.ink3).frame(width: 7, height: 7).accessibilityHidden(true)
                Text(model.footerModelName).font(HeronFont.sub).foregroundStyle(theme.ink)
            }
            if !model.footerLine.isEmpty {
                Text(model.footerLine).font(HeronFont.sub).foregroundStyle(theme.ink3)
            }
        }
        .padding(Spacing.s4).frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .top) { Rectangle().fill(theme.hairline).frame(height: 1) }
    }

    @ViewBuilder private func count(for d: Destination) -> some View {
        switch d {
        case .inbox:
            if model.waitingCount > 0 {
                Text("\(model.waitingCount)").font(HeronFont.subLabel).monospacedDigit().foregroundStyle(theme.waiting)
                    .contentTransition(.numericText())
                    .animation(Motion.animation(Motion.spring, reduceMotion: reduceMotion), value: model.waitingCount)
                    .padding(.horizontal, 6).padding(.vertical, 1)
                    .background(Capsule().fill(theme.waitingSoft))
            }
        case .memory:
            if let n = model.state?.memories, n > 0 { plain(n) }
        case .tasks:
            if model.tasks.openCount > 0 { plain(model.tasks.openCount) }
        case .evolution:
            let n = model.evolution.readyCount + model.evolution.pendingProposalCount
            if n > 0 { plain(n) }
        default: EmptyView()
        }
    }

    private func plain(_ n: Int) -> some View { Text("\(n)").font(HeronFont.sub).monospacedDigit().foregroundStyle(theme.ink3) }

    private func countLabel(_ d: Destination) -> String {
        switch d {
        case .inbox: model.waitingCount > 0 ? ", \(model.waitingCount) waiting for you" : ""
        case .memory: model.state.map { ", \($0.memories)" } ?? ""
        case .tasks: model.tasks.openCount > 0 ? ", \(model.tasks.openCount)" : ""
        default: ""
        }
    }
}

// MARK: Commands

/// ⌘1 to ⌘9 for the destinations, ⌘N for a new conversation, ⌘+ and ⌘− for text size.
public struct HeronCommands: Commands {
    let model: AppModel

    public init(model: AppModel) { self.model = model }

    public var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Conversation") { model.newConversation() }.keyboardShortcut("n", modifiers: .command).disabled(model.practice.isActive)
        }
        CommandGroup(before: .help) {
            Button("Find Your Way Around") { model.showsWayAround = true }.disabled(!model.canShowHelp)
            Button("Feature Tour…") { model.showsFeatureTour = true }.disabled(!model.canShowHelp)
        }
        CommandMenu("Go") {
            ForEach(Destination.allCases) { d in
                destinationButton(d).disabled(model.practice.isActive)
            }
            Divider()
            Button("While You Were Away") { Task { await model.recap.openNow() } }.disabled(model.practice.isActive)
            Button("Your Year with Heron") { model.recap.showsYear = true }.disabled(model.practice.isActive)
        }
        CommandGroup(after: .toolbar) {
            Button(model.voice.microphoneIsOn ? "End Talk" : "Talk") { Task { await model.voice.toggle() } }
                .keyboardShortcut(KeyEquivalent(Character(TalkHotKey.key)), modifiers: [.control, .option]).disabled(model.practice.isActive)
            Button(model.call.isOn ? "Hang Up" : "Call \(model.chat.selectedAgentName)") {
                if model.call.isOn { model.call.hangUp() } else { Task { await model.startCall() } }
            }
            .keyboardShortcut("c", modifiers: [.command, .shift])
            .disabled(model.call.isConnecting || model.practice.isActive)
            Button("Larger Text") { model.preferences.textSize = model.preferences.textSize.larger() }
                .keyboardShortcut("+", modifiers: .command)
            Button("Smaller Text") { model.preferences.textSize = model.preferences.textSize.smaller() }
                .keyboardShortcut("-", modifiers: .command)
        }
    }

    @ViewBuilder
    private func destinationButton(_ destination: Destination) -> some View {
        if let digit = destination.shortcutDigit {
            Button(destination.title) { model.go(destination) }
                .keyboardShortcut(KeyEquivalent(Character("\(digit)")), modifiers: .command)
        } else {
            Button(destination.title) { model.go(destination) }
        }
    }
}

/// Select mode's bottom bar: **Delete N conversations**, then one confirmation that names the count. A pinned conversation
/// in the selection is left out unless the owner chooses the second button.
struct BulkDeleteBar: View {
    let chat: ChatStore
    @Binding var confirming: Bool
    @Environment(\.heronTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            if let plan = chat.bulkDeletePlan {
                if confirming {
                    Text(plan.unpinnedCount > 0 ? plan.title : "Only pinned conversations are selected").font(HeronFont.body.weight(.semibold)).foregroundStyle(theme.ink)
                    Text(plan.message).font(HeronFont.sub).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
                    if plan.unpinnedCount > 0 {
                        Button(plan.buttonTitle) { run(plan, includingPinned: false) }.buttonStyle(HButtonStyle(.danger))
                    }
                    if plan.pinnedCount > 0 {
                        Button(plan.includingPinnedTitle) { run(plan, includingPinned: true) }.buttonStyle(HButtonStyle(.secondary))
                    }
                    Button("Cancel") { confirming = false }.buttonStyle(HButtonStyle(.secondary))
                } else {
                    Button("Delete \(plan.ids.count) \(plan.ids.count == 1 ? "conversation" : "conversations")…") { confirming = true }
                        .buttonStyle(HButtonStyle(.danger))
                }
            } else {
                Text("Select conversations to delete. ⌘-click or Shift-click picks several.").font(HeronFont.sub).foregroundStyle(theme.ink3)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(Spacing.s3).frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .top) { Rectangle().fill(theme.hairline).frame(height: 1) }
        .onChange(of: chat.selectedIDs) { _, ids in if ids.isEmpty { confirming = false } }
    }

    private func run(_ plan: BulkDeletePlan, includingPinned: Bool) {
        confirming = false
        Task { await chat.bulkDelete(ids: plan.ids, includingPinned: includingPinned) }
    }
}
