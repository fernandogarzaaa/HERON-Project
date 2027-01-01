import SwiftUI
import HeronCore

/// Show Heron: do a task once, check what Heron made of it, and let it repeat the task.
struct ShowView: View {
    @Bindable var model: AppModel
    @Environment(\.heronTheme) private var theme
    @Environment(\.heronURLOpener) private var urlOpener
    @State private var asking: LearnedTask?
    @State private var forgetting: LearnedTask?
    @State private var confirmsDiscard = false

    private var store: ShowStore { model.show }

    var body: some View {
        ScreenScaffold(loading: store.loadState.isLoading, failure: store.loadState.failureText, isEmpty: store.state == nil,
                       empty: EmptyStateView(title: "Show Heron", text: "Do a task once, and \(model.agentName) learns to repeat it.")) {
            VStack(alignment: .leading, spacing: Spacing.s4) {
                if let error = store.error {
                    Text(error).font(HeronFont.callout).foregroundStyle(theme.danger).fixedSize(horizontal: false, vertical: true)
                }
                if let note = store.note { line(note) }
                stage
                if !store.learned.isEmpty { learned }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .task { await store.load(); store.refreshPermissions() }
        .sheet(item: $asking) { task in
            RepeatSheet(task: task, agentName: model.agentName, onCancel: { asking = nil }, onRun: { values in asking = nil; Task { await model.repeatShown(task, values: values) } })
        }
        .confirmationDialog("Forget this task?", isPresented: Binding(get: { forgetting != nil }, set: { if !$0 { forgetting = nil } }), presenting: forgetting) { task in
            Button("Forget “\(task.name)”", role: .destructive) { Task { await store.forget(task) } }
        } message: { _ in Text("Heron deletes its steps. Conversations where it did the task stay.") }
        .confirmationDialog("Discard this recording?", isPresented: $confirmsDiscard) {
            Button("Discard recording", role: .destructive) { Task { await store.discard() } }
        } message: { Text("What Heron saw and the steps are deleted. This can't be undone.") }
    }

    @ViewBuilder private var stage: some View {
        if store.isShowing {
            showing
        } else if store.unsent != nil {
            unsent
        } else if let recording = store.recording {
            if store.plan != nil { ShowStepsView(model: model, recording: recording, onDiscard: { confirmsDiscard = true }) } else { lines(recording) }
        } else {
            start
        }
    }

    private func line(_ text: String) -> some View {
        Text(text).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
    }

    // MARK: Before and during

    private var start: some View {
        VStack(alignment: .leading, spacing: Spacing.s3) {
            Text("Do a task once while \(model.agentName) follows along. It writes down the steps, you check them, and after that you can just ask for it.")
                .foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: Spacing.s1) {
                Text("What is this task called?").foregroundStyle(theme.ink)
                HStack(spacing: Spacing.s2) {
                    TextField("Such as: File the power bill", text: Bindable(store).name)
                        .textFieldStyle(.roundedBorder).frame(maxWidth: 360)
                        .accessibilityLabel("Name of the task")
                        .onSubmit { Task { await store.start() } }
                    Button("Start showing") { Task { await store.start() } }.buttonStyle(HButtonStyle(.primary))
                }
            }
            HCheckbox(isOn: Bindable(store).skipsBrowsers, label: "Leave out my web browsers this time")
            if store.missingSight { permission("Heron needs Accessibility to read the names of buttons and windows.", pane: "Privacy_Accessibility") }
            if store.missingHearing { permission("Heron needs Input Monitoring to follow your clicks and typing. You may need to reopen Heron.", pane: "Privacy_ListenEvent") }
            VStack(alignment: .leading, spacing: Spacing.s2) {
                SectionLabel("What Heron records")
                line("What you click and type, and the names of the apps, windows and buttons. No video, no pictures of your screen and no sound.")
                line("Never what you type in password fields or a terminal, and nothing in password managers or System Settings.")
                line("Heron also leaves out bank, health, sign-in and private browser windows when it recognises them. It can miss one.")
                line("Only from Start to Stop, and for \(store.maxMinutes) minutes at most. You check everything before it goes to your AI model, and the recording is deleted when you save the task, or after 24 hours.")
            }
        }
    }

    private func permission(_ text: String, pane: String) -> some View {
        HStack(spacing: Spacing.s3) {
            Text(text).font(HeronFont.callout).foregroundStyle(theme.ink).fixedSize(horizontal: false, vertical: true)
            Button("Open System Settings") {
                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") { urlOpener.open(url) }
            }.buttonStyle(HButtonStyle(.link))
        }
    }

    private var showing: some View {
        VStack(alignment: .leading, spacing: Spacing.s3) {
            Text("\(model.agentName) is following along: \(store.name)").font(HeronFont.title3).foregroundStyle(theme.ink)
            line("Switch to your other apps and do the task as you always do. The black bar at the top of the screen shows that Heron is recording.")
            HStack(spacing: Spacing.s2) {
                Button("Stop and check") { Task { await store.stop() } }.buttonStyle(HButtonStyle(.primary))
                Button("Discard") { Task { await store.discard() } }.buttonStyle(HButtonStyle(.link))
            }
        }
    }

    private var unsent: some View {
        VStack(alignment: .leading, spacing: Spacing.s3) {
            line("Heron couldn't store the recording. It is still in memory and is lost when you quit Heron.")
            TextField("Name of the task", text: Bindable(store).name).textFieldStyle(.roundedBorder).frame(maxWidth: 360)
            HStack(spacing: Spacing.s2) {
                Button("Try again") { Task { await store.send() } }.buttonStyle(HButtonStyle(.primary)).disabled(store.isBusy)
                Button("Discard") { Task { await store.discard() } }.buttonStyle(HButtonStyle(.link))
            }
        }
    }

    // MARK: First check

    private func lines(_ recording: ShownRecording) -> some View {
        VStack(alignment: .leading, spacing: Spacing.s3) {
            Text("Here's what I saw: \(recording.name)").font(HeronFont.title3).foregroundStyle(theme.ink)
            line("This is only on your Mac so far. Take out anything I shouldn't use. When you continue, the lines you took out are deleted and the rest goes to your AI model.")
            RowGroup {
                ForEach(Array(recording.lines.enumerated()), id: \.element.id) { index, seen in
                    if index > 0 { RowDivider() }
                    row(seen)
                }
            }
            HStack(spacing: Spacing.s2) {
                Button(store.isWriting ? "Writing the steps…" : "Write the steps") { Task { await store.writeSteps() } }
                    .buttonStyle(HButtonStyle(.primary)).disabled(store.kept.isEmpty || store.isBusy)
                if store.isWriting { ProgressView().controlSize(.small).accessibilityHidden(true) }
                Button("Discard…") { confirmsDiscard = true }.buttonStyle(HButtonStyle(.link)).disabled(store.isBusy)
            }
        }
    }

    private func row(_ seen: ShownLine) -> some View {
        let gone = store.dropped.contains(seen.n)
        return HStack(alignment: .top, spacing: Spacing.s3) {
            VStack(alignment: .leading, spacing: 2) {
                Text(seen.text).foregroundStyle(gone || seen.isPrivate ? theme.ink3 : theme.ink).strikethrough(gone)
                    .fixedSize(horizontal: false, vertical: true)
                if !seen.app.isEmpty {
                    Text([seen.app, seen.window].filter { !$0.isEmpty }.joined(separator: " · ")).font(HeronFont.callout).foregroundStyle(theme.ink2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: Spacing.s2)
            Button(gone ? "Put back" : "Take out") { store.toggle(seen) }.buttonStyle(HButtonStyle(.link)).disabled(store.isBusy)
                .accessibilityLabel("\(gone ? "Put back" : "Take out"): \(seen.text)")
        }
        .padding(.horizontal, Spacing.s4).padding(.vertical, 10)
    }

    // MARK: Learned

    private var learned: some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            SectionLabel("Tasks \(model.agentName) has learned")
            RowGroup {
                ForEach(Array(store.learned.enumerated()), id: \.element.id) { index, task in
                    if index > 0 { RowDivider() }
                    HStack(spacing: Spacing.s3) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(task.name).foregroundStyle(theme.ink).lineLimit(2)
                            Text("\(task.steps == 1 ? "1 step" : "\(task.steps) steps") · learned \(Fmt.relative(task.learned))")
                                .font(HeronFont.callout).foregroundStyle(theme.ink2)
                        }
                        Spacer(minLength: Spacing.s2)
                        Button("Do it again") {
                            if task.changes.isEmpty { Task { await model.repeatShown(task) } } else { asking = task }
                        }.buttonStyle(HButtonStyle(.secondary)).accessibilityLabel("Do “\(task.name)” again")
                        Button("Forget…") { forgetting = task }.buttonStyle(HButtonStyle(.link)).accessibilityLabel("Forget “\(task.name)”")
                    }
                    .disabled(store.isBusy)
                    .padding(.horizontal, Spacing.s4).padding(.vertical, 10)
                }
            }
        }
    }
}

/// The second check: the steps, what changes each time, and the practice run.
private struct ShowStepsView: View {
    @Bindable var model: AppModel
    let recording: ShownRecording
    let onDiscard: () -> Void
    @Environment(\.heronTheme) private var theme

    private var store: ShowStore { model.show }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s3) {
            Text("Here's how I'd do it: \(recording.name)").font(HeronFont.title3).foregroundStyle(theme.ink)
            Text("Change any step in your own words. A name in double brackets, like [[amount]], stands for a value listed below. The steps come partly from words Heron saw on your screen, so check that each one is something you want.")
                .foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
            steps
            Button("Add a step") { store.addStep() }.buttonStyle(HButtonStyle(.link))
            if !store.usedInputs.isEmpty { inputs }
            VStack(alignment: .leading, spacing: Spacing.s1) {
                SectionLabel("Your rules (optional)")
                TextField("Such as: if there are two bills, ask me", text: rules, axis: .vertical).textFieldStyle(.roundedBorder).lineLimit(1...4)
                    .accessibilityLabel("Your rules")
            }
            actions
        }
        .disabled(store.isBusy)
    }

    private var rules: Binding<String> { Binding(get: { store.plan?.rules ?? "" }, set: { store.plan?.rules = $0 }) }

    /// By id, so a row that was just deleted never reads past the end of the list.
    private func text(_ step: ShownStep) -> Binding<String> {
        Binding(get: { store.plan?.steps.first { $0.id == step.id }?.text ?? "" },
                set: { new in if let i = store.plan?.steps.firstIndex(where: { $0.id == step.id }) { store.plan?.steps[i].text = new } })
    }

    private func how(_ step: ShownStep) -> Binding<ShownStep.How> {
        Binding(get: { store.plan?.steps.first { $0.id == step.id }?.how ?? .heron },
                set: { new in if let i = store.plan?.steps.firstIndex(where: { $0.id == step.id }) { store.plan?.steps[i].how = new } })
    }

    private var steps: some View {
        RowGroup {
            ForEach(Array((store.plan?.steps ?? []).enumerated()), id: \.element.id) { index, step in
                if index > 0 { RowDivider() }
                HStack(alignment: .top, spacing: Spacing.s3) {
                    Text("\(index + 1)").foregroundStyle(theme.ink3).monospacedDigit().frame(minWidth: 18, alignment: .trailing)
                    VStack(alignment: .leading, spacing: Spacing.s1) {
                        TextField("What this step should do", text: text(step), axis: .vertical).textFieldStyle(.plain).foregroundStyle(theme.ink)
                            .accessibilityLabel("Step \(index + 1)")
                        HStack(spacing: Spacing.s2) {
                            Picker("Done by", selection: how(step)) {
                                ForEach(ShownStep.How.allCases, id: \.self) { Text(ShowStore.title($0, agentName: model.agentName)).tag($0) }
                            }.pickerStyle(.menu).controlSize(.small).fixedSize()
                            if step.asks { HTag("Asks you first") }
                        }
                    }
                    Button { store.remove(step) } label: { Image(systemName: "xmark") }
                        .buttonStyle(.plain).foregroundStyle(theme.ink2).help("Remove this step").accessibilityLabel("Remove step \(index + 1)")
                }
                .padding(.horizontal, Spacing.s4).padding(.vertical, 10)
            }
        }
    }

    private var inputs: some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            SectionLabel("Values")
            RowGroup {
                ForEach(Array(store.usedInputs.enumerated()), id: \.element.id) { index, input in
                    if index > 0 { RowDivider() }
                    HStack(spacing: Spacing.s3) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(input.name).foregroundStyle(theme.ink)
                            TextField("Value", text: Binding(get: { input.value }, set: { store.setInput(input.name, value: $0) }))
                                .textFieldStyle(.plain).font(HeronFont.callout).foregroundStyle(theme.ink2).accessibilityLabel("Value of \(input.name)")
                            if store.wasRead(input) {
                                Text("Heron read this on your screen. Check that it's right.").font(HeronFont.foot).foregroundStyle(theme.ink2)
                            }
                        }
                        Picker("When repeated", selection: Binding(get: { input.changes }, set: { store.setInput(input.name, changes: $0) })) {
                            Text("Changes each time").tag(true)
                            Text("Stays the same").tag(false)
                        }.pickerStyle(.segmented).labelsHidden().fixedSize().accessibilityLabel("\(input.name) when repeated")
                    }
                    .padding(.horizontal, Spacing.s4).padding(.vertical, 10)
                }
            }
        }
    }

    @ViewBuilder private var actions: some View {
        switch recording.practice {
        case .running:
            Text("The practice run is going on in its own conversation.").foregroundStyle(theme.ink2)
            HStack(spacing: Spacing.s2) { openButton }
        case .done where store.canSave:
            Text("Did the practice run do what you wanted? Then save it. If not, change the steps and try again.").foregroundStyle(theme.ink)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: Spacing.s2) {
                Button("It worked, save it") { Task { await model.saveShown() } }.buttonStyle(HButtonStyle(.primary))
                Button("Try it again") { Task { await model.practiseShown() } }.buttonStyle(HButtonStyle(.secondary))
                openButton
                Button("Discard…", action: onDiscard).buttonStyle(HButtonStyle(.link))
            }
        default:
            Text("Heron does the task once while you watch, for real. It asks before each change it makes, unless unrestricted mode is on, and you can stop it at any moment. You can save the task after that.")
                .foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: Spacing.s2) {
                Button("Try it while I watch") { Task { await model.practiseShown() } }.buttonStyle(HButtonStyle(.primary))
                    .disabled(store.plan?.steps.isEmpty ?? true)
                Button("Discard…", action: onDiscard).buttonStyle(HButtonStyle(.link))
            }
        }
    }

    @ViewBuilder private var openButton: some View {
        if let session = recording.practiceSession {
            Button("Open the conversation") { Task { await model.openTeam(session) } }.buttonStyle(HButtonStyle(.link))
        }
    }
}

/// Asks for the values that are different this time. Each may stay empty: Heron then finds it or asks.
private struct RepeatSheet: View {
    let task: LearnedTask
    let agentName: String
    let onCancel: () -> Void
    let onRun: ([String: String]) -> Void
    @Environment(\.heronTheme) private var theme
    @State private var values: [String: String] = [:]

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s3) {
            Text(task.name).font(HeronFont.title2).foregroundStyle(theme.ink)
            Text("Fill in what you know. \(agentName) looks up the rest or asks you.").foregroundStyle(theme.ink2)
            ForEach(task.changes, id: \.self) { name in
                VStack(alignment: .leading, spacing: Spacing.s1) {
                    Text(name).foregroundStyle(theme.ink)
                    TextField("", text: Binding(get: { values[name] ?? "" }, set: { values[name] = $0 })).textFieldStyle(.roundedBorder).accessibilityLabel(name)
                }
            }
            HStack {
                Spacer()
                Button("Cancel", action: onCancel).buttonStyle(HButtonStyle(.secondary)).keyboardShortcut(.cancelAction)
                Button("Do it") { onRun(values.filter { !$0.value.isEmpty }) }.buttonStyle(HButtonStyle(.primary))
            }
        }
        .padding(Spacing.s6)
        .frame(width: 420)
    }
}

/// The bar that stays on top while a task is shown. Always dark, so it reads as "recording" over any window.
public struct ShowPillView: View {
    let store: ShowStore

    public init(store: ShowStore) { self.store = store }

    public var body: some View {
        HStack(spacing: 10) {
            Circle().fill(store.phase == .recording && store.status == .recording ? Color.red : Color.gray).frame(width: 9, height: 9).accessibilityHidden(true)
            Text(store.statusText).lineLimit(1)
            Text(store.clockText).monospacedDigit().foregroundStyle(.white.opacity(0.75))
            Button(store.phase == .paused ? "Go on" : "Pause") { store.togglePause() }
                .buttonStyle(.plain).padding(.horizontal, 10).padding(.vertical, 4).background(Capsule().fill(.white.opacity(0.16)))
            Button("Stop") { Task { await store.stop() } }
                .buttonStyle(.plain).padding(.horizontal, 10).padding(.vertical, 4).background(Capsule().fill(.white)).foregroundStyle(.black)
        }
        .font(.system(size: 13, weight: .medium))
        .foregroundStyle(.white)
        .padding(.horizontal, 14).padding(.vertical, 8)
        .background(Capsule().fill(Color(white: 0.1)))
        .overlay(Capsule().stroke(.white.opacity(0.18), lineWidth: 1))
        .fixedSize()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Task recording controls")
    }
}
