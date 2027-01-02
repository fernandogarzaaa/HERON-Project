import SwiftUI
import AppKit
import HeronAvatar
import HeronCore
import HeronText

/// Settings, in the window like every other page: ten everyday choices in Simple, and everything in Advanced.
struct SettingsPage: View {
    @Bindable var model: AppModel
    @Environment(\.heronTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var advanced: Bool { model.preferences.advancedSettings }
    private var entry: SettingsEntry { model.settingsEntry }

    var body: some View {
        VStack(spacing: 0) {
            header
            if model.showsSimpleSettings {
                SimpleSettings(model: model).modifier(Arriving())
            } else if advanced {
                HStack(spacing: 0) {
                    SettingsList(model: model).frame(width: HeronText.room(224))
                    content
                }
            } else {
                content
            }
        }
        .task { await model.load(.settings) }
    }

    private var header: some View {
        HStack(spacing: Spacing.s3) {
            if advanced || model.showsSimpleSettings {
                Text("Settings").font(HeronFont.title2).foregroundStyle(theme.ink).accessibilityAddTraits(.isHeader)
            } else {
                Button { model.goBack() } label: { Label("Settings", systemImage: "chevron.left") }
                    .buttonStyle(HButtonStyle(.link)).fixedSize().keyboardShortcut("[", modifiers: .command).accessibilityLabel("Back to Settings").help("Back to Settings (⌘[)")
                Text(entry.title).font(HeronFont.title2).foregroundStyle(theme.ink).lineLimit(1).accessibilityAddTraits(.isHeader)
            }
            Spacer(minLength: Spacing.s3)
            HSegmentBar(options: [false, true], title: { $0 ? "Advanced" : "Simple" }, isOn: { $0 == advanced }, pick: choose)
        }
        .frame(maxWidth: model.showsSimpleSettings ? SimpleSettings.width : .infinity, alignment: .leading)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, Spacing.s6).padding(.top, Spacing.s4).padding(.bottom, Spacing.s2)
    }

    private func choose(_ all: Bool) {
        model.preferences.advancedSettings = all
        // Simple starts at its list, and Advanced at the page that is open.
        if !all { model.openSettingsList() }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 0) {
            if entry == .tab(.connections) {
                HSegmentBar(options: [Destination.settings, .plugins], title: { $0 == .plugins ? "Add apps" : "Your accounts" }, isOn: { $0 == model.selection }) { page in
                    if page == .plugins { model.go(.plugins) } else { model.openSettings(.connections) }
                }
                .padding(.horizontal, Spacing.s6).padding(.top, Spacing.s2)
            }
            PageView(model: model, page: model.selection)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .modifier(Arriving()).id(entry)
    }
}

/// The list on the left of Advanced.
private struct SettingsList: View {
    @Bindable var model: AppModel
    @Environment(\.heronTheme) private var theme

    var body: some View {
        HScroll {
            VStack(alignment: .leading, spacing: 1) {
                ForEach(SettingsEntry.groups) { group in
                    if let title = group.title { SectionLabel(title).padding(.horizontal, Spacing.s2).padding(.top, Spacing.s4).padding(.bottom, 2) }
                    ForEach(group.entries) { row($0) }
                }
            }
            .padding(.leading, Spacing.s4).padding(.trailing, Spacing.s1).padding(.vertical, Spacing.s2)
        }
    }

    private func row(_ entry: SettingsEntry) -> some View {
        let on = model.settingsEntry == entry
        return Button { model.open(entry) } label: {
            HStack(spacing: Spacing.s2) {
                Image(systemName: entry.symbol).foregroundStyle(theme.accent).frame(width: HeronText.room(20)).accessibilityHidden(true)
                Text(entry.title).foregroundStyle(theme.ink).lineLimit(1)
                Spacer(minLength: 0)
                if case .page(let page) = entry, model.attention(page) > 0 { Text("\(model.attention(page))").font(HeronFont.sub).monospacedDigit().foregroundStyle(theme.ink3) }
            }
            .font(HeronFont.body)
            .padding(.horizontal, Spacing.s2).padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).fill(on ? theme.accentSoft : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

// MARK: Simple

/// The ten choices most people ever make.
struct SimpleSettings: View {
    @Bindable var model: AppModel
    @Environment(\.heronTheme) private var theme
    @State private var showsChanged = false

    /// The cards end where the switch above them does.
    static let width: CGFloat = 900

    private var settings: SettingsStore { model.settings }

    var body: some View {
        HScroll {
            VStack(alignment: .leading, spacing: Spacing.s4) {
                if let problem = settings.error ?? settings.loadState.failureText {
                    Text(problem).font(HeronFont.callout).foregroundStyle(theme.danger).fixedSize(horizontal: false, vertical: true)
                }
                RowGroup {
                    row(.tab(.heron), "Name and character", character) { AgentPortrait(look: model.looks.shown.heron, size: 28) }
                    RowDivider()
                    row(.tab(.appearance), "Look and text size", look) { icon("textformat.size") }
                    RowDivider()
                    row(.tab(.model), "\(model.agentName)'s AI", model.isModelConnected ? "\(model.footerModelName) answers" : "No AI connected yet") { icon("cpu") } end: { modelMenu }
                    RowDivider()
                    row(.tab(.connections), "Connectors", connectors) { icon("link") }
                    RowDivider()
                    row(.tab(.permissions), "When \(model.agentName) asks you", model.state?.unrestricted == true ? UnrestrictedCopy.title : settings.mode.sentence) { icon("hand.raised") } end: { modeMenu }
                }
                RowGroup {
                    row(.page(.memory), "What \(model.agentName) remembers", memory) { icon("brain") } end: {
                        if let on = settings.automaticMemory {
                            toggle("Learn about me from conversations", on) { await settings.setAutomaticMemory($0) }.disabled(settings.savingMemory)
                        }
                    }
                    RowDivider()
                    row(.tab(.headsUps), "Heads-ups and quiet hours", headsUps) { icon("bell") }
                    RowDivider()
                    row(.tab(.voice), "Voice", voice) { icon("waveform") }
                    RowDivider()
                    row(.tab(.phone), "Your iPhone", phone) { icon("iphone") }
                    RowDivider()
                    HStack(spacing: Spacing.s3) {
                        icon("moon")
                        words("Keep working while I'm away", "The Mac stays awake while it is plugged in")
                        Spacer(minLength: Spacing.s3)
                        toggle("Keep working while I'm away", model.keepWorking.isOn) { await model.keepWorking.set($0) }
                    }
                    .padding(.horizontal, Spacing.s4).padding(.vertical, 10)
                }
                if let problem = model.keepWorking.error ?? settings.memoryIssue {
                    Text(problem).font(HeronFont.callout).foregroundStyle(theme.danger).fixedSize(horizontal: false, vertical: true)
                }
                changed
            }
            .frame(maxWidth: Self.width, alignment: .leading)
            .padding(.horizontal, Spacing.s6).padding(.top, Spacing.s2).padding(.bottom, Spacing.s6)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .task { await model.phones.load(); await model.plugins.load() }
    }

    // MARK: Rows

    private func row<Icon: View>(_ entry: SettingsEntry, _ title: String, _ text: String, @ViewBuilder icon: () -> Icon) -> some View {
        row(entry, title, text, icon: icon) { EmptyView() }
    }

    /// The row opens its page, and what stands at its end changes the setting at once.
    private func row<Icon: View, End: View>(_ entry: SettingsEntry, _ title: String, _ text: String, @ViewBuilder icon: () -> Icon, @ViewBuilder end: () -> End) -> some View {
        HStack(spacing: Spacing.s3) {
            Button { model.open(entry) } label: {
                HStack(spacing: Spacing.s3) {
                    icon().frame(width: HeronText.room(28))
                    words(title, text)
                    Spacer(minLength: Spacing.s2)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            end()
            Button { model.open(entry) } label: { Image(systemName: "chevron.right").font(HeronFont.sub).foregroundStyle(theme.ink3).contentShape(Rectangle()) }
                .buttonStyle(.plain).accessibilityHidden(true)
        }
        .padding(.horizontal, Spacing.s4).padding(.vertical, 10)
    }

    private func words(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title).font(HeronFont.body.weight(.medium)).foregroundStyle(theme.ink)
            Text(text).font(HeronFont.callout).foregroundStyle(theme.ink2).lineLimit(2).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func icon(_ symbol: String) -> some View { Image(systemName: symbol).font(HeronFont.title3).foregroundStyle(theme.accent).frame(width: HeronText.room(28)).accessibilityHidden(true) }

    private func toggle(_ label: String, _ on: Bool, set: @escaping (Bool) async -> Void) -> some View {
        Toggle(label, isOn: Binding(get: { on }, set: { value in Task { await set(value) } })).toggleStyle(.switch).labelsHidden().controlSize(.small).help(label)
    }

    /// The AI apps and keys that are ready. Connecting one is on the page.
    private var modelMenu: some View {
        Menu {
            ForEach(settings.providers.filter { $0.isSelectable || $0.isActive }) { provider in
                Button { Task { await settings.select(provider: provider); await model.refreshState() } } label: {
                    if provider.isActive { Label(provider.displayName, systemImage: "checkmark") } else { Text(provider.displayName) }
                }
                .disabled(provider.isActive)
            }
            Divider()
            Button("Connect another AI…") { model.openSettings(.model) }
        } label: { Text(settings.providers.first(where: \.isActive)?.displayName ?? "Choose") }
            .menuStyle(.button).buttonStyle(HButtonStyle(.secondary)).fixedSize()
            .accessibilityLabel("\(model.agentName)'s AI")
    }

    private var modeMenu: some View {
        Menu {
            ForEach(PermissionMode.allCases, id: \.self) { mode in
                Button { Task { await model.setMode(mode) } } label: {
                    if settings.mode == mode, !settings.unrestricted { Label(mode.title, systemImage: "checkmark") } else { Text(mode.title) }
                }
            }
        } label: { Text(settings.unrestricted ? UnrestrictedCopy.title : settings.mode.title) }
            .menuStyle(.button).buttonStyle(HButtonStyle(.secondary)).fixedSize()
            .accessibilityLabel("When \(model.agentName) asks you")
    }

    // MARK: What each is set to

    private var character: String {
        let first = (model.persona.persona?.text ?? "").split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        return first.isEmpty ? model.agentName : "\(model.agentName). \(first)"
    }

    private var look: String {
        let p = model.preferences
        let mode = p.appearance == .system ? "light and dark with the Mac" : "always \(p.appearance.title.lowercased())"
        let size = switch p.textSize { case .s: "small text"; case .m: "standard text"; case .l: "large text"; case .xl: "extra large text" }
        return "\(p.theme.title), \(mode), \(size)"
    }

    private var connectors: String {
        let names = (settings.settings?.connections ?? []).filter(\.connected).map(\.name) + model.plugins.connected.map(\.name)
        switch names.count {
        case 0: return "Nothing connected yet. Add mail, calendars, Teams or your bank"
        case 1, 2: return names.joined(separator: " and ")
        default: return "\(names[0]), \(names[1]) and \(names.count - 2) more"
        }
    }

    private var memory: String {
        let count = model.state?.memories ?? 0
        let known = count == 0 ? "Nothing about you yet" : "\(count) \(count == 1 ? "thing" : "things") about you"
        return settings.automaticMemory == true ? "\(known), learned from chats" : known
    }

    private var headsUps: String {
        guard let choices = model.headsUps.choices else { return "Morning brief, meetings and urgent mail" }
        let on = [choices.brief ? "morning brief" : nil, choices.meetings ? "meetings" : nil, choices.mail ? "urgent mail" : nil].compactMap { $0 }
        var line = on.isEmpty ? "No heads-ups" : on.joined(separator: ", ")
        line = line.prefix(1).uppercased() + line.dropFirst()
        return model.headsUps.quiet.map { "\(line). Quiet from \($0.from) to \($0.to)" } ?? line
    }

    private var voice: String {
        let chosen = settings.settings?.voiceID ?? ""
        // "af_heart" is a code. People know that voice as Heart.
        let name = (settings.voiceListing?.voices.first { $0.id == chosen }?.name).map { name in
            name.contains("_") ? (name.split(separator: "_").last.map { $0.prefix(1).uppercased() + $0.dropFirst() } ?? name) : name
        }
        return [name, "Talk with \(TalkHotKey.label)"].compactMap { $0 }.joined(separator: ". ")
    }

    private var phone: String {
        let phones = model.phones.listing?.phones ?? []
        return phones.isEmpty ? "Not paired. Talk to \(model.agentName) from anywhere" : phones.count == 1 ? "\(phones[0].name) is paired" : "\(phones.count) phones are paired"
    }

    // MARK: Advanced

    @ViewBuilder private var changed: some View {
        let changes = model.advancedChanges
        if changes.isEmpty {
            HStack(spacing: Spacing.s1) {
                Text("Everything else is in Advanced, set the usual way.").foregroundStyle(theme.ink2)
                Button("Show it") { model.preferences.advancedSettings = true }.buttonStyle(HButtonStyle(.link))
            }
            .font(HeronFont.callout)
        } else {
            HStack(spacing: Spacing.s1) {
                Text("\(changes.count) advanced \(changes.count == 1 ? "setting is" : "settings are") changed from the usual.").foregroundStyle(theme.ink2)
                Button(changes.count == 1 ? "Show it" : "Show them") { showsChanged = true }.buttonStyle(HButtonStyle(.link))
                    .popover(isPresented: $showsChanged, arrowEdge: .bottom) {
                        VStack(alignment: .leading, spacing: Spacing.s2) {
                            ForEach(changes) { change in
                                Button { showsChanged = false; model.openSettings(change.tab) } label: {
                                    Label(change.text, systemImage: change.tab.symbol)
                                }
                                .buttonStyle(HButtonStyle(.link))
                            }
                        }
                        .padding(Spacing.s4)
                    }
            }
            .font(HeronFont.callout)
        }
    }
}

extension AppModel {
    struct AdvancedChange: Identifiable, Equatable {
        let tab: SettingsTab
        let text: String
        var id: String { text }
    }

    /// Settings Simple doesn't show that are not the way Heron comes, so nothing that matters is out of sight.
    var advancedChanges: [AdvancedChange] {
        guard let now = settings.settings else { return [] }
        var changes: [AdvancedChange] = []
        func add(_ changed: Bool, _ tab: SettingsTab, _ text: String) { if changed { changes.append(AdvancedChange(tab: tab, text: text)) } }
        add(now.unrestricted, .permissions, "Unrestricted mode is on")
        add(now.egress != "allowlist", .permissions, "Commands may reach any website")
        add(now.maxRepeats != 4, .permissions, "How often a step may repeat")
        add(now.allowSubscriptionUnattended, .model, "Schedules may use a subscription login")
        add(settings.conversationExpiryDays != 0, .general, "Old conversations are deleted after \(settings.conversationExpiryDays) days")
        add(link.isOn, .agentLink, "Agent Link is on")
        return changes
    }
}

/// Settings while the setup steps are on screen, which cover the pages.
struct SettingsSheet: View {
    @Bindable var model: AppModel
    @Environment(\.heronTheme) private var theme

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(model.settingsTab.title).font(HeronFont.title2).foregroundStyle(theme.ink).accessibilityAddTraits(.isHeader)
                Spacer()
                Button("Done") { model.settingsOverSetup = false }.buttonStyle(HButtonStyle(.primary)).keyboardShortcut(.cancelAction)
            }
            .padding(Spacing.s4)
            SettingsTabContent(model: model, tab: model.settingsTab)
        }
        .frame(width: min(HeronText.room(780), 960), height: 600)
        .background(theme.window)
        .task { await model.settings.load(); await model.persona.load() }
    }
}
