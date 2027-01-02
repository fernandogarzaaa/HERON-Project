import HeronCore
import SwiftUI
import HeronText

// MARK: Telegram

/// Settings › iPhone: writing to Heron from any phone, through a bot in Telegram.
struct TelegramSection: View {
    @Bindable var store: TelegramStore
    @State private var disconnecting = false
    @Environment(\.heronTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            SectionLabel("Telegram")
            HStack(alignment: .firstTextBaseline, spacing: Spacing.s3) {
                VStack(alignment: .leading, spacing: 2) {
                    if store.link?.paired == true { Label("Connected", systemImage: "checkmark.circle").foregroundStyle(theme.ok) }
                    Text(line).font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                if let link = store.link {
                    if !link.paired || link.rebindPending {
                        Button(link.configured ? "Finish…" : "Connect…") { store.begin() }.buttonStyle(HButtonStyle(.secondary))
                            .accessibilityLabel(link.configured ? "Finish connecting Telegram" : "Connect Telegram")
                    }
                    if link.configured {
                        Button("Disconnect…") { disconnecting = true }.buttonStyle(HButtonStyle(.secondary)).disabled(store.working)
                            .accessibilityLabel("Disconnect Telegram")
                    }
                }
            }
            if let error = store.error, !store.isConnecting {
                Text(error).font(HeronFont.callout).foregroundStyle(theme.danger).fixedSize(horizontal: false, vertical: true)
            }
        }
        .task { await store.load() }
        .sheet(isPresented: Binding(get: { store.isConnecting }, set: { if !$0 { store.close() } })) { TelegramSheet(store: store) }
        .confirmationDialog("Disconnect Telegram?", isPresented: $disconnecting) {
            Button("Disconnect", role: .destructive) { Task { await store.disconnect() } }
        } message: { Text("Heron forgets the bot's token and stops answering it. The bot itself stays in Telegram, where BotFather can delete it.") }
    }

    private var line: String {
        if store.link?.configured == true, store.link?.paired != true { return "Your bot is ready. It answers nobody until you connect your phone." }
        return "Write to Heron from any phone. Messages pass through Telegram's servers."
    }
}

struct TelegramSheet: View {
    @Bindable var store: TelegramStore
    @Environment(\.openURL) private var openURL
    @Environment(\.heronTheme) private var theme

    private static let botFather = URL(string: "https://t.me/BotFather")!

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s4) {
            switch store.step {
            case .token: token
            case .phone: phone
            case .confirm: confirm
            }
        }
        .padding(Spacing.s6)
        .frame(width: 480, alignment: .leading)
        .background(theme.surface)
    }

    @ViewBuilder private var token: some View {
        title("Connect Telegram")
        text("Heron gets a bot of its own in Telegram. Making one takes a minute.")
        VStack(alignment: .leading, spacing: Spacing.s2) {
            text("1. Open BotFather in Telegram and send it /newbot. It asks for a name, then gives you a token.")
            Button("Open BotFather") { openURL(Self.botFather) }.buttonStyle(HButtonStyle(.secondary))
        }
        VStack(alignment: .leading, spacing: Spacing.s2) {
            text("2. Paste the token here.")
            SecureField("Token from BotFather", text: $store.token).textFieldStyle(.roundedBorder)
                .accessibilityLabel("Token from BotFather")
                .onSubmit { Task { await store.connect() } }
            note("It's kept in your Mac's Keychain.")
        }
        problem
        HStack {
            Spacer()
            if store.working { ProgressView().controlSize(.small) }
            Button("Cancel") { store.close() }.buttonStyle(HButtonStyle(.secondary)).keyboardShortcut(.cancelAction)
            Button("Continue") { Task { await store.connect() } }.buttonStyle(HButtonStyle(.primary)).disabled(!store.canContinue)
        }
    }

    @ViewBuilder private var phone: some View {
        title("Now say hello from your phone")
        if let link = store.link?.link, let url = URL(string: link), url.scheme == "https" {
            HStack(alignment: .top, spacing: Spacing.s5) {
                if let picture = PhoneTab.picture(of: link) {
                    Image(nsImage: picture).interpolation(.none).resizable().frame(width: 160, height: 160)
                        .padding(Spacing.s3).background(Color.white, in: RoundedRectangle(cornerRadius: Radius.sheet))
                        .accessibilityLabel("Code that opens your bot in Telegram")
                }
                VStack(alignment: .leading, spacing: Spacing.s3) {
                    text("Scan this with your phone's camera, then press Start in Telegram.")
                    note("Only the first phone that does this can write to Heron. Show the code to nobody else.")
                    Button("Use Telegram on this Mac") { openURL(url) }.buttonStyle(HButtonStyle(.link))
                }
            }
        } else if let code = store.link?.code {
            text("Open your bot in Telegram and send it this code:")
            Text(code).font(HeronFont.title2).monospacedDigit().foregroundStyle(theme.ink).textSelection(.enabled)
            note("It works for five minutes, for the first phone that sends it. Show it to nobody else.")
        }
        problem
        HStack(spacing: Spacing.s2) {
            ProgressView().controlSize(.small)
            note("Waiting for your phone…")
            Spacer()
            Button("Finish later") { store.close() }.buttonStyle(HButtonStyle(.secondary)).keyboardShortcut(.cancelAction)
        }
        .task { await store.waitForPhone() }
    }

    @ViewBuilder private var confirm: some View {
        title("Is this your phone?")
        text("A phone just sent the code. It takes the place of the one that was connected before, and can write to Heron from now on.")
        problem
        HStack {
            Spacer()
            Button("No, disconnect") { Task { await store.disconnect() } }.buttonStyle(HButtonStyle(.secondary)).disabled(store.working)
                .keyboardShortcut(.cancelAction)
            Button("Yes, it's mine") { Task { await store.confirm() } }.buttonStyle(HButtonStyle(.primary)).disabled(store.working)
        }
    }

    @ViewBuilder private var problem: some View {
        if let error = store.error {
            Text(error).font(HeronFont.callout).foregroundStyle(theme.danger).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func title(_ words: String) -> some View {
        Text(words).font(HeronFont.title2).foregroundStyle(theme.ink).accessibilityAddTraits(.isHeader)
    }

    private func text(_ words: String) -> some View {
        Text(words).font(HeronFont.body).foregroundStyle(theme.ink).fixedSize(horizontal: false, vertical: true)
    }

    private func note(_ words: String) -> some View {
        Text(words).font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: Models on this Mac

/// Ollama and LM Studio with their models, and Use. In Settings › AI accounts and in the first-run guide.
struct LocalModelsSection: View {
    let store: LocalModelsStore
    /// The guide says nothing while neither app runs. Settings says how to get one.
    var saysHow = true
    /// Heron uses a model on this Mac from now on.
    let onUse: () async -> Void
    @Environment(\.openURL) private var openURL
    @Environment(\.heronTheme) private var theme

    private static let getOllama = URL(string: "https://ollama.com/download")!

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            if !store.shown.isEmpty || (saysHow && store.apps != nil) {
                SectionLabel("On this Mac")
                RowGroup {
                    ForEach(Array(store.shown.enumerated()), id: \.element.id) { index, app in
                        if index > 0 { RowDivider() }
                        row(app)
                    }
                    if store.shown.isEmpty {
                        framed {
                            line("Open Ollama or LM Studio, and its models show up here. They're free, and what you write stays on this Mac.")
                            Spacer(minLength: 0)
                            Button("Get Ollama") { openURL(Self.getOllama) }.buttonStyle(HButtonStyle(.link))
                        }
                    }
                }
            }
            if let note = store.note { line(note) }
            if let error = store.error {
                Text(error).font(HeronFont.callout).foregroundStyle(theme.danger).fixedSize(horizontal: false, vertical: true)
            }
        }
        // Always there, so that an app opened later is found.
        .frame(maxWidth: .infinity, alignment: .leading)
        .task { await store.watch() }
    }

    private func row(_ app: LocalModelApp) -> some View {
        framed {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: Spacing.s2) {
                    Text(app.name).font(HeronFont.body.weight(.semibold)).foregroundStyle(theme.ink)
                    if app.inUse != nil { HTag("In use", tone: .accent) }
                    if !app.running { HTag("Not running", tone: .danger) }
                }
                line(Self.line(app, starting: store.starting == app.id))
            }
            Spacer(minLength: 0)
            if app.running, !app.models.isEmpty {
                HPicker("Model in \(app.name)", selection: Binding(get: { store.choice(in: app) }, set: { store.pick($0, in: app) })) {
                    ForEach(app.models, id: \.self) { Text($0).tag($0) }
                }
                .labelsHidden().frame(maxWidth: 200).disabled(store.starting != nil)
                if store.starting == app.id {
                    ProgressView().controlSize(.small)
                } else if store.choice(in: app) != app.inUse {
                    Button("Use") { Task { if await store.use(app) { await onUse() } } }.buttonStyle(HButtonStyle(.secondary))
                        .disabled(store.starting != nil)
                        .accessibilityLabel("Use \(store.choice(in: app)) in \(app.name)")
                }
            }
        }
    }

    static func line(_ app: LocalModelApp, starting: Bool) -> String {
        if starting { return "Starting the model. A large one can take a few minutes." }
        if !app.running { return "Heron uses \(app.inUse ?? "a model") there. Open \(app.name) so it can answer." }
        if app.noTools { return "Its models can't use tools, which Heron needs to do things for you. Download one in \(app.name) that can." }
        if app.models.isEmpty { return "It has no models yet. Download one in \(app.name) that can use tools." }
        return "Free and private: what you write stays on this Mac."
    }

    private func framed<C: View>(@ViewBuilder _ content: () -> C) -> some View {
        HStack(alignment: .center, spacing: Spacing.s3) { content() }
            .padding(.horizontal, Spacing.s4).padding(.vertical, 10)
            .accessibilityElement(children: .contain)
    }

    private func line(_ words: String) -> some View {
        Text(words).font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: Heads-ups

/// Settings › General: what Heron tells the owner without being asked, and when it keeps quiet.
struct HeadsUpsSettings: View {
    let store: HeadsUpsStore
    @Environment(\.heronTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            SectionLabel("Heads-ups")
            if let choices = store.choices {
                HStack(spacing: Spacing.s2) {
                    Toggle(choices.brief ? "Morning brief at" : "Morning brief", isOn: on(choices.brief) { .brief($0) })
                    if choices.brief { time("Time of the morning brief", choices.briefAt) { .briefAt($0) } }
                }
                Toggle("Meetings, before they start and when two overlap", isOn: on(choices.meetings) { .meetings($0) })
                Toggle("Email marked urgent", isOn: on(choices.mail) { .mail($0) })
                note("From the calendar and mail you connected. They arrive as notifications and stay in your Inbox.")
                HStack(spacing: Spacing.s2) {
                    Toggle(store.quiet == nil ? "Quiet hours" : "Quiet hours from",
                           isOn: on(store.quiet != nil) { .quiet($0 ? HeadsUpsStore.usualQuiet : "") })
                    if let quiet = store.quiet {
                        time("Start of quiet hours", quiet.from) { .quiet("\($0)-\(quiet.to)") }
                        Text("to").foregroundStyle(theme.ink)
                        time("End of quiet hours", quiet.to) { .quiet("\(quiet.from)-\($0)") }
                    }
                }
                .padding(.top, Spacing.s1)
                note("Heron doesn't call or speak up then, and news arrives without a sound unless it's urgent.")
            }
            if let error = store.error {
                Text(error).font(HeronFont.callout).foregroundStyle(theme.danger).fixedSize(horizontal: false, vertical: true)
            }
        }
        .task { await store.load() }
    }

    private func on(_ now: Bool, _ change: @escaping (Bool) -> HeadsUpChoices.Change) -> Binding<Bool> {
        Binding { now } set: { new in Task { await store.change(change(new)) } }
    }

    private func time(_ label: String, _ now: String, _ change: @escaping (String) -> HeadsUpChoices.Change) -> some View {
        DatePicker(label, selection: Binding { IncomingCallSettings.date(now) } set: { day in Task { await store.change(change(IncomingCallSettings.time(day))) } },
                   displayedComponents: .hourAndMinute)
            .labelsHidden().fixedSize()
            .accessibilityLabel(label)
    }

    private func note(_ words: String) -> some View {
        Text(words).font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
    }
}
