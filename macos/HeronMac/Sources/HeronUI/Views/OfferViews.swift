import SwiftUI
import HeronCore

/// The answers to an offer other than doing it.
struct DeclineOfferMenu: View {
    let suggestion: Suggestion
    let answer: (SuggestionAnswer) -> Void

    var body: some View {
        if suggestion.cardClass == nil {
            Button("Not now") { answer(.dismiss) }.buttonStyle(HButtonStyle(.secondary))
        } else {
            Button("Not now") { answer(.snooze) }.buttonStyle(HButtonStyle(.secondary))
            Menu("More") {
                Button("Not useful") { answer(.dismiss) }
                Divider()
                Button("Don't suggest this again") { answer(.neverSource) }
                Button("Never suggest this kind of work") { answer(.neverKind) }
            }
            .menuStyle(.borderlessButton).fixedSize()
        }
    }
}

/// Today's first panel: what Heron can do now, or how to have it look.
struct OffersPanel: View {
    @Bindable var model: AppModel
    @Environment(\.heronTheme) private var theme
    @Environment(\.openSettings) private var openSettings

    private var offers: [Suggestion] { model.inbox.suggestions }

    var body: some View {
        if model.offers.settings != nil || !offers.isEmpty {
            VStack(alignment: .leading, spacing: Spacing.s2) {
                SectionLabel("\(model.agentName) can do these for you")
                if !offers.isEmpty {
                    RowGroup {
                        ForEach(Array(offers.prefix(5).enumerated()), id: \.element.id) { i, s in
                            if i > 0 { RowDivider() }
                            row(s)
                        }
                    }
                    if offers.count > 5 {
                        Button("See all \(offers.count) in the Inbox") { model.selection = .inbox }.buttonStyle(HButtonStyle(.link))
                    }
                } else if !model.offers.isOn {
                    turnOn
                } else if let line = model.offers.statusLine {
                    HStack(spacing: Spacing.s3) {
                        Text(line).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
                        if model.offers.needsSubscriptionConsent {
                            Button("Review in Settings") { model.openSettings(.connections); openSettings() }.buttonStyle(HButtonStyle(.link))
                        }
                    }
                }
                ForEach(model.startedOffers) { started in
                    HStack {
                        Text("Started: \(started.title)").font(HeronFont.callout).foregroundStyle(theme.ink2).lineLimit(1)
                        Button("Open") { Task { await model.openConversation(started.id) } }.buttonStyle(HButtonStyle(.link))
                    }
                }
                if let error = model.inbox.answerError {
                    Text(error).font(HeronFont.callout).foregroundStyle(theme.danger).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func row(_ s: Suggestion) -> some View {
        HStack(spacing: Spacing.s3) {
            VStack(alignment: .leading, spacing: 1) {
                Text(s.title).foregroundStyle(theme.ink).lineLimit(2)
                Text(s.why).font(HeronFont.callout).foregroundStyle(theme.ink2).lineLimit(2)
            }
            Spacer(minLength: Spacing.s3)
            Button("Details") { model.review(suggestion: s.id) }.buttonStyle(HButtonStyle(.link))
            DeclineOfferMenu(suggestion: s) { a in Task { await model.inbox.answer(s, a) } }
            Button("Do it") { Task { await model.approve(s, open: false) } }.buttonStyle(HButtonStyle(.primary))
                .accessibilityLabel("Do it: \(s.title)")
        }
        .padding(.horizontal, Spacing.s4).padding(.vertical, 10)
        .accessibilityElement(children: .contain)
    }

    private var turnOn: some View {
        HStack(spacing: Spacing.s4) {
            VStack(alignment: .leading, spacing: Spacing.s1) {
                Text("Let \(model.agentName) find work it can do").font(HeronFont.title3).foregroundStyle(theme.ink)
                Text("\(model.agentName) looks through your email, calendar, open tasks and unfinished code, and brings you tasks to approve. What it reads goes to your model provider. Nothing starts until you approve it.")
                    .font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: Spacing.s4)
            Button("Bring me tasks") { Task { await model.offers.setOn(true) } }.buttonStyle(HButtonStyle(.primary))
        }
        .heronCard()
    }
}

/// Settings › Connections: the switch, its sources, and what the last check found.
struct OffersSettings: View {
    @Bindable var model: AppModel
    @Environment(\.heronTheme) private var theme
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let offers = model.offers
        VStack(alignment: .leading, spacing: Spacing.s2) {
            Toggle("Bring me tasks to approve", isOn: Binding(get: { offers.isOn }, set: { on in Task { await offers.setOn(on) } }))
                .disabled(offers.settings == nil)
            Text("\(model.agentName) looks for work it can do and offers it on Today and in a notification. What it reads goes to your model provider. Nothing starts until you approve it.")
                .font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
            if offers.isOn {
                ForEach(OfferSource.allCases) { source in
                    VStack(alignment: .leading, spacing: 1) {
                        Toggle(OffersStore.title(source), isOn: Binding(get: { offers.settings?.sources.contains(source) ?? false },
                                                                        set: { on in Task { await offers.set(source, on) } }))
                        Text(OffersStore.explanation(source)).font(HeronFont.callout).foregroundStyle(theme.ink2)
                            .fixedSize(horizontal: false, vertical: true)
                        if source == .sessions, model.offersNeedSessions {
                            Button("Turn on in AI sessions") { model.go(.sessions); openWindow(id: "main") }.buttonStyle(HButtonStyle(.link))
                        }
                    }
                    .padding(.leading, Spacing.s4)
                }
                if let line = offers.statusLine {
                    Text(line).font(HeronFont.callout).foregroundStyle(theme.ink).fixedSize(horizontal: false, vertical: true)
                }
                if offers.needsSubscriptionConsent, model.settings.settings?.allowSubscriptionUnattended == false {
                    Button("Let Heron use my subscription for this") { Task { await model.settings.setUnattended(true) } }
                        .buttonStyle(HButtonStyle(.secondary))
                    Text("This also lets schedules use it. Check your provider's terms first.").font(HeronFont.callout).foregroundStyle(theme.ink2)
                }
            }
            if let error = offers.error { Text(error).font(HeronFont.callout).foregroundStyle(theme.danger) }
        }
        .task {
            await offers.load()
            await model.inherit.load()
        }
    }
}
