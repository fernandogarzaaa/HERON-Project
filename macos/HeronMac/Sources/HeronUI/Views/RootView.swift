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
                    .sheet(isPresented: $model.settingsOverSetup) { SettingsSheet(model: model) }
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

/// The toolbar without the window's title. macOS 14 can't leave it out and shows it.
private struct HidesToolbarTitle: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 15, *) { content.toolbar(removing: .title) } else { content }
    }
}

struct MainView: View {
    @Bindable var model: AppModel
    @Environment(\.heronTheme) private var theme
    @Environment(\.heronURLOpener) private var opener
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
            }
            .background(theme.window)
            .navigationTitle(title)
            // The page says its own name. The window keeps its title for Mission Control and VoiceOver.
            .modifier(HidesToolbarTitle())
            .toolbarBackground(.hidden, for: .windowToolbar)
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
        .overlay {
            if model.search.isOpen && model.canSearch { SearchPalette(model: model).transition(.opacity) }
        }
        .animation(reduceMotion ? Motion.crossfade : Motion.std, value: model.search.isOpen)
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
        ToolbarItem(placement: .navigation) {
            Text("Research preview").font(HeronFont.sub).foregroundStyle(theme.ink3).fixedSize()
        }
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
                    // VoiceOver would otherwise read the symbol's own name, "Block".
                    Label { Text(model.state?.mode.title ?? "Ask first") } icon: {
                        Image(systemName: "hand.raised").accessibilityLabel("Permission mode: \(model.state?.mode.title ?? "Ask first")")
                    }
                }
            }
                .help("Permission mode: \(model.state?.unrestricted == true ? UnrestrictedCopy.off : model.state?.mode.sentence ?? "")")
                .accessibilityLabel("Permission mode")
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

// MARK: Commands

/// ⌘K for the search, ⌘1 to ⌘5 for the places, ⌘N for a new conversation, ⌘+ and ⌘− for text size.
public struct HeronCommands: Commands {
    let model: AppModel

    public init(model: AppModel) { self.model = model }

    public var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Conversation") { model.newConversation() }.keyboardShortcut("n", modifiers: .command).disabled(model.practice.isActive)
        }
        CommandGroup(before: .windowList) {
            Button("Main Window") { model.bringForward?() }.keyboardShortcut("0", modifiers: .command)
        }
        CommandGroup(before: .help) {
            Button("Find Your Way Around") { model.showsWayAround = true }.disabled(!model.canShowHelp)
            Button("Feature Tour…") { model.showsFeatureTour = true }.disabled(!model.canShowHelp)
        }
        CommandGroup(replacing: .appSettings) {
            Button("Settings…") { model.showSettingsFromMenu() }.keyboardShortcut(",", modifiers: .command).disabled(model.practice.isActive)
        }
        CommandMenu("Go") {
            Button("Search…") { model.search.open(); model.bringForward?() }.keyboardShortcut("k", modifiers: .command).disabled(!model.canSearch)
            Divider()
            ForEach(Place.rows) { place in
                destinationButton(place).disabled(model.practice.isActive)
            }
            Divider()
            ForEach(Place.allCases) { place in
                Menu(place.title) {
                    ForEach(place.pages.filter { $0 != place.front }) { page in Button(page.title) { model.go(page) } }
                }
                .disabled(model.practice.isActive)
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

    private func destinationButton(_ place: Place) -> some View {
        Button(place.title) { model.go(place.front) }
            .keyboardShortcut(KeyEquivalent(Character("\(place.shortcutDigit ?? 0)")), modifiers: .command)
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
