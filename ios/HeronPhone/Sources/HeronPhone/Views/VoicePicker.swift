#if os(iOS)
import SwiftUI

/// Plays a few words in a voice, one voice at a time.
@MainActor
@Observable
final class VoiceSample {
    /// The voice being fetched or heard.
    private(set) var now: Voice?
    private(set) var isLoading = false
    @ObservationIgnored private let sound = CallSound()
    @ObservationIgnored private var playing: Task<Void, Never>?

    func toggle(_ voice: Voice, _ model: PhoneModel) {
        let same = now == voice
        stop()
        guard !same else { return }
        (now, isLoading) = (voice, true)
        playing = Task { [sound] in
            let data = await model.sample(voice)
            guard !Task.isCancelled else { return }
            isLoading = false
            if let data {
                do {
                    try await sound.open(hear: nil) { }
                    if !Task.isCancelled { await sound.play(Spoken.samples(data)) }
                } catch { model.problem = "The sound could not be played. Try again." }
            }
            guard !Task.isCancelled else { return }
            sound.close()
            now = nil
        }
    }

    func stop() {
        playing?.cancel()
        playing = nil
        if now != nil { sound.close() }
        (now, isLoading) = (nil, false)
    }
}

/// The voice of one agent: listen first, then choose.
struct VoicePicker: View {
    let model: PhoneModel
    let agent: String
    @State private var sample = VoiceSample()
    @State private var loading = true
    @State private var clones = false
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
            LazyVStack(spacing: 8) { ForEach(model.voices) { row($0) } }
            if !model.voices.isEmpty, !model.isDemo {
                Text("More voices can be added in Heron on your computer: Settings, then Voice.").font(.footnote).foregroundStyle(Look.ink2)
            }
            Button { sample.stop(); clones = true } label: { Label("Clone a voice", systemImage: "person.wave.2") }.buttonStyle(WideButton(quiet: true))
        }
        .task {
            await model.loadVoices()
            loading = false
        }
        .onDisappear { sample.stop() }
        .sheet(isPresented: $clones) { CloneVoice(model: model, agent: agent) }
        .confirmationDialog("Delete this voice?", isPresented: Binding { deletes != nil } set: { if !$0 { deletes = nil } }, titleVisibility: .visible, presenting: deletes) { voice in
            Button("Delete \(voice.title)", role: .destructive) { Task { await model.deleteClone(voice.id) } }
        } message: { _ in Text("The recording is deleted from your computer. Whoever speaks with it gets another voice.") }
    }

    private func row(_ voice: Voice) -> some View {
        let on = model.chosenVoices[agent]?.id == voice.id && model.chosenVoices[agent]?.engine == voice.engine, playing = sample.now == voice
        return HStack(spacing: 4) {
            Button { sample.toggle(voice, model) } label: {
                Group { if playing, sample.isLoading { ProgressView() } else { Image(systemName: playing ? "stop.fill" : "play.fill") } }
                    .foregroundStyle(Look.accent).frame(width: 48, height: 56).contentShape(.rect)
            }
            .accessibilityLabel(playing ? "Stop" : "Listen to \(voice.title)")
            Button { Task { if await model.speak(with: voice, agent: agent) { Buzz.tap() } } } label: {
                HStack {
                    VStack(alignment: .leading) {
                        Text(voice.title).fontWeight(.semibold)
                        Text(voice.more).font(.subheadline).foregroundStyle(Look.ink2)
                    }
                    Spacer(minLength: 0)
                    if on { Image(systemName: "checkmark").fontWeight(.semibold).foregroundStyle(Look.accent) }
                }
                .frame(minHeight: 56).contentShape(.rect)
            }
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
}
#endif
