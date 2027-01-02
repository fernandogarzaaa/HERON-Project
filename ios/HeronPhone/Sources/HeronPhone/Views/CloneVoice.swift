#if os(iOS)
import SwiftUI

/// Copy the voice of a person who is here and says yes. They read three texts aloud, and the first is their yes.
struct CloneVoice: View {
    private enum Step: Equatable { case about, reading(Reading, Int), made(Voice) }

    let model: PhoneModel
    let agent: String
    @State private var step = Step.about
    @State private var mine = true
    @State private var name = ""
    @State private var recorder = VoiceRecorder()
    @State private var sample = VoiceSample()
    @State private var records = false
    /// The computer is asked something, or listens to a recording.
    @State private var waits = false
    /// Why a text has to be read again.
    @State private var again: String?
    @State private var isGone = false
    @State private var openedFor: UUID?
    @State private var session: UUID?
    private var isCurrent: Bool { !isGone && openedFor == model.linkSelection }
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) { content }
                    .frame(maxWidth: .infinity, alignment: .leading).padding(20)
            }
            .background(Look.window)
            .navigationTitle("Clone a voice").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { leave(); dismiss() } } }
        }
        .foregroundStyle(Look.ink)
        .modifier(Around(model: model))
        .task { await model.followDownload() }
        .onChange(of: phase) {
            if phase != .active, records { cutShort() }
            if phase == .background, recorder.access != nil {
                cutShort()
                waits = false
            }
        }
        .onAppear { if openedFor == nil { openedFor = model.linkSelection } }
        .onChange(of: model.linkSelection) { leave(); dismiss() }
        .onDisappear { leave() }
        .interactiveDismissDisabled(records || waits)
    }

    private func leave() {
        guard !isGone else { return }
        isGone = true
        records = false
        recorder.stop()
        sample.stop()
        if let session { model.stopClone(session) }
    }

    @ViewBuilder
    private var content: some View {
        switch step {
        case .about: about
        case .reading(let reading, let page): read(reading, page)
        case .made(let voice): made(voice)
        }
    }

    // MARK: Before

    @ViewBuilder
    private var about: some View {
        Text(model.packs?.closer == true ? "A copy sounds close to the person. It is not the same voice." : "A copy sounds related to the person. It is not the same voice.").font(.title3.weight(.semibold))
        VStack(alignment: .leading, spacing: 12) {
            point("person.fill.checkmark", "The person is here with you, is an adult, and reads three short texts aloud. The first one is their yes.")
            point("desktopcomputer", "The recording goes to your own computer and stays there. The copy is only used on calls in Heron, always marked as cloned.")
            point("trash", "You can delete it at any time.")
            point("nosign", "Recordings, videos and famous people can't be cloned.")
        }
        if model.isDemo {
            Text("Pair your own computer to clone a voice. The demo can't.").foregroundStyle(Look.ink2)
        } else if let cloning = model.cloning { ready(cloning) } else { ProgressView().frame(maxWidth: .infinity) }
        if let credits = model.packs?.engines.map(\.credit), !credits.isEmpty { Text(credits.formatted(.list(type: .and))).font(.footnote).foregroundStyle(Look.ink2) }
    }

    private func point(_ symbol: String, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Image(systemName: symbol).foregroundStyle(Look.accent).frame(width: 24).fixedPlace().accessibilityHidden(true)
            Text(text)
        }
    }

    @ViewBuilder
    private func ready(_ cloning: Cloning) -> some View {
        if !cloning.available {
            Text("Your computer can't clone voices. It needs a Mac with Apple silicon.").foregroundStyle(Look.ink2)
        } else if cloning.agentLink {
            Text("Cloning is off while Agent Link is on: Heron's own microphone could take a copy for the person. Turn Agent Link off on your computer first.").foregroundStyle(Look.ink2)
        } else if !cloning.ready {
            Text("First your computer downloads what copies a voice.").foregroundStyle(Look.ink2)
            ForEach((model.packs?.engines ?? []).filter(\.available)) { EngineCard(model: model, engine: $0) }
        } else {
            Picker("Whose voice", selection: $mine) {
                Text("My voice").tag(true)
                Text("Someone else's").tag(false)
            }
            .pickerStyle(.segmented)
            VStack(alignment: .leading, spacing: 6) {
                Text(mine ? "Your name" : "Their name").font(.subheadline.weight(.semibold))
                TextField("Name", text: $name).textContentType(mine ? .givenName : nil).autocorrectionDisabled()
                    .padding(.horizontal, 16).frame(minHeight: 48).background(Look.raised, in: .rect(cornerRadius: 14))
            }
            Button(mine ? "Start reading" : "Hand them the phone") { begin() }.buttonStyle(WideButton())
                .disabled(waits || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }

    private func begin() {
        guard isCurrent, !waits else { return }
        let id = UUID()
        session = id
        waits = true
        Task {
            guard isCurrent, session == id else { return }
            let reading = await model.startClone(name, mine: mine, session: id)
            guard isCurrent, session == id else { return }
            if let reading { step = .reading(reading, 0) }
            waits = false
        }
    }

    // MARK: Reading

    @ViewBuilder
    private func read(_ reading: Reading, _ page: Int) -> some View {
        Text("Text \(page + 1) of \(reading.pages.count)").font(.subheadline.weight(.semibold)).foregroundStyle(Look.ink2)
        Text(reading.pages[page]).font(.system(.title2, design: .serif)).lineSpacing(6)
            .padding(20).frame(maxWidth: .infinity, alignment: .leading).background(Look.raised, in: .rect(cornerRadius: 20))
        if let again { Text(again).foregroundStyle(Look.danger) }
        if waits { ProgressView("Listening to it").frame(maxWidth: .infinity) } else {
            if records { Loudness(recorder: recorder) } else { Text("Read it in English, in your normal voice, somewhere quiet.").foregroundStyle(Look.ink2) }
            Button { records ? finish(reading, page) : record() } label: { Label(records ? "I'm done" : "Record", systemImage: records ? "stop.fill" : "mic.fill") }.buttonStyle(WideButton())
        }
    }

    private func record() {
        guard isCurrent else { return }
        guard model.canUseVoiceAudio else { return model.problem = "Finish the call or practice session first, then record your voice." }
        again = nil
        waits = true
        recorder.requestAccess { result in
            guard isCurrent else { return }
            defer { waits = false }
            do {
                try result.get()
                // It may have been closed while iOS asked.
                guard model.canUseVoiceAudio else {
                    model.problem = "Finish the call or practice session first, then record your voice."
                    return
                }
                try recorder.start { how in
                    if how == .full, case .reading(let reading, let page) = step { finish(reading, page) } else { cutShort() }
                }
                records = true
            } catch {
                model.problem = (error as? PhoneCall.Off)?.errorDescription ?? "The microphone could not be opened. Try again."
            }
        }
    }

    /// The app was left, or something else needed the microphone.
    private func cutShort() {
        recorder.stop()
        records = false
        again = "The recording stopped. Read the text again."
    }

    private func finish(_ reading: Reading, _ page: Int) {
        guard isCurrent, records else { return }
        (records, waits) = (false, true)
        let sound = recorder.finish()
        Task {
            do {
                guard isCurrent else { return }
                let voice = try await model.read(reading, page: page, sound: sound)
                guard isCurrent else { return }
                Buzz.joy()
                if let voice {
                    step = .made(voice)
                    await model.loadVoices()
                } else if page + 1 < reading.pages.count { step = .reading(reading, page + 1) } else {
                    step = .about
                    model.problem = "Your computer made no copy. Try again."
                }
            } catch {
                guard isCurrent else { return }
                again = PhoneModel.describe(error)
                UIAccessibility.post(notification: .announcement, argument: again)
            }
            waits = false
        }
    }

    // MARK: After

    @ViewBuilder
    private func made(_ voice: Voice) -> some View {
        Text("\(voice.title)'s voice is ready").font(Look.panelTitle)
        Text(model.packs?.closer == true ? "It sounds close, not the same. For the first half minute you hear a simpler copy." : "It sounds related, not the same.").foregroundStyle(Look.ink2)
        Button { if isCurrent { sample.toggle(voice, model) } } label: { Label(sample.now == nil ? "Listen" : "Stop", systemImage: sample.now == nil ? "play.fill" : "stop.fill") }.buttonStyle(WideButton(quiet: true))
        Button("Use it for \(model.name(of: agent))") {
            Task {
                guard isCurrent else { return }
                if await model.speak(with: voice, agent: agent), isCurrent { dismiss() }
            }
        }.buttonStyle(WideButton())
        Button("Delete it", role: .destructive) {
            Task {
                guard isCurrent else { return }
                await model.deleteClone(voice.id)
                if isCurrent { dismiss() }
            }
        }
        .frame(maxWidth: .infinity, minHeight: 44)
    }
}

/// How loud the reader is, so they see that they are heard.
private struct Loudness: View {
    let recorder: VoiceRecorder

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.1)) { _ in
            VStack(alignment: .leading, spacing: 6) {
                ProgressView(value: Double(recorder.level)).tint(Look.ok).accessibilityHidden(true)
                Text("Recording").font(.subheadline).foregroundStyle(Look.ink2)
            }
        }
    }
}
#endif
