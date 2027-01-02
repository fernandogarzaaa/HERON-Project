import SwiftUI
import HeronText
import HeronCore
import HeronInspector

/// Settings › Usage and limits: what the models cost this month, and the owner's limits, per bot and in total.
struct SpendingSection: View {
    let store: SettingsStore
    let spending: Spending
    @State private var draft: SpendingDraft
    @State private var isSaving = false
    /// What the last Save sent, so its answer replaces only that.
    @State private var sent: SpendingDraft?
    @Environment(\.heronTheme) private var theme

    init(store: SettingsStore, spending: Spending) {
        self.store = store
        self.spending = spending
        _draft = State(initialValue: SpendingDraft(spending))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s3) {
            SectionLabel("Spending limits")
            Text("Today \(spending.todayEstimate) · This month \(spending.monthEstimate)")
                .foregroundStyle(theme.ink).monospacedDigit()
            note("In US dollars, for models you pay for by use. Heron tells you when 80% of a limit is spent. When all of it is spent, Heron stops and says so, until the next day or month begins or you raise the limit. Subscriptions and models on this Mac are not counted and not stopped.")
            RowGroup {
                row("Everything, per day", spent: spending.todayEstimate, text: $draft.day)
                RowDivider()
                row("Everything, per month", spent: spending.monthEstimate, text: $draft.month)
                ForEach(spending.bots) { bot in
                    RowDivider()
                    row("\(bot.name), per month", spent: bot.monthEstimate, text: limit(of: bot.id))
                }
            }
            if let changes = spending.modelChanges {
                ForEach(changes.indices, id: \.self) { ModelChangeNotice(changes[$0]) }
            }
            if !draft.prices.isEmpty { prices }
            note(estimate)
            HStack(spacing: Spacing.s3) {
                Button("Save spending limits") { Task { await save() } }.buttonStyle(HButtonStyle(.primary)).disabled(isSaving)
                if let error = store.spendingError {
                    Text(error).font(HeronFont.callout).foregroundStyle(theme.danger).fixedSize(horizontal: false, vertical: true)
                }
            }
            if !store.unconfirmedCosts.isEmpty || store.unconfirmedCostError != nil { unconfirmed }
        }
        .task { await store.loadUnconfirmedCosts() }
        // Heron saved something else, or a new bot appeared: show that, and keep what was typed since.
        .onChange(of: SpendingDraft(spending)) { shown, saved in draft = draft.following(saved, from: shown, sent: sent) }
    }

    private func save() async {
        guard !isSaving else { return }
        isSaving = true
        sent = draft
        await store.saveSpending(draft)
        isSaving = false
    }

    private func row(_ title: String, spent: String, text: Binding<String>) -> some View {
        HStack(spacing: Spacing.s3) {
            Text(title).foregroundStyle(theme.ink)
            Spacer()
            Text(spent).font(HeronFont.callout).monospacedDigit().foregroundStyle(theme.ink2)
                .accessibilityLabel("Estimated spend \(spent)")
            amount("No limit", text: text).accessibilityLabel("Limit for \(title), in dollars")
        }
        .padding(.horizontal, Spacing.s4).padding(.vertical, 8)
    }

    private func amount(_ prompt: String, text: Binding<String>) -> some View {
        TextField(prompt, text: text).textFieldStyle(.roundedBorder).multilineTextAlignment(.trailing).frame(width: HeronText.room(96))
    }

    private var prices: some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            note("Heron does not know these models' prices. Enter what your provider charges for a million tokens. With a limit set, a model without a price does not run.")
            RowGroup {
                ForEach(Array(draft.prices.keys.sorted().enumerated()), id: \.element) { index, model in
                    if index > 0 { RowDivider() }
                    HStack(spacing: Spacing.s3) {
                        Text(model).foregroundStyle(theme.ink)
                        Spacer()
                        amount("Sent", text: price(of: model, \.input)).accessibilityLabel("\(model), dollars for a million tokens sent to it")
                        amount("Written", text: price(of: model, \.output)).accessibilityLabel("\(model), dollars for a million tokens written by it")
                    }
                    .padding(.horizontal, Spacing.s4).padding(.vertical, 8)
                }
            }
        }
    }

    private var unconfirmed: some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            SectionLabel("Were these charged?")
            if !store.unconfirmedCosts.isEmpty {
                note("Heron never heard what these requests cost, so it counts the estimate. Check your provider's bill, then answer. \"Not charged\" takes the estimate off.")
                RowGroup {
                    ForEach(Array(store.unconfirmedCosts.enumerated()), id: \.element.id) { index, cost in
                        if index > 0 { RowDivider() }
                        question(cost)
                    }
                }
            }
            if let error = store.unconfirmedCostError {
                HStack(spacing: Spacing.s3) {
                    Text(error).font(HeronFont.callout).foregroundStyle(theme.danger).fixedSize(horizontal: false, vertical: true)
                    Button("Check again") { Task { await store.loadUnconfirmedCosts() } }.buttonStyle(HButtonStyle(.link))
                }
            }
        }
    }

    private func question(_ cost: UnconfirmedCost) -> some View {
        let sent = Date(timeIntervalSince1970: TimeInterval(cost.at)).formatted(date: .abbreviated, time: .shortened)
        let request = "\(cost.model), \(sent), about \(Spending.dollars(cost.estimateUsd))"
        return HStack(spacing: Spacing.s3) {
            VStack(alignment: .leading, spacing: 2) {
                Text(cost.model).foregroundStyle(theme.ink)
                Text("\(cost.provider) · \(sent) · about \(Spending.dollars(cost.estimateUsd))")
                    .font(HeronFont.callout).foregroundStyle(theme.ink2).monospacedDigit()
            }
            Spacer()
            Button("Charged") { Task { await store.settle(cost, charged: true) } }.accessibilityLabel("Charged: \(request)")
            Button("Not charged") { Task { await store.settle(cost, charged: false) } }.accessibilityLabel("Not charged: \(request)")
        }
        .buttonStyle(HButtonStyle(.secondary)).disabled(store.isSettlingCost)
        .padding(.horizontal, Spacing.s4).padding(.vertical, 8)
    }

    private func limit(of bot: String) -> Binding<String> {
        Binding(get: { draft.bots[bot] ?? "" }, set: { draft.bots[bot] = $0 })
    }

    private func price(of model: String, _ side: WritableKeyPath<SpendingDraft.Price, String>) -> Binding<String> {
        Binding(get: { draft.prices[model]?[keyPath: side] ?? "" }, set: { draft.prices[model, default: SpendingDraft.Price()][keyPath: side] = $0 })
    }

    private var estimate: String {
        let base = "Amounts are estimates from the providers' prices as published on \(spending.pricesRead). Your provider's bill is what counts, and a reply already being written is finished."
        guard spending.unpricedCalls > 0 else { return base }
        return base + " Calls with no known price this month, left out: \(spending.unpricedCalls)."
    }

    private func note(_ text: String) -> some View {
        Text(text).font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
    }
}
