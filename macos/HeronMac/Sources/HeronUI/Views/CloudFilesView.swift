import SwiftUI
import HeronCore

struct CloudFilesView: View {
    @State private var store: CloudFilesStore
    @Environment(\.heronTheme) private var theme
    @Environment(\.heronURLOpener) private var opener
    let onBack: () -> Void

    init(client: any CoreClientProtocol, onBack: @escaping () -> Void) {
        _store = State(initialValue: CloudFilesStore { try await client.cloudFiles($0) })
        self.onBack = onBack
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s4) {
            HStack {
                Text("Cloud files").font(HeronFont.title2).foregroundStyle(theme.ink).accessibilityAddTraits(.isHeader)
                Spacer()
                Button("Back to folders", action: onBack).buttonStyle(HButtonStyle(.secondary))
                    .keyboardShortcut(.cancelAction)
            }
            switch store.phase {
            case .setup: setup
            case .signingIn:
                HStack {
                    ProgressView().controlSize(.small)
                    Text("Finish signing in to \(store.name) in your browser. If you closed the tab, cancel here and try again.")
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button("Cancel", action: store.cancel).buttonStyle(HButtonStyle(.secondary))
                }
            case let .ready(account): search(account, busy: false)
            case let .loading(account): search(account, busy: true)
            }
            if let message = store.message {
                Text(verbatim: message).foregroundStyle(theme.danger).fixedSize(horizontal: false, vertical: true)
            }
            Text("Only the selected provider receives your search. Heron keeps results in memory and sends nothing to an AI model. Sessions last up to 30 minutes and end when you leave this view. You can revoke consent in the provider’s settings.")
                .font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
        }
        .padding(Spacing.s6)
        .frame(width: 540, alignment: .leading)
        .background(theme.surface)
        .onDisappear { store.clientSecret = ""; store.disconnect() }
    }

    private var setup: some View {
        VStack(alignment: .leading, spacing: Spacing.s3) {
            Picker("Provider", selection: Binding(get: { store.provider }, set: store.choose)) {
                Text("OneDrive").tag(OAuthProviderID.microsoft)
                Text("Google Drive").tag(OAuthProviderID.google)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            Text(store.provider == .microsoft
                 ? "Microsoft requires permission to read your files. Heron requests only names, dates and details needed to open an original. OneDrive can match words inside files."
                 : "Search My Drive and shared drives by the beginning of a file name. Google allows Heron to see file details. This permission excludes file contents.")
                .foregroundStyle(theme.ink).fixedSize(horizontal: false, vertical: true)
            Text("This sign-in uses your account email to identify the session. Your mail and calendar connections stay separate.")
                .font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
            TextField("Public file search client ID, if not bundled", text: $store.clientID)
                .textFieldStyle(.roundedBorder).autocorrectionDisabled()
            if store.provider == .google {
                SecureField("Its client secret", text: $store.clientSecret).textFieldStyle(.roundedBorder)
            }
            DisclosureGroup("How to set up file search") {
                Text(store.provider == .microsoft
                     ? "Use a dedicated Entra public desktop app that supports /common and your account type, with delegated Files.Read. Single-tenant apps need a different sign-in address. Ask your administrator if access is restricted. Add http://localhost/oauth/callback/files/microsoft as a desktop redirect. Enter only the application ID."
                     : "Use a dedicated Google desktop OAuth client with the Drive API enabled and loopback redirects allowed. Google restricts the drive.metadata.readonly scope. Your account may need test access or approval. Enter its client ID and client secret. Heron uses the secret for this sign-in only and doesn't save it.")
                    .font(HeronFont.callout).foregroundStyle(theme.ink2).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Toggle("Allow \(store.name) file search for this session", isOn: $store.consent)
                .toggleStyle(.checkbox)
            Button("Continue to \(store.provider.displayName)…") { store.connect(opener) }
                .buttonStyle(HButtonStyle(.secondary)).disabled(!store.consent)
        }
    }

    private func search(_ account: String, busy: Bool) -> some View {
        VStack(alignment: .leading, spacing: Spacing.s3) {
            HStack {
                Text(verbatim: "\(store.name) · \(account)")
                    .lineLimit(1).truncationMode(.middle).foregroundStyle(theme.ink).privacySensitive()
                Spacer()
                Button("Disconnect", action: store.disconnect).buttonStyle(HButtonStyle(.secondary))
            }
            HStack {
                TextField(store.provider == .microsoft ? "Search OneDrive" : "Beginning of a file name", text: $store.query)
                    .textFieldStyle(.roundedBorder).autocorrectionDisabled()
                    .onSubmit { store.search() }.disabled(busy).privacySensitive()
                if busy {
                    ProgressView().controlSize(.small)
                    Button("Cancel", action: store.cancel).buttonStyle(HButtonStyle(.secondary))
                } else {
                    Button("Search", action: store.search).buttonStyle(HButtonStyle(.primary)).disabled(!store.canSearch)
                }
            }
            if store.query.unicodeScalars.count > 160 {
                Text("Use up to 160 characters.").foregroundStyle(theme.danger)
            }
            if store.searched {
                if store.files.isEmpty {
                    if !store.incomplete {
                        Text(store.cursor == nil ? "No matching files." : "No matching files on this page.")
                            .foregroundStyle(theme.ink2)
                    }
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: Spacing.s2) {
                            ForEach(store.files) { file in
                                HStack(spacing: Spacing.s3) {
                                    Image(systemName: file.folder ? "folder" : "doc").foregroundStyle(theme.ink2)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(verbatim: file.name).lineLimit(2).truncationMode(.middle)
                                        if let modified = file.modified {
                                            Text(Date(timeIntervalSince1970: TimeInterval(modified)), style: .date)
                                                .font(HeronFont.callout).foregroundStyle(theme.ink2)
                                        }
                                    }
                                    Spacer(minLength: Spacing.s2)
                                    Button("Open original") { store.open(file, using: opener) }
                                        .buttonStyle(HButtonStyle(.secondary)).disabled(busy)
                                        .accessibilityLabel("Open \(file.name) in \(store.name)")
                                }
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }.frame(maxHeight: 255).privacySensitive()
                }
                if store.cursor != nil {
                    Button("Load more", action: store.more).buttonStyle(HButtonStyle(.link)).disabled(busy)
                }
                if store.incomplete {
                    Text("Results may be incomplete. Try a more specific search or check \(store.name) directly.")
                        .font(HeronFont.callout).foregroundStyle(theme.ink2)
                }
                if store.openedWithoutKey {
                    Text("Heron removed the sharing key to keep it out of your browser history. If Google Drive asks for access, use the link the owner shared with you.")
                        .font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}
