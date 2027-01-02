import SwiftUI
import HeronCore

/// Settings, Connections: Teams and the other Microsoft apps, for several work and personal accounts.
struct MicrosoftSection: View {
    let store: MicrosoftStore
    /// Holds the app registration, which the mail sign-in uses too.
    let settings: SettingsStore
    @Environment(\.heronTheme) private var theme
    @Environment(\.heronURLOpener) private var opener
    @State private var picking: Picking?
    @State private var leaving: MicrosoftAccount?
    @State private var showsSetUp = false
    @State private var copied = false

    /// What the sheet is open for: a new account, or other apps for a known one.
    struct Picking: Identifiable {
        var account: MicrosoftAccount?
        var id: String { account?.id ?? "new" }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            SectionLabel("Microsoft apps")
            Text("Teams, OneDrive, SharePoint, the Outlook calendar, To Do and OneNote. Connect work and personal accounts side by side. Every answer and every approval says which account it is about. Outlook mail is connected above.")
                .font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
            if let error = store.loadError {
                HStack {
                    Text(error).font(HeronFont.callout).foregroundStyle(theme.danger).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button("Retry") { Task { await store.load() } }.buttonStyle(HButtonStyle(.secondary))
                }
            }
            if store.hasLoaded, store.loadError == nil || !store.list.parts.isEmpty {
                RowGroup {
                    ForEach(store.list.accounts) { account in
                        row(account)
                        RowDivider()
                    }
                    footer
                }
            }
        }
        .task { await store.load() }
        .sheet(item: $picking) { picking in
            MicrosoftPartsSheet(store: store, account: picking.account) { parts, personal in
                store.signIn(parts: parts, account: picking.account?.id, personal: personal) { opener.open($0) }
            }
        }
        .sheet(isPresented: $showsSetUp, onDismiss: { Task { await store.load() } }) {
            SignInAppSheet(provider: .microsoft, store: settings, current: settings.provider(.microsoft).ownClientID)
        }
        .confirmationDialog("Disconnect \(leaving?.label ?? "")?", isPresented: Binding(get: { leaving != nil }, set: { if !$0 { leaving = nil } }), presenting: leaving) { account in
            Button("Disconnect", role: .destructive) { Task { await store.disconnect(account) } }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Heron forgets this sign-in and the names of its chats. Nothing changes in your Microsoft apps. Microsoft keeps listing Heron as allowed until you remove it there.")
        }
    }

    private func row(_ account: MicrosoftAccount) -> some View {
        let busy = store.busy.contains(account.id)
        return VStack(alignment: .leading, spacing: Spacing.s2) {
            HStack(spacing: Spacing.s2) {
                Text(account.label).foregroundStyle(theme.ink)
                HTag(account.kind)
                if account.signedOut { HTag("Signed out", tone: .waiting) }
                Spacer(minLength: Spacing.s3)
                Button(account.signedOut ? "Sign in again…" : "Change apps…") { picking = Picking(account: account) }
                    .buttonStyle(HButtonStyle(.secondary)).disabled(store.waiting || busy)
                    .accessibilityLabel("\(account.signedOut ? "Sign in again to" : "Change apps of") \(account.label), \(account.kind)")
                Button("Disconnect") { leaving = account }
                    .buttonStyle(HButtonStyle(.secondary)).disabled(busy)
                    .accessibilityLabel("Disconnect \(account.label), \(account.kind)")
            }
            Text(store.titles(account)).font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
            Toggle("Use in conversations", isOn: Binding(get: { account.look }, set: { on in Task { await store.setLook(account, on) } }))
                .disabled(busy).accessibilityLabel("Use \(account.label), \(account.kind), in conversations")
            Text("Heron then looks things up here when you ask for something. It asks before it sends or adds anything, unless you chose \"Always allow\" for that.")
                .font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
            if account.parts.contains("chats") {
                Toggle("Tell me once a day about unread Teams chats", isOn: Binding(get: { account.notice }, set: { on in Task { await store.setNotice(account, on) } }))
                    .disabled(busy).accessibilityLabel("Tell me once a day about unread Teams chats of \(account.label)")
                Text("Microsoft lets apps like Heron check Teams for news only once a day. Keep notifications on in Teams for anything urgent.")
                    .font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, Spacing.s4).padding(.vertical, 10)
    }

    private var copyAdminMessage: some View {
        Button {
            guard let message = store.adminMessage else { return }
            NSPasteboard.general.clearContents()
            copied = NSPasteboard.general.setString(message, forType: .string)
        } label: {
            Label(copied ? "Copied" : "Copy message for your administrator", systemImage: copied ? "checkmark" : "doc.on.doc")
        }
        .buttonStyle(HButtonStyle(.secondary))
        .task(id: copied) {
            guard copied else { return }
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            copied = false
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: Spacing.s1) {
            if store.waiting {
                HStack(spacing: Spacing.s3) {
                    Image(systemName: "hourglass").foregroundStyle(theme.accent).accessibilityHidden(true)
                    Text(SourceCopy.waitingForSignIn).font(HeronFont.callout).foregroundStyle(theme.ink2)
                    Spacer(minLength: Spacing.s3)
                    Button("Cancel") { store.cancel() }.buttonStyle(HButtonStyle(.secondary))
                }
                if store.adminMessage != nil {
                    Text("Does Microsoft say that an administrator has to approve Heron? Send them the message below. Connect again once they have approved it.")
                        .font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
                    copyAdminMessage
                }
            } else if store.list.clientReady {
                Button(store.list.accounts.isEmpty ? "Connect a Microsoft account…" : "Add another Microsoft account…") { picking = Picking() }
                    .buttonStyle(HButtonStyle(store.list.accounts.isEmpty ? .primary : .secondary)).disabled(store.isFull)
                if store.isFull {
                    Text("Heron connects up to \(store.list.maxAccounts) Microsoft accounts here. Disconnect one to add another.")
                        .font(HeronFont.callout).foregroundStyle(theme.ink3).fixedSize(horizontal: false, vertical: true)
                }
            } else {
                Text("Heron needs an app registration at Microsoft first. One is enough for all your accounts, and for Outlook mail.")
                    .font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
                Button(SourceCopy.setUpSignIn(.microsoft) + "…") { showsSetUp = true }.buttonStyle(HButtonStyle(.link))
            }
            if let note = store.note {
                Text(note).font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
            }
            if let problem = store.problem {
                Text(problem).font(HeronFont.callout).foregroundStyle(theme.danger).fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel("Microsoft apps: \(problem)")
                if !store.waiting, store.adminMessage != nil { copyAdminMessage }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, Spacing.s4).padding(.vertical, 10)
    }
}

/// Which kind of account, and which apps of it.
struct MicrosoftPartsSheet: View {
    let store: MicrosoftStore
    let account: MicrosoftAccount?
    let onContinue: ([String], _ personal: Bool) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.heronTheme) private var theme
    @State private var personal: Bool
    @State private var picked: Set<String>

    init(store: MicrosoftStore, account: MicrosoftAccount?, onContinue: @escaping ([String], _ personal: Bool) -> Void) {
        self.store = store
        self.account = account
        self.onContinue = onContinue
        _personal = State(initialValue: account?.personal ?? false)
        _picked = State(initialValue: Set(account?.parts ?? []))
    }

    private var offered: [MicrosoftPart] { store.parts(personal: personal) }
    private var chosen: [String] { offered.map(\.id).filter(picked.contains) }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s4) {
            Text(account.map { "Apps of \($0.label)" } ?? "Connect a Microsoft account")
                .font(HeronFont.title2).foregroundStyle(theme.ink).accessibilityAddTraits(.isHeader)
            if account == nil {
                Picker("Kind of account", selection: $personal) {
                    Text("Work or school").tag(false)
                    Text("Personal").tag(true)
                }
                .pickerStyle(.segmented)
            }
            Text(personal
                 ? "Microsoft offers Teams and SharePoint to apps for work and school accounts only."
                 : "Most organizations want an administrator to approve Heron first. Heron then has a message ready that you can send them. Pick only what you need: they are asked about all of it at once.")
                .font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: Spacing.s3) {
                ForEach(offered) { part in
                    VStack(alignment: .leading, spacing: 1) {
                        HCheckbox(isOn: Binding(get: { picked.contains(part.id) }, set: { on in if on { picked.insert(part.id) } else { picked.remove(part.id) } }), label: part.title)
                        Text(personal ? part.about : part.about + " " + part.approvalText)
                            .font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
                            .padding(.leading, 16 + Spacing.s2)
                    }
                }
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.buttonStyle(HButtonStyle(.secondary)).keyboardShortcut(.cancelAction)
                Button("Continue in browser") {
                    let parts = chosen
                    dismiss()
                    onContinue(parts, personal)
                }
                .buttonStyle(HButtonStyle(.primary)).disabled(chosen.isEmpty).keyboardShortcut(.defaultAction)
            }
        }
        .padding(Spacing.s6)
        .frame(width: 480, alignment: .leading)
        .background(theme.surface)
    }
}
