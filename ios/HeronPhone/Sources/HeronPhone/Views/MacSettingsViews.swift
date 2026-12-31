#if os(iOS)
import HeronAvatar
import HeronInspector
import SwiftUI

private struct SettingsLoad: View {
    let model: PhoneModel
    let loaded: () -> Void

    var body: some View {
        Section {
            if let problem = model.computerSettingsProblem {
                Text(problem).foregroundStyle(Look.danger)
                Button("Try again") {
                    Task {
                        await model.loadComputerSettings()
                        if model.computerSettingsProblem == nil { loaded() }
                    }
                }
            } else {
                ProgressView().frame(maxWidth: .infinity)
            }
        }
    }
}

struct MacPersonaView: View {
    let model: PhoneModel
    @State private var name = ""
    @State private var text = ""
    @State private var maxChars = 2000
    @State private var isDefault = true
    @State private var loaded = false
    @State private var isSaving = false
    @State private var saved = false
    @State private var confirmReset = false

    private var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var charactersLeft: Int { maxChars - text.unicodeScalars.count }
    private var validName: Bool { ComputerSettings.Persona.validName(trimmedName) }
    private var canSave: Bool {
        !isSaving && model.status == .awake && validName && charactersLeft >= 0
    }

    var body: some View {
        List {
            if !loaded {
                SettingsLoad(model: model) { sync() }
            } else {
                Section {
                    TextField("Name", text: $name)
                        .autocorrectionDisabled()
                        .disabled(isSaving)
                } header: { Text("Name") } footer: {
                    Text(validName ? "1 to 40 characters." : "Choose a visible name of 1 to 40 characters.")
                        .foregroundStyle(validName ? Look.ink2 : Look.danger)
                }

                Section {
                    TextEditor(text: $text)
                        .frame(minHeight: 150)
                        .accessibilityLabel("Personality")
                        .disabled(isSaving)
                } header: { Text("Personality") } footer: {
                    Text("\(charactersLeft) characters left")
                        .monospacedDigit()
                        .foregroundStyle(charactersLeft < 0 ? Look.danger : Look.ink2)
                }

                Section {
                    Button(isSaving ? "Saving..." : "Save") {
                        Task { await save() }
                    }
                    .disabled(!canSave)

                    if saved, name == model.computerSettings?.persona.name, text == model.computerSettings?.persona.text {
                        Label("Saved on your Mac", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(Look.ok)
                    }
                    if let problem = model.computerSettingsProblem {
                        Text(problem).foregroundStyle(Look.danger)
                    }

                    if !isDefault {
                        Button("Reset personality to default", role: .destructive) {
                            confirmReset = true
                        }
                        .disabled(isSaving || model.status != .awake)
                    }
                }
            }
        }
        .navigationTitle("Name & personality")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: model.chosen) {
            (loaded, saved) = (false, false)
            await model.loadComputerSettings()
            if model.computerSettingsProblem == nil { sync() }
        }
        .onChange(of: model.computerSettings?.persona.name) { previous, current in
            if let current, previous == name { name = current }
        }
        .confirmationDialog("Reset \(model.mainName)'s personality to default?", isPresented: $confirmReset, titleVisibility: .visible) {
            Button("Reset", role: .destructive) { Task { await reset() } }
            Button("Cancel", role: .cancel) {}
        }
    }

    private func sync() {
        guard let persona = model.computerSettings?.persona else { return }
        name = persona.name
        text = persona.text
        maxChars = persona.max
        isDefault = persona.isDefault
        loaded = true
    }

    private func save() async {
        isSaving = true
        saved = false
        let renamed = trimmedName == model.computerSettings?.persona.name ? nil : trimmedName
        let edited = text == model.computerSettings?.persona.text ? nil : text
        let ok = await model.saveComputerSettings(ComputerSettingsPatch(name: renamed, personality: edited))
        isSaving = false
        if ok {
            sync()
            saved = true
        }
    }

    private func reset() async {
        isSaving = true
        saved = false
        let ok = await model.saveComputerSettings(ComputerSettingsPatch(resetPersonality: true))
        isSaving = false
        if ok {
            sync()
            saved = true
        }
    }
}

/// Safe general Mac preferences mirrored on iPhone.
struct MacGeneralView: View {
    let model: PhoneModel
    @State private var expiryDays = 0
    /// A time that deletes more than now, until the owner says yes.
    @State private var expiryAsk: Int?
    @State private var readAloud = false
    @State private var autoMemory = true
    @State private var loaded = false
    @State private var isSaving = false

    private static let expiryChoices: [(days: Int, label: String)] = [
        (0, "Never"),
        (7, "After 7 days"),
        (30, "After 30 days"),
        (90, "After 90 days"),
    ]

    var body: some View {
        List {
            if !loaded {
                SettingsLoad(model: model) { sync() }
            } else {
                if let problem = model.computerSettingsProblem {
                    Section { Text(problem).foregroundStyle(Look.danger) }
                }
                Section {
                    Picker("Delete old conversations", selection: $expiryDays) {
                        ForEach(Self.expiryChoices, id: \.days) { choice in
                            Text(choice.label).tag(choice.days)
                        }
                        if !Self.expiryChoices.contains(where: { $0.days == expiryDays }) {
                            Text("After \(expiryDays) days").tag(expiryDays)
                        }
                    }
                    .disabled(isSaving || model.status != .awake)
                    .onChange(of: expiryDays) { _, days in
                        guard loaded, let general = model.computerSettings?.general, general.conversationsExpireAfterDays != days else { return }
                        if general.deletesMore(after: days) { expiryAsk = days } else {
                            Task { await update(ComputerSettingsPatch(conversationsExpireAfterDays: days)) }
                        }
                    }
                    .confirmationDialog("Delete conversations older than \(expiryAsk ?? 0) days?",
                                        isPresented: Binding(get: { expiryAsk != nil }, set: { if !$0 { expiryAsk = nil; sync() } }),
                                        titleVisibility: .visible, presenting: expiryAsk) { days in
                        Button("Delete after \(days) days", role: .destructive) {
                            Task { await update(ComputerSettingsPatch(conversationsExpireAfterDays: days)) }
                        }
                        Button("Cancel", role: .cancel) {}
                    } message: { days in
                        Text("Within a day, Heron deletes the conversations on your Mac you have not touched for \(days) days. You can't get them back. Pinned conversations and ones still replying are kept.")
                    }
                } header: { Text("Conversations") } footer: {
                    Text("Heron deletes conversations you have not touched for that long, once a day. Pinned conversations and ones still replying are kept.")
                }

                Section {
                    Toggle(isOn: $readAloud) {
                        Label("Read replies aloud on Mac", systemImage: "speaker.wave.2")
                    }
                    .disabled(isSaving || model.status != .awake)
                    .onChange(of: readAloud) { _, on in
                        guard loaded, model.computerSettings?.general.readRepliesAloud != on else { return }
                        Task { await update(ComputerSettingsPatch(readRepliesAloud: on)) }
                    }

                    Toggle(isOn: $autoMemory) {
                        Label("Remember automatically", systemImage: "brain")
                    }
                    .disabled(isSaving || model.status != .awake)
                    .onChange(of: autoMemory) { _, on in
                        guard loaded, model.computerSettings?.general.autoMemory != on else { return }
                        Task { await update(ComputerSettingsPatch(autoMemory: on)) }
                    }
                } header: { Text("Behavior") } footer: {
                    Text("Changes apply immediately to Heron on your Mac.")
                }
            }
        }
        .navigationTitle("General")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: model.chosen) {
            loaded = false
            expiryAsk = nil
            await model.loadComputerSettings()
            if model.computerSettingsProblem == nil { sync() }
        }
    }

    private func sync() {
        guard let general = model.computerSettings?.general else { return }
        expiryDays = general.conversationsExpireAfterDays
        readAloud = general.readRepliesAloud
        autoMemory = general.autoMemory
        loaded = true
    }

    private func update(_ patch: ComputerSettingsPatch) async {
        isSaving = true
        _ = await model.saveComputerSettings(patch)
        isSaving = false
        sync()
    }
}

/// View Heron's active model and switch any bot's model among accounts already configured on the Mac.
struct MacModelsView: View {
    let model: PhoneModel
    @State private var menu: ModelMenu?
    @State private var failed = false

    private var bots: [Worker] {
        model.workers.filter { $0.saved && $0.id != "heron" }
    }

    var body: some View {
        List {
            if let menu {
                Section {
                    if let main = menu.choices.first(where: { $0.id.isEmpty }) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(main.model.isEmpty ? main.name : "\(main.name) · \(main.model)")
                                .foregroundStyle(Look.ink)
                            Text("Change \(model.mainName)'s model in Settings on your Mac.")
                                .font(.footnote)
                                .foregroundStyle(Look.ink2)
                        }
                    }
                } header: { Text(model.mainName) }

                if !bots.isEmpty {
                    Section {
                        ForEach(bots) { bot in
                            NavigationLink {
                                BotModelPickerView(model: model, bot: bot)
                            } label: {
                                LabeledContent(bot.name) {
                                    Text(menu.words(menu.pick(of: bot.id)) ?? "Default")
                                        .foregroundStyle(Look.ink2)
                                }
                            }
                        }
                    } header: { Text("Bots") } footer: {
                        Text("Switch any bot between models already set up on your Mac.")
                    }
                }

                Section {
                    ForEach(menu.choices) { choice in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(choice.name).foregroundStyle(Look.ink)
                                if !choice.model.isEmpty {
                                    Text(choice.model).font(.footnote).foregroundStyle(Look.ink2)
                                }
                            }
                            Spacer()
                            Text(choice.ready ? "Ready" : "Finish on Mac")
                                .font(.footnote)
                                .foregroundStyle(choice.ready ? Look.ok : Look.ink2)
                        }
                    }
                } header: { Text("Configured on your Mac") } footer: {
                    Text("Adding accounts, API keys, and subscription sign-ins stay on your Mac.")
                }
            } else if failed {
                Section {
                    Text("Could not load models from your Mac.")
                        .foregroundStyle(Look.ink2)
                    Button("Try again") { Task { await load() } }
                }
            } else {
                Section { ProgressView().frame(maxWidth: .infinity) }
            }
        }
        .navigationTitle("Models")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: model.chosen) { await load() }
    }

    private func load() async {
        failed = false
        menu = nil
        menu = await model.models()
        failed = menu == nil
    }
}

private struct BotModelPickerView: View {
    let model: PhoneModel
    let bot: Worker
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ScrollView {
            ModelPanel(model: model, agent: bot.id) { dismiss() }
                .padding()
        }
        .background(Look.window.ignoresSafeArea())
        .navigationTitle(bot.name)
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Read-only view of Mac token usage and spending.
struct MacUsageView: View {
    let model: PhoneModel

    private var usage: ComputerSettings.Usage? { model.computerSettings?.usage }

    var body: some View {
        List {
            if let usage, model.computerSettingsProblem == nil {
                Section {
                    LabeledContent("Today") {
                        Text("\(usage.todayTokens.formatted()) tokens").monospacedDigit()
                    }
                    LabeledContent("This month") {
                        Text("\(usage.monthTokens.formatted()) tokens").monospacedDigit()
                    }
                    LabeledContent("Pace") {
                        Text(usage.level).foregroundStyle(Look.ink2)
                    }
                    if usage.dailyLimit > 0 {
                        LabeledContent("Daily limit") {
                            Text("\(usage.dailyLimit.formatted()) tokens").monospacedDigit().foregroundStyle(Look.ink2)
                        }
                    }
                    if usage.monthlyLimit > 0 {
                        LabeledContent("Monthly limit") {
                            Text("\(usage.monthlyLimit.formatted()) tokens").monospacedDigit().foregroundStyle(Look.ink2)
                        }
                    }
                } header: { Text("Tokens") }

                Section {
                    LabeledContent("Today") {
                        Text(usage.spending.todayEstimate).monospacedDigit()
                    }
                    LabeledContent("This month") {
                        Text(usage.spending.monthEstimate).monospacedDigit()
                    }
                    if let changes = usage.spending.modelChanges {
                        ForEach(changes.indices, id: \.self) { ModelChangeNotice(changes[$0]) }
                    }
                    if let cap = usage.spending.dayLimit {
                        LabeledContent("Daily cap") {
                            Text(ComputerSettings.Usage.Spending.currency(cap)).monospacedDigit().foregroundStyle(Look.ink2)
                        }
                    }
                    if let cap = usage.spending.monthLimit {
                        LabeledContent("Monthly cap") {
                            Text(ComputerSettings.Usage.Spending.currency(cap)).monospacedDigit().foregroundStyle(Look.ink2)
                        }
                    }
                } header: { Text("Estimated spend") } footer: {
                    if (usage.spending.unpricedCalls ?? 0) > 0 {
                        Text("Estimates exclude calls with no known price.")
                    }
                    Text("Limits and pricing rules are edited on your Mac.")
                }

                if !usage.models.isEmpty {
                    Section("By model this month") {
                        ForEach(usage.models) { row in
                            LabeledContent(row.model) {
                                Text("\(row.tokens.formatted())").monospacedDigit().foregroundStyle(Look.ink2)
                            }
                        }
                    }
                }

                let activeDays = usage.days.filter { $0.tokens > 0 }
                if !activeDays.isEmpty {
                    Section("Recent days") {
                        ForEach(activeDays) { row in
                            LabeledContent(row.day) {
                                Text("\(row.tokens.formatted())").monospacedDigit().foregroundStyle(Look.ink2)
                            }
                        }
                    }
                }
            } else {
                SettingsLoad(model: model) {}
            }
        }
        .navigationTitle("Usage")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: model.chosen) { await model.loadComputerSettings() }
    }

}

/// Voice picker shortcut hosted inside Settings navigation.
struct MacVoiceSettingsView: View {
    let model: PhoneModel

    var body: some View {
        ScrollView {
            VoicePicker(model: model, agent: "heron")
                .padding()
        }
        .background(Look.window.ignoresSafeArea())
        .navigationTitle("Voice")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Look editor shortcut hosted inside Settings navigation.
struct MacLookSettingsView: View {
    let model: PhoneModel

    var body: some View {
        ScrollView {
            LookEditor(model: model, agent: "heron", tryOn: { _ in }, didSave: {})
                .padding()
        }
        .keepLookDescriptionVisible()
        .background(Look.window.ignoresSafeArea())
        .navigationTitle("Look")
        .navigationBarTitleDisplayMode(.inline)
    }
}
#endif
