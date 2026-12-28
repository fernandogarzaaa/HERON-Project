#if os(macOS) || os(iOS)
import SwiftUI

@MainActor
struct PracticeConversation<Stage: View>: View {
    let store: PracticeStore
    let stage: (PracticePerson) -> Stage
    @State private var confirmDiscard = false

    var body: some View {
        if let person = store.person {
            stage(person).practiceStage(for: person)
        }
        if store.isConnecting {
            ProgressView("Getting ready…")
        } else if let practice = store.practice {
            VStack(alignment: .leading, spacing: 8) {
                Text("\(store.person?.name ?? "Character") · \(store.title(ofKind: practice.kind))")
                    .font(.headline)
                if let last = practice.lines.last, !last.you {
                    Text(last.text).font(.title3).textSelection(.enabled)
                }
                if !store.pending.isEmpty {
                    Text(store.pending).textSelection(.enabled)
                }
                if !store.hearing.isEmpty {
                    Text(store.hearing).foregroundStyle(.secondary)
                }
                if let problem = store.problem {
                    Text(problem).foregroundStyle(.red).textSelection(.enabled)
                }
            }
            if store.isSending {
                ProgressView(store.isEnding ? "Saving your answer…" : "Waiting for a reply…")
            } else if store.problem != nil, !store.pending.isEmpty {
                Button("Try saving again") { Task { await store.retryTurn() } }
                    .buttonStyle(.borderedProminent)
                Button("Discard unsaved words…") { confirmDiscard = true }
                    .confirmationDialog("Discard the words that couldn’t be saved?", isPresented: $confirmDiscard) {
                        Button("Discard and reload", role: .destructive) { Task { await store.discardPendingAndReload() } }
                    } message: {
                        Text("This opens the last conversation saved on your Mac. You can copy your words above first.")
                    }
            }
            PracticeScore(rubric: practice.rubric)
            PracticeTranscript(practice: practice, name: store.person?.name ?? "Character")
        }
    }
}

@MainActor
struct PracticeControls: View {
    @Bindable var store: PracticeStore
    @State private var confirmEnd = false
    @FocusState private var typing: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if store.isConnecting {
                Button("Cancel") { Task { await store.end() } }
            } else if let practice = store.practice {
                if !store.isVoice, store.isOn, !store.isSending, store.pending.isEmpty {
                    HStack(alignment: .bottom) {
                        TextField("Your answer", text: $store.draft, axis: .vertical)
                            .lineLimit(1...4).textFieldStyle(.roundedBorder)
                            .focused($typing)
                        Button {
                            typing = false
                            Task { await store.sendText() }
                        } label: {
                            Label("Send answer", systemImage: "arrow.up").labelStyle(.iconOnly)
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(store.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
                if store.isOn {
                    HStack {
                        if store.isVoice {
                            Button { store.setMuted(!store.isMuted) } label: {
                                Label(store.isMuted ? "Unmute" : "Mute", systemImage: store.isMuted ? "mic.slash" : "mic")
                            }
                            .buttonStyle(.bordered)
                            Text(voiceState).font(.callout).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 6)
                        Text(timerInterval: Date(timeIntervalSince1970: TimeInterval(practice.startedAt))...practice.timeIsUpAt)
                            .monospacedDigit().multilineTextAlignment(.trailing)
                            .accessibilityLabel("Time left")
                    }
                    if store.isVoice {
                    Button("Continue in text") { store.continueInText() }
                        .buttonStyle(.bordered)
                        .accessibilityHint("Closes the microphone and keeps the same conversation.")
                }
                Button("End and get feedback") {
                        if store.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            Task { await store.end() }
                        } else {
                            confirmEnd = true
                        }
                    }
                    .confirmationDialog("End without sending your draft?", isPresented: $confirmEnd) {
                        Button("Discard draft and end", role: .destructive) { Task { await store.end() } }
                    }
                }
            }
        }
        .frame(maxWidth: 760, alignment: .leading)
        .padding(.horizontal).padding(.vertical, 10)
        .frame(maxWidth: .infinity)
        .background(.background)
        .overlay(alignment: .top) { Divider() }
    }

    private var voiceState: String {
        if store.isMuted { return "Muted" }
        if store.isSpeaking { return "Speaking" }
        return store.hearing.isEmpty ? "Listening" : "Hearing your answer"
    }
}
#endif
