import SwiftUI
import HeronText
import HeronCore

/// "Who do you need?": describe it, or start from a ready-made helper, or start empty. All three fill the same
/// form, and nothing is added until its button.
struct AddAgentSheet: View {
    @Bindable var model: AppModel
    @State private var words = ""
    @State private var showsChange = false
    @Environment(\.heronTheme) private var theme

    private var store: AgentsStore { model.agents }
    private var desktop: PermissionMode { model.state?.mode ?? .ask }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s4) {
            HStack(alignment: .firstTextBaseline) {
                Text("Who do you need?").font(HeronFont.title2).foregroundStyle(theme.ink).accessibilityAddTraits(.isHeader)
                Spacer()
                Button(words: "Close") { model.desk.sheet = nil }.keyboardShortcut(.cancelAction)
            }
            HScroll {
                VStack(alignment: .leading, spacing: Spacing.s4) {
                    describe
                    if store.form != nil { form }
                    starters
                    Button("Start empty") {
                        store.startEmpty()
                        showsChange = true
                    }
                    .buttonStyle(HButtonStyle(.secondary))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            // The button stays put, outside the part that scrolls.
            if store.form != nil {
                if let error = store.saveError { problem(error) }
                addButton
            }
        }
        .padding(Spacing.s6)
        .frame(width: 580, height: 660)
        .task { if store.starterState == .idle { await store.loadStarters() } }
    }

    private var describe: some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            TextField("Such as Someone who keeps an eye on my bills", text: $words, axis: .vertical)
                .lineLimit(2...4)
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel("Describe who you need")
            Button(store.isFilling ? "Filling it in…" : "Fill it in") {
                showsChange = false
                Task { await store.fill(words) }
            }
            .buttonStyle(HButtonStyle(.secondary))
            .disabled(store.isFilling || words.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            if let error = store.fillError { problem(error) }
        }
    }

    // MARK: The form

    private var form: some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            if let look = store.form?.look { AgentPortrait(look: look, size: 72) }
            summary
            if let note = store.form?.note, !note.isEmpty { quiet(note) }
            quiet("Nothing is added until you press the button.")
            Button { showsChange.toggle() } label: {
                Label("Change something", systemImage: showsChange ? "chevron.down" : "chevron.right")
            }
            .buttonStyle(HButtonStyle(.link))
            .accessibilityValue(showsChange ? "Open" : "Closed")
            if showsChange {
                fields
                if let starter = store.selectedStarter { details(starter) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .heronCard()
        .disabled(store.isAdding)
    }

    /// Name, job title, what it may do and two lines of its character.
    private var summary: some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            label("Name")
            TextField("Name", text: Binding(get: { store.newName }, set: { store.noteNameTyped($0) }))
                .textFieldStyle(.roundedBorder).accessibilityLabel("New agent name")
            label("Job title")
            TextField("Such as Careful code reviewer", text: Binding(get: { store.form?.title ?? "" }, set: { store.form?.title = $0 }))
                .textFieldStyle(.roundedBorder).accessibilityLabel("Job title")
            quiet("What it may do: \(AgentDeskStore.mayWords((store.form?.ceiling ?? .ask).clamped(to: desktop)))")
            if let character = store.form?.personality, !character.isEmpty {
                Text(character).foregroundStyle(theme.ink).lineLimit(2)
            }
        }
    }

    private var fields: some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            label("Character")
            TextField("Such as Sceptical but kind", text: Binding(get: { store.form?.personality ?? "" }, set: { store.form?.personality = $0 }), axis: .vertical)
                .lineLimit(2...4).textFieldStyle(.roundedBorder).accessibilityLabel("Character")
            label("Instructions")
            TextEditor(text: Binding(get: { store.form?.instructions ?? "" }, set: { store.form?.instructions = $0 }))
                .font(HeronFont.body)
                .frame(minHeight: 88, maxHeight: 140)
                .padding(6)
                .background(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).fill(theme.raised))
                .accessibilityLabel("Instructions")
            label("What it may do")
            mayPicker
        }
    }

    private var mayPicker: some View {
        HPicker("What it may do", selection: Binding(get: { (store.form?.ceiling ?? .ask).clamped(to: desktop) }, set: { store.form?.ceiling = $0 })) {
            ForEach(desktop.ceilingChoices, id: \.self) { Text(AgentDeskStore.mayWords($0)).tag($0) }
        }
        .labelsHidden()
        .accessibilityLabel("What it may do")
    }

    private var addButton: some View {
        let name = store.newName.trimmingCharacters(in: .whitespacesAndNewlines)
        return Button(store.isAdding ? "Adding…" : "Add \(name.isEmpty ? "agent" : name)") {
            Task { if await store.add(desktop: desktop) { model.desk.sheet = nil } }
        }
        .buttonStyle(HButtonStyle(.primary))
        .disabled(name.isEmpty || store.isAdding)
    }

    /// What else a ready-made helper brings.
    private func details(_ starter: AgentStarter) -> some View {
        var lines: [String] = []
        if !starter.skills.isEmpty { lines.append("Skills: \(starter.skills.joined(separator: ", "))") }
        if let harness = starter.suggestedHarness, !harness.isEmpty { lines.append("Harness: \(harness)") }
        if let room = starter.roomStyle?.trimmingCharacters(in: .whitespacesAndNewlines), !room.isEmpty {
            lines.append("Suggested room: \(room.capitalized)")
        }
        if !starter.suggestedRules.isEmpty { lines.append("Template rules: \(starter.suggestedRules.map(\.line).joined(separator: ", "))") }
        if !starter.suggestedApps.isEmpty { lines.append("Apps to connect later: \(starter.suggestedApps.joined(separator: ", "))") }
        return VStack(alignment: .leading, spacing: Spacing.s1) {
            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in quiet(line) }
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: Ready-made helpers

    private var starters: some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            SectionLabel("Or start from one of these")
            if store.starterState.isLoading {
                ProgressView("Loading templates").controlSize(.small)
            } else if let why = store.starterState.failureText {
                problem("Couldn't load templates. \(why)")
                Button("Reload templates") { Task { await store.loadStarters() } }.buttonStyle(HButtonStyle(.secondary))
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 100), spacing: Spacing.s2, alignment: .top)], spacing: Spacing.s2) {
                ForEach(store.starters) { tile($0) }
            }
        }
    }

    private func tile(_ starter: AgentStarter) -> some View {
        let selected = store.selectedStarter?.id == starter.id
        // The job first, then its usual name. A free name is worked out when the form fills.
        return Button {
            showsChange = false
            store.choose(starter)
        } label: {
            VStack(spacing: Spacing.s1) {
                AgentPortrait(look: starter.look ?? AgentLook(), size: 48)
                Text(starter.title)
                    .font(HeronFont.callout.weight(.semibold))
                    .foregroundStyle(theme.ink)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                Text(starter.defaultName ?? "").font(HeronFont.sub).foregroundStyle(theme.ink2).lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .padding(Spacing.s2)
            .background(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).fill(selected ? theme.raised : Color.clear))
            .overlay(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).stroke(selected ? theme.accent : theme.hairline, lineWidth: selected ? 1.5 : 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(starter.title)
        .accessibilityLabel([starter.title, starter.defaultName ?? ""].filter { !$0.isEmpty }.joined(separator: ", "))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func label(_ text: String) -> some View {
        Text(text).font(HeronFont.subLabel).foregroundStyle(theme.ink3)
    }

    private func quiet(_ text: String) -> some View {
        Text(text).font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
    }

    private func problem(_ text: String) -> some View {
        Text(text).font(HeronFont.callout).foregroundStyle(theme.danger).fixedSize(horizontal: false, vertical: true)
    }
}
