import SwiftUI
import HeronCore

/// "Sign in" at the end of a signed-out row for Claude Code or Codex.
struct ProviderSignInButton: View {
    let provider: ProviderStatus
    let store: ProviderSignInStore
    @Environment(\.heronTheme) private var theme

    var body: some View {
        if store.providerID != provider.id {
            Button("Sign in") { Task { await store.begin(provider.id) } }
                .buttonStyle(HButtonStyle(.secondary))
                .disabled(store.isOpen)
                .help(store.isOpen ? "Finish or cancel the other sign-in first." : "Opens the sign-in page in your browser")
                .accessibilityLabel("Sign in to \(provider.displayName)")
        }
    }
}

/// Under the row: the open sign-in and its steps, or why the last one did not work.
struct ProviderSignInSteps: View {
    let provider: ProviderStatus
    @Bindable var store: ProviderSignInStore
    @Environment(\.heronTheme) private var theme

    /// The browser page belongs to this company.
    private var company: String { provider.id == "codex-cli" ? "ChatGPT" : "Claude" }

    var body: some View {
        if store.providerID == provider.id {
            VStack(alignment: .leading, spacing: Spacing.s2) { steps }
                .font(HeronFont.body)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(Spacing.s3)
                .background(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).fill(theme.raised))
                .accessibilityElement(children: .contain)
        } else if let problem = store.problems[provider.id] {
            trouble(problem)
        }
    }

    @ViewBuilder private var steps: some View {
        switch store.progress?.phase ?? "" {
        case "waiting":
            Text("Sign in on \(company)'s page in your browser, then come back here.")
                .foregroundStyle(theme.ink).fixedSize(horizontal: false, vertical: true)
            if store.progress?.takesCode == true {
                Text("Only if the page shows you a code, paste it here.").font(HeronFont.callout).foregroundStyle(theme.ink2)
                HStack(spacing: Spacing.s2) {
                    TextField("Code from the page", text: $store.code).textFieldStyle(.roundedBorder).font(HeronFont.body)
                        .frame(maxWidth: 280)
                        .onSubmit { Task { await store.sendCode() } }
                    Button("Continue") { Task { await store.sendCode() } }
                        .buttonStyle(HButtonStyle(.secondary)).disabled(!store.canSendCode)
                }
            }
            if let problem = store.problems[provider.id] { trouble(problem) }
            HStack(spacing: Spacing.s3) {
                if let page = store.progress?.url.flatMap(URL.init(string:)) {
                    Link("Open the page again", destination: page).font(HeronFont.body)
                }
                cancel
            }
        case "checking":
            working("Checking the sign-in…")
        default:
            working("Opening \(company)'s page in your browser…")
            cancel
        }
    }

    private var cancel: some View {
        Button("Cancel") { Task { await store.cancel() } }.buttonStyle(HButtonStyle(.link))
            .accessibilityLabel("Cancel the sign-in to \(provider.displayName)")
    }

    private func working(_ text: String) -> some View {
        HStack(spacing: Spacing.s2) {
            ProgressView().controlSize(.small).accessibilityHidden(true)
            Text(text).foregroundStyle(theme.ink)
        }
    }

    private func trouble(_ text: String) -> some View {
        Text(text).font(HeronFont.callout).foregroundStyle(theme.danger).fixedSize(horizontal: false, vertical: true)
    }
}
