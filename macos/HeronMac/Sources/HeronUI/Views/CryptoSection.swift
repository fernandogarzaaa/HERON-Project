import SwiftUI
import HeronCore
import HeronText

/// What is in the crypto accounts, trades the owner says yes to, price alerts and limits. Accounts are connected
/// and removed in `CryptoConnectorSection`.
struct CryptoSection: View {
    let store: CryptoStore
    /// Opens the place where accounts are connected, when it is on another page.
    var connect: (() -> Void)?
    @Environment(\.heronTheme) private var theme

    @State private var goingLive: CryptoAccount?

    private var list: CryptoList { store.list }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s4) {
            SectionLabel("Crypto")
            Text("See what you have at exchanges and in wallets, hear about prices, and trade with your yes to each trade. Practice money comes first. Prices can fall fast and trades can't be undone.")
                .foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true).frame(maxWidth: BillsView.words, alignment: .leading)
            HStack(spacing: Spacing.s2) {
                Button(list.stopped ? "Allow trading again" : "Stop all trading") { Task { await store.stop(!list.stopped) } }
                    .buttonStyle(HButtonStyle(list.stopped ? .secondary : .danger))
                if !list.accounts.isEmpty {
                    Button("Look again") { Task { await store.change(.refresh, .page) } }.buttonStyle(HButtonStyle(.secondary))
                }
            }
            .disabled(!store.hasLoaded)
            if list.stopped { Text("All trading is stopped.").foregroundStyle(theme.waiting) }
            CryptoProblem(store: store, part: .page)
            if store.hasLoaded, list.accounts.isEmpty, let connect {
                Button("Connect an account", action: connect).buttonStyle(HButtonStyle(.secondary))
            }
            ForEach(list.accounts) { account in
                CryptoAccountCard(store: store, account: account, goLive: { goingLive = account })
            }
            CryptoTradeForm(store: store)
            if !list.trades.isEmpty {
                DisclosureGroup("Trades from Heron") {
                    VStack(alignment: .leading, spacing: Spacing.s1) {
                        ForEach(list.trades) { CryptoNote("\(cryptoMoment($0.at)), \($0.account): \($0.text)") }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            CryptoAlertsForm(store: store)
            CryptoLimits(store: store)
        }
        .task { await store.load() }
        .confirmationDialog("Allow real trades at \(goingLive?.name ?? "")?", isPresented: Binding(get: { goingLive != nil }, set: { if !$0 { goingLive = nil } }), presenting: goingLive) { account in
            Button("Allow real trades") { Task { await store.change(.live(account: account.id, on: true), .account(account.id)) } }
        } message: { account in
            Text("\(account.standing) Each trade still asks you.")
        }
    }
}

/// Connecting an exchange or a wallet, and the ones that are connected.
struct CryptoConnectorSection: View {
    let store: CryptoStore
    @Environment(\.heronTheme) private var theme
    @State private var isConnecting = false
    @State private var removing: CryptoAccount?

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s3) {
            SectionLabel("Crypto accounts and wallets")
            ForEach(store.list.accounts) { account in
                HStack(spacing: Spacing.s2) {
                    Text(account.name).foregroundStyle(theme.ink)
                    if account.wallet || account.kind != account.name {
                        Text(account.wallet ? "Wallet on \(account.kind)" : account.kind).font(HeronFont.callout).foregroundStyle(theme.ink2)
                    }
                    Spacer()
                    Button("Remove") { removing = account }
                        .buttonStyle(HButtonStyle(.secondary)).accessibilityLabel("Remove \(account.name)").disabled(store.busy)
                }
            }
            CryptoProblem(store: store, part: .remove)
            DisclosureGroup("Connect an account", isExpanded: $isConnecting) { CryptoConnectForm(store: store) { isConnecting = false } }
        }
        .task { await store.load() }
        .confirmationDialog("Remove \(removing?.name ?? "") from Heron?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing) { account in
            Button("Remove", role: .destructive) { Task { await store.change(.remove(account.id), .remove) } }
        } message: { account in
            Text(account.wallet ? "Your wallet itself is not touched." : "Its key is deleted here. Delete it at the exchange too.")
        }
    }
}

private func cryptoMoment(_ at: Int) -> String {
    Date(timeIntervalSince1970: TimeInterval(at)).formatted(date: .abbreviated, time: .shortened)
}

/// "36100.00" as an amount of US dollars.
private func cryptoDollars(_ usd: String) -> String {
    Decimal(string: usd, locale: Locale(identifier: "en_US_POSIX"))?.formatted(.currency(code: "USD")) ?? "$\(usd)"
}

private struct CryptoNote: View {
    let text: String
    @Environment(\.heronTheme) private var theme
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(HeronFont.callout).foregroundStyle(theme.ink2).monospacedDigit().textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
    }
}

private struct CryptoProblem: View {
    let store: CryptoStore
    let part: CryptoStore.Part
    @Environment(\.heronTheme) private var theme
    var body: some View {
        if let problem = store.problems[part] {
            Text(problem).font(HeronFont.callout).foregroundStyle(theme.danger).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct CryptoField: View {
    let title: String
    @Binding var text: String
    var example = ""
    var hidden = false
    @Environment(\.heronTheme) private var theme
    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s1) {
            Text(title).font(HeronFont.callout).foregroundStyle(theme.ink2)
            Group {
                if hidden { SecureField(example, text: $text) } else { TextField(example, text: $text) }
            }
            .textFieldStyle(.roundedBorder).autocorrectionDisabled().frame(maxWidth: 320).accessibilityLabel(title)
        }
    }
}

private struct CryptoAccountCard: View {
    let store: CryptoStore
    let account: CryptoAccount
    let goLive: () -> Void
    @Environment(\.heronTheme) private var theme

    private var place: String {
        account.wallet ? "Wallet on \(account.kind). \(account.address ?? "")" : account.standing
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            Text("\(account.name): \(cryptoDollars(account.usd))").font(HeronFont.body.weight(.semibold)).monospacedDigit().foregroundStyle(theme.ink)
            CryptoNote("\(place) Read \(cryptoMoment(account.at)).")
            if !account.problem.isEmpty { Text(account.problem).foregroundStyle(theme.waiting).fixedSize(horizontal: false, vertical: true) }
            ForEach(Array(account.holdings.prefix(30).enumerated()), id: \.offset) { _, held in
                Text("\(held.amount) \(held.coin), \(held.usd.map(cryptoDollars) ?? "no price found")").monospacedDigit().foregroundStyle(theme.ink)
            }
            if account.holdings.isEmpty { Text("Nothing in it.").foregroundStyle(theme.ink3) }
            if account.unknownTokens > 0 {
                CryptoNote("\(account.unknownTokens) unknown \(account.unknownTokens == 1 ? "token" : "tokens") left out. Such tokens are often bait, so don't open links in them.")
            }
            if account.canTrade && !account.pretend {
                HCheckbox(isOn: Binding(get: { account.live }, set: { on in
                    if on { goLive() } else { Task { await store.change(.live(account: account.id, on: false), .account(account.id)) } }
                }), label: "Allow real trades here")
                    .disabled(store.busy || (!account.live && !store.list.practised))
                CryptoNote(store.list.practised ? "Each one shows you the total and asks first." : "Make one practice trade first.")
            }
            if let past = store.history[account.id] {
                if past.isEmpty { Text("No past trades found.").foregroundStyle(theme.ink3) }
                ForEach(Array(past.prefix(50).enumerated()), id: \.offset) { _, t in
                    CryptoNote("\(cryptoMoment(t.at)): \(t.buy ? "bought" : "sold") \(t.amount) \(t.pair) at \(t.price)\(t.fee.isEmpty ? "" : ", fee \(t.fee)")")
                }
            }
            HStack(spacing: Spacing.s2) {
                if let page = account.explorer.flatMap(URL.init(string:)) {
                    Link("All transactions", destination: page)
                } else if !account.wallet {
                    Button("Past trades") { Task { await store.loadHistory(account) } }.buttonStyle(HButtonStyle(.secondary))
                }
            }
            .disabled(store.busy)
            CryptoProblem(store: store, part: .account(account.id))
        }
        .frame(maxWidth: .infinity, alignment: .leading).heronCard()
    }
}

struct CryptoConnectForm: View {
    let store: CryptoStore
    let done: () -> Void
    @State private var place = "wallet"
    @State private var key = ""
    @State private var secret = ""
    @State private var passphrase = ""
    @State private var address = ""
    @State private var chain = ""
    @State private var name = ""
    @Environment(\.heronTheme) private var theme

    private var platform: CryptoPlatform? { store.list.platforms.first { $0.id == place } }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            HPicker("Where", selection: $place) {
                Text("A wallet, such as Phantom").tag("wallet")
                ForEach(store.list.platforms) { Text($0.name).tag($0.id) }
            }
            .fixedSize()
            if let platform {
                CryptoNote(platform.standing + (platform.trades ? "" : " Heron only looks at it."))
                if !store.list.canKeepKeys { CryptoNote("This computer has no password store, so Heron can't keep a key here.") }
                CryptoNote("Make an API key in your account there. Switch on reading, and spot trading only if you want to trade from Heron. Never switch on withdrawals: Heron refuses such a key. The key stays in this Mac's Keychain.")
                CryptoField(title: "API key", text: $key)
                CryptoField(title: "Secret", text: $secret, hidden: true)
                if platform.passphrase { CryptoField(title: "Passphrase of this key", text: $passphrase, hidden: true) }
            } else {
                CryptoNote("Paste the public address, the one you give to people who send you coins. Heron can look at it and can't spend from it. Never type your recovery phrase or private key anywhere, here included.")
                CryptoField(title: "Public address", text: $address)
                HPicker("Network", selection: $chain) {
                    Text("Find out from the address").tag("")
                    ForEach(store.list.chains) { Text($0.name).tag($0.id) }
                }
                .fixedSize()
                CryptoField(title: "Name", text: $name, example: "Phantom")
            }
            Button("Connect") { Task { await connect() } }.buttonStyle(HButtonStyle(.primary)).disabled(store.busy)
            CryptoProblem(store: store, part: .connect)
        }
        .frame(maxWidth: .infinity, alignment: .leading).heronCard()
        // A secret typed here is gone when the form closes.
        .onDisappear { forget() }
    }

    private func connect() async {
        let typed: CryptoRequest.Connection = platform.map { .exchange(platform: $0.id, key: key, secret: secret, passphrase: passphrase) } ?? .wallet(address: address, chain: chain, name: name)
        guard await store.change(.connect(typed), .connect) else { return }
        forget()
        done()
    }

    private func forget() { (key, secret, passphrase, address, name) = ("", "", "", "", "") }
}

private struct CryptoTradeForm: View {
    let store: CryptoStore
    @State private var account = "practice"
    @State private var buy = true
    @State private var coin = ""
    @State private var quote = "PHP"
    @State private var much = ""
    @Environment(\.heronTheme) private var theme

    private var purse: String {
        let held = store.list.practice.map { "\($0.amount) \($0.coin)" }.joined(separator: ", ")
        return "Practice money: \(held.isEmpty ? "none left" : held)."
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            Text("Trade").font(HeronFont.body.weight(.semibold)).foregroundStyle(theme.ink)
            HPicker("With", selection: $account) {
                if !store.places.contains(where: { $0.id == account }) { Text(account.isEmpty ? "Choose account" : account).tag(account) }
                ForEach(store.places) { Text($0.name).tag($0.id) }
            }.fixedSize()
            HSegments("Side", selection: $buy, [true, false]) { $0 ? "Buy" : "Sell" }.fixedSize()
            CryptoField(title: "Coin", text: $coin, example: "BTC")
            HPicker("Paid in", selection: $quote) {
                if !store.quotes(for: account).contains(quote) { Text(quote.isEmpty ? "Currency" : quote).tag(quote) }
                ForEach(store.quotes(for: account), id: \.self) { Text($0).tag($0) }
            }.fixedSize()
            CryptoField(title: buy ? "How much to spend" : "How much of the coin", text: $much)
            if account == "practice" { CryptoNote(purse) }
            Button("Show the total") {
                Task { await store.prepare(.init(account: account, buy: buy, coin: coin, quote: quote, much: much)) }
            }
            .buttonStyle(HButtonStyle(store.preview == nil ? .primary : .secondary)).disabled(store.busy)
            if let preview = store.preview {
                Text(preview.text).foregroundStyle(theme.ink).monospacedDigit().textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: Spacing.s2) {
                    Button(preview.pretend ? "Make the practice trade" : buy ? "Buy with real money" : "Sell for real money") { Task { await store.place() } }
                        .buttonStyle(HButtonStyle(.primary))
                    Button("Don't") { store.dropPreview() }.buttonStyle(HButtonStyle(.secondary))
                }
                .disabled(store.busy)
            }
            if let outcome = store.outcome { Text(outcome).foregroundStyle(theme.ink).fixedSize(horizontal: false, vertical: true) }
            CryptoProblem(store: store, part: .trade)
        }
        .frame(maxWidth: .infinity, alignment: .leading).heronCard()
        .onChange(of: account) { _, now in
            if let first = store.quotes(for: now).first { quote = first }
            store.dropPreview()
        }
        // A prepared trade belongs to what stands above it.
        .onChange(of: [buy ? "buy" : "sell", coin, quote, much]) { store.dropPreview() }
        .onChange(of: store.places.map(\.id)) { _, there in
            if !there.contains(account) { account = "practice" }
        }
    }
}

private struct CryptoAlertsForm: View {
    let store: CryptoStore
    @State private var coin = ""
    @State private var above = true
    @State private var price = ""
    @Environment(\.heronTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            Text("Price alerts").font(HeronFont.body.weight(.semibold)).foregroundStyle(theme.ink)
            ForEach(store.list.alerts) { alert in
                HStack(spacing: Spacing.s2) {
                    Text("\(alert.coin) \(alert.above ? "above" : "below") $\(alert.price)").monospacedDigit().foregroundStyle(theme.ink)
                    Button("Remove") { Task { await store.change(.removeAlert(alert.id), .alert) } }
                        .buttonStyle(HButtonStyle(.secondary)).accessibilityLabel("Remove the alert for \(alert.coin)")
                }
            }
            CryptoField(title: "Coin", text: $coin, example: "BTC")
            HPicker("Tell me when it is", selection: $above) {
                Text("above").tag(true)
                Text("below").tag(false)
            }
            .fixedSize()
            CryptoField(title: "US dollars", text: $price)
            Button("Add the alert") {
                Task {
                    if await store.change(.addAlert(coin: coin, above: above, price: price), .alert) { (coin, price) = ("", "") }
                }
            }
            .buttonStyle(HButtonStyle(.secondary))
            CryptoProblem(store: store, part: .alert)
        }
        .disabled(store.busy)
        .frame(maxWidth: .infinity, alignment: .leading).heronCard()
    }
}

private struct CryptoLimits: View {
    let store: CryptoStore
    @State private var perTrade = ""
    @State private var perDay = ""
    @Environment(\.heronTheme) private var theme

    var body: some View {
        let list = store.list
        VStack(alignment: .leading, spacing: Spacing.s2) {
            Text("Limits and privacy").font(HeronFont.body.weight(.semibold)).foregroundStyle(theme.ink)
            CryptoField(title: "Most for one trade, in US dollars", text: $perTrade)
            CryptoField(title: "Most in 24 hours, in US dollars", text: $perDay)
            Button("Save the limits") { Task { await store.change(.limits(perTrade: perTrade, perDay: perDay), .limits) } }.buttonStyle(HButtonStyle(.secondary))
            CryptoNote("Real trades in the last 24 hours: \(cryptoDollars(list.spentToday)) of \(cryptoDollars(list.perDay)).")
            HCheckbox(isOn: Binding(get: { list.inChat }, set: { on in Task { await store.change(.inChat(on), .limits) } }), label: "Let conversations use my crypto accounts")
            CryptoNote("Then you can ask “What is my crypto worth?” or “Buy BTC for 500 pesos”. The amounts go to your AI model. It never sees your keys, and every trade still asks you.")
            HCheckbox(isOn: Binding(get: { list.tellChanges }, set: { on in Task { await store.change(.tellChanges(on), .limits) } }), label: "Tell me when an amount changes")
            CryptoNote("Heron looks about every 15 minutes while it runs. Changes under half a dollar are left out.")
            CryptoProblem(store: store, part: .limits)
        }
        .disabled(store.busy)
        .frame(maxWidth: .infinity, alignment: .leading).heronCard()
        .onChange(of: [list.perTrade, list.perDay], initial: true) { (perTrade, perDay) = (list.perTrade, list.perDay) }
    }
}
