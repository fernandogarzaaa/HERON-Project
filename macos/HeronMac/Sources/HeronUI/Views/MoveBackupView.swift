import SwiftUI
import AppKit
import HeronCore

/// Settings › General › Move to another Mac.
struct MoveBackupView: View {
    let store: MoveBackupStore
    /// Starts the core again, which puts a restored file in place.
    let restart: () -> Void
    @Environment(\.heronTheme) private var theme
    @State private var isSaving = false
    @State private var opened: OpenedFile?

    private struct OpenedFile: Identifiable {
        let url: URL
        var id: URL { url }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            SectionLabel("Move to another Mac")
            Text(MoveBackupStore.about).font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: Spacing.s2) {
                Button("Save a backup…") { store.clearError(); isSaving = true }.buttonStyle(HButtonStyle(.secondary))
                Button("Restore a backup…") { choose() }.buttonStyle(HButtonStyle(.secondary))
            }
            .disabled(store.status == nil)
            if let made = store.status?.lastMade {
                Text("Last saved \(Fmt.relative(Date(timeIntervalSince1970: TimeInterval(made)))).").font(HeronFont.callout).foregroundStyle(theme.ink2)
            }
            if store.status?.pending == true {
                Text("A backup is ready. Heron puts it in place when it starts next.").font(HeronFont.callout).foregroundStyle(theme.ink)
                HStack(spacing: Spacing.s2) {
                    Button("Restart Heron's core") { restartAndReport() }.buttonStyle(HButtonStyle(.secondary))
                    Button("Don't restore it") { Task { await store.cancelRestore() } }.buttonStyle(HButtonStyle(.link))
                }
            }
            if let report = store.status?.report { result(report) }
            if let error = store.error, !isSaving, opened == nil {
                Text(error).font(HeronFont.callout).foregroundStyle(theme.danger).fixedSize(horizontal: false, vertical: true)
            }
        }
        .task { await store.load() }
        .sheet(isPresented: $isSaving) { SaveBackupSheet(store: store, onClose: { isSaving = false }) }
        .sheet(item: $opened) { file in
            RestoreBackupSheet(store: store, file: file.url, onClose: { opened = nil }, onReady: { opened = nil; restartAndReport() })
        }
    }

    private func result(_ report: RestoreReport) -> some View {
        VStack(alignment: .leading, spacing: Spacing.s1) {
            Label(report.ok ? "Your backup is restored." : "Your backup was not restored.", systemImage: report.ok ? "checkmark" : "exclamationmark.triangle")
                .foregroundStyle(report.ok ? theme.ok : theme.danger)
            ForEach(Array(report.notes.enumerated()), id: \.offset) { _, note in
                Text(note).font(HeronFont.callout).foregroundStyle(theme.ink2).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
            Button("OK") { Task { await store.forgetReport() } }.buttonStyle(HButtonStyle(.link))
        }
    }

    private func choose() {
        store.clearError()
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.message = "Choose a file that ends in .heronbackup."
        panel.prompt = "Choose"
        if panel.runModal() == .OK, let url = panel.url { opened = OpenedFile(url: url) }
    }

    private func restartAndReport() {
        restart()
        Task { await store.load() }
    }
}

/// Lines that say what a backup file does not hold.
private struct LeftOutList: View {
    let lines: [String]
    @Environment(\.heronTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s1) {
            Text("Not in the file").font(HeronFont.subLabel).foregroundStyle(theme.ink)
            ForEach(lines, id: \.self) { line in
                HStack(alignment: .firstTextBaseline, spacing: Spacing.s2) {
                    Text("•").foregroundStyle(theme.ink3)
                    Text(line).font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}

private struct SaveBackupSheet: View {
    let store: MoveBackupStore
    let onClose: () -> Void
    @Environment(\.heronTheme) private var theme
    @State private var password = ""
    @State private var again = ""
    @State private var isSaved = false

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s4) {
            Text(isSaved ? "Your backup is saved" : "Save a backup").font(HeronFont.title2).foregroundStyle(theme.ink)
                .accessibilityAddTraits(.isHeader)
            if isSaved, let saved = store.saved {
                Text("\(saved.file.lastPathComponent) holds \(MoveBackupStore.words(saved.contents)).").foregroundStyle(theme.ink)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                VStack(alignment: .leading, spacing: Spacing.s2) {
                    SecureField("Password", text: $password).textFieldStyle(.roundedBorder).accessibilityLabel("Password for the backup")
                    SecureField("The same password again", text: $again).textFieldStyle(.roundedBorder).accessibilityLabel("The same password again")
                    if !password.isEmpty, let problem = store.problem(password: password, again: again) {
                        Text(problem).font(HeronFont.callout).foregroundStyle(theme.ink2)
                    }
                }
            }
            Text(MoveBackupStore.keepThePassword).foregroundStyle(theme.ink)
            LeftOutList(lines: store.leftOut)
            if let error = store.error {
                Text(error).font(HeronFont.callout).foregroundStyle(theme.danger).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: Spacing.s2) {
                if store.isWorking { ProgressView().controlSize(.small) }
                Spacer()
                if isSaved {
                    Button("Show in Finder") { if let file = store.saved?.file { NSWorkspace.shared.activateFileViewerSelecting([file]) } }
                        .buttonStyle(HButtonStyle(.secondary))
                    Button("Done", action: onClose).buttonStyle(HButtonStyle(.primary)).keyboardShortcut(.defaultAction)
                } else {
                    Button("Cancel", action: onClose).buttonStyle(HButtonStyle(.secondary)).keyboardShortcut(.cancelAction).disabled(store.isWorking)
                    Button("Save…") { save() }.buttonStyle(HButtonStyle(.primary)).keyboardShortcut(.defaultAction)
                        .disabled(store.isWorking || store.problem(password: password, again: again) != nil)
                }
            }
        }
        .padding(Spacing.s6)
        .frame(width: 520)
        .background(theme.surface)
    }

    private func save() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Heron \(Fmt.format("yyyy-MM-dd", Date())).heronbackup"
        guard panel.runModal() == .OK, var file = panel.url else { return }
        if file.pathExtension != "heronbackup" { file.appendPathExtension("heronbackup") }
        let target = file
        Task {
            guard await store.make(to: target, password: password) else { return }
            password = ""
            again = ""
            isSaved = true
        }
    }
}

private struct RestoreBackupSheet: View {
    let store: MoveBackupStore
    let file: URL
    let onClose: () -> Void
    let onReady: () -> Void
    @Environment(\.heronTheme) private var theme
    @State private var password = ""
    @State private var contents: BackupContents?

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s4) {
            Text("Restore a backup").font(HeronFont.title2).foregroundStyle(theme.ink)
                .accessibilityAddTraits(.isHeader)
            if let contents {
                Text("\(file.lastPathComponent), from \(Fmt.format("yyyy-MM-dd HH:mm", Date(timeIntervalSince1970: TimeInterval(contents.createdAt)))), holds \(MoveBackupStore.words(contents)).")
                    .foregroundStyle(theme.ink).fixedSize(horizontal: false, vertical: true)
                Text(MoveBackupStore.replaces).foregroundStyle(theme.ink).fixedSize(horizontal: false, vertical: true)
                LeftOutList(lines: store.leftOut)
            } else {
                Text(file.lastPathComponent).font(HeronFont.mono).foregroundStyle(theme.ink2)
                SecureField("Password of the backup", text: $password).textFieldStyle(.roundedBorder).accessibilityLabel("Password of the backup")
            }
            if let error = store.error {
                Text(error).font(HeronFont.callout).foregroundStyle(theme.danger).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: Spacing.s2) {
                if store.isWorking { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel", action: onClose).buttonStyle(HButtonStyle(.secondary)).keyboardShortcut(.cancelAction).disabled(store.isWorking)
                if contents == nil {
                    Button("Look inside") { Task { contents = await store.look(at: file, password: password) } }
                        .buttonStyle(HButtonStyle(.primary)).keyboardShortcut(.defaultAction).disabled(store.isWorking || password.isEmpty)
                } else {
                    // No default button: Return must not replace the data here.
                    Button("Replace and restart") {
                        Task { if await store.restore(file, password: password) { onReady() } }
                    }
                    .buttonStyle(HButtonStyle(.danger)).disabled(store.isWorking)
                }
            }
        }
        .padding(Spacing.s6)
        .frame(width: 520)
        .background(theme.surface)
    }
}
