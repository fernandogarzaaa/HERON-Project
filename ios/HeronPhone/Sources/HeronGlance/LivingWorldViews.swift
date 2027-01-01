import Foundation

/// A clock label and its time interval at the moment this card becomes visible.
public struct LivingWorldEntry {
    public let date: Date
    let state: HeronLiveActivityState
    let hasBriefing: Bool
    /// When a break ends that the sleeping app won't mark as over. Nothing draws the card again then, so a countdown would
    /// stay at 0:00.
    let breakEnd: Date?

    init(date: Date, snapshot: LivingWorldSnapshot) {
        self.date = date
        state = HeronLiveActivityState(snapshot.display(at: date))
        hasBriefing = !snapshot.briefing.isEmpty
        breakEnd = nil
    }

    public init(state: HeronLiveActivityState, date: Date = .now, stale: Bool = false) {
        let displayedAt = stale ? max(date, state.deadline ?? date) : date
        self.date = displayedAt
        self.state = state.display(at: displayedAt)
        hasBriefing = false
        breakEnd = stale && self.state.phase == "breakTime" ? self.state.endDate : nil
    }

    public var title: String {
        switch state.phase {
        case "focusing": "Focus"
        case "breakTime": breakEnd == nil ? "Break" : "Break until"
        case "paused": "Paused"
        default: state.headline
        }
    }

    var countdown: ClosedRange<Date>? {
        guard let deadline = state.endDate, deadline > date else { return nil }
        return date...deadline
    }

    /// WidgetKit can switch to the break and then to done while the phone app sleeps.
    static func timeline(for snapshot: LivingWorldSnapshot, at date: Date) -> [Self] {
        var entries = [Self(date: date, snapshot: snapshot)]
        while let end = entries.last?.countdown?.upperBound {
            entries.append(Self(date: end, snapshot: snapshot))
        }
        return entries
    }
}

#if os(iOS) && canImport(WidgetKit) && canImport(SwiftUI)
import SwiftUI
import WidgetKit

extension LivingWorldEntry: TimelineEntry {
    public var clock: some View {
        Group {
            if let breakEnd { Text(breakEnd, style: .time) }
            else if let countdown { Text(timerInterval: countdown, countsDown: true) }
            else { Text(state.clock) }
        }
        .monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
    }
}

/// Home Screen widget: focus clock and inbox count, from the App Group snapshot.
public struct LivingWorldWidget: Widget {
    public init() {}

    public var body: some WidgetConfiguration {
        StaticConfiguration(kind: "heron.living", provider: LivingWorldProvider()) { entry in
            LivingWorldWidgetView(entry: entry)
        }
        .configurationDisplayName("Heron Focus")
        .description("Focus time and what needs you.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

struct LivingWorldProvider: TimelineProvider {
    func placeholder(in context: Context) -> LivingWorldEntry {
        LivingWorldEntry(date: .now, snapshot: .quiet)
    }

    func getSnapshot(in context: Context, completion: @escaping (LivingWorldEntry) -> Void) {
        completion(LivingWorldEntry(date: .now, snapshot: LivingWorldStore()?.read() ?? .quiet))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<LivingWorldEntry>) -> Void) {
        let snapshot = LivingWorldStore()?.read() ?? .quiet
        let entries = LivingWorldEntry.timeline(for: snapshot, at: .now)
        completion(Timeline(entries: entries, policy: .never))
    }
}

struct LivingWorldWidgetView: View {
    let entry: LivingWorldEntry

    init(entry: LivingWorldEntry) { self.entry = entry }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Heron").font(.caption).foregroundStyle(.secondary)
            HStack(spacing: 4) {
                Text(entry.title)
                if entry.countdown != nil || entry.state.phase == "paused" { entry.clock }
            }
            .font(.headline)
            Text(entry.state.mood.capitalized).font(.caption)
            if entry.hasBriefing {
                Text("Morning briefing").font(.caption2)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .containerBackground(for: .widget) { Color.clear }
    }
}

/// Lock Screen layout for the focus Live Activity. The widget extension draws this.
public struct LivingWorldLockScreen: View {
    public var state: HeronLiveActivityState
    public var stale: Bool

    public init(state: HeronLiveActivityState, stale: Bool = false) {
        self.state = state
        self.stale = stale
    }

    public var body: some View {
        let entry = LivingWorldEntry(state: state, stale: stale)
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text(entry.title).font(.headline)
                Text(entry.state.mood.capitalized).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            entry.clock.font(.title2).multilineTextAlignment(.trailing)
        }
        .padding()
    }
}
#endif
