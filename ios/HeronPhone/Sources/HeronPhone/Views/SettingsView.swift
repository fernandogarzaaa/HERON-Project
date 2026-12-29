#if os(iOS)
import AppIntents
import HeronInspector
import SwiftUI

/// The computers this phone knows, and how it behaves.
struct SettingsView: View {
    let model: PhoneModel
    let cards: CardKeeper
    let read: (String) -> Void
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
                    NavigationLink { MacPersonaView(model: model) } label: { Label("Name & personality", systemImage: "person.text.rectangle") }
                    NavigationLink { MacVoiceSettingsView(model: model) } label: { Label("Voice", systemImage: "waveform") }
                    NavigationLink { MacLookSettingsView(model: model) } label: { Label("Look", systemImage: "sparkles") }
                    NavigationLink { MacModelsView(model: model) } label: { Label("Models", systemImage: "cpu") }
                    NavigationLink { MacGeneralView(model: model) } label: { Label("General", systemImage: "slider.horizontal.3") }
                    NavigationLink { MacUsageView(model: model) } label: { Label("Usage", systemImage: "chart.bar") }
                    NavigationLink { PhoneDebuggerView(model: model) } label: { Label("Agent debugger", systemImage: "ladybug") }
                    NavigationLink { EvolutionTimelineView(model: model) } label: { Label("Memory & Evolution", systemImage: "brain") }
                    NavigationLink { InheritView(model: model, read: read) } label: { Label("Import past AI sessions", systemImage: "rectangle.stack") }
                } header: { Text("Heron on your Mac") } footer: {
                    Text("Permissions, connections, API keys, subscriptions, and VM settings stay on your Mac. Approvals and rollbacks happen there too.")
                }
                Section {
                    NavigationLink { HistoryView(model: model, read: read) } label: { Label("Conversations", systemImage: "bubble.left") }
                    Button { readingScan = true } label: { Label("Read a scan on this iPhone", systemImage: "text.viewfinder") }
                    if !model.isDemo {
                        Button { approves = true } label: {
                            LabeledContent { Text(approving) } label: { Label("Allow things from here", systemImage: "faceid").foregroundStyle(Look.ink) }
                        }
                    }
                    NavigationLink { RulesView(model: model) } label: { Label("Ask me first", systemImage: "hand.raised") }
                    NavigationLink { QuietView(model: model) } label: { Label("Quiet hours", systemImage: "moon") }
                    if let id = model.chosen {
                        NavigationLink { ReachView(model: model, computer: id) } label: { Label("What Heron can reach", systemImage: "iphone") }
                    }
                    Toggle(isOn: $buzzes) { Label("Vibrations", systemImage: "hand.tap") }
                    NavigationLink { StageReportView() } label: {
                        Label("Animation performance", systemImage: "gauge.with.dots.needle.50percent")
                    }
                }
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
                        Button { model.problem = nil } label: { Image(systemName: "xmark").frame(width: 44, height: 44) }.accessibilityLabel("Close").padding(-12)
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
#endif
