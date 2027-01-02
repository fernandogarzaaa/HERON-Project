import SwiftUI
import HeronCore
import HeronText

/// The parts of a profile, each a row that shows what it holds now and opens to change it.
struct AgentProfileRows: View {
    enum Part: Hashable { case character, instructions, ceiling, look, work }

    @Bindable var model: AppModel
    let agent: NamedAgent
    @State private var open: Set<Part> = []
    @State private var workNote: String?
    @Environment(\.heronTheme) private var theme
    @Environment(\.openSettings) private var openSettings

    private var store: AgentsStore { model.agents }
    private var desktop: PermissionMode { model.state?.mode ?? .ask }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            row(.character, "Name and character", characterValue) { character }
            if !agent.isDefault {
                row(.instructions, "How it works", agent.instructions.isEmpty ? "No instructions yet" : agent.instructions) { instructions }
                row(.ceiling, "What it may do", AgentDeskStore.mayWords(agent.modeCeiling.clamped(to: desktop))) { ceiling }
            }
            row(.look, "Look and voice", lookValue) { look }
            row(.work, "Leading and checking", workValue) { work }
        }
    }

    private func row<Content: View>(_ part: Part, _ title: String, _ value: String, @ViewBuilder content: () -> Content) -> some View {
        let isOpen = open.contains(part)
        let inner = content()
        return VStack(alignment: .leading, spacing: Spacing.s2) {
            Button {
                if isOpen { open.remove(part) } else { open.insert(part) }
            } label: {
                HStack(spacing: Spacing.s3) {
                    Text(title).font(HeronFont.body.weight(.semibold)).foregroundStyle(theme.ink).frame(width: HeronText.room(160), alignment: .leading)
                    Text(value).font(HeronFont.callout).foregroundStyle(theme.ink2).lineLimit(1)
                    Spacer(minLength: 0)
                    Image(systemName: isOpen ? "chevron.down" : "chevron.right").font(HeronFont.sub).foregroundStyle(theme.ink3)
                }
                .padding(.vertical, 10)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(title), \(value)")
            .accessibilityValue(isOpen ? "Open" : "Closed")
            if isOpen {
                inner.padding(.bottom, Spacing.s3)
            }
            RowDivider()
        }
    }

    // MARK: Values

    private var characterValue: String {
        if agent.isDefault { return "You change this in Settings" }
        return agent.identity.personality.isEmpty ? "Not described yet" : agent.identity.personality
    }

    private var lookValue: String {
        let saved = model.looks.look(of: agent.id)
        let voice = agent.isDefault ? model.settings.voice : agent.voice
        let name = VoiceOptions(listing: model.settings.voiceListing).voices(for: VoiceEngine(rawValue: voice.engine) ?? .kokoro)
            .first { $0.id == voice.voiceID && $0.name != $0.id }?.name
        let look = saved.map { "Drawn as a \($0.body)" } ?? "Its own look"
        return name.map { "\(look), voice \($0)" } ?? look
    }

    private var workValue: String {
        guard store.work.target == .agent(agent.id), let settings = store.work.settings else {
            return store.work.error == nil ? "Reading…" : "Could not be read"
        }
        let lead = settings.harnesses.first { $0.id == settings.harness }?.name ?? settings.harnesses.first?.name ?? model.agentName
        let check = settings.check.map { "Done when \($0.command) passes" } ?? "No check"
        return "Led by \(lead). \(check)"
    }

    // MARK: Name and character

    @ViewBuilder private var character: some View {
        let calls = agent.callNames.filter { $0.caseInsensitiveCompare(agent.name) != .orderedSame }
        if !calls.isEmpty { note("Also answers to \(calls.joined(separator: ", ")).") }
        if agent.isDefault {
            note("The name and personality are changed in Settings.")
            Button("Change in Settings") { openPersona() }.buttonStyle(HButtonStyle(.secondary))
        } else {
            characterFields
        }
    }

    private var characterFields: some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            if !store.starters.isEmpty {
                Menu(words: "Copy profile text from") {
                    ForEach(store.starters) { starter in
                        Button(starter.title) {
                            store.start(from: starter)
                            store.draftCeiling = store.draftCeiling.clamped(to: desktop)
                        }
                    }
                }
                .fixedSize()
            }
            if store.editorStarter != nil { note("Not saved yet. Saving also replaces how it works.") }
            label("Name")
            TextField("Name", text: Bindable(store).draftName).textFieldStyle(.roundedBorder).accessibilityLabel("Name")
            label("Who it is")
            TextField("Such as Careful code reviewer", text: Bindable(store).draftTitle)
                .textFieldStyle(.roundedBorder).accessibilityLabel("Who it is")
            label("Character")
            TextField("Such as Sceptical but kind", text: Bindable(store).draftPersonality, axis: .vertical)
                .lineLimit(2...4).textFieldStyle(.roundedBorder).accessibilityLabel("Character")
            label("Good at")
            TextField("Such as code review, security", text: Bindable(store).draftExpertise)
                .textFieldStyle(.roundedBorder).accessibilityLabel("Good at, with commas between")
            save(.character, "Save name and character")
        }
    }

    // MARK: How it works, what it may do

    private var instructions: some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            TextEditor(text: Bindable(store).draftInstructions)
                .font(HeronFont.body)
                .frame(minHeight: 100, maxHeight: 180)
                .padding(6)
                .background(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).fill(theme.raised))
                .accessibilityLabel("How it works")
            save(.instructions, "Save how it works")
        }
    }

    @ViewBuilder private var ceiling: some View {
        if agent.borrowed {
            note("This one is from someone else, so its limits stay as they are.")
        } else {
            HPicker("What it may do", selection: Bindable(store).draftCeiling) {
                ForEach(desktop.ceilingChoices, id: \.self) { Text(AgentDeskStore.mayWords($0)).tag($0) }
            }
            .pickerStyle(.radioGroup)
            .labelsHidden()
            .accessibilityLabel("What it may do")
            note("It can never do more than this Mac is set to (\(desktop.title)).")
            save(.ceiling, "Save what it may do")
        }
    }

    // MARK: Look and voice

    private var look: some View {
        VStack(alignment: .leading, spacing: Spacing.s3) {
            LookEditor(store: model.looks, agent: agent.id, name: agent.name,
                       fallback: model.looks.look(of: agent.id) ?? model.looks.shown.heron) { await model.office.load() }
            if agent.isDefault { heronVoice } else { agentVoice }
        }
    }

    private var heronVoice: some View {
        VoicePickers(voice: Binding(get: { model.settings.voice }, set: { next in Task { await model.settings.setVoice(next) } }),
                     options: VoiceOptions(listing: model.settings.voiceListing),
                     onPreview: { voice in Task { await model.audio.preview(agentName: agent.name, voice: voice) } },
                     isSpeaking: model.audio.isSpeaking,
                     packs: model.settings.voicePacks)
    }

    private var agentVoice: some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            VoicePickers(voice: Bindable(store).draftVoice,
                         options: VoiceOptions(listing: model.settings.voiceListing),
                         onPreview: { voice in Task { await model.audio.preview(agentName: agent.name, agent: agent.id, voice: voice) } },
                         isSpeaking: model.audio.isSpeaking,
                         packs: model.settings.voicePacks)
            save(.voice, "Save voice")
        }
    }

    // MARK: Leading and checking

    private var work: some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            WorkFields(store: store.work)
            HStack(spacing: Spacing.s2) {
                Button("Save leading and checking") { saveWork() }
                    .buttonStyle(HButtonStyle(.secondary))
                    .disabled(store.work.settings == nil)
                if let workNote { note(workNote) }
            }
        }
    }

    // MARK: Pieces

    private func save(_ part: AgentsStore.ProfilePart, _ title: String) -> some View {
        HStack(spacing: Spacing.s2) {
            Button(title) { Task { await savePart(part) } }
                .buttonStyle(HButtonStyle(.secondary))
                .disabled(store.isSaving)
            if let text = store.partNotes[part] {
                Text(text).font(HeronFont.callout).foregroundStyle(text == "Saved" ? theme.ok : theme.danger)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func savePart(_ part: AgentsStore.ProfilePart) async {
        await store.savePart(part, desktop: desktop)
        // A rename shows wherever the look is named.
        if part == .character { await model.looks.load() }
    }

    private func saveWork() {
        Task {
            workNote = nil
            if await store.work.save() { workNote = "Saved" }
        }
    }

    private func openPersona() {
        model.desk.sheet = nil
        model.openSettings(.heron)
        openSettings()
    }

    private func label(_ text: String) -> some View {
        Text(text).font(HeronFont.subLabel).foregroundStyle(theme.ink3)
    }

    private func note(_ text: String) -> some View {
        Text(text).font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
    }
}
