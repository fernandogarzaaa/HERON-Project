import AppKit
import SwiftUI
import HeronText
import HeronCore

/// Subscriptions and bills: what renews, what got dearer, what is due, and the cancellation to send.
struct BillsView: View {
    @Bindable var model: AppModel
    @Environment(\.heronTheme) private var theme
    @State private var askingToForget = false

    /// Long lines are hard to read across a wide card.
    static let words: CGFloat = 600

    private var store: BillsStore { model.bills }

    var body: some View {
        ScreenScaffold(loading: !store.hasLoaded, failure: store.loadError, isEmpty: !store.hasLoaded, empty: EmptyView()) {
            VStack(alignment: .leading, spacing: Spacing.s4) {
                Text("Your subscriptions and regular bills, found in your mail: what renews, what costs more and what is due. Heron never pays, cancels or sends anything itself.")
                    .foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true).frame(maxWidth: Self.words, alignment: .leading)
                part("Needs a look", store.near)
                part("Is this yours?", store.unknown)
                SectionLabel("Subscriptions")
                if !store.list.aMonth.isEmpty {
                    Text("About \(store.list.aMonth.map(\.text).joined(separator: " and ")) a month.").foregroundStyle(theme.ink2)
                }
                if store.subscriptions.isEmpty { Text(none).foregroundStyle(theme.ink3).fixedSize(horizontal: false, vertical: true) }
                ForEach(store.subscriptions) { BillCard(model: model, store: store, bill: $0) }
                part("Bills", store.bills)
                if !store.ended.isEmpty {
                    DisclosureGroup("Cancelled") {
                        VStack(alignment: .leading, spacing: Spacing.s3) {
                            ForEach(store.ended) { BillCard(model: model, store: store, bill: $0) }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                if let statements = store.list.statements { StatementsSection(model: model, store: store, list: statements) }
                SectionLabel("Mail")
                mail
                CryptoSection(store: model.crypto) { model.openSettings(.connections) }
            }
        }
        .task { await store.load() }
        .confirmationDialog("Remove all bills and subscriptions found in your mail?", isPresented: $askingToForget) {
            Button("Remove all", role: .destructive) { Task { await store.forget() } }
        }
    }

    @ViewBuilder private func part(_ title: String, _ rows: [Bill]) -> some View {
        if !rows.isEmpty {
            SectionLabel(title)
            ForEach(rows) { BillCard(model: model, store: store, bill: $0) }
        }
    }

    private var none: String {
        if store.near.contains(where: { $0.subscription && $0.ended == nil }) { return "The others are listed above." }
        return store.list.on ? "None found yet." : "Turn on mail checks below to look for subscriptions."
    }

    private var mail: some View {
        let list = store.list
        return VStack(alignment: .leading, spacing: Spacing.s2) {
            HCheckbox(isOn: Binding(get: { list.on }, set: { on in Task { await store.setOn(on) } }), label: "Look for bills in my mail")
                .disabled(!list.on && !list.canReadMail)
            Text("Heron looks through your mail for subjects such as “receipt”, “invoice” and “renewal”, up to 13 months back. The lines about money go to your AI model. Heron keeps the company, the price, the days and one sentence from each mail, not the mail.")
                .font(HeronFont.callout).foregroundStyle(theme.ink3).fixedSize(horizontal: false, vertical: true).frame(maxWidth: Self.words, alignment: .leading)
            HPicker("Tell me before a bill is due", selection: Binding(get: { list.days }, set: { days in Task { await store.setDays(days) } })) {
                ForEach(Set([1, 2, 3, 5, 7, 14, list.days]).sorted(), id: \.self) { Text($0 == 1 ? "1 day" : "\($0) days").tag($0) }
            }
            .fixedSize()
            if let note { Text(note).font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true) }
            if !list.on && !list.bills.isEmpty {
                Button("Remove all bills") { askingToForget = true }.buttonStyle(HButtonStyle(.secondary))
            }
            if let error = store.settingsError { Text(error).font(HeronFont.callout).foregroundStyle(theme.danger) }
        }
        .disabled(store.saving)
        .frame(maxWidth: .infinity, alignment: .leading).heronCard()
    }

    private var note: String? {
        let list = store.list
        if !list.canReadMail { return "Connect your mail in Settings › Connectors first." }
        if !list.on { return nil }
        if !list.note.isEmpty { return list.note }
        guard list.lookedAt > 0 else { return "The first mail check starts within a few minutes." }
        return "Last looked \(moment(list.lookedAt))."
    }
}

private func moment(_ at: Int) -> String {
    Date(timeIntervalSince1970: TimeInterval(at)).formatted(date: .abbreviated, time: .shortened)
}

private struct BillCard: View {
    let model: AppModel
    @Bindable var store: BillsStore
    let bill: Bill
    @Environment(\.heronTheme) private var theme

    private var isBusy: Bool { store.busy.contains(bill.id) }
    private var saysCancelled: Bool { bill.has("says_cancelled") }
    private var isDrafting: Bool { !bill.draft.isEmpty && bill.askedToCancel == nil && bill.ended == nil && !bill.isNew }

    private var status: String {
        var parts: [String] = []
        if bill.events.isEmpty, let next = bill.next { parts.append(next.text()) }
        if let paid = bill.lastPaid { parts.append("Last paid \(BillDay.text(paid)).") }
        if let ended = bill.ended { parts.append("Cancelled \(moment(ended)).") } else if let asked = bill.askedToCancel { parts.append("You asked them to cancel on \(moment(asked)).") }
        parts.append("Mail from \(bill.address).")
        return parts.joined(separator: " ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            Text(bill.title).font(HeronFont.body.weight(.semibold)).foregroundStyle(theme.ink).fixedSize(horizontal: false, vertical: true)
            ForEach(bill.events, id: \.what) { Text($0.text()).foregroundStyle(theme.waiting).fixedSize(horizontal: false, vertical: true) }
            Text(status).font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
            if bill.isNew || !bill.events.isEmpty, let quote = bill.quote {
                Text("“\(quote)”")
                    .foregroundStyle(theme.ink2).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, Spacing.s3)
                    .overlay(alignment: .leading) { Rectangle().fill(theme.outside).frame(width: 2) }
                    .accessibilityLabel("The words it came from: \(quote)")
            }
            if bill.isNew {
                Text("Heron has not seen enough mail to be sure of this sender, so check the address. If you don't know it, don't call, click or pay anything in that mail.")
                    .foregroundStyle(theme.ink).fixedSize(horizontal: false, vertical: true)
            }
            if isDrafting { cancellation }
            HStack(spacing: Spacing.s2) { buttons }.disabled(isBusy)
            if let problem = store.problems[bill.id] {
                Text(problem).font(HeronFont.callout).foregroundStyle(theme.danger).fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading).heronCard()
    }

    private func say(_ title: String, _ said: BillRequest.Said, _ kind: HButtonKind = .secondary) -> some View {
        Button(title) { Task { await store.mark(bill, said) } }.buttonStyle(HButtonStyle(kind))
    }

    @ViewBuilder private var buttons: some View {
        if bill.isNew {
            say("It's mine", .mine, .primary)
            say("Not mine", .notMine)
        } else if bill.ended != nil {
            if bill.has("charged_after_end") { say("I've dealt with it", .settled, .primary) }
            say("It's still active", .resumed)
        } else {
            if saysCancelled {
                say("Yes, it's cancelled", .ended, .primary)
                say("No, it's active", .active)
            }
            if bill.has("due") { say("I paid it", .settled, saysCancelled ? .secondary : .primary) }
            if bill.askedToCancel != nil {
                say("It's cancelled", .ended, .primary)
                say("I'm keeping it", .resumed)
            } else if bill.subscription && bill.draft.isEmpty {
                Button(isBusy ? "Working…" : "Draft a cancellation") { Task { await store.writeCancellation(bill) } }
                    .buttonStyle(HButtonStyle(bill.events.isEmpty || bill.has("due") || saysCancelled ? .secondary : .primary))
            }
            if !bill.events.isEmpty && !bill.has("due") && !saysCancelled && bill.askedToCancel == nil { say("Keep it", .settled) }
            Menu(words: "More") {
                if bill.subscription && bill.askedToCancel == nil && !saysCancelled {
                    Button("Already cancelled") { Task { await store.mark(bill, .ended) } }
                }
                Button("Not mine") { Task { await store.mark(bill, .notMine) } }
            }
            .fixedSize()
        }
    }

    private var advice: String {
        bill.whereToCancel ?? (bill.writeTo.isEmpty ? "Nobody reads the address this mail came from, so look up their support address. " : "")
            + "Some companies cancel only in your account on their website. Go there yourself, not through a link in a mail."
    }

    private var cancellation: some View {
        let text = Binding(get: { store.draft(for: bill) }, set: { store.typed[bill.id] = $0 })
        return VStack(alignment: .leading, spacing: Spacing.s2) {
            Text(advice).foregroundStyle(theme.ink).fixedSize(horizontal: false, vertical: true)
            Text("Your cancellation. Change it as you like; you send it.").font(HeronFont.callout).foregroundStyle(theme.ink2)
            TextField("Cancellation", text: text, axis: .vertical).lineLimit(4...12).textFieldStyle(.roundedBorder).accessibilityLabel("Your cancellation")
            HStack(spacing: Spacing.s2) {
                if let link = bill.mailLink(text: text.wrappedValue) {
                    Button("Open in Mail") { model.urlOpener.open(link) }.buttonStyle(HButtonStyle(.primary))
                }
                Button("Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text.wrappedValue, forType: .string)
                }
                .buttonStyle(HButtonStyle(.secondary))
                say("I sent it", .askedToCancel)
                Button("Write another") { Task { await store.writeCancellation(bill) } }.buttonStyle(HButtonStyle(.secondary))
            }
            .disabled(isBusy)
        }
    }
}
