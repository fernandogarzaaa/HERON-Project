import AppKit
import SwiftUI
import HeronText
import UniformTypeIdentifiers
import HeronCore

/// The Plugins page: what is connected and added, ways of working to add, and apps to connect.
struct PluginsView: View {
    let store: PluginsStore

    init(model: AppModel) {
        store = model.plugins
    }

    init(store: PluginsStore) {
        self.store = store
    }
    @Environment(\.heronTheme) private var theme
    @State private var choosesFile = false
    @State private var session = SystemSessionWatcher()

    private let columns = [GridItem(.adaptive(minimum: 260), spacing: Spacing.s3, alignment: .top)]

    var body: some View {
        ScreenScaffold(loading: store.loadState.isLoading, failure: nil, isEmpty: store.apps.isEmpty,
                       empty: EmptyStateView(title: "No apps to show", text: store.loadState.failureText ?? "Heron's list of apps did not load.",
                                             actionTitle: "Retry", action: { Task { await store.load() } })) {
            VStack(alignment: .leading, spacing: Spacing.s5) {
                if store.appsOnly {
                    Text("Search \(store.apps.count) services by name, category or task. Review access before connecting. Your agents and teams can use connected apps.")
                        .foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
                    appSearch
                } else {
                    Text(PluginsCopy.intro).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
                }
                if !store.hasVault { Text(PluginsCopy.noVault).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true) }
                if let notice = store.notice { Text(notice).foregroundStyle(theme.danger).fixedSize(horizontal: false, vertical: true) }
                if !store.connected.isEmpty || !store.installed.isEmpty { yours }
                if !store.appsOnly { ways }
                appsToConnect
            }
        }
        .onAppear {
            let current = CGSessionCopyCurrentDictionary() as? [String: Any]
            store.setLocked(current?["CGSSessionScreenIsLocked"] as? Bool == true)
            session.start { [store] locked in
                store.setLocked(locked)
                if !locked { Task { await store.load() } }
            }
        }
        .onDisappear { session.stop() }
        .task { await store.load() }
        // A sign-in finished in the browser after its window here was closed shows up on coming back.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await store.refreshVisible() }
        }
        .sheet(isPresented: Binding(get: { store.step != nil }, set: { if !$0 && store.step != nil { store.close() } })) {
            PluginsSheet(store: store)
        }
        .fileImporter(isPresented: $choosesFile, allowedContentTypes: [.folder, .zip, .data]) { result in
            if case .success(let url) = result { Task { await store.look(at: url.path(percentEncoded: false)) } }
        }
    }

    private var yours: some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            SectionLabel("Yours")
            LazyVGrid(columns: columns, alignment: .leading, spacing: Spacing.s3) {
                ForEach(store.connected) { app in
                    PluginTile(name: app.name, text: PluginsCopy.status(app), needsOwner: app.changed || app.state == "sign_in" || (app.operationCount ?? 0) > 0, action: "Open") {
                        Task { await store.openApp(app.id) }
                    }
                }
                ForEach(store.installed) { plugin in
                    PluginTile(name: plugin.name, text: plugin.enabled ? plugin.about : "Switched off", action: "Open") { store.openPlugin(plugin) }
                }
            }
        }
    }

    private var ways: some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            SectionLabel("Ways of working")
            LazyVGrid(columns: columns, alignment: .leading, spacing: Spacing.s3) {
                ForEach(store.offered) { plugin in
                    PluginTile(name: plugin.name, text: plugin.about, action: "Add") { Task { await store.look(at: "heron:\(plugin.id)") } }
                }
            }
            HStack(spacing: Spacing.s2) {
                TextField("GitHub address, folder or zip file", text: Bindable(store).source)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { Task { await store.look(at: store.source) } }
                    .accessibilityLabel("Where the plugin is")
                Button("Look at it") { Task { await store.look(at: store.source) } }
                    .buttonStyle(HButtonStyle(.secondary))
                    .disabled(store.source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Button("Choose…") { choosesFile = true }.buttonStyle(HButtonStyle(.secondary))
            }
            ForEach(store.suggested, id: \.source) { suggestion in
                HStack(spacing: Spacing.s2) {
                    Text("Heron reads plugins made for Claude too.").font(HeronFont.callout).foregroundStyle(theme.ink2)
                    Button("Browse \(suggestion.name.lowercased())") { Task { await store.look(at: suggestion.source) } }.buttonStyle(HButtonStyle(.link))
                }
            }
        }
    }

    private var appSearch: some View {
        HStack(spacing: Spacing.s2) {
            TextField("Find an app", text: Bindable(store).search)
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel("Search apps and services")
            Button("Add by address") { store.startAddress() }.buttonStyle(HButtonStyle(.secondary))
        }
    }

    private var appsToConnect: some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            if !store.available.isEmpty { SectionLabel("Apps to connect") }
            if !store.appsOnly { appSearch }
            ForEach(store.available, id: \.category) { group in
                Text(group.category).font(HeronFont.callout).foregroundStyle(theme.ink3).padding(.top, Spacing.s1)
                LazyVGrid(columns: columns, alignment: .leading, spacing: Spacing.s3) {
                    ForEach(group.apps) { app in
                        PluginTile(name: app.name, text: app.about, detailLines: nil, action: "Connect") { store.startConnecting(app) }
                    }
                }
            }
            if store.available.isEmpty && store.connected.isEmpty {
                Text("No matching apps in this list. Try a different name or task.").foregroundStyle(theme.ink2)
            }
            directory
        }
    }

    @ViewBuilder private var directory: some View {
        if let found = store.found {
            Text(PluginsCopy.directory).font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
            if found.isEmpty { Text("Nothing there by that name.").foregroundStyle(theme.ink2) }
            LazyVGrid(columns: columns, alignment: .leading, spacing: Spacing.s3) {
                ForEach(found) { app in
                    PluginTile(name: app.name, text: "\(app.about) Published by \(app.publisher).", action: "Connect") {
                        store.useAddress(name: app.name, url: app.url, needsKey: app.needsKey)
                    }
                }
            }
        } else if !store.search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            Button(store.isSearching ? "Searching…" : "Search the public directory") { Task { await store.searchDirectory() } }
                .buttonStyle(HButtonStyle(.secondary)).disabled(store.isSearching)
        }
        if let message = store.directoryError { Text(message).foregroundStyle(theme.danger).fixedSize(horizontal: false, vertical: true) }
    }
}

/// One app or plugin: its initial, its name, a line about it and one button.
private struct PluginTile: View {
    let name: String
    let text: String
    var needsOwner = false
    var detailLines: Int? = 3
    let action: String
    let perform: () -> Void
    @Environment(\.heronTheme) private var theme

    var body: some View {
        HStack(alignment: .top, spacing: Spacing.s3) {
            Text(String(name.prefix(1)).uppercased())
                .font(HeronFont.title3).foregroundStyle(theme.accent)
                .frame(width: 32, height: 32)
                .background(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).fill(theme.accentSoft))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(name).fontWeight(.semibold).foregroundStyle(theme.ink)
                Text(text).font(HeronFont.callout).foregroundStyle(needsOwner ? theme.waiting : theme.ink2).lineLimit(detailLines)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            Button(action, action: perform).buttonStyle(HButtonStyle(.secondary)).accessibilityLabel("\(action) \(name)")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .heronCard(padding: Spacing.s3)
    }
}

/// The page's one sheet.
struct PluginsSheet: View {
    private enum Focus { case close }

    let store: PluginsStore
    @FocusState private var focus: Focus?
    @Environment(\.heronTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HScroll {
                VStack(alignment: .leading, spacing: Spacing.s4) { content }.padding(Spacing.s6)
            }
            if let message = store.error {
                Text(message).foregroundStyle(theme.danger).fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, Spacing.s6).padding(.vertical, Spacing.s2)
                    .accessibilityLabel("That didn't work. \(message)")
            }
            RowDivider()
            HStack(spacing: Spacing.s2) {
                if store.isWorking { ProgressView().controlSize(.small).accessibilityLabel("Working") }
                Spacer()
                Button("Close") { store.close() }.buttonStyle(HButtonStyle(.secondary)).keyboardShortcut(.cancelAction)
                    .focused($focus, equals: .close)
            }
            .padding(Spacing.s4)
        }
        .frame(width: 620, height: 640, alignment: .topLeading)
        .background(theme.surface)
        .defaultFocus($focus, .close)
        .onChange(of: startsOnClose, initial: true) { _, starts in if starts { focus = .close } }
    }

    /// An app's page can ask the owner to accept something, so the keyboard does not start on it.
    private var startsOnClose: Bool {
        if case .app = store.step { return true }
        return false
    }

    @ViewBuilder private var content: some View {
        switch store.step {
        case let .connect(target, needsKey): ConnectStep(store: store, target: target, needsKey: needsKey).id("\(target.name)\(needsKey)")
        case let .address(name, url): AddressStep(store: store, name: name, url: url)
        case let .otherSite(target, site, message, clientID):
            title("Sign in somewhere else?", PluginsCopy.otherSiteLead)
            Text(message).foregroundStyle(theme.ink).fixedSize(horizontal: false, vertical: true)
            Button("Sign in at \(site)") { Task { await store.connect(target, clientID: clientID, signInAt: site) } }
                .buttonStyle(HButtonStyle(.secondary)).disabled(store.isWorking)
        case let .signIn(target, _):
            title("Finish in your browser", PluginsCopy.finish(target.name))
            HStack(spacing: Spacing.s2) {
                if store.canReopenSignIn {
                    Button("Open \(target.name) again") { store.openSignInAgain() }.buttonStyle(HButtonStyle(.secondary))
                }
                if store.error != nil { Button("Start over") { Task { await store.connect(target) } }.buttonStyle(HButtonStyle(.primary)) }
            }
        case let .app(detail, fresh): AppStep(store: store, detail: detail, fresh: fresh).id(detail.app.id)
        case .looking(let source):
            title(store.error == nil ? "Looking at the plugin" : "Couldn't look at that", source.hasPrefix("heron:") ? "" : source)
            Text("Nothing is added yet.").foregroundStyle(theme.ink2)
        case let .collection(collection, source): list(collection, source)
        case let .review(plugin, check, _, _): review(plugin, check)
        case let .plugin(plugin, fresh): PluginStep(store: store, plugin: plugin, fresh: fresh).id(plugin.id)
        case nil: EmptyView()
        }
    }

    private func title(_ text: String, _ lead: String) -> some View { StepTitle(text: text, lead: lead) }

    @ViewBuilder private func list(_ collection: PluginCollection, _ source: String) -> some View {
        title(collection.name, "Look at one before you add it.")
        RowGroup {
            ForEach(Array(collection.plugins.enumerated()), id: \.offset) { i, plugin in
                if i > 0 { RowDivider() }
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(plugin.name).foregroundStyle(theme.ink)
                        Text(plugin.about).font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer()
                    if plugin.available {
                        Button("Look") { Task { await store.look(at: source, plugin: plugin.name) } }
                            .buttonStyle(HButtonStyle(.secondary)).accessibilityLabel("Look at \(plugin.name)")
                    } else {
                        Text("Kept elsewhere").font(HeronFont.callout).foregroundStyle(theme.ink3)
                    }
                }
                .padding(.horizontal, Spacing.s4).padding(.vertical, 10)
            }
        }
    }

    @ViewBuilder private func review(_ plugin: PluginCard, _ check: PluginCheck) -> some View {
        title(check.installed ? "Update \(plugin.name)" : "Add \(plugin.name)", plugin.about)
        if !plugin.own { Text(PluginsCopy.origin(plugin)).font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true) }
        if check.installed && check.same {
            Text("You already have exactly this.").foregroundStyle(theme.ink2)
        } else {
            Button(check.installed ? "Update" : "Add") { Task { await store.install() } }.buttonStyle(HButtonStyle(.primary)).disabled(store.isWorking)
        }
        PluginParts(store: store, plugin: plugin, reviewing: true)
    }
}

private struct StepTitle: View {
    let text: String
    let lead: String
    @Environment(\.heronTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s1) {
            Text(text).font(HeronFont.title2).foregroundStyle(theme.ink).accessibilityAddTraits(.isHeader)
            if !lead.isEmpty { Text(lead).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true) }
        }
    }
}

private struct ConnectStep: View {
    let store: PluginsStore
    let target: AppTarget
    let needsKey: Bool
    @Environment(\.heronTheme) private var theme
    @Environment(\.heronURLOpener) private var opener
    @State private var key = ""
    @State private var clientID = ""

    private var asksForKey: Bool { needsKey || target.signIn == "key" }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s4) {
            StepTitle(text: "Connect \(target.name)", lead: target.about)
            if !target.id.isEmpty {
                Text(verbatim: target.url)
                    .font(HeronFont.callout).foregroundStyle(theme.ink2)
                    .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
            Text(PluginsCopy.how(target, needsKey: needsKey)).foregroundStyle(theme.ink).fixedSize(horizontal: false, vertical: true)
            Text(PluginsCopy.eachUseAsks).font(HeronFont.callout).foregroundStyle(theme.ink2)
            if asksForKey {
                SecureField("Key", text: $key).textFieldStyle(.roundedBorder)
                if let page = URL(string: target.keyUrl), !target.keyUrl.isEmpty {
                    Button("Make a key in \(target.name)") { opener.open(page) }.buttonStyle(HButtonStyle(.link))
                }
            }
            if needsKey {
                TextField("Or a client ID, if \(target.name) gave you one for Heron", text: $clientID).textFieldStyle(.roundedBorder)
            }
            Button(store.isWorking ? "Connecting…" : "Connect") { Task { await store.connect(target, key: key, clientID: clientID) } }
                .buttonStyle(HButtonStyle(.primary))
                .disabled(store.isWorking || (asksForKey && key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && clientID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
        }
    }
}

private struct AddressStep: View {
    let store: PluginsStore
    @State var name: String
    @State var url: String

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s4) {
            StepTitle(text: "Add an app by its address", lead: PluginsCopy.address)
            TextField("Name", text: $name).textFieldStyle(.roundedBorder)
            TextField("https://", text: $url).textFieldStyle(.roundedBorder).accessibilityLabel("Address")
            Button("Continue") { store.useAddress(name: name, url: url) }.buttonStyle(HButtonStyle(.primary)).keyboardShortcut(.defaultAction)
        }
    }
}

/// A connected app: its switches, and what agents can do in it.
extension AppCard {
    var offersActiveLookups: Bool {
        state == "connected" && !changed && lookupsOffered && lookupCount > 0
    }
}

extension AppDetail {
    var toolsPaused: Bool { app.state != "connected" || app.changed || !pin.isEmpty }
    var showsLookupChoice: Bool { pin.isEmpty && app.offersActiveLookups }

    func toolPrompt(lookup: Bool) -> String {
        if toolsPaused { return "Paused" }
        guard lookup && showsLookupChoice && app.lookups else { return "Asks you" }
        return app.permittedLookupCount == 0 ? "Allow lookup" : "Allowed"
    }
}

private struct AppStep: View {
    let store: PluginsStore
    let detail: AppDetail
    let fresh: Bool
    @Environment(\.heronTheme) private var theme
    @State private var confirmsDisconnect = false

    private var app: AppCard { detail.app }

    private var lead: String {
        if app.state == "connected" && !detail.pin.isEmpty { return "Review the tool changes before using this connection." }
        if detail.toolsPaused || app.toolCount == 0 || (fresh && !detail.showsLookupChoice) {
            return PluginsCopy.connectionSummary(app)
        }
        return app.about.isEmpty ? app.url : app.about
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s4) {
            StepTitle(text: fresh && !detail.toolsPaused ? "\(app.name) is connected" : app.name,
                      lead: lead)
            if app.state == "sign_in" {
                Text("\(app.name) no longer accepts Heron's sign-in.").foregroundStyle(theme.ink)
                Button("Sign in again") { store.startConnecting(app) }.buttonStyle(HButtonStyle(.primary))
            }
            if !detail.pin.isEmpty { changedTools }
            if !detail.toolsPaused, let items = detail.operations, !items.isEmpty {
                SectionLabel("Recent lookups")
                Text("This service may bill separately. Progress is available for up to 30 minutes while this connection stays open. Restarting Heron or replacing the connection clears it.")
                    .font(HeronFont.callout).foregroundStyle(theme.ink2)
                ForEach(items) { item in
                    LookupCard(store: store, app: app, item: item)
                }
            }
            if detail.showsLookupChoice {
                option("Allow automatic lookups", PluginsCopy.connectionSummary(app),
                       isOn: app.lookups) { await store.setLookups(app.id, $0) }
            }
            option("Agents may use this app", "Switch it off to keep the sign-in and stop every agent from using it.", isOn: app.state != "off") {
                await store.setEnabled(app.id, $0)
            }
            tools("Looks things up", detail.tools.filter(\.looksOnly), asks: detail.toolPrompt(lookup: true))
            tools("Sends or changes things", detail.tools.filter { !$0.looksOnly }, asks: detail.toolPrompt(lookup: false))
            Button("Disconnect") { confirmsDisconnect = true }.buttonStyle(HButtonStyle(.secondary))
                .confirmationDialog("Disconnect \(app.name)?", isPresented: $confirmsDisconnect, titleVisibility: .visible) {
                    Button("Disconnect", role: .destructive) { Task { await store.disconnect(app.id) } }
                    Button("Cancel", role: .cancel) {}
                } message: { Text("Heron forgets its sign-in. Nothing in \(app.name) changes.") }
        }
    }

    private var changedTools: some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            Text("Its tools changed since you connected it").fontWeight(.semibold).foregroundStyle(theme.ink)
            Text("All tools in this app are paused. Review the changes before using them again. The service supplies these descriptions and cannot grant permissions.")
                .foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
            Text(verbatim: app.url).font(HeronFont.mono).textSelection(.enabled)
            if let changes = detail.changes, !changes.isEmpty {
                ForEach(Array(changes.enumerated()), id: \.offset) { _, line in
                    Text(verbatim: line).font(HeronFont.callout).fixedSize(horizontal: false, vertical: true)
                }
                Button("Accept these tools") { Task { await store.acceptTools(app.id, pin: detail.pin) } }
                    .buttonStyle(HButtonStyle(.secondary)).disabled(store.isWorking || app.state != "connected")
                    // Another list of tools is another button, so the focus does not stay on it.
                    .id(detail.pin)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(Spacing.s4)
        .background(RoundedRectangle(cornerRadius: Radius.card, style: .continuous).fill(theme.waitingSoft))
    }

    private func option(_ title: String, _ text: String, isOn: Bool, set: @escaping (Bool) async -> Void) -> some View {
        Toggle(isOn: Binding(get: { isOn }, set: { on in Task { await set(on) } })) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).foregroundStyle(theme.ink)
                Text(text).font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .toggleStyle(.switch)
        .disabled(store.isWorking)
        .heronCard(padding: Spacing.s3)
    }

    @ViewBuilder private func tools(_ title: String, _ tools: [AppTool], asks: String) -> some View {
        if !tools.isEmpty {
            VStack(alignment: .leading, spacing: Spacing.s2) {
                SectionLabel(title)
                RowGroup {
                    ForEach(Array(tools.enumerated()), id: \.element.id) { i, tool in
                        if i > 0 { RowDivider() }
                        HStack(alignment: .top) {
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: Spacing.s2) {
                                    Text(tool.title).foregroundStyle(theme.ink)
                                    if tool.changed { HTag("New or changed", tone: .waiting) }
                                }
                                // The title is the service's to choose. This is the name approvals use.
                                if tool.title != tool.name { Text(tool.name).font(HeronFont.mono).foregroundStyle(theme.ink3).textSelection(.enabled) }
                                if !tool.about.isEmpty {
                                    Text(tool.about).font(HeronFont.callout).foregroundStyle(theme.ink2).lineLimit(tool.changed ? nil : 3).fixedSize(horizontal: false, vertical: true)
                                }
                            }
                            Spacer()
                            HPicker("When agents want to use \(tool.title)", selection: Binding(get: { tool.setting }, set: { setting in
                                Task { await store.setTool(app.id, tool.name, setting) }
                            })) {
                                Text(asks).tag("ask")
                                Text("Never").tag("never")
                            }
                            .labelsHidden().fixedSize().disabled(store.isWorking || detail.toolsPaused)
                        }
                        .padding(.horizontal, Spacing.s4).padding(.vertical, 10)
                    }
                }
            }
        }
    }
}

private struct PluginStep: View {
    let store: PluginsStore
    let plugin: PluginCard
    let fresh: Bool
    @State private var confirmsRemoval = false

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s4) {
            StepTitle(text: fresh ? "\(plugin.name) is added" : plugin.name,
                      lead: fresh ? "Every agent knows these ways of working now, and uses one when your request fits." : plugin.about)
            PluginParts(store: store, plugin: plugin, reviewing: false)
            HStack(spacing: Spacing.s2) {
                Button(plugin.enabled ? "Switch off" : "Switch on") { Task { await store.setPluginEnabled(plugin.id, !plugin.enabled) } }
                    .buttonStyle(HButtonStyle(.secondary))
                if !plugin.source.isEmpty {
                    Button("Look for an update") { Task { await store.look(at: plugin.source) } }.buttonStyle(HButtonStyle(.secondary))
                }
                Button("Remove") { confirmsRemoval = true }.buttonStyle(HButtonStyle(.secondary))
            }
            .confirmationDialog("Remove \(plugin.name)?", isPresented: $confirmsRemoval, titleVisibility: .visible) {
                Button("Remove", role: .destructive) { Task { await store.removePlugin(plugin.id) } }
                Button("Cancel", role: .cancel) {}
            } message: { Text("Agents no longer know these ways of working. Apps you connected stay connected.") }
        }
    }
}

/// What a plugin teaches, the apps it works with, and what Heron leaves out. A review shows every word.
private struct PluginParts: View {
    let store: PluginsStore
    let plugin: PluginCard
    let reviewing: Bool
    @Environment(\.heronTheme) private var theme

    var body: some View {
        if !plugin.skills.isEmpty {
            VStack(alignment: .leading, spacing: Spacing.s2) {
                SectionLabel("What it teaches your agents")
                ForEach(plugin.skills) { skill in
                    if reviewing, let text = skill.text {
                        DisclosureGroup {
                            words(text)
                            ForEach(Array((skill.files ?? []).enumerated()), id: \.offset) { _, file in
                                Text(file.name).font(HeronFont.callout).foregroundStyle(theme.ink3)
                                words(file.text)
                            }
                        } label: { line(skill) }
                    } else {
                        line(skill)
                    }
                }
            }
        }
        if !plugin.apps.isEmpty {
            VStack(alignment: .leading, spacing: Spacing.s2) {
                SectionLabel("Apps it works with")
                ForEach(Array(plugin.apps.enumerated()), id: \.offset) { _, app in
                    HStack {
                        Text(app.name).foregroundStyle(theme.ink)
                        Spacer()
                        if store.isConnected(app) {
                            Text("Connected").font(HeronFont.callout).foregroundStyle(theme.ok)
                        } else if let saved = store.matchingApp(app), saved.isAdded {
                            Text(PluginsCopy.status(saved)).font(HeronFont.callout).foregroundStyle(theme.ink2)
                            if !reviewing {
                                Button("Open") { Task { await store.openApp(saved.id) } }
                                    .buttonStyle(HButtonStyle(.secondary)).accessibilityLabel("Open \(app.name)")
                            }
                        } else if !reviewing {
                            Button("Connect") { store.connect(app) }.buttonStyle(HButtonStyle(.secondary)).accessibilityLabel("Connect \(app.name)")
                        }
                    }
                }
                if reviewing { Text(PluginsCopy.adding).font(HeronFont.callout).foregroundStyle(theme.ink2) }
            }
        }
        if !plugin.skipped.isEmpty {
            VStack(alignment: .leading, spacing: Spacing.s1) {
                SectionLabel("What Heron leaves out")
                ForEach(plugin.skipped, id: \.self) { Text($0).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true) }
            }
        }
    }

    private func line(_ skill: PluginSkill) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(skill.name).fontWeight(.semibold).foregroundStyle(theme.ink)
            Text(skill.about).font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func words(_ text: String) -> some View {
        Text(verbatim: text).font(HeronFont.mono).foregroundStyle(theme.ink2).textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(Spacing.s3)
            .background(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).fill(theme.raised))
    }
}

struct LookupCard: View {
    let store: PluginsStore
    let app: AppCard
    let item: AppOperation
    @Environment(\.heronTheme) private var theme
    @State private var ready = false
    @State private var resumed = false

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            Text(verbatim: item.tool).font(HeronFont.mono).textSelection(.enabled)
            Text(item.status).fontWeight(.semibold).foregroundStyle(theme.ink)
            if !item.message.isEmpty {
                Text("From \(app.name)").font(HeronFont.callout).foregroundStyle(theme.ink2)
                Text(verbatim: item.message).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
            if item.state == "month" {
                ReportMonthForm(store: store, app: app, item: item)
            } else if item.canPoll {
                HStack {
                    Button("Check progress") { Task { await store.advance(app.id, item, .poll) } }
                        .disabled(!ready || store.isWorking)
                    if item.canCancel {
                        Button("Request cancellation") { Task { await store.advance(app.id, item, .cancel) } }
                            .disabled(store.isWorking)
                    }
                }
                .buttonStyle(HButtonStyle(.secondary))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .heronCard(padding: Spacing.s3)
        .task(id: item) {
            ready = false
            guard item.canPoll else { return }
            do { try await Task.sleep(for: .milliseconds(max(0, item.afterMs))) } catch { return }
            guard !Task.isCancelled else { return }
            ready = true
            if !resumed && !store.isWorking {
                resumed = true
                await store.advance(app.id, item, .poll)
            }
        }
    }
}

private struct ReportMonthForm: View {
    let store: PluginsStore
    let app: AppCard
    let item: AppOperation
    @State private var year = Calendar(identifier: .gregorian).component(.year, from: Date())
    @State private var month = 0
    @State private var expired = false

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            Text(verbatim: app.url).font(HeronFont.mono).textSelection(.enabled)
            if expired {
                Text("This request expired. Check the current lookup in Apps and plugins.")
            } else {
                Text("Only the month will be added to this lookup. It grants no new permissions.")
                    .fixedSize(horizontal: false, vertical: true)
                HPicker("Month", selection: $month) {
                    Text("Choose a month").tag(0)
                    ForEach(1...12, id: \.self) { number in
                        Text(Calendar(identifier: .gregorian).monthSymbols[number - 1]).tag(number)
                    }
                }
                Stepper("Year \(String(year))", value: $year, in: LookupMonth.years)
                HStack {
                    Button("Decline") { Task { await store.advance(app.id, item, .decline) } }
                    if let value = LookupMonth.value(year: year, month: month) {
                        Button("Send \(value)") { Task { await store.advance(app.id, item, .month(value)) } }
                            // The next question is another button, so the focus does not stay on it.
                            .id(item.id)
                    }
                }
                .buttonStyle(HButtonStyle(.secondary))
                .disabled(store.isWorking)
            }
        }
        .task(id: item.id) {
            do { try await Task.sleep(for: .milliseconds(max(0, item.afterMs))) } catch { return }
            if !Task.isCancelled { expired = true }
        }
    }
}
