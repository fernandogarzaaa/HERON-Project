import SwiftUI
import HeronText
import HeronCore

/// Who leads the work, and the command that has to pass before it counts as done.
struct WorkFields: View {
    @Bindable var store: WorkStore
    @Environment(\.heronTheme) private var theme

    var body: some View {
        if let settings = store.settings {
            VStack(alignment: .leading, spacing: Spacing.s3) {
                VStack(alignment: .leading, spacing: Spacing.s1) {
                    Text("Who leads the work").font(HeronFont.subLabel).foregroundStyle(theme.ink3)
                    HPicker("Who leads the work", selection: $store.harness) {
                        if store.isConversation {
                            Text("Same as the bot (\(store.botsHarness))").tag("")
                        } else if store.harness.isEmpty {
                            Text("Default").tag("")
                        }
                        ForEach(store.harnesses) { Text($0.name).tag($0.id) }
                    }
                    .labelsHidden()
                    .fixedSize()
                    note("Claude Code and Codex lead with their own way of working. They use Heron's tools, so your permissions and approvals stay the same.")
                    ForEach(store.blocked, id: \.self) { note($0) }
                }
                VStack(alignment: .leading, spacing: Spacing.s1) {
                    Text("Done when this command passes").font(HeronFont.subLabel).foregroundStyle(theme.ink3)
                    TextField(settings.agentCheck.map { "The bot's: \($0.command)" } ?? "Such as npm test", text: $store.command)
                        .textFieldStyle(.roundedBorder)
                        .autocorrectionDisabled()
                        .accessibilityLabel("Done when this command passes")
                    if store.choice.check != nil {
                        Stepper("Up to \(store.tries) \(store.tries == 1 ? "try" : "tries")", value: $store.tries, in: WorkStore.tries).fixedSize()
                    }
                    note("Heron runs it after work that changed something, with your usual permissions. \(settings.agentCheck == nil ? "Leave it empty for no check." : "Leave it empty to use the bot's.")")
                }
            }
        }
        if let error = store.error {
            Text(error).font(HeronFont.callout).foregroundStyle(theme.danger).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func note(_ text: String) -> some View {
        Text(text).font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
    }
}

/// The same choices in a sheet, for one conversation or for Heron.
struct WorkSheet: View {
    let title: String
    let target: WorkStore.Target
    let chosen: WorkChoice?
    /// Takes the choice of a conversation that has not started.
    let onChoose: (WorkChoice) -> Void
    @State private var store: WorkStore
    @State private var saving = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.heronTheme) private var theme

    init(title: String, client: any CoreClientProtocol, target: WorkStore.Target, chosen: WorkChoice? = nil, onChoose: @escaping (WorkChoice) -> Void = { _ in }) {
        self.title = title
        self.target = target
        self.chosen = chosen
        self.onChoose = onChoose
        _store = State(initialValue: WorkStore(client: client))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s4) {
            Text(title).font(HeronFont.title2).foregroundStyle(theme.ink)
            if let last = store.settings?.lastCheck { Text(last.text).foregroundStyle(theme.ink2).textSelection(.enabled) }
            WorkFields(store: store)
            HStack(spacing: Spacing.s2) {
                Spacer()
                Button("Cancel") { dismiss() }.buttonStyle(HButtonStyle(.secondary)).keyboardShortcut(.cancelAction)
                Button("Save") { Task { await save() } }.buttonStyle(HButtonStyle(.primary)).disabled(store.settings == nil || saving)
            }
        }
        .padding(Spacing.s6)
        .frame(width: 520)
        .task { await store.load(target, chosen: chosen) }
    }

    private func save() async {
        saving = true
        defer { saving = false }
        guard await store.save() else { return }
        if case .new = target { onChoose(store.choice) }
        dismiss()
    }
}
