#if os(iOS)
import SwiftUI

/// What Heron always asks about first. From here a rule can be added; taking one away is done at the computer.
struct RulesView: View {
    let model: PhoneModel
    @State private var word = ""
    @State private var working = false

    var body: some View {
        List {
            Section { AwayNote(model: model).listRowInsets(EdgeInsets()) }.listRowBackground(Color.clear)
            if let rules = model.askRules { lists(rules) } else if let problem = model.rulesProblem {
                Section {
                    Text(problem).foregroundStyle(Look.danger)
                    Button("Try again") { Task { await model.loadRules() } }.frame(minHeight: 44)
                }
            } else if model.status == .awake {
                HStack(spacing: 10) { ProgressView(); Text("Asking your computer").foregroundStyle(Look.ink2) }
            }
        }
        .disabled(working)
        .navigationTitle("Ask me first").navigationBarTitleDisplayMode(.inline)
        .task(id: model.status == .awake) { await model.loadRules() }
    }

    @ViewBuilder
    private func lists(_ rules: AskRules) -> some View {
        Section {
            if rules.rules.isEmpty { Text("No rules yet.").foregroundStyle(Look.ink2) }
            ForEach(Array(rules.rules.enumerated()), id: \.offset) { _, rule in Label(rule, systemImage: "hand.raised").foregroundStyle(Look.ink) }
        } header: { Text("Heron always asks") } footer: {
            Text("Each time, whatever else you allowed. Rules are taken away at your computer: Activity, then Always ask. So nobody can loosen them with this phone.")
        }
        if !rules.offers.isEmpty {
            Section("Add a rule") {
                ForEach(rules.offers) { offer in
                    Button { add(.offer(offer.id)) } label: { Label(offer.words, systemImage: "plus.circle").frame(minHeight: 44) }
                }
            }
        }
        Section {
            HStack(spacing: 10) {
                TextField("A name, a file, a website", text: $word).submitLabel(.done).onSubmit(addWord)
                Button("Add", action: addWord).fontWeight(.semibold).disabled(word.trimmingCharacters(in: .whitespaces).count < 2)
            }
            .frame(minHeight: 44)
        } header: { Text("When something mentions") } footer: {
            Text("Heron looks for this in the short line it shows for each step, not in all of a file or an email.")
        }
    }

    private func addWord() {
        let new = word.trimmingCharacters(in: .whitespaces)
        guard new.count >= 2 else { return }
        add(.mentions(new))
    }

    private func add(_ rule: NewRule) {
        working = true
        Task {
            if await model.add(rule) {
                Buzz.tap()
                if case .mentions = rule { word = "" }
            }
            working = false
        }
    }
}

/// After the owner said no: whether Heron should always ask about such things.
struct RuleOfferCard: View {
    let model: PhoneModel
    @State private var working = false

    var body: some View {
        if let offer = model.ruleOffer {
            VStack(alignment: .leading, spacing: 12) {
                Label("Always ask you first?", systemImage: "hand.raised").font(.headline)
                Text("\(offer.words), Heron would ask you every time. You can take this back at your computer.").font(.subheadline).foregroundStyle(Look.ink2)
                SideBySide {
                    Button("No, thanks") { model.declineRule() }.buttonStyle(WideButton(quiet: true))
                    Button("Always ask") {
                        working = true
                        Task {
                            if await model.add(.offer(offer.id)) { Buzz.tap() }
                            working = false
                        }
                    }
                    .buttonStyle(WideButton())
                }
            }
            .disabled(working)
            .padding(16)
            .background(Look.raised, in: .rect(cornerRadius: 20))
        }
    }
}
#endif
