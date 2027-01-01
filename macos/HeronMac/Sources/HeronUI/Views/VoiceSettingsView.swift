import SwiftUI
import HeronCore

/// What the voice picker offers: the engines that can speak on this Mac now, and their voices. Until the core has
/// answered (or when it can't), the built-in catalog stands in.
struct VoiceOptions: Equatable {
    var listing: VoiceListing?

    /// The engines to pick from, in the picker's order. An engine that can't speak here is not offered.
    var engines: [VoiceEngine] {
        guard let listing else { return VoiceEngine.allCases }
        let available = listing.availableEngines
        return VoiceEngine.allCases.filter { engine in
            available.contains(engine.rawValue) && (engine == .system || listing.voices(for: engine.rawValue).contains { $0.id != "owner" && $0.installed })
        }
    }

    /// The voices of an available engine. The owner's own cloned voice is not offered: nothing records one yet.
    func voices(for engine: VoiceEngine) -> [VoiceChoice] {
        guard engines.contains(engine) else { return [] }
        if let listing {
            let choices = listing.voices(for: engine.rawValue).filter { $0.id != "owner" && $0.installed }
            if !choices.isEmpty || engine != .system { return choices }
        }
        return VoiceCatalog.voices(for: engine).map { VoiceChoice(engine: engine.rawValue, id: $0, name: $0) }
    }

    /// An engine's voices with one heading for each accent. Voices without an accent in their id come under no heading.
    func groups(for engine: VoiceEngine) -> [VoiceGroup] {
        var groups: [VoiceGroup] = []
        for choice in voices(for: engine) {
            let title = engine == .kokoro ? VoiceGroup.accent(of: choice.id) : ""
            if let index = groups.firstIndex(where: { $0.title == title }) {
                groups[index].voices.append(choice)
            } else {
                groups.append(VoiceGroup(title: title, voices: [choice]))
            }
        }
        return groups
    }

    /// The saved voice when it can't speak here though its engine can: its file is not on this Mac. The picker still shows it,
    /// so the owner sees what is chosen, but doesn't offer it.
    func missing(_ voice: AgentVoice) -> VoiceChoice? {
        guard let listing, let engine = VoiceEngine(rawValue: voice.engine), engines.contains(engine),
              !voices(for: engine).contains(where: { $0.id == voice.voiceID }) else { return nil }
        return listing.voices(for: voice.engine).first { $0.id == voice.voiceID }
            ?? VoiceChoice(engine: voice.engine, id: voice.voiceID, name: voice.voiceID, installed: false)
    }

    /// The saved Kokoro voice when Kokoro has no files here at all, so that they can be downloaded.
    func withoutFiles(_ voice: AgentVoice) -> VoiceChoice? {
        guard isUnavailable(voice), voice.engine == AgentVoice.kokoro else { return nil }
        return listing?.voices(for: voice.engine).first { $0.id == voice.voiceID }
    }

    /// Why this voice's engine can't speak, in the core's words. Nil when it can, or the core didn't say.
    func reason(for voice: AgentVoice) -> String? { listing?.reason(for: voice.engine) }

    /// True when the voice's own engine is one the picker doesn't offer.
    func isUnavailable(_ voice: AgentVoice) -> Bool {
        guard listing != nil else { return false }
        return !engines.contains { $0.rawValue == voice.engine }
    }
}

/// Voices that speak with one accent.
struct VoiceGroup: Equatable, Identifiable {
    var title: String
    var voices: [VoiceChoice]
    var id: String { title }

    /// The accent a Kokoro id starts with: `bf_emma` is British.
    static func accent(of id: String) -> String {
        switch id.first {
        case "a": "American"
        case "b": "British"
        case "e": "Spanish"
        case "f": "French"
        case "h": "Hindi"
        case "i": "Italian"
        case "j": "Japanese"
        case "p": "Portuguese"
        case "z": "Chinese"
        default: ""
        }
    }
}

/// Settings › Voice, and the same pickers in the agent editor.
struct VoicePickers: View {
    @Binding var voice: AgentVoice
    var options: VoiceOptions
    /// Speaks "Hi, I'm <name>." in the chosen voice, saved or not. Nil leaves the preview button out.
    var onPreview: ((AgentVoice) -> Void)?
    var isSpeaking = false
    /// Where a saved voice that is not on this Mac can be downloaded from.
    var packs: VoicePackStore?
    @Environment(\.heronTheme) private var theme

    private var engine: VoiceEngine { VoiceEngine(rawValue: voice.engine) ?? .kokoro }

    private var engineNote: String {
        switch engine {
        case .system: "The Mac's own voice."
        case .kokoro: "Made on this Mac. Voices from other languages read English with their accent."
        case .pocket: "Pocket is optional. It is used only when you choose it."
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s3) {
            Picker("Engine", selection: Binding(get: { engine }, set: { selectEngine($0) })) {
                ForEach(options.engines, id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .accessibilityLabel("Voice engine")
            HStack(spacing: Spacing.s2) {
                Picker("Voice", selection: Binding(get: { voice.voiceID }, set: { voice.voiceID = $0 })) {
                    if let missing = options.missing(voice) {
                        Text("\(missing.name), not on this Mac").tag(missing.id).selectionDisabled()
                    }
                    ForEach(options.groups(for: engine)) { group in
                        Section(group.title) {
                            ForEach(group.voices, id: \.id) { choice in
                                Text(choice.name).tag(choice.id)
                            }
                        }
                    }
                }
                .accessibilityLabel("Voice")
                if let onPreview {
                    Button { onPreview(voice) } label: {
                        Label(isSpeaking ? "Speaking" : "Preview", systemImage: "play.fill")
                    }
                    .buttonStyle(HButtonStyle(.secondary))
                    .help("Hear \"Hi, I'm …\" in this voice")
                    .accessibilityLabel("Preview voice")
                }
            }
            Text(engineNote)
                .font(HeronFont.callout)
                .foregroundStyle(theme.ink2)
            if let missing = options.missing(voice) ?? (packs?.listing?.available == true ? options.withoutFiles(voice) : nil) {
                MissingVoiceNote(missing: missing, packs: packs)
            } else if options.isUnavailable(voice) {
                Text("Using the Mac's voice: \(options.reason(for: voice) ?? "this voice can't speak on this Mac").")
                    .font(HeronFont.callout)
                    .foregroundStyle(theme.ink2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        // Until the core has said which voices are here, nothing can be picked.
        .disabled(options.listing == nil)
    }

    private func selectEngine(_ next: VoiceEngine) {
        let voices = options.voices(for: next).map(\.id)
        let id = voices.contains(voice.voiceID) ? voice.voiceID : (voices.first ?? AgentVoice.defaultVoiceID)
        voice = AgentVoice(engine: next.rawValue, voiceID: id)
    }
}

struct VoiceTab: View {
    @Bindable var model: AppModel
    @Environment(\.heronTheme) private var theme

    private var store: SettingsStore { model.settings }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s4) {
            Text("Talk uses the microphone on this Mac. Audio stays in memory and is not saved. A spoken yes does not approve anything: approvals stay on screen until you click them.")
                .foregroundStyle(theme.ink2)
                .fixedSize(horizontal: false, vertical: true)
            VoicePickers(voice: Binding(get: { store.voice }, set: { next in Task { await store.setVoice(next) } }),
                         options: VoiceOptions(listing: store.voiceListing),
                         onPreview: { voice in Task { await model.audio.preview(agentName: model.agentName, voice: voice) } },
                         isSpeaking: model.audio.isSpeaking,
                         packs: store.voicePacks)
            if let line = model.audio.voiceLine {
                Text(line)
                    .font(HeronFont.callout)
                    .foregroundStyle(theme.ink2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text("This is \(model.agentName)'s voice. A named agent's voice is chosen on the Agents screen. The Talk button and \(TalkHotKey.label) start and end listening. Pressing either also stops speech.")
                .font(HeronFont.callout)
                .foregroundStyle(theme.ink3)
                .fixedSize(horizontal: false, vertical: true)
            VoicePackList(store: store.voicePacks)
            Toggle("Read replies aloud", isOn: Binding(get: { store.readRepliesAloud }, set: { on in Task { await store.setReadRepliesAloud(on) } }))
            Text("Agents always answer you aloud when you speak. Turn this on to hear replies in the open conversation too.")
                .font(HeronFont.callout)
                .foregroundStyle(theme.ink3)
                .fixedSize(horizontal: false, vertical: true)
            IncomingCallSettings(store: model.incoming, agentName: model.agentName)
            pronunciation
            if let error = store.voiceError {
                Text(error).font(HeronFont.callout).foregroundStyle(theme.danger).fixedSize(horizontal: false, vertical: true)
            }
        }
        .task { await store.loadVoice() }
    }

    /// espeak-ng makes Kokoro say words better. It is not bundled (its licence is GPL-3.0): the owner installs it and
    /// confirms where it is.
    private var pronunciation: some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            Text("Pronunciation (espeak-ng)").font(HeronFont.subLabel).foregroundStyle(theme.ink3)
            if store.espeakPath.isEmpty {
                Text("Optional. Heron knows how English words sound. espeak-ng helps with names and unusual words. Heron checks only the usual install places, never your PATH, and asks before using what it finds.")
                    .font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
            } else {
                Text("Using espeak-ng at \(store.espeakPath).").font(HeronFont.callout).foregroundStyle(theme.ink2)
            }
            HStack(spacing: Spacing.s2) {
                Button("Find espeak-ng") { store.findEspeak() }.buttonStyle(HButtonStyle(.secondary))
                if let found = store.espeakCandidate {
                    Button("Use \(found)") { Task { await store.useEspeak(found) } }.buttonStyle(HButtonStyle(.primary))
                }
                if !store.espeakPath.isEmpty {
                    Button("Stop using it") { Task { await store.useEspeak("") } }.buttonStyle(HButtonStyle(.secondary))
                }
            }
            if let note = store.espeakNote {
                Text(note).font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
