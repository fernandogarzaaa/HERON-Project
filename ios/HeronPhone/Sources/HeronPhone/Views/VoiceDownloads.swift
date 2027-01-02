#if os(iOS)
import SwiftUI

/// Everything there is to speak with: what the computer can download, and the voice an owner can make on this phone.
/// Nothing is downloaded before a tap.
struct VoiceDownloads: View {
    let model: PhoneModel
    let agent: String
    @State private var access: PersonalVoice.Access?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase

    var body: some View {
        NavigationStack {
            List {
                if let packs = model.packs {
                    if packs.available {
                        Section {
                            ForEach(packs.packs) { row($0) }
                        } header: { Text("Kokoro voices") } footer: {
                            Text("Voices from other languages read English with their accent. They are kept on your computer and speak without the internet. A voice that a bot uses is not removed.")
                        }
                    }
                    Section {
                        ForEach(packs.engines) { EngineCard(model: model, engine: $0).buttonStyle(.borderless) }
                    } header: { Text("To clone a voice") }
                }
                Section { personal } header: { Text("Apple's Personal Voice") }
            }
            .navigationTitle("More voices").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .modifier(Around(model: model))
        .task { await model.followDownload() }
        .onChange(of: phase, initial: true) {
            // It may have been made in the Settings app meanwhile.
            if phase == .active, access == .allowed { model.personalVoices = PersonalVoice.all }
        }
    }

    private func row(_ pack: VoicePacks.Pack) -> some View {
        let selection = model.linkSelection
        let here = pack.voices - pack.missing
        return HStack {
            VStack(alignment: .leading) {
                Text(pack.title)
                Text(pack.missing == 0 ? "\(pack.voices) voices, all here" : "\(here) of \(pack.voices) here, \(pack.bytes.formatted(.byteCount(style: .file))) to download").font(.footnote).foregroundStyle(Look.ink2)
            }
            Spacer()
            if pack.missing > 0 { DownloadButton(model: model, want: .pack(pack.id), name: pack.title) }
        }
        .swipeActions { if pack.removable > 0 { Button("Remove", role: .destructive) { model.voiceAction(for: selection) { await model.remove(.pack(pack.id)) } } } }
    }

    @ViewBuilder
    private var personal: some View {
        Text("Your own voice, made by your iPhone. \(model.name(of: agent)) can speak with it on this phone, for you alone. The character's mouth stays still, because no app can hear a Personal Voice.")
        switch access {
        case nil: Button("Use my Personal Voice") { Task { await ask() } }
        case .unsupported: Text("This phone can't make a Personal Voice.").foregroundStyle(Look.ink2)
        case .refused:
            Text("Heron may not use it. In the Settings app, open Accessibility, then Personal Voice, and turn on Allow Apps to Request to Use. Then allow Heron in the same place.").foregroundStyle(Look.ink2)
        case .allowed:
            if model.personalVoices.isEmpty {
                Text("You have none yet. In the Settings app, open Accessibility, then Personal Voice, and choose Create a Personal Voice. When it is ready, it is in the list of voices here.").foregroundStyle(Look.ink2)
            } else { Text("Ready: \(model.personalVoices.map(\.title).formatted(.list(type: .and))). Choose it in the list of voices.") }
        }
    }

    private func ask() async {
        access = await PersonalVoice.access()
        if access == .allowed { model.personalVoices = PersonalVoice.all }
    }
}

/// What an engine is and needs, before it is downloaded.
struct EngineCard: View {
    let model: PhoneModel
    let engine: VoicePacks.Engine

    var body: some View {
        let selection = model.linkSelection
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(engine.title).fontWeight(.semibold)
                Spacer()
                if engine.installed { Button("Remove", role: .destructive) { model.voiceAction(for: selection) { await model.remove(.engine(engine.id)) } }.font(.subheadline) } else if engine.available {
                    DownloadButton(model: model, want: .engine(engine.id), name: engine.title)
                }
            }
            Text(engine.about)
            Text("\(engine.languages). \(engine.bytes.formatted(.byteCount(style: .file))) to download. Uses about \(engine.memory.formatted(.byteCount(style: .memory))) of memory while it speaks.").font(.footnote).foregroundStyle(Look.ink2)
            if let warning = engine.warning, engine.available { Label(warning, systemImage: "exclamationmark.triangle").font(.footnote) }
            if !engine.available { Text("Your computer can't use it. It needs a Mac with Apple silicon.").font(.footnote).foregroundStyle(Look.ink2) }
            if let job = model.packs?.job, job.want == .engine(engine.id), job.state == "failed", let why = job.error { Text(why).font(.footnote).foregroundStyle(Look.danger) }
        }
    }
}

/// Starts a download on the computer, and is its progress. A second tap stops it.
struct DownloadButton: View {
    let model: PhoneModel
    let want: VoicePacks.Want
    let name: String
    /// The stop mark inside its progress ring, 9 points at the standard text size. It grows with the ring.
    @ScaledMetric(relativeTo: .title3) private var stopSize: CGFloat = 9
    @ScaledMetric(relativeTo: .title3) private var ringSize: CGFloat = 24

    var body: some View {
        let selection = model.linkSelection
        let job = model.packs?.job, runs = job?.isRunning == true, mine = runs && job?.want == want
        Button {
            Buzz.tap()
            model.voiceAction(for: selection) {
                if mine { await model.cancelDownload() } else { await model.download(want) }
            }
        } label: {
            Group {
                if mine, let job {
                    ZStack {
                        Circle().stroke(Look.hairline, lineWidth: 3)
                        Circle().trim(from: 0, to: job.part).stroke(Look.accent, style: .init(lineWidth: 3, lineCap: .round)).rotationEffect(.degrees(-90))
                        Image(systemName: "stop.fill").font(.system(size: stopSize))
                    }
                    .frame(width: ringSize, height: ringSize)
                } else { Image(systemName: "arrow.down.circle").font(.title3) }
            }
            .foregroundStyle(Look.accent).frame(minWidth: 44, minHeight: 44).contentShape(.rect)
        }
        .disabled(runs && !mine)
        .accessibilityLabel(mine ? "Stop downloading \(name)" : "Download \(name)")
    }
}
#endif
