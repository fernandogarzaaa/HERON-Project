import AppKit
import SwiftUI
import HeronCore

/// The top of the Evolution page: which Heron this is, what it is changing about itself, and what it
/// couldn't do yet.
struct OwnCodeView: View {
    let store: OwnCodeStore
    let open: (String) -> Void
    @Environment(\.heronTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s5) {
            if let code = store.code {
                about(code)
                if !code.changes.isEmpty { changes(code.changes) }
                if !code.gaps.isEmpty { gaps(code.gaps) }
            }
            if let error = store.error {
                Text(error).font(HeronFont.callout).foregroundStyle(theme.danger).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func about(_ code: OwnCode) -> some View {
        VStack(alignment: .leading, spacing: Spacing.s3) {
            HStack(alignment: .firstTextBaseline) {
                Text("Heron \(code.version)").font(HeronFont.title3).foregroundStyle(theme.ink)
                if let commit = code.commit {
                    Text(commit.prefix(8)).font(HeronFont.foot.monospaced()).foregroundStyle(theme.ink3)
                        .help("Built from commit \(commit)").textSelection(.enabled)
                }
                Spacer(minLength: Spacing.s2)
                if let page = URL(string: code.repository) { Link("Code on GitHub", destination: page).font(HeronFont.callout) }
            }
            Text("Ask Heron how it works, and it reads its own code to answer. Ask for something it can’t do, and it can offer to change itself. You approve the plan before it starts and see every line before it goes anywhere.")
                .foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
            folder(code)
            if code.official {
                Toggle("Open a draft pull request as soon as the checks pass", isOn: Binding(
                    get: { code.openPullRequest },
                    set: { on in Task { await store.setOpensPullRequest(on) } }
                ))
                .disabled(store.isSaving)
                Text("The draft is public on GitHub before you have read it. Merging and releasing stay with you.")
                    .font(HeronFont.sub).foregroundStyle(theme.ink3).fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .heronCard()
    }

    @ViewBuilder private func folder(_ code: OwnCode) -> some View {
        if let folder = code.folder {
            HStack {
                Label((folder as NSString).abbreviatingWithTildeInPath, systemImage: "folder")
                    .foregroundStyle(theme.ink).lineLimit(1).truncationMode(.middle).help(folder)
                Spacer(minLength: Spacing.s2)
                Button("Change…", action: choose).buttonStyle(HButtonStyle(.secondary))
                Button("Stop using") { Task { await store.use(folder: "") } }.buttonStyle(HButtonStyle(.link))
            }
            .disabled(store.isSaving)
        } else {
            VStack(alignment: .leading, spacing: Spacing.s2) {
                Text(code.missing ? "Heron’s code is no longer in the folder you chose." : "To change itself, Heron needs a copy of its code on this Mac.")
                    .foregroundStyle(code.missing ? theme.danger : theme.ink).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: Spacing.s2) {
                    ForEach(code.suggested.prefix(2), id: \.self) { path in
                        Button("Use \((path as NSString).abbreviatingWithTildeInPath)") { Task { await store.use(folder: path) } }
                            .buttonStyle(HButtonStyle(.primary)).lineLimit(1).truncationMode(.middle).help(path)
                    }
                    Button("Choose a folder…", action: choose).buttonStyle(HButtonStyle(.secondary))
                }
            }
            .disabled(store.isSaving)
        }
    }

    private func changes(_ changes: [OwnCode.Change]) -> some View {
        VStack(alignment: .leading, spacing: Spacing.s3) {
            Text("Changing now").font(HeronFont.title3).foregroundStyle(theme.ink)
            ForEach(changes) { change in
                HStack(spacing: Spacing.s3) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(change.title).font(HeronFont.body.weight(.semibold)).foregroundStyle(theme.ink).lineLimit(2)
                        Text(change.stage.prefix(1).uppercased() + change.stage.dropFirst()).font(HeronFont.callout).foregroundStyle(theme.ink2)
                    }
                    Spacer(minLength: Spacing.s2)
                    if let page = change.page { Link("Pull request", destination: page).font(HeronFont.callout) }
                    Button("Open") { open(change.sessionId) }.buttonStyle(HButtonStyle(.secondary)).accessibilityLabel("Open \(change.title)")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .heronCard()
            }
        }
    }

    private func gaps(_ gaps: [OwnCode.Gap]) -> some View {
        VStack(alignment: .leading, spacing: Spacing.s3) {
            Text("What Heron couldn’t do yet").font(HeronFont.title3).foregroundStyle(theme.ink)
            VStack(alignment: .leading, spacing: Spacing.s2) {
                ForEach(Array(gaps.enumerated()), id: \.offset) { _, gap in
                    HStack(alignment: .firstTextBaseline) {
                        Text(gap.what).foregroundStyle(theme.ink).fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: Spacing.s2)
                        if gap.count > 1 { Text("\(gap.count) times").font(HeronFont.sub).monospacedDigit().foregroundStyle(theme.ink3) }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .heronCard()
        }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "Use this folder"
        panel.message = "Choose the folder with Heron’s code."
        if panel.runModal() == .OK, let url = panel.url { Task { await store.use(folder: url.path) } }
    }
}
