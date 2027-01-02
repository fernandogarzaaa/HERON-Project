import SwiftUI
import HeronText
import AppKit
import HeronCore

/// AI sessions: work that other AI tools left unfinished on this Mac, and a way to go on with it here.
struct InheritView: View {
    @Bindable var model: AppModel
    @Environment(\.heronTheme) private var theme
    @State private var showsAll = false

    private static let shortList = 20
    private var store: InheritStore { model.inherit }
    var mainModelTitle: String { "\(model.agentName)'s model" }

    var body: some View {
        ScreenScaffold(loading: store.loadState.isLoading, failure: nil, isEmpty: store.found == nil && store.error == nil,
                       empty: EmptyStateView(title: "AI sessions", text: "Looking for the AI tools on this Mac.")) {
            VStack(alignment: .leading, spacing: Spacing.s4) {
                Text("Pick up work you started in another AI tool. \(model.agentName) can continue where you left off using any of your model accounts.")
                    .foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
                if store.found != nil { switches }
                if let error = store.error ?? model.settings.error {
                    HStack(alignment: .firstTextBaseline, spacing: Spacing.s3) {
                        Text(error).font(HeronFont.callout).foregroundStyle(theme.danger).fixedSize(horizontal: false, vertical: true)
                        if store.error != nil {
                            Button("Try again") { Task { await store.discover() } }
                                .buttonStyle(HButtonStyle(.link)).disabled(store.busy)
                        }
                    }
                }
                if let summary = store.summary {
                    Text(summary.line).font(HeronFont.callout).foregroundStyle(theme.ink).fixedSize(horizontal: false, vertical: true)
                }
                if store.isOn, store.discovered != nil {
                    if !store.showingLibraryResult { sources }
                    sessions
                    if !store.showingLibraryResult { cloud }
                } else if store.isOn, store.error == nil {
                    ProgressView("Looking for sessions")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .task {
            await store.discover()
            await model.teams.load()
            if model.settings.settings == nil { await model.settings.load() }
        }
        .sheet(isPresented: Bindable(store).isAsking) {
            InheritConsentView(onCancel: { store.isAsking = false }, onContinue: { Task { await store.confirm() } })
        }
    }

    // MARK: Switches

    private var switches: some View {
        VStack(alignment: .leading, spacing: Spacing.s3) {
            toggle("Find my sessions from other AI tools", detail: store.toolsLine(agentName: model.agentName),
                   isOn: Binding(get: { store.isOn }, set: { on in Task { await store.setOn(on) } }))
                .disabled(store.busy)
            toggle("Ask before work moves to another account",
                   detail: store.found?.onLimit == .ask ? "At a usage limit, \(model.agentName) asks before switching accounts." : "At a usage limit, \(model.agentName) switches accounts automatically and tells you.",
                   isOn: Binding(get: { store.found?.onLimit == .ask }, set: { asks in Task { await store.setAsksFirst(asks) } }))
                .disabled(store.busy)
            if store.isOn {
                if let settings = model.settings.settings {
                    toggle("Let Heron use a subscription login by itself",
                           detail: "Off: Heron moves work it starts itself only to accounts with an API key. This also covers schedules. Check your provider's terms before turning this on.",
                           isOn: Binding(get: { settings.allowSubscriptionUnattended }, set: { on in Task { await model.settings.setUnattended(on) } }))
                }
                if model.teams.loadError == nil && model.teams.accounts.accounts.isEmpty {
                    HStack(spacing: Spacing.s3) {
                        Text("Work can only move once you add another model account.").font(HeronFont.callout).foregroundStyle(theme.ink)
                        Button("Add an account") { model.go(.agents) }.buttonStyle(HButtonStyle(.link))
                    }
                }
            }
        }
    }

    private func toggle(_ title: String, detail: String, isOn: Binding<Bool>) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Toggle(title, isOn: isOn)
            Text(detail).font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
        }
    }


    // MARK: Sources

    private var sources: some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            SectionLabel("Sources on this Mac")
            if let days = store.discovered?.days {
                Text("Showing sessions from the last \(days) days. Import continues eligible sessions with your AI provider, including finished sessions.")
                    .font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
            }
            if store.sources.contains(where: \.partial) {
                Button("Check sources again") { Task { await store.discover() } }
                    .buttonStyle(HButtonStyle(.link)).disabled(store.busy)
            }
            if store.sources.isEmpty {
                Text("No other AI tools detected on this Mac.").foregroundStyle(theme.ink2)
            } else {
                RowGroup {
                    ForEach(Array(store.sources.enumerated()), id: \.element.id) { index, source in
                        if index > 0 { RowDivider() }
                        sourceRow(source)
                    }
                }
                HStack(spacing: Spacing.s3) {
                    Button(store.importing == "*" ? "Importing…" : "Import every source") {
                        Task { await store.startImport() }
                    }
                    .buttonStyle(HButtonStyle(.primary))
                    .disabled(store.busy || store.importable(from: nil).isEmpty)
                    if store.importing != nil {
                        Button(store.stopsImport ? "Stopping…" : "Stop importing") { store.stopImport() }
                            .buttonStyle(HButtonStyle(.secondary)).disabled(store.stopsImport)
                    }
                }
                .confirmationDialog("Continue \(store.importAsk?.count ?? 0) sessions?", isPresented: Binding(get: { store.importAsk != nil }, set: { if !$0 { store.importAsk = nil } }),
                                    titleVisibility: .visible, presenting: store.importAsk) { ask in
                    Button("Continue \(ask.count) sessions") { Task { await store.importSessions(from: ask.source) } }
                    // Return cancels.
                    Button("Cancel", role: .cancel) {}.keyboardShortcut(.defaultAction)
                } message: { _ in
                    Text("Each one starts now with your AI provider, finished ones too, and counts toward your usage.")
                }
            }
        }
    }

    private func sourceRow(_ source: InheritStore.SourcePreview) -> some View {
        HStack(alignment: .top, spacing: Spacing.s3) {
            VStack(alignment: .leading, spacing: 2) {
                Text(source.name).foregroundStyle(theme.ink)
                Text(source.readable ? source.countLine : "\(model.agentName) can see this tool but can't read its sessions yet.")
                    .font(HeronFont.callout).foregroundStyle(theme.ink2)
                if let preview = source.preview {
                    Text(preview.title).font(HeronFont.callout).foregroundStyle(theme.ink2).lineLimit(1)
                }
            }
            Spacer(minLength: Spacing.s2)
            if store.importing == source.id {
                ProgressView().controlSize(.small).accessibilityLabel("Importing \(source.name)")
            } else if source.readable {
                Button("Import") { Task { await store.startImport(from: source.id) } }
                    .buttonStyle(HButtonStyle(.secondary))
                    .disabled(store.busy || !source.sessions.contains(where: \.canContinue))
                    .accessibilityLabel("Import sessions from \(source.name)")
            }
        }
        .padding(.horizontal, Spacing.s4).padding(.vertical, 10)
        .accessibilityElement(children: .contain)
    }

    // MARK: Sessions

    private var sessions: some View {
        let all = store.sessions
        return VStack(alignment: .leading, spacing: Spacing.s2) {
            if store.showingLibraryResult {
                HStack {
                    SectionLabel(all.count > 1 ? "Possible matches from search" : "Session from search")
                    Spacer()
                    Button("Back to session list") { store.focusLibraryResult(nil) }.buttonStyle(HButtonStyle(.link))
                }
            } else {
                SectionLabel(store.showsFinished ? "Recent sessions" : "Unfinished sessions")
                HCheckbox(isOn: Binding(get: { store.showsFinished }, set: { shows in Task { await store.setShowsFinished(shows) } }), label: "Show finished sessions too")
            }
            if all.isEmpty {
                Text(store.emptySessionsLine).foregroundStyle(theme.ink2)
            } else {
                RowGroup {
                    ForEach(Array(all.prefix(showsAll ? all.count : Self.shortList).enumerated()), id: \.element.id) { index, session in
                        if index > 0 { RowDivider() }
                        row(session)
                    }
                }
                if all.count > Self.shortList && !showsAll {
                    Button("Show all \(all.count)") { showsAll = true }.buttonStyle(HButtonStyle(.link))
                }
            }
        }
    }

    // MARK: From the cloud

    private var cloud: some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            SectionLabel("Bring a Claude Code session from the cloud")
            ForEach(Array(InheritStore.cloudSteps.enumerated()), id: \.offset) { index, step in
                Text("\(index + 1). \(step)").foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: Spacing.s3) {
                Text(InheritStore.cloudCommand).font(HeronFont.mono).foregroundStyle(theme.ink).textSelection(.enabled)
                Button("Copy command") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(InheritStore.cloudCommand, forType: .string)
                }
                .buttonStyle(HButtonStyle(.secondary))
                Button("Look again") { Task { await store.discover() } }.buttonStyle(HButtonStyle(.link)).disabled(store.busy)
            }
            Text(InheritStore.cloudNote).font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func row(_ session: InheritedSession) -> some View {
        HStack(alignment: .top, spacing: Spacing.s3) {
            VStack(alignment: .leading, spacing: 2) {
                Text(session.title).foregroundStyle(theme.ink).lineLimit(2)
                Text([session.tool, InheritStore.place(session), Fmt.relative(session.changed)].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(HeronFont.callout).foregroundStyle(theme.ink2).lineLimit(1).help(session.folder)
                if store.showingLibraryResult, !session.folder.isEmpty {
                    Text(verbatim: session.folder)
                        .font(HeronFont.callout.monospaced()).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityHint("Project folder")
                }
                Text(InheritStore.reason(session)).font(HeronFont.callout).foregroundStyle(theme.ink2).lineLimit(2)
            }
            Spacer(minLength: Spacing.s2)
            if store.continuing == session.key {
                ProgressView().controlSize(.small).accessibilityLabel("Starting")
            } else if session.canContinue {
                actions(session)
            }
        }
        .padding(.horizontal, Spacing.s4).padding(.vertical, 10)
        .accessibilityElement(children: .contain)
    }

    private func actions(_ session: InheritedSession) -> some View {
        HStack(spacing: Spacing.s2) {
            Button("Continue") { Task { await model.continueInherited(session) } }
                .buttonStyle(HButtonStyle(.secondary))
                .help(session.stop.why == "limited" ? "\(model.agentName) picks an account that still has room." : "Continue with \(mainModelTitle).")
                .accessibilityLabel("Continue \(session.title)")
            Menu {
                Button("In its own copy of the project") { Task { await model.continueInherited(session, copy: true) } }
                    .disabled(session.folder.isEmpty)
                Divider()
                Button(mainModelTitle) { Task { await model.continueInherited(session, account: "settings") } }
                ForEach(model.teams.accounts.accounts) { account in
                    Button(account.name) { Task { await model.continueInherited(session, account: account.id) } }
                        .disabled(account.blocked != nil)
                }
            } label: { Text("More…").nativeWords() }
                .menuStyle(.borderlessButton).fixedSize()
                .accessibilityLabel("More ways to continue \(session.title)")
        }
        .disabled(store.busy)
    }
}

/// Shown each time the page's first switch is turned on.
struct InheritConsentView: View {
    let onCancel: () -> Void
    let onContinue: () -> Void
    @Environment(\.heronTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s3) {
            Text("Let Heron read your sessions from other AI tools?").font(HeronFont.title2).foregroundStyle(theme.ink)
            ForEach(InheritStore.consent, id: \.self) { line in
                Text(line).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button("Cancel", action: onCancel).buttonStyle(HButtonStyle(.secondary)).keyboardShortcut(.cancelAction)
                Button("Turn on", action: onContinue).buttonStyle(HButtonStyle(.primary))
            }
        }
        .padding(Spacing.s6)
        .frame(width: 460)
    }
}
