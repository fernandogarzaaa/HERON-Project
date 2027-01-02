import SwiftUI
import HeronCore

/// The owner's Philippine banks and e-wallets among the other connections: what Heron finds in their mail, and the
/// sheet with the switch and the passwords. The accounts themselves are on the Money page.
struct StatementsConnector: View {
    let model: AppModel
    @Environment(\.heronTheme) private var theme
    @State private var isOpen = false

    private var mail: StatementMail? { model.bills.list.statements?.mail }

    var body: some View {
        HStack(spacing: Spacing.s3) {
            Image(systemName: "building.columns").foregroundStyle(theme.accent).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: Spacing.s1) {
                Text("Philippine banks and e-wallets").font(HeronFont.body.weight(.semibold)).foregroundStyle(theme.ink)
                Text("GCash, Maya, BDO, BPI and 15 more, from the statements they mail you. Heron never signs in to your bank.")
                    .font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
                if let locked = mail?.lockedText {
                    Text(locked).font(HeronFont.callout).foregroundStyle(theme.waiting)
                } else if mail?.on == true {
                    Text("On").font(HeronFont.callout).foregroundStyle(theme.ink2)
                }
            }
            Spacer(minLength: 0)
            Button(mail?.on == true ? "Open…" : "Connect…") { isOpen = true }
                .buttonStyle(HButtonStyle(.secondary)).accessibilityLabel(mail?.on == true ? "Open Philippine banks and e-wallets" : "Connect Philippine banks and e-wallets")
        }
        .heronCard()
        .task { await model.bills.load() }
        // A password that was typed does not stay behind in a closed sheet.
        .sheet(isPresented: $isOpen, onDismiss: { model.bills.filePasswords = [:] }) { StatementsConnectorSheet(store: model.bills) }
    }
}

struct StatementsConnectorSheet: View {
    let store: BillsStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.heronTheme) private var theme

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Philippine banks and e-wallets").font(HeronFont.title2).accessibilityAddTraits(.isHeader)
                Spacer()
                Button("Done") { dismiss() }.buttonStyle(HButtonStyle(.secondary)).keyboardShortcut(.cancelAction)
            }
            .padding(Spacing.s4)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: Spacing.s4) {
                    if let mail = store.list.statements?.mail {
                        StatementMailCard(store: store, mail: mail)
                        Text("Your accounts, with the money in and out of each month, are on the Money page. You can add a file there yourself too.")
                            .foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
                    } else if let problem = store.loadError {
                        Text(problem).foregroundStyle(theme.danger).fixedSize(horizontal: false, vertical: true)
                        Button("Try again") { Task { await store.load() } }.buttonStyle(HButtonStyle(.secondary))
                    } else if store.hasLoaded {
                        Text("Statements can’t be read right now.").foregroundStyle(theme.ink2)
                    } else {
                        SkeletonRows(count: 2)
                    }
                }
                .padding(Spacing.s4).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(width: 560, height: 460)
    }
}

/// Statements that come by mail: the switch, what waits for a password, and what was left.
private struct StatementMailCard: View {
    @Bindable var store: BillsStore
    let mail: StatementMail
    @Environment(\.heronTheme) private var theme

    private var status: String? {
        if !mail.ready { return "Connect Gmail, Outlook or another mailbox under Connectors first. The Mail app alone is not enough, because Heron can’t see its attached files." }
        if let note = store.mailNote { return note }
        guard mail.on else { return nil }
        if !mail.note.isEmpty { return mail.note }
        return mail.lookedAt > 0 ? "Last looked \(sent(mail.lookedAt))." : "The first look starts within a few minutes."
    }

    private func sent(_ at: Int) -> String {
        Date(timeIntervalSince1970: Double(at)).formatted(date: .abbreviated, time: .shortened)
    }

    private func note(_ text: String) -> some View {
        Text(text).font(HeronFont.callout).foregroundStyle(theme.ink3).fixedSize(horizontal: false, vertical: true)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            HCheckbox(isOn: Binding(get: { mail.on }, set: { on in Task { await store.setStatementsFromMail(on) } }), label: "Add statements from my mail")
                .disabled(store.saving || (!mail.on && !mail.ready))
            note("Heron looks through the last 13 months for PDF and CSV files from banks and e-wallets such as GCash, Maya, BDO, BPI, Metrobank, UnionBank and Landbank. It opens one only when your mail server confirmed the sender. No AI sees these mails or files.")
            if let error = store.settingsError { Text(error).foregroundStyle(theme.danger).fixedSize(horizontal: false, vertical: true) }
            if let status { Text(status).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true) }
            ForEach(mail.waiting) { locked($0) }
            if !mail.left.isEmpty {
                DisclosureGroup("Files Heron did not add") {
                    VStack(alignment: .leading, spacing: Spacing.s2) {
                        ForEach(mail.left) { file in
                            HStack(alignment: .firstTextBaseline, spacing: Spacing.s2) {
                                note("\(file.bank), \(sent(file.at)): \(file.why)")
                                Spacer(minLength: 0)
                                Button("Hide") { Task { await store.dismissStatement(file) } }
                                    .buttonStyle(HButtonStyle(.secondary)).disabled(store.saving).accessibilityLabel("Hide the file from \(file.bank)")
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading).heronCard()
    }

    private func locked(_ waiting: StatementsWaiting) -> some View {
        let files = waiting.files == 1 ? "1 statement" : "\(waiting.files) statements"
        let bank = waiting.bank
        let opening = store.openingStatements == bank
        return VStack(alignment: .leading, spacing: Spacing.s1) {
            Text("\(bank): \(files) locked").font(HeronFont.body.weight(.semibold)).foregroundStyle(theme.ink)
            note("The newest came on \(sent(waiting.at)). That mail says how the password is made.")
            Text("Password of the file, not of your account").foregroundStyle(theme.ink2)
            HStack(spacing: Spacing.s2) {
                SecureField("", text: Binding(get: { store.filePasswords[bank] ?? "" }, set: { store.filePasswords[bank] = $0 }))
                    .textFieldStyle(.roundedBorder).frame(maxWidth: 280).accessibilityLabel("Password of the \(bank) file")
                    .onSubmit { Task { await store.openStatements(bank) } }
                Button(opening ? "Opening…" : "Open") { Task { await store.openStatements(bank) } }
                    .buttonStyle(HButtonStyle(.primary)).disabled(store.openingStatements != nil || (store.filePasswords[bank] ?? "").isEmpty)
                    .accessibilityLabel("Open \(files) from \(bank)")
            }
            if let problem = store.fileProblems[bank] { Text(problem).foregroundStyle(theme.danger).fixedSize(horizontal: false, vertical: true) }
        }
        .padding(.top, Spacing.s2)
    }
}
