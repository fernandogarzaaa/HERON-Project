#if os(macOS) || os(iOS)
import HeronText
import SwiftUI

@MainActor
struct PracticeReview: View {
    let store: PracticeStore
    let practice: Practice
    @State private var isDeleting = false

    private var name: String { store.person(practice.person)?.name ?? "Character" }

    var body: some View {
        Button { store.close() } label: { Label("All practices", systemImage: "chevron.left").nativeWords() }
        VStack(alignment: .leading, spacing: 6) {
            Text("\(store.title(ofKind: practice.kind)) with \(name)").font(HeronText.title2.bold())
                .accessibilityAddTraits(.isHeader)
            Text(practice.about).foregroundStyle(.secondary)
        }
        if let note = store.note { Text(note).textSelection(.enabled) }
        if store.isReadOnly {
            Label("Viewing only", systemImage: "eye").foregroundStyle(.secondary)
        }
        PracticePaceView(timing: store.timings(for: practice))
        if store.canPinDraft {
            Toggle("Pin this draft for Open Practice", isOn: Binding(get: { store.isPinned }, set: { store.setPinned($0) }))
            Text("The shortcut opens your pinned draft on this device after unlock. You choose when to resume or turn on the microphone.")
                .font(HeronText.callout).foregroundStyle(.secondary)
        }
        if store.canResume {
            PracticeModes(store: store, resuming: true) { mode in await store.resume(mode) }
        }
        if let feedback = practice.feedback {
            Text(feedback.summary).font(HeronText.title3).textSelection(.enabled)
            points("What worked", feedback.good)
            points("What to change", feedback.better)
            if !feedback.next.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Next time").font(HeronText.headline)
                    Text(feedback.next).textSelection(.enabled)
                }
            }
            Text("Coaching uses your words. It can’t assess your expression or tone.")
                .font(HeronText.callout).foregroundStyle(.secondary)
        } else if store.isWritingFeedback {
            ProgressView("Reading your answers…")
        } else {
            if let problem = store.feedbackProblem { Text(problem).foregroundStyle(.red) }
            if practice.hasSpoken && !store.isReadOnly {
                Button(words: practice.endedAt == nil ? "Finish and get feedback" : "Try feedback again") {
                    Task { await store.writeFeedback() }
                }
                .buttonStyle(.borderedProminent)
            }
        }
        PracticeScore(rubric: practice.rubric)
        if !store.isReadOnly, !practice.retryChoices.isEmpty {
            PracticeRetryPicker(store: store, practice: practice)
                .disabled(store.isWritingFeedback)
        }
        counts
        PracticeTranscript(practice: practice, name: name)
        Button(words: "Practice this again") { store.repeatShown() }
            .buttonStyle(.bordered).disabled(store.isWritingFeedback || store.isReadOnly)
        Button(words: "Delete practice…", role: .destructive) { isDeleting = true }
            .disabled(store.isWritingFeedback || store.isReadOnly)
            .confirmationDialog("Delete this practice?", isPresented: $isDeleting) {
                Button("Delete practice", role: .destructive) {
                    Task { await store.delete(practice.id) }
                }
            } message: {
                Text("This removes the conversation and feedback from your Mac and paired devices.")
            }
    }

    @ViewBuilder private func points(_ title: String, _ points: [PracticePoint]) -> some View {
        if !points.isEmpty {
            VStack(alignment: .leading, spacing: 14) {
                Text(title).font(HeronText.headline).accessibilityAddTraits(.isHeader)
                ForEach(Array(points.enumerated()), id: \.offset) { _, point in
                    VStack(alignment: .leading, spacing: 6) {
                        Text("“\(point.quote)”").italic()
                            .padding(.leading, 10)
                            .overlay(alignment: .leading) { Rectangle().fill(Color.accentColor).frame(width: 2) }
                        Text(point.note)
                        if !point.instead.isEmpty { Text(point.instead).foregroundStyle(.secondary) }
                    }
                    .textSelection(.enabled)
                }
            }
        }
    }

    private var counts: some View {
        let numbers = practice.numbers
        return VStack(alignment: .leading, spacing: 6) {
            Text("Your answers").font(HeronText.headline)
            LabeledContent("Words", value: "\(numbers.yourWords)")
            LabeledContent("Share of conversation", value: "\(numbers.yourShare)%")
            LabeledContent("Longest answer", value: "\(numbers.longestAnswer) words")
            LabeledContent("Questions", value: "\(numbers.questions)")
            LabeledContent("Hedges", value: "\(numbers.hedges)")
            LabeledContent("Interruptions", value: "\(numbers.cutIn)")
        }
        .monospacedDigit()
    }
}

struct PracticeScore: View {
    let rubric: PracticeRubric

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Practice goals · \(rubric.earned) of \(rubric.possible)").font(HeronText.headline)
                .accessibilityAddTraits(.isHeader)
            Text("These checks look for specific English phrases in your answers. They can miss context.")
                .font(HeronText.callout).foregroundStyle(.secondary)
            ForEach(rubric.criteria) { item in
                Label {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(item.title).fontWeight(.medium)
                        if let quote = item.evidence {
                            Text("“\(quote)”").italic().textSelection(.enabled)
                        } else {
                            Text(item.tip).foregroundStyle(.secondary)
                        }
                    }
                } icon: {
                    Image(systemName: item.met ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(item.met ? Color.accentColor : .secondary)
                        .accessibilityLabel(item.met ? "Met" : "Still to try")
                }
                .accessibilityElement(children: .combine)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

struct PracticeTranscript: View {
    let practice: Practice
    let name: String

    var body: some View {
        DisclosureGroup("Transcript (\(practice.lines.count))") {
            LazyVStack(alignment: .leading, spacing: 14) {
                ForEach(Array(practice.lines.enumerated()), id: \.offset) { _, line in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(line.you ? "You" : name).font(HeronText.callout.bold()).foregroundStyle(.secondary)
                        Text(line.text).textSelection(.enabled)
                    }
                }
            }
            .padding(.top, 8)
        }
    }
}
#endif
