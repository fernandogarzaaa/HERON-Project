import SwiftUI
import HeronText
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
            Menu(words: "More") {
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

    private var offers: [Suggestion] { model.inbox.offers }

    var body: some View {
        if model.offers.settings != nil || model.offers.error != nil || !offers.isEmpty {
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
                }
                if let summary = model.offerSourceSummary {
                    HStack(spacing: Spacing.s3) {
                        VStack(alignment: .leading, spacing: Spacing.s1) {
                            Text(summary)
                            if model.canShowOfferStatus, let line = model.offers.statusLine { Text(line) }
                        }
                        .font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: Spacing.s3)
                        Button(model.offers.isOn ? "Review in Settings" : "Choose sources") {
                            model.openSettings(.connections)
                            openSettings()
                        }
                        .buttonStyle(HButtonStyle(.link))
                    }
                }
                OfferSettingsError(offers: model.offers)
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
}

private struct OfferSettingsError: View {
    let offers: OffersStore
    @Environment(\.heronTheme) private var theme

    var body: some View {
        if let error = offers.error {
            HStack(spacing: Spacing.s2) {
                Text(error).font(HeronFont.callout).foregroundStyle(theme.danger).fixedSize(horizontal: false, vertical: true)
                Button("Reload") { Task { await offers.load() } }.buttonStyle(HButtonStyle(.link))
                    .disabled(offers.saving)
            }
        }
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
            if let settings = offers.settings, !offers.needsReload {
                Toggle(settings.usesLegacyWork ? "Legacy work" : "Bring me tasks to approve",
                       isOn: Binding(get: { offers.isOn }, set: { on in Task { await offers.setOn(on) } }))
                    .disabled(offers.saving || model.settings.awarenessBusy || (!offers.isOn && settings.sources.isEmpty))
                if let summary = model.offerSourceSummary {
                    Text(summary).font(HeronFont.callout).foregroundStyle(theme.ink).fixedSize(horizontal: false, vertical: true)
                }
                if settings.usesLegacyWork {
                    Text("Choosing a source replaces legacy work with suggestions for your approval.")
                        .font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
                }
                Text(settings.sources == [.sessions]
                     ? "\(model.agentName) can look for unfinished AI sessions on this Mac. Continuing a session can send details to a model."
                     : "\(model.agentName) can send details from selected sources, saved preferences and earlier suggestions to your model provider. Review suggestions on Today or in the Inbox.")
                    .font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
                ForEach(OfferSource.allCases) { source in
                    let selected = settings.selectedSources.contains(source)
                    let needsAccess = source == .sessions && model.offerSessionAccess != true
                    VStack(alignment: .leading, spacing: 1) {
                        Toggle(OffersStore.title(source), isOn: Binding(get: { selected },
                                                                        set: { on in Task { await offers.set(source, on) } }))
                            .disabled(offers.saving || model.settings.awarenessBusy || (needsAccess && !selected))
                        Text(OffersStore.explanation(source)).font(HeronFont.callout).foregroundStyle(theme.ink2)
                            .fixedSize(horizontal: false, vertical: true)
                        if needsAccess {
                            Text(model.offerSessionAccess == false ? "AI session access is off." : "AI session access is unconfirmed.")
                                .font(HeronFont.callout).foregroundStyle(theme.ink2)
                            Button("Review AI sessions") {
                                SettingsMainAction.sessions.perform(on: model) { openWindow(id: $0) }
                            }
                            .buttonStyle(HButtonStyle(.link)).disabled(model.sessionNavigationIssue != nil)
                            if let issue = model.sessionNavigationIssue {
                                Text(issue).font(HeronFont.callout).foregroundStyle(theme.ink2)
                            }
                        }
                    }
                    .padding(.leading, Spacing.s4)
                }
                if model.canShowOfferStatus, let line = offers.statusLine {
                    Text(line).font(HeronFont.callout).foregroundStyle(theme.ink).fixedSize(horizontal: false, vertical: true)
                    if let check = settings.lastCheck {
                        LabeledContent(settings.usesLegacyWork ? "Last recorded check" : "Model suggestions") { Text(check.formatted(date: .abbreviated, time: .shortened)) }
                            .font(HeronFont.callout).foregroundStyle(theme.ink2)
                    }
                }
                if model.canShowOfferStatus, offers.needsSubscriptionConsent, model.settings.settings?.allowSubscriptionUnattended == false {
                    Button("Let \(model.agentName) use my subscription for this") { Task { await model.settings.setUnattended(true) } }
                        .buttonStyle(HButtonStyle(.secondary))
                    Text("This also lets schedules use it. Check your provider's terms first.").font(HeronFont.callout).foregroundStyle(theme.ink2)
                }
            }
            OfferSettingsError(offers: offers)
        }
        .task { await offers.load() }
    }
}
