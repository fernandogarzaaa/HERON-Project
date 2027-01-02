#if os(iOS)
import AppIntents
import HeronInspector
import SwiftUI

/// The computers this phone knows, and how it behaves.
struct SettingsView: View {
    let model: PhoneModel
    let cards: CardKeeper
    let read: (String) -> Void
    let open: (LakeHome.Page) -> Void
    @AppStorage(Buzz.key) private var buzzes = true
    @AppStorage(CarRules.seen) private var carSeen = false
    @AppStorage(CarRules.whileLocked) private var carWhileLocked = false
    @AppStorage(CardChoice.work) private var showsWork = true
    @AppStorage(CardChoice.names) private var showsNames = false
    @State private var approves = false
    @State private var readingScan = false
    @State private var forgets: Computer?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section { AwayNote(model: model).listRowInsets(EdgeInsets()) }.listRowBackground(Color.clear)
                Section {
                    NavigationLink { PhoneFeatureTourView(model: model, control: featureControl) } label: {
                        Label("Feature tour", systemImage: "map")
                    }
                    .accessibilityIdentifier("phone.settings.tour")
                }
                Section {
                    featureControl(.persona)
                    featureControl(.voice)
                    featureControl(.look)
                    featureControl(.models)
                    featureControl(.general)
                    featureControl(.usage)
                    featureControl(.debugger)
                    featureControl(.memory)
                    featureControl(.sessions)
                } header: { Text("Heron on your Mac") } footer: {
                    Text("Permissions, connections, API keys, subscriptions, and VM settings stay on your Mac. Approvals and rollbacks happen there too.")
                }
                Section {
                    featureControl(.conversations)
                    Button { readingScan = true } label: { Label("Read a scan on this iPhone", systemImage: "text.viewfinder") }
                    if !model.isDemo {
                        Button { approves = true } label: {
                            LabeledContent { Text(approving) } label: { Label("Allow things from here", systemImage: "faceid").foregroundStyle(Look.ink) }
                        }
                    }
                    featureControl(.rules)
                    featureControl(.quiet)
                    featureControl(.reach)
                    Toggle(isOn: $buzzes) { Label("Vibrations", systemImage: "hand.tap") }
                    NavigationLink { StageReportView() } label: {
                        Label("Animation performance", systemImage: "gauge.with.dots.needle.50percent")
                    }
                }
                if !model.isDemo { NoticesSection(notices: model.notices) }
                Section {
                    Text("Hold the Action button to call Heron: in the iPhone's Settings app, open Action Button, choose Shortcut, then Call Heron.")
                    Text("Or say \u{201C}Hey Siri, talk to Heron\u{201D}. For a bot, say its name: \u{201C}Hey Siri, talk to \(example) in Heron\u{201D}.")
                    ShortcutsLink()
                } header: { Text("Call with one press") } footer: {
                    Text("A locked iPhone asks for you first, so nobody else can start a call. The Action button is on iPhone 15 Pro and later models.")
                }
                if carSeen {
                    Section {
                        Toggle(isOn: $carWhileLocked) { Label("Calls while locked", systemImage: "car") }
                    } header: { Text("In the car") } footer: {
                        Text("Off, a call in the car starts only while this iPhone is unlocked. On, anyone in your car can talk to your agents while it is connected. Neither way can anything be allowed from the car.")
                    }
                }
                Section {
                    Toggle(isOn: $showsWork) { Label("Show work that is going on", systemImage: "lock.iphone") }
                    Toggle(isOn: $showsNames) { Label("Show names and titles", systemImage: "text.below.photo") }
                } header: { Text("Lock Screen") } footer: {
                    Text(showsNames ? "Anyone who sees your phone can read who is working and what the conversation is called. What Heron asks is never shown there."
                         : "The Lock Screen shows how many are working and whether something needs you. It names nobody.")
                }
                .onChange(of: showsWork) { cards.chose(model) }
                .onChange(of: showsNames) { cards.chose(model) }
                Section {
                    ForEach(model.computers) { computer in
                        row(computer.id, model.label(computer), computer.hosts.first ?? "")
                            .swipeActions { Button("Forget", role: .destructive) { forgets = computer } }
                    }
                    row(PhoneModel.demoID, "Demo computer", "Made up, to look around")
                } header: { Text("Computers") } footer: {
                    Text("Swipe to forget a computer. That removes its key from this phone. If you lose this phone, remove it on the computer: Settings, then Phone.")
                }
                if !model.aiAllowed.isEmpty {
                    Section {
                        Text(model.aiAllowed.formatted(.list(type: .and)))
                        Button("Stop sending", role: .destructive) { model.stopAI() }
                    } header: { Text("Reads what you write") } footer: {
                        Text("After this, nothing you write or say here goes to your computer's AI until you allow it again. What was sent already stays where it is.")
                    }
                }
                Section("Another computer") {
                    PairButtons(model: model) { dismiss() }.listRowBackground(Color.clear).listRowInsets(EdgeInsets())
                }
                Section {
                    Link(destination: Web.privacy) { Label("Privacy policy", systemImage: "hand.raised") }
                    Link(destination: Web.help) { Label("Get help", systemImage: "questionmark.circle") }
                }
            }
            .navigationTitle("Settings").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .modifier(Around(model: model))
        .sheet(isPresented: $readingScan) { ScanReviewView() }
        .sheet(isPresented: $approves) { ApproveSetup(model: model) }
        .forgetting($forgets, model)
    }

    @ViewBuilder
    private func featureControl(_ destination: PhoneFeatureTour.Destination) -> some View {
        switch destination {
        case .persona:
            NavigationLink { MacPersonaView(model: model) } label: { Label(destination.rawValue, systemImage: "person.text.rectangle") }
        case .look:
            NavigationLink { MacLookSettingsView(model: model) } label: { Label(destination.rawValue, systemImage: "sparkles") }
        case .debugger:
            NavigationLink { PhoneDebuggerView(model: model) } label: { Label(destination.rawValue, systemImage: "ladybug") }
        case .sessions:
            NavigationLink { InheritView(model: model, read: read) } label: { Label(destination.rawValue, systemImage: "rectangle.stack") }
        case .voice:
            NavigationLink { MacVoiceSettingsView(model: model) } label: { Label(destination.rawValue, systemImage: "waveform") }
        case .models:
            NavigationLink { MacModelsView(model: model) } label: { Label(destination.rawValue, systemImage: "cpu") }
        case .general:
            NavigationLink { MacGeneralView(model: model) } label: { Label(destination.rawValue, systemImage: "slider.horizontal.3") }
        case .usage:
            NavigationLink { MacUsageView(model: model) } label: { Label(destination.rawValue, systemImage: "chart.bar") }
        case .memory:
            NavigationLink { EvolutionTimelineView(model: model) } label: { Label(destination.rawValue, systemImage: "brain") }
        case .conversations:
            NavigationLink { HistoryView(model: model, read: read) } label: { Label(destination.rawValue, systemImage: "bubble.left") }
        case .rules:
            NavigationLink { RulesView(model: model) } label: { Label(destination.rawValue, systemImage: "hand.raised") }
        case .quiet:
            NavigationLink { QuietView(model: model) } label: { Label(destination.rawValue, systemImage: "moon") }
        case .reach:
            if let id = model.chosen {
                NavigationLink { ReachView(model: model, computer: id) } label: { Label(destination.rawValue, systemImage: "iphone") }
            }
        case .jobs:
            Button { open(.jobs) } label: { Label(destination.rawValue, systemImage: "clock") }
        case .practice:
            Button { open(.practice) } label: { Label(destination.rawValue, systemImage: "bubble.left.and.bubble.right") }
        }
    }

    private var example: String { model.callable.first { $0.id != "heron" }?.name ?? "Willow" }

    private var approving: String {
        switch model.approving {
        case .on: "On"
        case .waiting: "Numbers waiting"
        case .off: "Off"
        }
    }

    private func row(_ id: String, _ name: String, _ more: String) -> some View {
        Button {
            if model.chosen != id { model.choose(id) }
            if model.chosen == id { dismiss() }
        } label: {
            HStack {
                VStack(alignment: .leading) {
                    Text(name).foregroundStyle(Look.ink)
                    Text(more).font(.footnote).foregroundStyle(Look.ink2)
                }
                Spacer()
                if model.chosen == id { Image(systemName: "checkmark").foregroundStyle(Look.accent) }
            }
        }
        .accessibilityAddTraits(model.chosen == id ? .isSelected : [])
    }
}

/// What may come up over any screen: what went wrong, and whose AI reads along.
struct Around: ViewModifier {
    @Bindable var model: PhoneModel

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .top) {
                if let problem = model.problem {
                    HStack(alignment: .top, spacing: 10) {
                        Text(problem).font(.subheadline).frame(maxWidth: .infinity, alignment: .leading)
                        Button { model.problem = nil } label: { Image(systemName: "xmark").frame(width: 44, height: 44).fixedPlace() }.accessibilityLabel("Close").padding(-12)
                    }
                    .foregroundStyle(Look.ink)
                    .padding(16)
                    .background(Look.window, in: .rect(cornerRadius: 18))
                    .overlay { RoundedRectangle(cornerRadius: 18).stroke(Look.danger, lineWidth: 1.5) }
                    .padding(.horizontal, 14).padding(.top, 60)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .onAppear { UIAccessibility.post(notification: .announcement, argument: problem) }
                }
            }
            .animation(.snappy, value: model.problem)
            .overlay { if model.asksAI { question } else { ReachCard(model: model) } }
    }

    private var names: String { model.aiToAllow.formatted(.list(type: .and)) }

    private var question: some View {
        ZStack {
            Color.black.opacity(0.45).ignoresSafeArea()
            VStack(alignment: .leading, spacing: 14) {
                Text("Who reads what you write").font(Look.panelTitle)
                Text("What you write and say to your agents goes to your computer. Your computer sends it on to \(names), whose AI writes the answers.")
                Text("What your agents read for you, such as files or mail, goes there too. You chose this AI on your computer, and you can change it there. AI use runs on your own provider account, and \(AppName.text) includes no AI credits.").font(.subheadline).foregroundStyle(Look.ink2)
                Link("Privacy policy", destination: Web.privacy).font(.subheadline)
                Button("Allow") { model.allowAI() }.buttonStyle(WideButton())
                Button("Not now") { model.asksAI = false }.buttonStyle(WideButton(quiet: true))
            }
            .foregroundStyle(Look.ink)
            .padding(22)
            .background(Look.window, in: .rect(cornerRadius: 26))
            .padding(20)
        }
        .accessibilityAddTraits(.isModal)
    }
}

/// Whether this phone hears from the computer while the app is closed, and what to do when it doesn't.
private struct NoticesSection: View {
    let notices: PhoneModel.Notices
    @Environment(\.openURL) private var openURL

    var body: some View {
        Section {
            LabeledContent { Text(state) } label: { Label("Notifications", systemImage: "bell") }
                .accessibilityIdentifier("phone.settings.notifications")
            if notices == .off {
                Button("Turn on in iPhone Settings") {
                    if let url = URL(string: UIApplication.openNotificationSettingsURLString) { openURL(url) }
                }
            }
        } footer: { Text(words) }
    }

    private var state: String {
        switch notices {
        case .on: "On"
        case .off: "Off"
        case .failed: "Not working"
        case .unused: "Not used"
        case .waiting: "Waiting for your computer"
        }
    }

    private var words: String {
        switch notices {
        case .on, .waiting: "Heron tells you when it needs your answer and when a job you gave it here is done."
        case .off: "This iPhone doesn't let Heron notify you, so you won't hear when it needs your answer, and it can't call you."
        case .failed: "Notifications could not be set up. Heron tries again each time you open the app."
        case .unused: "Notifications are switched off on your computer."
        }
    }
}
#endif
