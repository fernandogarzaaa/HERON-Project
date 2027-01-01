import HeronCore
import SwiftUI

struct LivePracticeEntry: View {
    let model: AppModel
    @State private var presented = false

    var body: some View {
        HStack {
            Spacer()
            Button { presented = true } label: {
                Label("Try live interruptions…", systemImage: "waveform")
            }
            .buttonStyle(HButtonStyle(.link))
            .help("Review a separate paid, audio-only rehearsal with an AI partner.")
        }
        .padding(.horizontal)
        .sheet(isPresented: $presented) { LivePracticeSheet(model: model) }
    }
}

private struct LivePracticeSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.heronTheme) private var theme
    @State private var trial: LiveRehearsal

    init(model: AppModel) {
        _trial = State(initialValue: LiveRehearsal(access: .mac(model), audio: SystemLivePracticeAudio()))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("Live interruptions").font(HeronFont.title2)
                Spacer()
                Text("BETA").font(HeronFont.subLabel).foregroundStyle(theme.ink2)
            }
            switch trial.phase {
            case .consent:
                instructions
                Divider()
                Text("This Mac sends your microphone audio and a fixed exercise to OpenAI’s GPT-Live 1.2. Use a private room and fictional details. The voice is AI-generated.")
                Text("No meeting, chat history, camera, screen or tools. Heron keeps usage totals only and requests no recording. OpenAI’s API data policies apply.")
                Text("Up to 30 seconds on your OpenAI API account at $0.05 per minute. The first 15 seconds count even if you stop early. Heron reserves $0.03 and keeps the reservation if final usage is missing.")
                Toggle("I agree to send audio and pay for this rehearsal.", isOn: $trial.consent)
                    .toggleStyle(.checkbox)
                HStack {
                    Button("Cancel") { dismiss() }.buttonStyle(HButtonStyle(.secondary))
                        .keyboardShortcut(.cancelAction)
                    Spacer()
                    Button("Start live rehearsal") { trial.begin() }
                        .buttonStyle(HButtonStyle(.primary)).disabled(!trial.consent)
                }
            case .permission, .connecting, .active:
                instructions
                if trial.phase == .active {
                    HStack {
                        Label("Microphone on", systemImage: "mic.fill").foregroundStyle(theme.danger)
                        Spacer()
                        Text("\(trial.secondsLeft) seconds left").monospacedDigit()
                    }
                    ProgressView(value: Double(trial.secondsLeft), total: Double(LivePracticeRequest.seconds))
                } else {
                    HStack {
                        ProgressView().controlSize(.small)
                        Text(trial.phase == .permission ? "Checking microphone permission…" : "Connecting to OpenAI…")
                    }
                }
                Button(trial.phase == .active ? "Mute and end" : "Cancel rehearsal") { trial.stop() }
                    .buttonStyle(HButtonStyle(.danger)).keyboardShortcut(.cancelAction)
            case .stopping:
                Label("Microphone off", systemImage: "mic.slash")
                Text("Checking final audio usage…")
            case .ended:
                Label(trial.message, systemImage: "mic.slash")
                Text(trial.receipt).font(HeronFont.sub).foregroundStyle(theme.ink2)
                if trial.interruptions > 0 {
                    Text(trial.interruptions == 1 ? "Playback stopped once for your voice." : "Playback stopped \(trial.interruptions) times for your voice.")
                    Text("Did your partner switch to Friday? Try the same correction in regular voice practice to compare.")
                }
                HStack {
                    Spacer()
                    Button("Done") { dismiss() }.buttonStyle(HButtonStyle(.primary)).keyboardShortcut(.cancelAction)
                }
            }
        }
        .padding(24)
        .frame(width: 490, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .background(theme.surface)
        .interactiveDismissDisabled(trial.phase != .consent && trial.phase != .ended)
        .onDisappear { trial.stop() }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active && trial.phase != .permission { trial.stop() }
        }
    }

    private var instructions: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Ask “What’s the workshop plan?”").font(HeronFont.title3)
            Text("As soon as you hear Tuesday, interrupt with “Actually, it’s Friday.” Listen for the corrected day.")
        }
    }
}
