import SwiftUI
import AppKit
import HeronCore

/// The sheet behind Install on a missing CLI: the exact command, the third-party warning, the streamed output.
struct InstallSheetView: View {
    let store: InstallStore
    /// Where "Sign in" goes for an app whose sign-in Heron can start. Every other one gets its command.
    var signIn: ProviderSignInStore?
    @Environment(\.heronTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s4) {
            Text("Install \(store.provider?.displayName ?? "")").font(HeronFont.title2).foregroundStyle(theme.ink)
                .accessibilityAddTraits(.isHeader)
            if let command = store.command {
                VStack(alignment: .leading, spacing: Spacing.s1) {
                    SectionLabel("Command")
                    Text(command).font(HeronFont.callout.monospaced()).textSelection(.enabled)
                        .padding(Spacing.s3).frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).fill(theme.raised))
                        .accessibilityLabel("Command: \(command)")
                }
            }
            if store.phase == .confirming {
                Text(InstallStore.warning).font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
                if store.showsScriptWarning {
                    Text(InstallStore.scriptsWarning).font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
                        .accessibilityLabel(InstallStore.scriptsWarning)
                } else if store.showsScriptsSkipped {
                    Text(InstallStore.scriptsSkipped).font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
                }
                if store.showsHomebrewNote {
                    Text(InstallStore.homebrewNote).font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
                }
            }
            if !store.lines.isEmpty { output }
            status
            HStack {
                Spacer()
                buttons
            }
        }
        .padding(Spacing.s6)
        .frame(width: 520, alignment: .leading)
        .background(theme.surface)
        .accessibilityElement(children: .contain)
    }

    private var canSignIn: Bool { signIn != nil && store.signInCommand != nil && store.provider?.signsInHere == true }

    private var output: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 1) {
                if store.droppedLines { Text("Earlier output was dropped.").font(HeronFont.callout).foregroundStyle(theme.ink2) }
                ForEach(Array(store.lines.suffix(200).enumerated()), id: \.offset) { _, line in
                    Text(line).font(HeronFont.caption.monospaced()).foregroundStyle(theme.ink).frame(maxWidth: .infinity, alignment: .leading)
                }
            }.padding(Spacing.s2)
        }
        .frame(height: 150)
        .background(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).fill(theme.raised))
        .accessibilityLabel("Install output")
    }

    @ViewBuilder private var status: some View {
        switch store.phase {
        case .running:
            HStack(spacing: Spacing.s2) { ProgressView().controlSize(.small); Text("Installing…").font(HeronFont.callout).foregroundStyle(theme.ink2) }
        case .finished(let installed):
            if installed {
                Text("\(store.provider?.displayName ?? "It") is installed.").font(HeronFont.callout).foregroundStyle(theme.ink)
                if canSignIn {
                    Text("Next, sign in. Its page opens in your browser.").font(HeronFont.callout).foregroundStyle(theme.ink2)
                } else if let login = store.signInCommand {
                    Text("Next, sign in. Run `\(login)` in Terminal.").font(HeronFont.callout).foregroundStyle(theme.ink2)
                }
            } else {
                Text("The install finished, but Heron could not find it yet. Check again in a moment.").font(HeronFont.callout).foregroundStyle(theme.ink2)
            }
        case .failed(let message):
            Text(message).font(HeronFont.callout).foregroundStyle(theme.danger).fixedSize(horizontal: false, vertical: true)
        case .idle, .confirming:
            EmptyView()
        }
    }

    @ViewBuilder private var buttons: some View {
        switch store.phase {
        case .confirming:
            Button("Cancel") { store.close() }.buttonStyle(HButtonStyle(.secondary)).keyboardShortcut(.cancelAction)
            Button("Install") { Task { await store.confirm() } }.buttonStyle(HButtonStyle(.primary))
        case .running:
            Button("Cancel") { Task { await store.cancel() } }.buttonStyle(HButtonStyle(.secondary))
        case .finished(let installed):
            if canSignIn, let provider = store.provider, let signIn {
                Button("Done") { store.close() }.buttonStyle(HButtonStyle(.secondary))
                Button("Sign in") {
                    // The steps show on the app's row, which is behind this sheet.
                    store.close()
                    Task { await signIn.begin(provider.id) }
                }.buttonStyle(HButtonStyle(.primary)).keyboardShortcut(.defaultAction)
            } else if let login = store.signInCommand {
                Button("Copy sign-in command") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(login, forType: .string)
                }.buttonStyle(HButtonStyle(.secondary)).help("Copies `\(login)`")
            } else if !installed {
                Button("Check again") { Task { await store.checkAgain() } }.buttonStyle(HButtonStyle(.secondary))
            }
            if !canSignIn {
                Button("Done") { store.close() }.buttonStyle(HButtonStyle(.primary)).keyboardShortcut(.defaultAction)
            }
        case .failed:
            Button("Close") { store.close() }.buttonStyle(HButtonStyle(.primary)).keyboardShortcut(.defaultAction)
        case .idle:
            EmptyView()
        }
    }
}
