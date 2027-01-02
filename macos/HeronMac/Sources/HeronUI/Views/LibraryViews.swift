import AppKit
import HeronCore
import SwiftUI
import HeronText

struct LibrarySection: View {
    let model: AppModel
    @Environment(\.openWindow) private var openWindow
    @Environment(\.scenePhase) private var scenePhase
    @State private var session = SystemSessionWatcher()
    @State private var sessionLocked = true

    private struct AppAccess: Equatable {
        let id: String
        let state: String
        let lookups: Bool
        let changed: Bool
    }

    private struct AccountAccess: Equatable {
        let id: String
        let connected: Bool
        let needsSignIn: Bool
    }

    private struct Access: Equatable {
        let connections: [ConnectionInfo]?
        let accounts: [AccountAccess]
        let changing: Set<String>
        let grants: [Grant]
        let exclusions: [NeverRule]
        let mode: PermissionMode?
        let unrestricted: Bool?
        let calendarDenied: Bool
        let mailProblem: LocalMailProblem?
        let sessions: Bool?
        let sessionDays: Int?
        let apps: [AppAccess]
        let appRevision: Int
        let paused: Bool
        let changingApps: Bool
        let locked: Bool
    }

    var body: some View {
        let settings = model.settings
        let store = settings.library
        let accounts = settings.oauthProviders.flatMap { provider in
            provider.accounts.map { account in
                AccountAccess(id: provider.provider.accountKey(account.id), connected: account.connected, needsSignIn: account.needsSignIn)
            }
        }
        let apps = model.plugins.apps.filter(\.isAdded).map { AppAccess(id: $0.id, state: $0.state, lookups: $0.lookups, changed: $0.changed) }
        let access = Access(connections: settings.settings?.connections, accounts: accounts,
                            changing: settings.busySources, grants: settings.grants, exclusions: settings.nevers,
                            mode: settings.settings?.mode, unrestricted: settings.settings?.unrestricted,
                            calendarDenied: settings.localCalendarDenied, mailProblem: settings.localMailProblem,
                            sessions: model.inherit.found?.enabled, sessionDays: model.inherit.found?.days, apps: apps,
                            appRevision: model.plugins.accessRevision,
                            paused: model.paused, changingApps: model.plugins.isWorking, locked: sessionLocked || model.link.isLocked || scenePhase == .background)
        let poll = !access.locked && scenePhase == .active && store.status?.state == .scanning
        let sessionIssue = access.locked ? "Unlock this Mac before opening AI sessions." : model.sessionNavigationIssue
        LibraryPanel(store: store, agentName: model.agentName, sessionIssue: sessionIssue,
                     draftIssue: model.libraryDraftIssue, openSessions: { match in
            guard !access.locked, model.sessionNavigationIssue == nil else { return }
            model.inherit.focusLibraryResult(match)
            SettingsMainAction.sessions.perform(on: model) { openWindow(id: $0) }
        }, draft: { text in
            guard model.prepareLibraryDraft(text) else { return false }
            if let main = NSApp.windows.first(where: { $0.identifier?.rawValue == "main" && $0.isVisible }) {
                main.makeKeyAndOrderFront(nil)
            } else {
                openWindow(id: "main")
            }
            return true
        })
        .onAppear {
            sessionLocked = screenIsLocked
            session.start { locked in
                sessionLocked = locked || screenIsLocked
                if sessionLocked { store.leave() }
            }
        }
        .task(id: access) {
            guard !Task.isCancelled else { return }
            if access.locked { store.leave() } else { await store.reconnect() }
        }
        .task(id: poll) {
            if poll { await store.watchScan() }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { store.cancelDraft() }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if !access.locked { Task { await store.load() } }
        }
        .onDisappear {
            session.stop()
            sessionLocked = true
            store.leave()
        }
    }

    private var screenIsLocked: Bool {
        guard let current = CGSessionCopyCurrentDictionary() as? [String: Any] else { return true }
        return current["CGSSessionScreenIsLocked"] as? Bool == true
    }
}

struct LibraryPanel: View {
    @Bindable var store: LibraryStore
    let agentName: String
    let sessionIssue: String?
    let draftIssue: String?
    let openSessions: (LibraryMatch?) -> Void
    let draft: @MainActor (String) -> Bool
    @Environment(\.heronTheme) private var theme
    @State private var expanded: Bool

    init(store: LibraryStore, expanded: Bool = false, agentName: String = "Heron", sessionIssue: String? = nil,
         draftIssue: String? = nil, openSessions: @escaping (LibraryMatch?) -> Void = { _ in },
         draft: @escaping @MainActor (String) -> Bool = { _ in false }) {
        self.store = store
        self.agentName = agentName
        self.sessionIssue = sessionIssue
        self.draftIssue = draftIssue
        self.openSessions = openSessions
        self.draft = draft
        _expanded = State(initialValue: expanded)
    }

    var body: some View {
        RowGroup {
            VStack(alignment: .leading, spacing: Spacing.s3) {
                HStack(spacing: Spacing.s3) {
                    Image(systemName: "text.magnifyingglass")
                        .font(HeronFont.title3).foregroundStyle(theme.accent)
                        .frame(width: 34, height: 34)
                        .background(theme.accentSoft, in: RoundedRectangle(cornerRadius: Radius.control))
                        .accessibilityHidden(true)
                    Text("Search across this Mac and connected accounts")
                        .font(HeronFont.title3).foregroundStyle(theme.ink)
                        .fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
                    Spacer(minLength: Spacing.s1)
                    if let status = store.status {
                        statusTag(status.state)
                        Toggle("Search across this Mac and connected accounts", isOn: Binding(
                            get: { status.enabled }, set: { store.requestToggle($0) }
                        ))
                        .labelsHidden().toggleStyle(.switch)
                        .accessibilityLabel("Search across this Mac and connected accounts")
                        .accessibilityHint("Opens a confirmation before changing access.")
                    }
                }
                switch store.phase {
                case .checking:
                    progress("Checking search access…")
                case let .changing(command):
                    progress(command.progress)
                case let .unknown(problem):
                    HStack {
                        Label(problem, systemImage: "exclamationmark.triangle")
                            .font(HeronFont.callout).foregroundStyle(theme.danger)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        Button("Check status") { Task { await store.load() } }
                            .buttonStyle(HButtonStyle(.secondary))
                    }
                case let .available(status):
                    summary(status)
                    if let sessionIssue, expanded || hasSessionMatches {
                        Text(sessionIssue).font(HeronFont.callout).foregroundStyle(theme.ink2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if status.enabled {
                        search
                        results
                    }
                    RowDivider()
                    DisclosureGroup(isExpanded: $expanded) {
                        LibraryDetails(status: status, store: store, agentName: agentName, draftIssue: draftIssue,
                                       openSessions: sessionIssue == nil ? { openSessions(nil) } : nil, draft: draft)
                            .padding(.top, Spacing.s3)
                    } label: {
                        Text(status.enabled ? "Coverage and sources" : "Sources and access")
                            .font(HeronFont.subLabel).foregroundStyle(theme.ink)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(Spacing.s4)
        }
        .accessibilityElement(children: .contain)
        .onChange(of: draftIssue) { _, _ in store.cancelDraft() }
        .sheet(item: Binding(get: { store.review }, set: { if $0 == nil { store.cancelReview() } })) { review in
            LibraryConsentSheet(review: review, agentName: agentName, cancel: store.cancelReview, confirm: { store.confirm(review) })
        }
    }

    private func progress(_ label: String) -> some View {
        HStack {
            ProgressView().controlSize(.small).accessibilityHidden(true)
            Text(label).foregroundStyle(theme.ink2).font(HeronFont.callout)
        }
    }

    private func statusTag(_ state: LibraryStatus.State) -> HTag {
        switch state {
        case .off: HTag("Off")
        case .scanning: HTag("Scanning", tone: .accent)
        case .complete: HTag("Scan complete", tone: .ok)
        case .partial: HTag("Partial", tone: .waiting)
        case .stopped: HTag("Stopped", tone: .waiting)
        case .paused: HTag("Paused", tone: .waiting)
        case .failed: HTag("Scan failed", tone: .danger)
        }
    }

    @ViewBuilder
    private func summary(_ status: LibraryStatus) -> some View {
        if status.enabled {
            HStack(spacing: Spacing.s3) {
                VStack(alignment: .leading, spacing: Spacing.s1) {
                    Text("\(countPhrase(status.files, "file")) · \(countPhrase(status.folders, "folder"))")
                        .foregroundStyle(theme.ink).monospacedDigit()
                    Text("Text indexed in \(status.content) of \(countPhrase(status.files, "file")). Some paths may be excluded.")
                        .font(HeronFont.callout).foregroundStyle(theme.ink2).monospacedDigit()
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: Spacing.s1)
                if status.state == .scanning {
                    Button(action: store.stop) { Label("Stop scan", systemImage: "stop.fill") }
                        .buttonStyle(HButtonStyle(.secondary)).help("Keep what Heron has indexed so far.")
                } else if status.backgroundPaused == true {
                    Button("Check again") { Task { await store.load() } }.buttonStyle(HButtonStyle(.secondary))
                } else {
                    Button(action: store.refresh) { Label("Refresh", systemImage: "arrow.clockwise") }
                        .buttonStyle(HButtonStyle(.secondary)).help("Scan again for new, changed and removed files.")
                }
            }
            if status.backgroundPaused == true {
                Text("Resume Heron to scan for changes. You can still search the files already indexed.")
                    .font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
            }
            if status.state == .scanning {
                ProgressView().progressViewStyle(.linear).tint(theme.accent)
                    .accessibilityLabel("Scanning this Mac")
                    .accessibilityValue("\(countPhrase(status.files, "file")) indexed so far")
            }
        } else {
            Text("Find file and folder names, readable text, and content already synced to this Mac. Turn on search to start a scan.")
                .font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
        }
        if let message = status.message, !message.isEmpty {
            Text(verbatim: message).font(HeronFont.callout)
                .foregroundStyle(status.state == .failed ? theme.danger : theme.ink2)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var search: some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            HStack(spacing: Spacing.s2) {
                HStack(spacing: Spacing.s2) {
                    Image(systemName: "magnifyingglass").foregroundStyle(theme.ink2).accessibilityHidden(true)
                    TextField("Search local sources", text: $store.query)
                        .textFieldStyle(.plain).foregroundStyle(theme.ink)
                        .accessibilityLabel("Search local sources").onSubmit { store.search() }
                    if !store.query.isEmpty {
                        Button { store.query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(theme.ink2) }
                            .buttonStyle(.plain).accessibilityLabel("Clear search")
                    }
                }
                .padding(Spacing.s2)
                .background(theme.raised, in: RoundedRectangle(cornerRadius: Radius.control))
                .overlay(RoundedRectangle(cornerRadius: Radius.control).stroke(theme.cardBorder))
                HPicker("Source", selection: $store.source) {
                    ForEach(LibrarySource.allCases, id: \.self) { source in
                        let off = store.status?.sources.first(where: { $0.id == source.rawValue })?.state == .off
                        Text(verbatim: off ? "\(source.label) (off)" : source.label).tag(source)
                    }
                }
                .labelsHidden().pickerStyle(.menu).fixedSize().accessibilityLabel("Search source")
                if store.results == .searching {
                    Button("Cancel", action: store.clearResults).buttonStyle(HButtonStyle(.secondary))
                } else {
                    Button("Search", action: store.search).buttonStyle(HButtonStyle(.primary)).disabled(!store.canSearch)
                }
            }
            if !store.query.isEmpty && LibraryQuery(store.query) == nil {
                Text("Use up to 256 characters on one line, including a letter or number.")
                    .font(HeronFont.callout).foregroundStyle(theme.danger)
            } else if let source = store.status?.sources.first(where: { $0.id == store.source.rawValue }), source.state == .off {
                if store.results == .idle {
                    Text(verbatim: source.detail)
                        .font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
                }
            } else if store.source == .email {
                Text("Search runs once on email already synced to Heron. To search Mail directly by sender or subject, review a separate search in the Mac Mail row above.")
                    .font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
            } else {
                Text(verbatim: "Local searches stay on this Mac. Ask \(agentName) about connected apps in a separate chat.")
                    .font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var hasSessionMatches: Bool {
        guard case let .found(page) = store.results else { return false }
        return page.matches.contains { $0.kind == .history }
    }

    @ViewBuilder
    private var results: some View {
        switch store.results {
        case .idle: EmptyView()
        case .searching: progress("Searching local sources…")
        case .scanUpdated:
            Label("The Mac scan has changed. Search again for current results.", systemImage: "arrow.clockwise")
                .font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
        case .failed:
            Text("Heron couldn’t finish this search. Try again or check the source below.")
                .font(HeronFont.callout).foregroundStyle(theme.danger)
        case let .found(page):
            LibraryResultsView(page: page, openSessions: sessionIssue == nil ? openSessions : nil)
        }
    }
}

struct LibraryConsentSheet: View {
    let review: LibraryStore.Review
    var agentName = "Heron"
    let cancel: () -> Void
    let confirm: () -> Void
    @Environment(\.heronTheme) private var theme

    var body: some View {
        let enabling = review == .enable
        VStack(alignment: .leading, spacing: Spacing.s4) {
            Label(enabling ? "Turn on Mac-wide search?" : "Turn off Mac-wide search?",
                  systemImage: enabling ? "text.magnifyingglass" : "trash")
                .font(HeronFont.title2).foregroundStyle(theme.ink).accessibilityAddTraits(.isHeader)
            if enabling {
                Text("Heron scans accessible files and folders now and refreshes the index daily when background work is available. It indexes names, locations and readable text on this Mac. It skips secret stores and may miss excluded, unreadable or cloud-only files.")
                Text("Search also uses selected folders, synced email and calendars, Heron chats and AI sessions you’ve allowed. This doesn’t connect accounts, scan remote apps or change permissions.")
                Text(verbatim: "Local search stays on this Mac. In permitted Mac owner chats, \(agentName) can send matching locations and excerpts to your chosen AI provider. Provider charges may apply.")
            } else {
                Text("Heron hides search results and removes the Mac-wide index. Your files, selected folders, connected accounts and their separate permissions stay as they are.")
                Text("Turning search back on starts a new scan.")
            }
            HStack(spacing: Spacing.s2) {
                Spacer()
                Button("Cancel", action: cancel).buttonStyle(HButtonStyle(.secondary)).keyboardShortcut(.cancelAction)
                Button(enabling ? "Turn on and scan" : "Turn off and remove index", action: confirm)
                    .buttonStyle(HButtonStyle(enabling ? .primary : .danger))
            }
        }
        .font(HeronFont.body).foregroundStyle(theme.ink2)
        .fixedSize(horizontal: false, vertical: true)
        .padding(Spacing.s6).frame(width: 490, alignment: .leading).background(theme.surface)
    }
}

private extension LibraryCommand {
    var progress: String {
        switch self {
        case .enable: "Starting a scan…"
        case .disable: "Removing the Mac-wide index…"
        case .refresh: "Refreshing the index…"
        case .stop: "Stopping the scan…"
        }
    }
}

extension LibrarySource {
    var label: String {
        switch self {
        case .all: "All local sources"
        case .mac: "Mac files"
        case .email: "Synced email"
        case .calendar: "Calendar"
        case .documents: "Selected folders"
        case .history: "AI sessions"
        case .chats: "Heron chats"
        }
    }
}
