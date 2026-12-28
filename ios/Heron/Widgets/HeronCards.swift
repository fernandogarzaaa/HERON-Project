import ActivityKit
import AppIntents
import HeronGlance
import SwiftUI
import WidgetKit

// The cards on the Lock Screen and in the Dynamic Island. Nothing on them can say yes to anything.

struct WorkCardWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: WorkActivity.self) { context in
            Card { WorkCardView(work: Work(context), isSmall: $0) }
                .widgetURL(Work(context).link)
        } dynamicIsland: { context in
            let work = Work(context)
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) { Figure(name: work.figure).frame(width: 56, height: 56) }
                DynamicIslandExpandedRegion(.trailing) { work.clock.font(.callout).foregroundStyle(GlanceLook.ink2).frame(width: 64).padding(.top, 4) }
                DynamicIslandExpandedRegion(.bottom) { WorkWords(work: work).frame(maxWidth: .infinity, alignment: .leading) }
            } compactLeading: {
                HeronGlyph().frame(width: 20, height: 22).foregroundStyle(work.color).accessibilityLabel(work.headline)
            } compactTrailing: {
                work.count.accessibilityHidden(true)
            } minimal: {
                HeronGlyph().frame(width: 18, height: 20).foregroundStyle(work.color).accessibilityLabel(work.headline)
            }
            .widgetURL(work.link)
            .keylineTint(work.color)
        }
        .alsoSmall()
    }
}

struct CallCardWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: CallActivity.self) { context in
            Card { CallCardView(startedAt: context.attributes.startedAt, state: context.state, isSmall: $0) }
                .widgetURL(link(context.state))
        } dynamicIsland: { context in
            let state = context.state
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) { Figure(name: GlanceStore()?.read()?.heron?.waving).frame(width: 56, height: 56) }
                DynamicIslandExpandedRegion(.trailing) { HangUpButton() }
                DynamicIslandExpandedRegion(.center) { CallWordsView(startedAt: context.attributes.startedAt, state: state).frame(maxWidth: .infinity, alignment: .leading) }
            } compactLeading: {
                Image(systemName: state.isMuted ? "mic.slash.fill" : "phone.fill").foregroundStyle(state.color).accessibilityLabel(state.headline)
            } compactTrailing: {
                Clock(since: context.attributes.startedAt).frame(maxWidth: 48).foregroundStyle(state.color)
            } minimal: {
                Image(systemName: state.isMuted ? "mic.slash.fill" : "phone.fill").foregroundStyle(state.color).accessibilityLabel(state.headline)
            }
            .widgetURL(link(state))
            .keylineTint(state.color)
        }
        .alsoSmall()
    }

    private func link(_ state: CallActivity.ContentState) -> URL? { state.needsYou ? GlanceLink.needs : nil }
}

private extension WidgetConfiguration {
    /// A layout of its own on the Watch, where iOS can show one.
    func alsoSmall() -> some WidgetConfiguration {
        if #available(iOS 18, *) { return supplementalActivityFamilies([.small]) }
        return self
    }
}

// MARK: The work

/// A work card, ready to draw.
private struct Work {
    let card: WorkCard?
    let isOld: Bool
    let startedAt: Date

    init(_ context: ActivityViewContext<WorkActivity>) {
        card = context.attributes.card(context.state)
        isOld = context.isStale
        startedAt = context.attributes.startedAt
    }

    var headline: String {
        guard let card, !isOld || card.over else { return "Open \(GlanceLook.app) for the latest" }
        return card.headline
    }

    var line: String? { isOld ? nil : card?.line }
    private var needsYou: Bool { !isOld && card?.waiting ?? 0 > 0 }
    var color: Color { needsYou ? GlanceLook.gold : GlanceLook.accent }
    var link: URL? { needsYou ? GlanceLink.needs : nil }

    var figure: String? {
        let heron = GlanceStore()?.read()?.heron
        guard let card, !isOld else { return heron?.sleeping }
        return card.waiting > 0 ? heron?.waving : card.over ? heron?.sleeping : heron?.fishing
    }

    @ViewBuilder var clock: some View { if let card, !card.over, !isOld { Clock(since: startedAt) } }

    @ViewBuilder var count: some View {
        if isOld || card == nil { Image(systemName: "ellipsis").foregroundStyle(GlanceLook.ink2) }
        else if let card, card.waiting > 0 { Image(systemName: "exclamationmark.circle.fill").foregroundStyle(GlanceLook.gold) }
        else if let card, card.over { Image(systemName: "checkmark").foregroundStyle(GlanceLook.accent) }
        else if let card { Text("\(card.working)").monospacedDigit().foregroundStyle(GlanceLook.accent) }
    }
}

private struct WorkWords: View {
    let work: Work

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(work.headline).font(.headline).foregroundStyle(work.color == GlanceLook.gold ? GlanceLook.gold : GlanceLook.ink).lineLimit(2)
            if let line = work.line { Text(line).font(.subheadline).foregroundStyle(GlanceLook.ink2).lineLimit(1) }
        }
        .accessibilityElement(children: .combine)
    }
}

private struct WorkCardView: View {
    let work: Work
    let isSmall: Bool

    var body: some View {
        HStack(spacing: 12) {
            Figure(name: work.figure).frame(width: isSmall ? 34 : 64, height: isSmall ? 34 : 64)
            WorkWords(work: work)
            Spacer(minLength: 0)
            if !isSmall { work.clock.font(.callout).foregroundStyle(GlanceLook.ink2).frame(width: 64) }
        }
    }
}

// MARK: The call

private extension CallActivity.ContentState {
    var headline: String { needsYou ? "Needs your yes" : name.map { "On a call with \($0)" } ?? "On a call" }
    var color: Color { needsYou ? GlanceLook.gold : GlanceLook.accent }
}

private struct CallWordsView: View {
    let startedAt: Date
    let state: CallActivity.ContentState

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(state.headline).font(.headline).foregroundStyle(state.needsYou ? GlanceLook.gold : GlanceLook.ink).lineLimit(2)
            HStack(spacing: 6) {
                if state.needsYou { Text("Open \(GlanceLook.app)") } else {
                    if state.isMuted { Label("Muted", systemImage: "mic.slash.fill") }
                    Clock(since: startedAt, leading: true)
                }
            }
            .font(.subheadline).foregroundStyle(GlanceLook.ink2).lineLimit(1)
        }
    }
}

private struct CallCardView: View {
    let startedAt: Date
    let state: CallActivity.ContentState
    let isSmall: Bool

    var body: some View {
        HStack(spacing: 12) {
            if !isSmall { Figure(name: GlanceStore()?.read()?.heron?.waving).frame(width: 64, height: 64) }
            CallWordsView(startedAt: startedAt, state: state)
            Spacer(minLength: 0)
            HangUpButton()
        }
    }
}

private struct HangUpButton: View {
    var body: some View {
        Button(intent: HangUp()) { Image(systemName: "phone.down.fill").font(.title3).foregroundStyle(.white).frame(width: 48, height: 48).background(Color(red: 0.83, green: 0.18, blue: 0.15), in: .circle) }
            .buttonStyle(.plain).accessibilityLabel("Hang up")
    }
}

// MARK: Parts

/// The ground of a card. Its content hears whether it is on the Watch, where there is less room.
private struct Card<Content: View>: View {
    @ViewBuilder let content: (Bool) -> Content

    var body: some View {
        Group { if #available(iOS 18, *) { Fitted(content: content) } else { content(false).padding(14) } }
            .foregroundStyle(GlanceLook.ink).activityBackgroundTint(GlanceLook.ground).activitySystemActionForegroundColor(GlanceLook.ink)
    }
}

@available(iOS 18, *)
private struct Fitted<Content: View>: View {
    let content: (Bool) -> Content
    @Environment(\.activityFamily) private var family

    var body: some View { content(family == .small).padding(family == .small ? 6 : 14) }
}

/// Heron as the app last drew it, or in one colour when it hasn't.
private struct Figure: View {
    let name: String?
    private let store = GlanceStore()

    var body: some View {
        if let name, store?.picture(name) != nil { GlancePicture(name, in: store) } else { HeronGlyph().foregroundStyle(GlanceLook.ink2).padding(6).accessibilityHidden(true) }
    }
}

/// Focus session on the Lock Screen and in the Dynamic Island. The snapshot stays on the phone.
struct FocusCardWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: HeronLiveActivityAttributes.self) { context in
            LivingWorldLockScreen(state: HeronLiveActivityState(context.state))
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) { Text("Heron").font(.caption) }
                DynamicIslandExpandedRegion(.trailing) { FocusClock(state: context.state) }
                DynamicIslandExpandedRegion(.bottom) { FocusHeadline(state: context.state).frame(maxWidth: .infinity, alignment: .leading) }
            } compactLeading: {
                Image(systemName: "timer").accessibilityLabel(context.state.headline)
            } compactTrailing: {
                FocusClock(state: context.state)
            } minimal: {
                Image(systemName: "timer").accessibilityLabel(context.state.headline)
            }
        }
    }
}

/// How long it has been going. iOS counts by itself, so this needs no news.
private struct Clock: View {
    let since: Date
    var leading = false
    var until: Date? = nil
    var countsDown = false

    var body: some View {
        if countsDown, let until {
            Text(timerInterval: min(since, until)...until, countsDown: true).monospacedDigit().multilineTextAlignment(leading ? .leading : .trailing)
        } else {
            Text(timerInterval: since...since.addingTimeInterval(8 * 3600), countsDown: false).monospacedDigit().multilineTextAlignment(leading ? .leading : .trailing)
        }
    }
}

/// Focus and break clocks count down from the Live Activity snapshot. Pause keeps the stored clock.
private struct FocusClock: View {
    let state: HeronLiveActivityAttributes.ContentState

    var body: some View {
        if state.countsDown {
            Clock(since: state.at, until: state.endDate, countsDown: true)
        } else {
            Text(state.clock).monospacedDigit()
        }
    }
}

private struct FocusHeadline: View {
    let state: HeronLiveActivityAttributes.ContentState

    var body: some View {
        if state.countsDown {
            Text(state.phase == "focusing" ? "Focus" : "Break")
        } else {
            Text(state.headline)
        }
    }
}
