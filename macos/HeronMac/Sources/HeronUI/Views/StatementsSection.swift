import SwiftUI
import UniformTypeIdentifiers
import HeronCore

/// Money in and out of the owner's bank and e-wallet accounts, from statements they added.
struct StatementsSection: View {
    let model: AppModel
    @Bindable var store: BillsStore
    let list: StatementList
    @Environment(\.heronTheme) private var theme
    @State private var picksFile = false
    @State private var removing: StatementAccount?

    var body: some View {
        SectionLabel("Statements")
        Text("See what came in and went out of your Philippine bank and e-wallet accounts, such as GCash, Maya, BDO or BPI. Add the PDF or CSV they send you.")
            .foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true).frame(maxWidth: BillsView.words, alignment: .leading)
        if let problem = list.problem { Text(problem).foregroundStyle(theme.danger) }
        ForEach(list.accounts) { account in
            StatementCard(store: store, account: account) { removing = account }
        }
        if let mail = list.mail { fromMail(mail) }
        adding
            .confirmationDialog("Remove \(removing?.name ?? "this account") and all its payments from Heron?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing) { account in
                Button("Remove", role: .destructive) { Task { await store.removeStatements(account) } }
            }
    }

    /// The switch and the passwords are where the bank is connected.
    private func fromMail(_ mail: StatementMail) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Spacing.s3) {
            Text(mail.lockedText ?? (mail.on ? "Heron adds the statements in your mail by itself." : "Heron can also find the statements in your mail."))
                .foregroundStyle(mail.lockedText == nil ? theme.ink2 : theme.waiting).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button(mail.lockedText == nil ? "Open Connectors" : "Enter passwords") { model.openSettings(.connections) }
            .buttonStyle(HButtonStyle(.secondary)).accessibilityHint("Opens Philippine banks and e-wallets in Connectors")
        }
        .heronCard()
    }

    private var adding: some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            field("Password, if the file is locked") { SecureField("", text: $store.statementPassword).accessibilityLabel("Password, if the file is locked") }
            note("The mail with your statement says how its password is made. For GCash it’s your last name in small letters and the last 4 digits of your number. Never type your MPIN, a one-time code or your bank sign-in here.")
            field("Account name, if Heron can’t tell") { TextField("BDO savings", text: $store.statementAccount).accessibilityLabel("Account name, if Heron can’t tell") }
            Button(store.addingStatement ? "Reading the statement…" : "Choose a statement…") { picksFile = true }
                .buttonStyle(HButtonStyle(.secondary)).disabled(store.addingStatement)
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
        Text(text).font(HeronFont.callout).foregroundStyle(theme.ink3).fixedSize(horizontal: false, vertical: true).frame(maxWidth: BillsView.words, alignment: .leading)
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
