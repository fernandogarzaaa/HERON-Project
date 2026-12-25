#if os(iOS)
import SwiftUI

/// The computers this phone knows, and how it behaves.
struct SettingsView: View {
    let model: PhoneModel
    let cards: CardKeeper
    let read: (String) -> Void
    @AppStorage(Buzz.key) private var buzzes = true
    @AppStorage(CardChoice.work) private var showsWork = true
    @AppStorage(CardChoice.names) private var showsNames = false
    @State private var approves = false
    @State private var forgets: Computer?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section { AwayNote(model: model).listRowInsets(EdgeInsets()) }.listRowBackground(Color.clear)
                Section {
                    NavigationLink { HistoryView(model: model, read: read) } label: { Label("Conversations", systemImage: "bubble.left") }
                    if !model.isDemo {
                        Button { approves = true } label: {
                            LabeledContent { Text(approving) } label: { Label("Allow things from here", systemImage: "faceid").foregroundStyle(Look.ink) }
                        }
                    }
                    if let id = model.chosen {
                        NavigationLink { ReachView(model: model, computer: id) } label: { Label("What Heron can reach", systemImage: "iphone") }
                    }
                    Toggle(isOn: $buzzes) { Label("Vibrations", systemImage: "hand.tap") }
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
            .navigationTitle("Your computer").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .modifier(Around(model: model))
        .sheet(isPresented: $approves) { ApproveSetup(model: model) }
        .confirmationDialog("Forget this computer?", isPresented: Binding { forgets != nil } set: { if !$0 { forgets = nil } }, titleVisibility: .visible, presenting: forgets) { computer in
            Button("Forget \(model.label(computer))", role: .destructive) { model.forget(computer.id) }
        } message: { _ in Text("To use it from here again, pair it again.") }
    }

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
            dismiss()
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
