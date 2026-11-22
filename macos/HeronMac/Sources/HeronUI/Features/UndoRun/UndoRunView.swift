import SwiftUI
import HeronCore

/// What a run's undo shows under the run's row: the button, the line saying what happened, and the two lists
/// (heron-v1-features.md, F4). Nothing in the lists is reverted. Colour is never the only signal: the "Can't be undone
/// here" list carries a label and an icon.
struct UndoRunPanel: View {
    @Bindable var model: AppModel
    let run: RunRecord
    @Environment(\.heronTheme) private var theme
    @Environment(\.openSettings) private var openSettings

    private var undo: UndoRunStore { model.undoRun }
    private var state: UndoRunState { undo.state(for: run) }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s3) {
            HStack(spacing: Spacing.s3) {
                Button { Task { await undo.undo(run) } } label: {
                    Text("Undo this run's file edits")
                }
                .buttonStyle(HButtonStyle(.secondary))
                .disabled(state.isWorking)
                .accessibilityHint("Restores the files this run saved with its file tools. Nothing else is undone.")
                if state.isWorking { ProgressView().controlSize(.small) }
                Spacer(minLength: 0)
            }
            if let message = state.errorMessage {
                Label(message, systemImage: "exclamationmark.triangle").font(HeronFont.sub).foregroundStyle(theme.danger)
            }
            if state.hasResult { result }
        }
        .padding(.horizontal, Spacing.s4).padding(.bottom, 10).padding(.top, 2)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var result: some View {
        VStack(alignment: .leading, spacing: Spacing.s3) {
            Text(UndoRunStore.summary(state)).font(HeronFont.sub).foregroundStyle(theme.ink2)
                .accessibilityIdentifier("undo-summary")
            if state.conflict != nil {
                Button("Restore it anyway…") { undo.reconsider(run) }
                    .buttonStyle(HButtonStyle(.link)).font(HeronFont.sub)
            }
            if !state.undone.isEmpty { fileList("Restored", state.undone, symbol: "checkmark") }
            if !state.skipped.isEmpty {
                fileList("Left as it is", state.skipped.map { "\($0.path) · \($0.why)" }, symbol: "minus")
            }
            if !state.alsoChanged.isEmpty { alsoChanged }
            if !state.cannotUndo.isEmpty { cannotUndo }
        }
    }

    private func fileList(_ title: String, _ items: [String], symbol: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            SectionLabel(title)
            ForEach(items, id: \.self) { item in
                Label { Text(item).font(HeronFont.sub).foregroundStyle(theme.ink).lineLimit(2) } icon: {
                    Image(systemName: symbol).imageScale(.small).foregroundStyle(theme.ink3)
                }
            }
        }
    }

    /// Changes to Heron's own state. The owner retires or removes them on the screen each tool maps to.
    private var alsoChanged: some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            SectionLabel("Also changed")
            Text("Not undone. Retire or remove these where they live.").font(HeronFont.sub).foregroundStyle(theme.ink3)
            RowGroup {
                ForEach(Array(state.alsoChanged.enumerated()), id: \.element.id) { i, change in
                    if i > 0 { RowDivider() }
                    ChangeRow(change: change, tag: nil) {
                        if let target = UndoRunStore.target(forTool: change.tool) {
                            Button(target.title) { open(target) }.buttonStyle(HButtonStyle(.link)).font(HeronFont.sub)
                        }
                    }
                }
            }
        }
    }

    private var cannotUndo: some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            SectionLabel("Can't be undone here")
            Text("Heron ran or sent these. Check them yourself.").font(HeronFont.sub).foregroundStyle(theme.ink3)
            RowGroup {
                ForEach(Array(state.cannotUndo.enumerated()), id: \.element.id) { i, change in
                    if i > 0 { RowDivider() }
                    ChangeRow(change: change, tag: "Can't be undone") { EmptyView() }
                }
            }
        }
    }

    private func open(_ target: UndoRunTarget) {
        switch target {
        case .screen(let destination): model.go(destination)
        case .settings(let tab): model.openSettings(tab); openSettings()
        }
    }
}

private struct ChangeRow<Trailing: View>: View {
    let change: RunChange
    let tag: String?
    @ViewBuilder var trailing: Trailing
    @Environment(\.heronTheme) private var theme

    var body: some View {
        HStack(alignment: .top, spacing: Spacing.s3) {
            VStack(alignment: .leading, spacing: 2) {
                Text(UndoRunStore.toolPhrase(change.tool)).foregroundStyle(theme.ink)
                Text(change.summary).font(HeronFont.sub).foregroundStyle(theme.ink2).lineLimit(2)
            }
            Spacer(minLength: Spacing.s3)
            if let tag { HTag(tag, tone: .danger, symbol: "exclamationmark.triangle") }
            trailing
        }
        .padding(.horizontal, Spacing.s4).padding(.vertical, 10)
        .accessibilityElement(children: .combine)
    }
}

/// The two buttons of the conflict confirmation, as data, so a test can pin which one Return triggers. "Keep my version"
/// is the default action (Return) and the cancel role; "Restore anyway" is destructive and has no keyboard shortcut.
enum UndoConflictChoice: CaseIterable {
    case keepMine, restoreAnyway

    var title: String {
        switch self {
        case .keepMine: "Keep my version"
        case .restoreAnyway: "Restore anyway"
        }
    }

    var role: ButtonRole {
        switch self {
        case .keepMine: .cancel
        case .restoreAnyway: .destructive
        }
    }

    /// The shortcut the button carries. Only "Keep my version" has one: Return.
    var shortcut: KeyboardShortcut? {
        switch self {
        case .keepMine: .defaultAction
        case .restoreAnyway: nil
        }
    }
}

private struct UndoConflictButton: View {
    let choice: UndoConflictChoice
    let action: () -> Void

    var body: some View {
        if let shortcut = choice.shortcut {
            Button(choice.title, role: choice.role, action: action).keyboardShortcut(shortcut)
        } else {
            Button(choice.title, role: choice.role, action: action)
        }
    }
}

extension View {
    /// The confirmation before a file that changed after the run is restored anyway. Return doesn't confirm a restore:
    /// "Keep my version" is the default action, and "Restore anyway" is destructive with no shortcut.
    @MainActor
    func undoConflictConfirmation(model: AppModel) -> some View {
        let undo = model.undoRun
        let run = model.runs.runs.first { $0.runID == undo.confirmingRunID }
        let conflict = run.flatMap { undo.state(for: $0).conflict }
        return confirmationDialog(conflict.map { "“\($0.path)” \($0.why)." } ?? "This file changed.",
                                  isPresented: Binding(get: { undo.confirmingRunID != nil && conflict != nil },
                                                       set: { if !$0, let run { undo.keepConflictingFile(run) } }),
                                  titleVisibility: .visible) {
            if let run {
                UndoConflictButton(choice: .restoreAnyway) { Task { await undo.restoreAnyway(run) } }
                UndoConflictButton(choice: .keepMine) { undo.keepConflictingFile(run) }
            }
        } message: {
            Text("Restoring it replaces your later changes with the version from before the run. Heron keeps a copy of the current file beside it.")
        }
    }
}
