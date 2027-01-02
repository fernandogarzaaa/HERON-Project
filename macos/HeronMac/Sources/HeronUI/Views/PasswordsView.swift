import SwiftUI
import UniformTypeIdentifiers
import HeronCore

/// The logins Heron can sign in to websites with: import an export, add one by hand, change or remove one.
struct PasswordsView: View {
    @Bindable var model: AppModel
    @Environment(\.heronTheme) private var theme
    @Environment(\.openSettings) private var openSettings

    private var store: PasswordsStore { model.passwords }

    var body: some View {
        ScreenScaffold(loading: !store.hasLoaded, failure: store.loadError, isEmpty: !store.hasLoaded, empty: EmptyView()) {
            VStack(alignment: .leading, spacing: Spacing.s4) {
                VStack(alignment: .leading, spacing: Spacing.s1) {
                    Text(PasswordsCopy.intro).foregroundStyle(theme.ink2)
                    Text(PasswordsCopy.kept).font(HeronFont.callout).foregroundStyle(theme.ink3)
                }
                .fixedSize(horizontal: false, vertical: true)
                if let problem = store.list.vault.problem { PasswordsProblem(text: problem) }
                if !store.list.vault.available {
                    PasswordsProblem(text: "Heron can't reach this Mac's Keychain, so it can't keep passwords.")
                } else if store.offer != nil {
                    ImportPreview(store: store)
                } else {
                    ImportBox(store: store)
                    if store.isEditing {
                        LoginForm(store: store)
                    } else {
                        Button("Add a login by hand") { store.startAdding() }.buttonStyle(HButtonStyle(.secondary))
                    }
                }
                if store.offer == nil { logins }
                if store.linkedCount > 0 {
                    HStack(spacing: Spacing.s2) {
                        Text("\(store.linkedCount) more linked from the Keychain or 1Password.").font(HeronFont.callout).foregroundStyle(theme.ink2)
                        Button("Show in Settings") { model.openSettings(.permissions); openSettings() }.buttonStyle(HButtonStyle(.link))
                    }
                }
            }
        }
        .task { await store.load() }
        .onDisappear { store.endEditing() }
        .confirmationDialog("Remove this login?", isPresented: Binding(get: { store.pendingRemoval != nil }, set: { if !$0 { store.pendingRemoval = nil } }),
                            presenting: store.pendingRemoval) { _ in
            Button("Remove", role: .destructive) { Task { await store.confirmRemoval() } }
            Button("Cancel", role: .cancel) { store.pendingRemoval = nil }
        } message: { login in
            Text("Heron deletes the login for \(login.host) from its vault. Your account on the site stays as it is.")
        }
    }

    @ViewBuilder private var logins: some View {
        SectionLabel("Saved logins")
        if let error = store.error { PasswordsProblem(text: error) }
        if store.ours.isEmpty {
            Text("None yet. Without one, Heron hands you the browser to sign in yourself.").foregroundStyle(theme.ink3)
        } else {
            if store.showsSearch {
                TextField("Search", text: Bindable(store).search).textFieldStyle(.roundedBorder).frame(maxWidth: 280)
                    .accessibilityLabel("Search saved logins")
            }
            if store.shown.isEmpty { Text("No login matches.").foregroundStyle(theme.ink3) }
            LazyVStack(spacing: 0) {
                ForEach(store.shown) { login in
                    LoginRow(store: store, login: login)
                    RowDivider()
                }
            }
        }
    }
}

private struct PasswordsProblem: View {
    let text: String
    @Environment(\.heronTheme) private var theme
    var body: some View {
        Text(text).font(HeronFont.callout).foregroundStyle(theme.danger).fixedSize(horizontal: false, vertical: true)
    }
}

private struct LoginRow: View {
    @Bindable var store: PasswordsStore
    let login: StoredLogin
    @Environment(\.heronTheme) private var theme

    var body: some View {
        HStack(spacing: Spacing.s2) {
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: Spacing.s2) {
                    Text(login.host).foregroundStyle(theme.ink)
                    if !login.opens { HTag("Can't be opened", tone: .danger) }
                }
                Text([login.vault.username ?? "", login.label == login.host ? "" : login.label].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(HeronFont.callout).foregroundStyle(theme.ink2)
            }
            .lineLimit(1)
            Spacer()
            Button("Change") { store.startChanging(login) }.buttonStyle(HButtonStyle(.secondary)).disabled(!login.opens)
                .accessibilityLabel("Change the login for \(login.host)")
            Button("Remove") { store.pendingRemoval = login }.buttonStyle(HButtonStyle(.secondary))
                .accessibilityLabel("Remove the login for \(login.host)")
        }
        .padding(.vertical, Spacing.s2)
        .disabled(store.isBusy)
    }
}

private struct LoginForm: View {
    @Bindable var store: PasswordsStore
    @Environment(\.heronTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            Text(store.editing.map { "Change the login for \($0.host)" } ?? "Add a login")
                .font(HeronFont.body.weight(.semibold)).foregroundStyle(theme.ink)
            Grid(alignment: .leading, horizontalSpacing: Spacing.s3, verticalSpacing: Spacing.s2) {
                row("Website") { TextField("github.com", text: $store.site) }
                row("Username") { TextField("Email or username", text: $store.username) }
                row("Password") { SecureField(store.editing == nil ? "" : "Leave empty to keep it", text: $store.password) }
                row("Name") { TextField("Optional, such as Work GitHub", text: $store.label) }
            }
            .textFieldStyle(.roundedBorder)
            if let error = store.formError { PasswordsProblem(text: error) }
            HStack(spacing: Spacing.s2) {
                Button("Save login") { Task { await store.save() } }.buttonStyle(HButtonStyle(.primary)).disabled(!store.canSave)
                Button("Cancel") { store.endEditing() }.buttonStyle(HButtonStyle(.secondary))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .heronCard()
        .onSubmit { Task { await store.save() } }
    }

    private func row(_ name: String, @ViewBuilder field: () -> some View) -> some View {
        GridRow {
            Text(name).foregroundStyle(theme.ink2)
            field().accessibilityLabel(name)
        }
    }
}

/// Where an export is dropped, and what is left to do with it after the import.
private struct ImportBox: View {
    @Bindable var store: PasswordsStore
    @State private var isDropTarget = false
    @State private var picksFile = false
    @Environment(\.heronTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s3) {
            if store.importNote != nil || store.leftover != nil { finished }
            VStack(spacing: Spacing.s2) {
                Image(systemName: "key").font(HeronFont.plain(.title2)).foregroundStyle(theme.ink2).accessibilityHidden(true)
                Text("Drop a password export here").font(HeronFont.body.weight(.semibold)).foregroundStyle(theme.ink)
                Text("From Safari, Apple Passwords, Chrome, Edge, Firefox, 1Password, Bitwarden, LastPass, Dashlane, Proton Pass, NordPass or KeePassXC. \(PasswordsCopy.plain)")
                    .font(HeronFont.callout).foregroundStyle(theme.ink2).multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true).frame(maxWidth: 520)
                Button("Choose a file…") { picksFile = true }.buttonStyle(HButtonStyle(.secondary)).disabled(store.isBusy)
            }
            .frame(maxWidth: .infinity)
            .padding(Spacing.s5)
            .background(RoundedRectangle(cornerRadius: Radius.card, style: .continuous).fill(isDropTarget ? theme.raised : theme.surface))
            .overlay(RoundedRectangle(cornerRadius: Radius.card, style: .continuous)
                .strokeBorder(isDropTarget ? theme.accent : theme.ink3, style: StrokeStyle(lineWidth: 1, dash: [6, 4])))
            .contentShape(Rectangle())
            .dropDestination(for: URL.self) { urls, _ in
                let files = urls.filter(\.isFileURL)
                guard !files.isEmpty else { return false }
                Task { await store.take(files) }
                return true
            } isTargeted: { isDropTarget = $0 }
            .fileImporter(isPresented: $picksFile, allowedContentTypes: [.item]) { result in
                if case .success(let file) = result { Task { await store.take([file]) } }
            }
            if let error = store.importError { PasswordsProblem(text: error) }
        }
    }

    private var finished: some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            if let note = store.importNote {
                Text(note).foregroundStyle(theme.ink).fixedSize(horizontal: false, vertical: true)
            }
            if let file = store.leftover {
                Text(PasswordsCopy.leftover(file.name)).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: Spacing.s2) {
                    Button("Delete the file") { Task { await store.deleteExport() } }.buttonStyle(HButtonStyle(.danger))
                    Button("Keep it") { store.keepExport() }.buttonStyle(HButtonStyle(.secondary))
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .heronCard()
    }
}

/// What is in the export. Nothing is saved until the owner says so.
private struct ImportPreview: View {
    @Bindable var store: PasswordsStore
    @Environment(\.heronTheme) private var theme

    private func rows(_ state: String) -> [PasswordImport.Row] { store.offer?.rows.filter { $0.state == state } ?? [] }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s3) {
            if let offer = store.offer {
                Text("Choose what to save").font(HeronFont.body.weight(.semibold)).foregroundStyle(theme.ink)
                Text(PasswordsCopy.found(offer)).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
            }
            buttons
            LazyVStack(alignment: .leading, spacing: Spacing.s2) {
                group("New", "new")
                group("Replace the saved password", "changed")
                group("Already saved", "saved")
                group("Heron can't use these", "skipped")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .heronCard()
    }

    private var buttons: some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            HStack(spacing: Spacing.s2) {
                Button("Save \(store.ticked.count) \(store.ticked.count == 1 ? "login" : "logins")") { Task { await store.saveImport() } }
                    .buttonStyle(HButtonStyle(.primary)).disabled(store.ticked.isEmpty || store.isBusy)
                Button("Don't save any") { Task { await store.cancelImport() } }.buttonStyle(HButtonStyle(.secondary)).disabled(store.isBusy)
            }
            if let error = store.importError { PasswordsProblem(text: error) }
        }
    }

    @ViewBuilder private func group(_ title: String, _ state: String) -> some View {
        let rows = rows(state)
        if !rows.isEmpty {
            HStack {
                SectionLabel("\(title) (\(rows.count))")
                Spacer()
                if rows[0].canSave {
                    let all = rows.allSatisfy { store.ticked.contains($0.row) }
                    Button(all ? "Untick all" : "Tick all") { store.setAll(state, !all) }.buttonStyle(HButtonStyle(.link))
                }
            }
            ForEach(rows) { row in line(row) }
        }
    }

    @ViewBuilder private func line(_ row: PasswordImport.Row) -> some View {
        let name = [row.site.isEmpty ? row.title : row.site, row.username].filter { !$0.isEmpty }.joined(separator: " · ")
        if row.canSave {
            HCheckbox(isOn: Binding(get: { store.ticked.contains(row.row) }, set: { store.setTicked(row, $0) }), label: name)
        } else {
            VStack(alignment: .leading, spacing: 1) {
                Text(name).foregroundStyle(theme.ink2)
                if let note = row.note { Text(note).font(HeronFont.callout).foregroundStyle(theme.ink3) }
            }
        }
    }
}
