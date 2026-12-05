import SwiftUI
import HeronCore

/// Settings › Voice, and the same pickers in the agent editor.
struct VoicePickers: View {
    @Binding var voice: AgentVoice
    @Environment(\.heronTheme) private var theme

    private var engine: VoiceEngine { VoiceEngine(rawValue: voice.engine) ?? .kokoro }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s3) {
            Picker("Engine", selection: Binding(get: { engine }, set: { selectEngine($0) })) {
                ForEach(VoiceEngine.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .accessibilityLabel("Voice engine")
            Picker("Voice", selection: Binding(get: { voice.voiceID }, set: { voice.voiceID = $0 })) {
                ForEach(VoiceCatalog.voices(for: engine), id: \.self) { id in
                    Text(id).tag(id)
                }
            }
            .accessibilityLabel("Voice")
            Text(engine == .kokoro
                 ? "Kokoro is the default. Heron starts on af_heart."
                 : "Pocket is optional. It is used only when you choose it for an agent.")
                .font(HeronFont.callout)
                .foregroundStyle(theme.ink2)
        }
    }

    private func selectEngine(_ next: VoiceEngine) {
        let voices = VoiceCatalog.voices(for: next)
        let id = voices.contains(voice.voiceID) ? voice.voiceID : (next == .kokoro ? AgentVoice.defaultVoiceID : "alba")
        voice = AgentVoice(engine: next.rawValue, voiceID: id)
    }
}

struct VoiceTab: View {
    @Bindable var model: AppModel
    @Environment(\.heronTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s4) {
            Text("Talk uses the microphone on this Mac. Audio stays in memory and is not saved. A spoken yes does not approve anything: approvals stay on screen until you click them.")
                .foregroundStyle(theme.ink2)
                .fixedSize(horizontal: false, vertical: true)
            VoicePickers(voice: Binding(get: { model.preferences.agentVoice }, set: { model.preferences.agentVoice = $0 }))
            Text("This is Heron's voice. A named agent's voice is chosen on the Agents screen. The Talk button and \(TalkHotKey.label) start and end listening.")
                .font(HeronFont.callout)
                .foregroundStyle(theme.ink3)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
