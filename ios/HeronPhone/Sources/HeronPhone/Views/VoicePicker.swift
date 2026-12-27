#if os(iOS)
import SwiftUI

/// Plays a few words in a voice, one voice at a time.
@MainActor
@Observable
final class VoiceSample {
    /// The voice being fetched or heard.
    private(set) var now: Voice?
    private(set) var isLoading = false
    @ObservationIgnored private var sound: CallSound?
    @ObservationIgnored private let personal = PersonalVoice()
    @ObservationIgnored private var playing: Task<Void, Never>?

    func toggle(_ voice: Voice, _ model: PhoneModel) {
        let same = now == voice
        stop()
        guard !same else { return }
        guard !model.isPracticing else { return model.problem = "End practice first, then listen to a voice." }
        (now, isLoading) = (voice, true)
        // One for each sample, so that ending an old one never ends the next.
        let sound = CallSound()
        self.sound = sound
        let lost: @Sendable () -> Void = { [weak self] in Task { @MainActor in if self?.sound === sound { self?.stop() } } }
        playing = Task {
            defer { sound.close() }
            if voice.isPersonal {
                guard !Task.isCancelled else { return }
                guard !model.isPracticing else { return stop() }
                isLoading = false
                try? await sound.open(hear: nil, lost: lost)
                guard !Task.isCancelled else { return }
                guard !model.isPracticing else { return stop() }
                await personal.say(DemoVoices.sample, voice.id)
            } else {
                let data = await model.sample(voice)
                guard !Task.isCancelled else { return }
                guard !model.isPracticing else { return stop() }
                isLoading = false
                if let data {
                    do {
                        try await sound.open(hear: nil, lost: lost)
                        if !Task.isCancelled, !model.isPracticing { await sound.play(Spoken.samples(data)) }
                    } catch { model.problem = "The sound could not be played. Try again." }
                }
            }
            guard !Task.isCancelled else { return }
            now = nil
        }
    }

    func stop() {
        playing?.cancel()
        playing = nil
        personal.stop()
        sound?.close()
        sound = nil
        (now, isLoading) = (nil, false)
    }
}

/// The voice of one agent: listen first, then choose.
struct VoicePicker: View {
    private enum Sheet: String, Identifiable { case more, clone; var id: String { rawValue } }

    let model: PhoneModel
    let agent: String
    @State private var sample = VoiceSample()
    @State private var loading = true
    @State private var sheet: Sheet?
    @State private var deletes: Voice?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                Text("\(model.name(of: agent))'s voice").font(Look.panelTitle).accessibilityAddTraits(.isHeader)
                Text("Listen first, then tap the one you like.").foregroundStyle(Look.ink2)
            }
            .padding(.trailing, 48)
            if model.voices.isEmpty {
                if loading { ProgressView().frame(maxWidth: .infinity, minHeight: 80) } else {
                    Text("Your computer has no voices to choose from, so calls use this phone's own voice.").foregroundStyle(Look.ink2)
                }
            }
            LazyVStack(spacing: 8) { ForEach(model.personalVoices + model.voices) { row($0) } }
            if !model.isDemo { Button { sheet = .more } label: { Label("Download more voices", systemImage: "arrow.down.circle") }.buttonStyle(WideButton(quiet: true)) }
            Button { sheet = .clone } label: { Label("Clone a voice", systemImage: "person.wave.2") }.buttonStyle(WideButton(quiet: true))
        }
        .task {
            await model.loadVoices()
            loading = false
            // A download that was begun before goes on.
            await model.followDownload()
        }
        .onChange(of: sheet) { sample.stop() }
        .onChange(of: sheet != nil || sample.now != nil) { _, uses in model.voicePickerBusy = uses }
        .onDisappear {
            sample.stop()
            model.voicePickerBusy = false
        }
        .sheet(item: $sheet) { sheet in
            switch sheet {
            case .more: VoiceDownloads(model: model)
            case .clone: CloneVoice(model: model, agent: agent)
            }
        }
        .confirmationDialog("Delete this voice?", isPresented: Binding { deletes != nil } set: { if !$0 { deletes = nil } }, titleVisibility: .visible, presenting: deletes) { voice in
            Button("Delete \(voice.title)", role: .destructive) { Task { await model.deleteClone(voice.id) } }
        } message: { _ in Text("The recording is deleted from your computer. Whoever speaks with it gets another voice.") }
    }

    private func row(_ voice: Voice) -> some View {
        let own = model.voice(of: agent), on = own?.id == voice.id && own?.engine == voice.engine
        return HStack(spacing: 4) {
            if voice.isHere { listen(voice) } else { DownloadButton(model: model, want: .voice(voice.id), name: voice.title).frame(width: 48, height: 56) }
            Button { Task { if await model.speak(with: voice, agent: agent) { Buzz.tap() } } } label: {
                HStack {
                    VStack(alignment: .leading) {
                        Text(voice.title).fontWeight(.semibold)
                        Text(voice.isHere ? voice.more : "\(voice.more). Not downloaded.").font(.subheadline).foregroundStyle(Look.ink2)
                    }
                    Spacer(minLength: 0)
                    if on { Image(systemName: "checkmark").fontWeight(.semibold).foregroundStyle(Look.accent) }
                }
                .frame(minHeight: 56).contentShape(.rect)
            }
            .disabled(!voice.isHere)
            .accessibilityElement(children: .combine).accessibilityAddTraits(on ? .isSelected : [])
            if voice.isClone {
                Button { deletes = voice } label: { Image(systemName: "trash").foregroundStyle(Look.ink2).frame(width: 44, height: 56).contentShape(.rect) }
                    .accessibilityLabel("Delete \(voice.title)")
            }
        }
        .buttonStyle(.plain).padding(.trailing, 14)
        .background(Look.raised, in: .rect(cornerRadius: 16))
        .overlay { if on { RoundedRectangle(cornerRadius: 16).stroke(Look.accent, lineWidth: 2) } }
    }

    private func listen(_ voice: Voice) -> some View {
        let playing = sample.now == voice
        return Button { sample.toggle(voice, model) } label: {
            Group { if playing, sample.isLoading { ProgressView() } else { Image(systemName: playing ? "stop.fill" : "play.fill") } }
                .foregroundStyle(Look.accent).frame(width: 48, height: 56).contentShape(.rect)
        }
        .accessibilityLabel(playing ? "Stop" : "Listen to \(voice.title)")
    }
}
#endif
