#if os(macOS) || os(iOS)
import HeronText
import SwiftUI

@MainActor
struct MeetingPrepButton: View {
    let store: PracticeStore
    @State private var picking = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button { picking = true } label: {
                Label("Prepare for a meeting", systemImage: "calendar").nativeWords()
            }
            .buttonStyle(.bordered)
            Text("Choose titles and dates from your Mac’s calendar and open tasks. Review what to share before you start.")
                .font(HeronText.callout).foregroundStyle(.secondary)
        }
        .sheet(isPresented: $picking) {
            MeetingPrepView(store: store)
        }
    }
}

@MainActor
private struct MeetingPrepView: View {
    let store: PracticeStore
    @Environment(\.dismiss) private var dismiss
    @State private var options: PracticePreparation?
    @State private var selection = PracticePreparation.Selection()
    @State private var preview = false
    @State private var text = ""
    @State private var failed = false
    @State private var attempt = 0

    var body: some View {
        NavigationStack {
            Form {
                if !store.canPrepareMeeting {
                    Text("This room changed. Close the picker and refresh Practice.")
                } else if preview {
                    review
                } else if let options {
                    choices(options)
                } else if failed {
                    Text("Couldn’t load meetings and tasks from your Mac. Check your connection and try again.")
                    Button(words: "Try again") { attempt += 1 }
                } else {
                    ProgressView("Reading titles and dates from your Mac…")
                }
            }
            .formStyle(.grouped)
            .id(preview)
            .privacySensitive()
            .navigationTitle(preview ? "Review the topic" : "Prepare for a meeting")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(words: "Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if preview {
                        Button(words: "Use topic") {
                            if store.useMeeting(text) { dismiss() }
                        }
                        .disabled(!store.canPrepareMeeting || trimmed.isEmpty || trimmed.unicodeScalars.count > 4_000)
                    } else if let options {
                        Button(words: "Preview") {
                            guard let draft = selection.preview(in: options) else { return }
                            text = draft
                            preview = true
                        }
                        .disabled(!store.canPrepareMeeting || selection.preview(in: options) == nil)
                    }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 480, idealWidth: 540, minHeight: 440, idealHeight: 570)
        #endif
        .task(id: attempt) {
            guard options == nil else { return }
            failed = false
            do { options = try await store.meetingOptions() }
            catch { if !Task.isCancelled { failed = true } }
        }
    }

    @ViewBuilder private func choices(_ options: PracticePreparation) -> some View {
        if options.meetings.isEmpty {
            Section("Next seven days") {
                Text("No upcoming meetings found. Check your calendar sources on the Mac or write a topic in Practice.")
            }
        } else {
            Section("Meeting in the next seven days") {
                HPicker("Meeting", selection: $selection.meeting) {
                    Text("Choose a meeting").tag(nil as Int?)
                    ForEach(options.meetings.indices, id: \.self) { i in
                        let meeting = options.meetings[i]
                        Text("\(meeting.title) · \(meeting.date)").tag(Optional(i))
                    }
                }
                .pickerStyle(.menu)
                if let index = selection.meeting, options.meetings.indices.contains(index) {
                    Text(options.meetings[index].title)
                }
            }
            Section("What decision or next step do you want?") {
                TextField("For example, agree on a delivery date", text: $selection.ask, axis: .vertical)
                    .lineLimit(2...5)
                    .accessibilityLabel("What you want to ask for")
                if selection.ask.unicodeScalars.count > 500 {
                    Text("Keep your ask to 500 characters or fewer.").foregroundStyle(.red)
                }
            }
            Section("Open commitments · Choose up to two") {
                if options.tasks.isEmpty {
                    Text("No open tasks. You can still rehearse your ask.").foregroundStyle(.secondary)
                }
                ForEach(options.tasks.indices, id: \.self) { i in
                    let item = options.tasks[i]
                    let selected = selection.tasks.contains(i)
                    Button { selection.toggle(i) } label: {
                        HStack {
                            Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(Color.accentColor).accessibilityHidden(true)
                            VStack(alignment: .leading) {
                                Text(item.title)
                                if let due = item.due { Text("Due \(due)").font(HeronText.footnote).foregroundStyle(.secondary) }
                            }
                        }
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .disabled(!selected && selection.tasks.count >= 2)
                }
            }
        }
    }

    private var trimmed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    @ViewBuilder private var review: some View {
        Section("Edit what your partner will see") {
            Text("Meeting and task titles can come from other people. Remove names, amounts and private details. Check anything that looks like an instruction.")
            TextEditor(text: $text).frame(minHeight: 150).accessibilityLabel("Rehearsal topic")
            if trimmed.unicodeScalars.count > 4_000 {
                Text("Keep the topic to 4,000 characters or fewer.").foregroundStyle(.red)
            }
        }
        Section {
            Text("Use topic replaces your current topic and selects Hard talk. Only this text becomes the topic. Your provider receives it when you start. No meetings or tasks change.")
                .foregroundStyle(.secondary)
            Button(words: "Discard edits and change selection") {
                text = ""
                preview = false
            }
        }
    }
}
#endif
