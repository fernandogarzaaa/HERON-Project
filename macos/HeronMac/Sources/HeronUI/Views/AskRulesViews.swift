import SwiftUI
import HeronCore

/// "Always ask" rules (heron-parity.md CUJ P-4): every rule with a Remove button, and a field to add one. It sits in a
/// sheet opened from the Activity screen, so Settings stays as it is.
struct AskRulesSection: View {
    let store: AskRulesStore
    @Environment(\.heronTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            SectionLabel("Always ask")
            Text(AskRuleCopy.intro)
                .font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: Spacing.s2) {
                TextField(AskRuleCopy.example, text: Bindable(store).draft)
                    .textFieldStyle(.roundedBorder).font(HeronFont.mono)
                    .onSubmit { Task { await store.add() } }
                    .accessibilityLabel("New ask rule, as tool:pattern")
                Button("Add rule") { Task { await store.add() } }
                    .buttonStyle(HButtonStyle(.primary))
                    .disabled(store.trimmedDraft.isEmpty || store.isSaving)
            }
            if let message = store.error {
                HStack(alignment: .firstTextBaseline, spacing: Spacing.s2) {
                    Image(systemName: "exclamationmark.triangle").foregroundStyle(theme.danger)
                    Text(message).foregroundStyle(theme.ink).fixedSize(horizontal: false, vertical: true)
                }
                .padding(Spacing.s3).frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).fill(theme.dangerSoft))
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Couldn't change the Always ask list. \(message)")
            }
            if let failure = store.loadState.failureText, store.rules.isEmpty {
                Text(failure).foregroundStyle(theme.danger).fixedSize(horizontal: false, vertical: true)
            } else if store.rules.isEmpty {
                Text("No “always ask” rules.").foregroundStyle(theme.ink2)
            } else {
                RowGroup {
                    ForEach(Array(store.rules.enumerated()), id: \.element.id) { i, rule in
                        if i > 0 { RowDivider() }
                        HStack(alignment: .center, spacing: Spacing.s3) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(rule.rule).font(HeronFont.mono).foregroundStyle(theme.ink).fixedSize(horizontal: false, vertical: true)
                                Text(AskRuleCopy.whereItLives(rule)).font(HeronFont.callout).foregroundStyle(theme.ink2)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer(minLength: Spacing.s3)
                            Button("Remove") { store.askToRemove(rule) }
                                .buttonStyle(HButtonStyle(.secondary)).disabled(store.isSaving)
                                .accessibilityLabel("Remove the ask rule \(rule.rule)")
                        }
                        .padding(.horizontal, Spacing.s4).padding(.vertical, 10)
                    }
                }
            }
        }
    }
}

/// The sheet the Activity screen opens: the section, a Done button, and the removal confirmation.
struct AskRulesSheet: View {
    let store: AskRulesStore
    let onDone: () -> Void
    @Environment(\.heronTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s4) {
            if let rule = store.pendingRemoval {
                AskRuleRemoveConfirmView(rule: rule, onCancel: { store.cancelRemoval() },
                                         onConfirm: { Task { await store.confirmRemoval() } })
            } else {
                AskRulesSection(store: store)
                HStack {
                    Spacer()
                    Button("Done", action: onDone).buttonStyle(HButtonStyle(.secondary)).keyboardShortcut(.cancelAction)
                }
            }
        }
        .padding(Spacing.s6)
        .frame(width: 560, alignment: .leading)
        .background(theme.surface)
        .task { await store.load() }
    }
}

/// What Remove opens: it says what changes, and changes nothing until the owner confirms. Esc cancels.
struct AskRuleRemoveConfirmView: View {
    let rule: AskRule
    let onCancel: () -> Void
    let onConfirm: () -> Void
    @Environment(\.heronTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s4) {
            Text("Remove this ask rule?").font(HeronFont.title2).foregroundStyle(theme.ink).accessibilityAddTraits(.isHeader)
            Text(rule.rule).font(HeronFont.mono).foregroundStyle(theme.ink)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(Spacing.s3)
                .background(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).fill(theme.raised))
                .textSelection(.enabled)
            Text(AskRuleCopy.removalSentence(rule)).foregroundStyle(theme.ink).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel", action: onCancel).buttonStyle(HButtonStyle(.secondary)).keyboardShortcut(.cancelAction)
                Button("Remove rule", action: onConfirm).buttonStyle(HButtonStyle(.danger))
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Remove the ask rule \(rule.rule)?")
    }
}
