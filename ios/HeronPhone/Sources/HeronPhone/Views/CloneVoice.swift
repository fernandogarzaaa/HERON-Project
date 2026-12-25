#if os(iOS)
import Speech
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
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) { content }
                    .frame(maxWidth: .infinity, alignment: .leading).padding(20)
            }
            .background(Look.window)
            .navigationTitle("Clone a voice").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
        }
        .foregroundStyle(Look.ink)
        .modifier(Around(model: model))
        .task {
            // Follows a download that was begun before.
            if model.cloning?.download.running == true { await model.downloadCloning() }
        }
        .onDisappear {
            recorder.stop()
            sample.stop()
            if case .reading = step { model.stopClone() }
        }
        .interactiveDismissDisabled(records || waits)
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
        Text("A copy sounds related to the person. It is not the same voice.").font(.title3.weight(.semibold))
        VStack(alignment: .leading, spacing: 12) {
            point("person.fill.checkmark", "The person is here with you, is an adult, and reads three short texts aloud. The first one is their yes.")
            point("desktopcomputer", "The recording goes to your own computer and stays there. The copy is only used on calls in Heron, always marked as cloned.")
            point("trash", "You can delete it at any time.")
            point("nosign", "Recordings, videos and famous people can't be cloned.")
        }
        if model.isDemo {
            Text("Pair your own computer to clone a voice. The demo can't.").foregroundStyle(Look.ink2)
        } else if let cloning = model.cloning { ready(cloning) } else { ProgressView().frame(maxWidth: .infinity) }
        Text("Made with Pocket TTS by Kyutai (CC BY 4.0).").font(.footnote).foregroundStyle(Look.ink2)
    }

    private func point(_ symbol: String, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Image(systemName: symbol).foregroundStyle(Look.accent).frame(width: 24).accessibilityHidden(true)
            Text(text)
        }
    }

    @ViewBuilder
    private func ready(_ cloning: Cloning) -> some View {
        if !cloning.available {
            Text("Your computer can't clone voices. It needs a Mac with Apple silicon.").foregroundStyle(Look.ink2)
        } else if cloning.agentLink {
            Text("Cloning is off while Agent Link is on: Heron's own microphone could take a copy for the person. Turn Agent Link off on your computer first.").foregroundStyle(Look.ink2)
        } else if cloning.download.running {
            ProgressView(value: Double(min(cloning.download.received, cloning.download.bytes)), total: Double(max(cloning.download.bytes, 1))) { Text("Your computer is getting ready") }.tint(Look.accent)
        } else if !cloning.ready {
            if let error = cloning.download.error { Text(error).foregroundStyle(Look.danger) }
            Button("Get ready (\(cloning.download.bytes.formatted(.byteCount(style: .file))) on your computer)") { Task { await model.downloadCloning() } }.buttonStyle(WideButton())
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
        waits = true
        Task {
            if let reading = await model.startClone(name, mine: mine), !reading.pages.isEmpty { step = .reading(reading, 0) }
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
        again = nil
        waits = true
        Task {
            do {
                // The texts are in English, whatever the phone speaks.
                try recorder.start(try await PhoneCall.recognizer(Locale(identifier: "en_US")))
                records = true
            } catch { model.problem = (error as? PhoneCall.Off)?.errorDescription ?? "The microphone could not be opened. Try again." }
            waits = false
        }
    }

    private func finish(_ reading: Reading, _ page: Int) {
        (records, waits) = (false, true)
        Task {
            let take = await recorder.finish()
            do {
                let voice = try await model.read(reading, page: page, heard: take.heard, sound: take.sound)
                Buzz.joy()
                if let voice {
                    step = .made(voice)
                    await model.loadVoices()
                } else { step = .reading(reading, page + 1) }
            } catch {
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
        Text("It sounds related, not the same.").foregroundStyle(Look.ink2)
        Button { sample.toggle(voice, model) } label: { Label(sample.now == nil ? "Listen" : "Stop", systemImage: sample.now == nil ? "play.fill" : "stop.fill") }.buttonStyle(WideButton(quiet: true))
        Button("Use it for \(model.name(of: agent))") { Task { if await model.speak(with: voice, agent: agent) { dismiss() } } }.buttonStyle(WideButton())
        Button("Delete it", role: .destructive) {
            Task {
                await model.deleteClone(voice.id)
                dismiss()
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
                Text(recorder.isFull ? "That is long enough. Tap I'm done." : "Recording").font(.subheadline).foregroundStyle(Look.ink2)
            }
        }
    }
}
#endif
