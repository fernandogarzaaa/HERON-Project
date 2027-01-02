import AppKit
import SwiftUI
import HeronText
import HeronCore

/// Agents in video calls: those in one now, sending one, notes from past calls, and the meeting server.
struct CallsView: View {
    @Bindable var model: AppModel
    @Environment(\.heronTheme) private var theme

    private var store: CallsStore { model.calls }

    var body: some View {
        ScreenScaffold(loading: !store.hasLoaded, failure: store.hasLoaded && store.list.server.address.isEmpty ? store.loadError : nil,
                       isEmpty: !store.hasLoaded, empty: EmptyView()) {
            VStack(alignment: .leading, spacing: Spacing.s4) {
                Text("Send an agent to a Google Meet, Microsoft Teams or Zoom call. Everyone there sees that it is an AI and that it is listening. It answers when someone says its name, and brings you notes.")
                    .foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
                ForEach(store.live) { LiveCallCard(store: store, call: $0) }
                // The server comes first until there is one.
                if !store.list.server.hasKey { MeetingServerSection(store: store) }
                joinForm
                SectionLabel("Past calls")
                if store.past.isEmpty {
                    Text("No calls yet. Notes and suggested tasks appear here after each one.").foregroundStyle(theme.ink3)
                }
                if let note = store.deleteNote { Text(note).font(HeronFont.callout).foregroundStyle(theme.ink2) }
                ForEach(store.past) { PastCallCard(store: store, followUps: model.followUps, call: $0) }
                if store.list.server.hasKey { MeetingServerSection(store: store) }
            }
        }
        .task {
            await model.agents.load()
            await model.followUps.load()
            await store.follow()
        }
    }

    private var joinForm: some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            Text("Send an agent to a call").font(HeronFont.body.weight(.semibold)).foregroundStyle(theme.ink)
            TextField("Call link, such as https://meet.google.com/…", text: Bindable(store).link)
                .textFieldStyle(.roundedBorder).accessibilityLabel("Call link")
            HPicker("Agent", selection: Bindable(store).agent) {
                if store.agent.isEmpty || !model.agents.agents.contains(where: { $0.id == store.agent }) {
                    Text("Choose an agent").tag(store.agent)
                }
                ForEach(model.agents.agents) { Text($0.name).tag($0.id) }
            }
            .fixedSize()
            TextField("What it should know or do there", text: Bindable(store).brief, axis: .vertical)
                .lineLimit(2...6).textFieldStyle(.roundedBorder).accessibilityLabel("What it should know or do there")
            Text("It may repeat this to the people in the call. It takes nothing else of yours with it: no memory, files or chats. The AI model it runs on reads what is said.")
                .font(HeronFont.callout).foregroundStyle(theme.ink3).fixedSize(horizontal: false, vertical: true)
            if let error = store.joinError { CallProblem(text: error) }
            Button("Join the call") { Task { await store.join() } }
                .buttonStyle(HButtonStyle(.primary)).disabled(!store.canJoin)
        }
        .callCard()
    }
}

private struct CallProblem: View {
    let text: String
    @Environment(\.heronTheme) private var theme
    var body: some View {
        Text(text).font(HeronFont.callout).foregroundStyle(theme.danger).fixedSize(horizontal: false, vertical: true)
    }
}

private extension View {
    func callCard() -> some View { frame(maxWidth: .infinity, alignment: .leading).heronCard() }
}

/// What was said, other people's words marked as outside content.
private struct CallLines: View {
    let lines: [CallLine]
    @Environment(\.heronTheme) private var theme

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Spacing.s1) {
                ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                    (Text(line.label + ": ").fontWeight(.semibold) + Text(line.text))
                        .foregroundStyle(line.own ? theme.accent : theme.ink)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .defaultScrollAnchor(.bottom)
        .frame(maxHeight: 280)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.leading, Spacing.s3)
        .overlay(alignment: .leading) { Rectangle().fill(theme.outside).frame(width: 2) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("What was said in the call")
    }
}

private struct LiveCallCard: View {
    @Bindable var store: CallsStore
    let call: AgentCall
    @Environment(\.heronTheme) private var theme

    private var words: Binding<String> {
        Binding(get: { store.words[call.id] ?? "" }, set: { store.words[call.id] = $0 })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            Text("\(call.agentName) · \(call.place)").font(HeronFont.body.weight(.semibold)).foregroundStyle(theme.ink)
            Text("\(call.phaseTitle). Shown there as “\(call.shownName)”.").font(HeronFont.callout).foregroundStyle(theme.ink2)
            if !call.note.isEmpty { Text(call.note).font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true) }
            if let lines = call.lines, !lines.isEmpty { CallLines(lines: lines) }
            HStack(spacing: Spacing.s2) {
                TextField("Have \(call.agentName) say something", text: words)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { Task { await store.say(in: call) } }
                Button("Say it") { Task { await store.say(in: call) } }
                    .buttonStyle(HButtonStyle(.primary))
                    .disabled(!call.canSay || store.busy.contains(call.id) || words.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Button("Leave the call") { Task { await store.leave(call) } }
                    .buttonStyle(HButtonStyle(.secondary))
                    .disabled(!call.canLeave || store.busy.contains(call.id))
            }
            if let problem = store.problems[call.id] { CallProblem(text: problem) }
        }
        .callCard()
    }
}

private struct PastCallCard: View {
    @Bindable var store: CallsStore
    let followUps: FollowUpsStore
    let call: AgentCall
    @State private var showsLines = false
    @State private var isDeleting = false
    @Environment(\.heronTheme) private var theme

    private var when: String {
        Date(timeIntervalSince1970: TimeInterval(call.startedAt)).formatted(date: .abbreviated, time: .shortened)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            Text("\(call.agentName) · \(call.place)").font(HeronFont.body.weight(.semibold)).foregroundStyle(theme.ink)
            Text(when + (call.phase == "failed" ? ". It did not take part." : "")).font(HeronFont.callout).foregroundStyle(theme.ink2)
            if !call.note.isEmpty { Text(call.note).font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true) }
            if !call.notes.isEmpty {
                Text(call.notes).foregroundStyle(theme.ink).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
            if !call.suggestions.isEmpty { suggestions }
            if !promises.isEmpty { promised }
            if call.meetingId != nil {
                DisclosureGroup("What was said", isExpanded: $showsLines) {
                    if let lines = store.transcripts[call.id] { CallLines(lines: lines) }
                }
                .onChange(of: showsLines) { _, open in if open { Task { await store.showTranscript(of: call) } } }
                if call.notes.isEmpty {
                    Button("Write the notes again") { Task { await store.writeNotes(call) } }
                        .buttonStyle(HButtonStyle(.secondary)).disabled(store.busy.contains(call.id))
                }
                if !call.serverCopyDeleted {
                    Text("Your meeting server still has its own copy of this call.").font(HeronFont.callout).foregroundStyle(theme.ink3)
                }
            }
            Button("Delete…") { isDeleting = true }
                .buttonStyle(HButtonStyle(.link)).disabled(store.busy.contains(call.id))
                .accessibilityLabel("Delete the \(call.place) call from \(when)")
            if let problem = store.problems[call.id] { CallProblem(text: problem) }
        }
        .callCard()
        .confirmationDialog("Delete this call?", isPresented: $isDeleting) {
            Button("Delete", role: .destructive) { Task { await store.delete(call) } }
        } message: {
            Text("Its notes, suggested tasks, promises and what was said go from this Mac. Tasks you already added stay.")
        }
    }

    private var promises: [FollowUp] { followUps.from(call: call.id) }

    private var promised: some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            Text("Who promised what").font(HeronFont.subLabel).foregroundStyle(theme.ink3)
            ForEach(promises) { item in
                (Text((item.isMine ? "You" : item.maybeMe ? "\(item.who) (you?)" : item.who) + ": ").fontWeight(.semibold) + Text(item.what + (item.dueText.map { ", by \($0)" } ?? "")))
                    .foregroundStyle(theme.ink).fixedSize(horizontal: false, vertical: true)
            }
            Text("Waiting on others has these, with a nudge or a start.").font(HeronFont.callout).foregroundStyle(theme.ink3)
        }
    }

    private var suggestions: some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            Text("Suggested tasks").font(HeronFont.subLabel).foregroundStyle(theme.ink3)
            ForEach(Array(call.suggestions.enumerated()), id: \.offset) { index, suggestion in
                HStack(alignment: .firstTextBaseline, spacing: Spacing.s3) {
                    Text(suggestion.text).foregroundStyle(theme.ink).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: Spacing.s2)
                    if suggestion.task != nil {
                        Text("On your list").font(HeronFont.callout).foregroundStyle(theme.ink3)
                    } else {
                        Button("Add task") { Task { await store.addTask(index, from: call) } }
                            .buttonStyle(HButtonStyle(.secondary)).disabled(store.busy.contains(call.id))
                            .accessibilityLabel("Add task: \(suggestion.text)")
                    }
                }
            }
        }
    }
}

private struct MeetingServerSection: View {
    @Bindable var store: CallsStore
    @Environment(\.heronTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s3) {
            SectionLabel("Your meeting server")
            VStack(alignment: .leading, spacing: Spacing.s2) {
                Text(store.serverLine)
                    .font(HeronFont.callout).foregroundStyle(theme.ink2)
                if !store.list.server.hasKey { setup }
                HCheckbox(isOn: $store.usesAnotherComputer, label: "It runs on another computer")
                if store.usesAnotherComputer {
                    TextField("Address", text: $store.address).textFieldStyle(.roundedBorder).accessibilityLabel("Address")
                    SecureField("Key (empty keeps the saved one)", text: $store.key).textFieldStyle(.roundedBorder).accessibilityLabel("Key")
                }
                if let error = store.serverError { CallProblem(text: error) }
                Button("Connect") { Task { await store.connect() } }
                    .buttonStyle(HButtonStyle(.primary)).disabled(store.isChecking)
            }
            .callCard()
        }
    }

    @ViewBuilder private var setup: some View {
        Text("Agents join through Attendee, a program that runs on your own Mac with Docker, so there is no meeting service to pay or to trust. Setting it up takes one command, and up to half an hour the first time.")
            .foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
        if let command = store.setupCommand {
            Text("Open Docker Desktop, then paste this in Terminal. When it says it is ready, press Connect.")
                .foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
            Text(command).font(HeronFont.mono).foregroundStyle(theme.ink).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            Button("Copy the command") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(command, forType: .string)
            }
            .buttonStyle(HButtonStyle(.secondary))
        } else {
            Button("Show the command") { Task { await store.showSetupCommand() } }.buttonStyle(HButtonStyle(.secondary))
        }
    }
}
