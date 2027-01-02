#if os(iOS)
import SwiftUI

/// Plays a few words in a voice, one voice at a time.
@MainActor
@Observable
final class VoiceSample {
    /// The voice being fetched or heard.
    private static let previews = DispatchQueue(label: "app.heron.voice.previews")
    private(set) var now: Voice?
    private(set) var isLoading = false
    @ObservationIgnored private var sound: CallSound?
    @ObservationIgnored private let personal = PersonalVoice()
    @ObservationIgnored private var playing: Task<Void, Never>?

    func toggle(_ voice: Voice, _ model: PhoneModel) {
        let same = now == voice
        stop()
        guard !same else { return }
        guard model.canUseVoiceAudio else { return model.problem = "Finish the call or practice session first, then listen to a voice." }
        (now, isLoading) = (voice, true)
        // One for each sample, so that ending an old one never ends the next.
        let sound = CallSound(queue: Self.previews)
        self.sound = sound
        let lost: @Sendable () -> Void = { [weak self] in Task { @MainActor in if self?.sound === sound { self?.stop() } } }
        let selection = model.linkSelection
        playing = Task {
            defer {
                sound.close()
                if self.sound === sound {
                    self.sound = nil
                    (now, isLoading) = (nil, false)
                    playing = nil
                }
            }
            guard !Task.isCancelled, selection == model.linkSelection else { return }
            if voice.isPersonal {
                guard !Task.isCancelled else { return }
                guard model.canUseVoiceAudio else { return stop() }
                isLoading = false
                do {
                    try await Self.playPersonal {
                        try await sound.open(onlyIfFree: true, hear: nil, lost: lost)
                    } say: {
                        guard model.canUseVoiceAudio, selection == model.linkSelection else { return }
                        await personal.say(DemoVoices.sample, voice.id)
                    }
                } catch {
                    guard !Task.isCancelled, selection == model.linkSelection else { return }
                    model.problem = "The sound could not be played. Try again."
                }
            } else {
                let data = await model.sample(voice)
                guard !Task.isCancelled, selection == model.linkSelection else { return }
                guard model.canUseVoiceAudio else { return stop() }
                isLoading = false
                if let data {
                    do {
                        try await sound.open(onlyIfFree: true, hear: nil, lost: lost)
                        if !Task.isCancelled, model.canUseVoiceAudio, selection == model.linkSelection { await sound.play(Spoken.samples(data)) }
                    } catch {
                        guard !Task.isCancelled, selection == model.linkSelection else { return }
                        model.problem = "The sound could not be played. Try again."
                    }
                }
            }
        }
    }

    static func playPersonal(open: @MainActor () async throws -> Void, say: @MainActor () async -> Void) async throws {
        try await open()
        try Task.checkCancellation()
        await say()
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
    @State private var deletes: (voice: Voice, selection: UUID)?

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
        .task(id: model.linkSelection) {
            loading = true
            await model.loadVoices()
            guard !Task.isCancelled else { return }
            loading = false
            // A download that was begun before goes on.
            await model.followDownload()
        }
        .onChange(of: sheet) { sample.stop() }
        .onChange(of: model.linkSelection) { sample.stop(); deletes = nil; sheet = nil }
        .onChange(of: sheet != nil || sample.now != nil) { _, uses in model.voicePickerBusy = uses }
        .onDisappear {
            sample.stop()
            model.voicePickerBusy = false
        }
        .sheet(item: $sheet) { sheet in
            switch sheet {
            case .more: VoiceDownloads(model: model, agent: agent)
            case .clone: CloneVoice(model: model, agent: agent)
            }
        }
        .confirmationDialog("Delete this voice?", isPresented: Binding { deletes != nil } set: { if !$0 { deletes = nil } }, titleVisibility: .visible, presenting: deletes) { pending in
            Button("Delete \(pending.voice.title)", role: .destructive) {
                model.voiceAction(for: pending.selection) { await model.deleteClone(pending.voice.id) }
            }
        } message: { _ in Text("The recording is deleted from your computer. Whoever speaks with it gets another voice.") }
    }

    private func row(_ voice: Voice) -> some View {
        let selection = model.linkSelection
        let own = model.voice(of: agent), on = own?.id == voice.id && own?.engine == voice.engine
        return HStack(spacing: 4) {
            if voice.isHere { listen(voice) } else { DownloadButton(model: model, want: .voice(voice.id), name: voice.title).frame(width: 48, height: 56) }
            Button {
                model.voiceAction(for: selection) {
                    if await model.speak(with: voice, agent: agent) { Buzz.tap() }
                }
            } label: {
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
                Button { deletes = (voice, selection) } label: { Image(systemName: "trash").foregroundStyle(Look.ink2).frame(width: 44, height: 56).fixedPlace().contentShape(.rect) }
                    .accessibilityLabel("Delete \(voice.title)")
            }
        }
        .buttonStyle(.plain).padding(.trailing, 14)
        .background(Look.raised, in: .rect(cornerRadius: 16))
        .overlay { if on { RoundedRectangle(cornerRadius: 16).stroke(Look.accent, lineWidth: 2) } }
    }

    private func listen(_ voice: Voice) -> some View {
        let playing = sample.now == voice
        let selection = model.linkSelection
        return Button {
            if selection == model.linkSelection { sample.toggle(voice, model) }
        } label: {
            Group { if playing, sample.isLoading { ProgressView() } else { Image(systemName: playing ? "stop.fill" : "play.fill") } }
                .foregroundStyle(Look.accent).frame(width: 48, height: 56).contentShape(.rect)
        }
        .accessibilityLabel(playing ? "Stop" : "Listen to \(voice.title)")
    }
}
#endif
