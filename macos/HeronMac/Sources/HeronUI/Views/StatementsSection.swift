import SwiftUI
import UniformTypeIdentifiers
import HeronCore

/// Money in and out of the owner's bank and e-wallet accounts, from statements they added.
struct StatementsSection: View {
    @Bindable var store: BillsStore
    let list: StatementList
    @Environment(\.heronTheme) private var theme
    @State private var picksFile = false
    @State private var removing: StatementAccount?

    var body: some View {
        SectionLabel("Statements")
        Text("See what came in and went out of your Philippine bank and e-wallet accounts, such as GCash, Maya, BDO or BPI. Add the PDF or CSV they send you.")
            .foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
        if let problem = list.problem { Text(problem).foregroundStyle(theme.danger) }
        ForEach(list.accounts) { account in
            StatementCard(store: store, account: account) { removing = account }
        }
        if let mail = list.mail { StatementMailCard(store: store, mail: mail) }
        adding
            .confirmationDialog("Remove \(removing?.name ?? "this account") and all its payments from Heron?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing) { account in
                Button("Remove", role: .destructive) { Task { await store.removeStatements(account) } }
            }
    }

    private var adding: some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            field("Password, if the file is locked") { SecureField("", text: $store.statementPassword).accessibilityLabel("Password, if the file is locked") }
            note("The mail with your statement says how its password is made. For GCash it’s your last name in small letters and the last 4 digits of your number. Never type your MPIN, a one-time code or your bank sign-in here.")
            field("Account name, if Heron can’t tell") { TextField("BDO savings", text: $store.statementAccount).accessibilityLabel("Account name, if Heron can’t tell") }
            Button(store.addingStatement ? "Reading the statement…" : "Choose a statement…") { picksFile = true }
                .buttonStyle(HButtonStyle(.primary)).disabled(store.addingStatement)
                .fileImporter(isPresented: $picksFile, allowedContentTypes: [.pdf, .commaSeparatedText, .tabSeparatedText]) { result in
                    if case .success(let file) = result { Task { await store.addStatement(file) } }
                }
            if let added = store.statementNote { Text(added).foregroundStyle(theme.ink).fixedSize(horizontal: false, vertical: true) }
            if let error = store.statementError { Text(error).foregroundStyle(theme.danger).fixedSize(horizontal: false, vertical: true) }
            note("The file is read on this Mac, without AI. Heron keeps its payments, encrypted, and not the file or its password.")
            HCheckbox(isOn: Binding(get: { list.inChat }, set: { on in Task { await store.setStatementsInChat(on) } }), label: "Let conversations use my statements")
                .disabled(store.saving)
            note("Then you can ask “How much did I spend with GCash in May?”. The payments and sums Heron looks up for that go to your AI model.")
        }
        .frame(maxWidth: .infinity, alignment: .leading).heronCard()
    }

    private func field(_ title: String, @ViewBuilder _ control: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: Spacing.s1) {
            Text(title).foregroundStyle(theme.ink2)
            control().textFieldStyle(.roundedBorder).frame(maxWidth: 280)
        }
    }

    private func note(_ text: String) -> some View {
        Text(text).font(HeronFont.callout).foregroundStyle(theme.ink3).fixedSize(horizontal: false, vertical: true)
    }
}

/// Statements that come by mail: the switch, what waits for a password, and what was left.
private struct StatementMailCard: View {
    @Bindable var store: BillsStore
    let mail: StatementMail
    @Environment(\.heronTheme) private var theme

    private var status: String? {
        if !mail.ready { return "Connect your mail in Settings › Connections first. The Mail app alone is not enough, because Heron can’t see its attached files." }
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

private struct StatementCard: View {
    let store: BillsStore
    let account: StatementAccount
    let remove: () -> Void
    @Environment(\.heronTheme) private var theme

    private var span: String {
        var parts: [String] = []
        if let from = account.from, let to = account.to { parts.append("Statements from \(BillDay.text(from)) to \(BillDay.text(to)).") }
        if account.unsure > 0 {
            let one = account.unsure == 1
            parts.append("Heron could not tell for \(account.unsure) \(one ? "payment" : "payments") if the money came in or went out. The sums leave \(one ? "it" : "them") out.")
        }
        return parts.joined(separator: " ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            Text(account.name).font(HeronFont.body.weight(.semibold)).foregroundStyle(theme.ink)
            Text(span).font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
            ForEach(account.months) { StatementMonthRow(store: store, account: account, month: $0) }
            Button("Remove", action: remove).buttonStyle(HButtonStyle(.secondary)).accessibilityLabel("Remove \(account.name)")
        }
        .frame(maxWidth: .infinity, alignment: .leading).heronCard()
    }
}

private struct StatementMonthRow: View {
    let store: BillsStore
    let account: StatementAccount
    let month: StatementMonth
    @Environment(\.heronTheme) private var theme
    @State private var isOpen = false

    private func amount(_ row: StatementRow) -> String {
        let sum = account.text(abs(row.cents))
        return row.sure ? "\(row.cents > 0 ? "in" : "out") \(sum)" : "in or out not known, \(sum)"
    }

    var body: some View {
        DisclosureGroup(isExpanded: $isOpen) {
            // A busy wallet has hundreds of payments in a month.
            LazyVStack(alignment: .leading, spacing: Spacing.s1) {
                ForEach(Array((store.statementRows[BillsStore.rowsKey(account, month)] ?? []).enumerated()), id: \.offset) { _, row in
                    Text("\(BillDay.text(row.day)): \(amount(row))\(row.what.isEmpty ? "" : ", \(row.what)")")
                        .font(HeronFont.callout).monospacedDigit().foregroundStyle(theme.ink2)
                        .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } label: {
            Text("\(month.title): \(account.text(month.moneyIn)) in, \(account.text(month.moneyOut)) out").monospacedDigit().foregroundStyle(theme.ink)
        }
        // Also when another file was added while it is open.
        .task(id: isOpen && store.statementRows[BillsStore.rowsKey(account, month)] == nil) {
            if isOpen { await store.loadRows(account, month) }
        }
    }
}
