#if os(iOS) && canImport(WidgetKit) && canImport(SwiftUI)
import SwiftUI
import WidgetKit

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

public struct LivingWorldEntry: TimelineEntry {
    public let date: Date
    let snapshot: LivingWorldSnapshot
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
        let entry = LivingWorldEntry(date: .now, snapshot: snapshot)
        let countingDown = snapshot.phase == "focusing" || snapshot.phase == "breakTime"
        let policy: TimelineReloadPolicy = countingDown ? .never : .after(.now.addingTimeInterval(15 * 60))
        completion(Timeline(entries: [entry], policy: policy))
    }
}

struct LivingWorldWidgetView: View {
    let entry: LivingWorldEntry

    init(entry: LivingWorldEntry) { self.entry = entry }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Heron").font(.caption).foregroundStyle(.secondary)
            LivingWorldHeadline(snapshot: entry.snapshot).font(.headline)
            Text(entry.snapshot.mood.capitalized).font(.caption)
            if !entry.snapshot.briefing.isEmpty {
                Text("Morning briefing").font(.caption2)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .padding()
    }
}

/// Active focus and break clocks count down in SwiftUI. Paused and idle stay on the stored clock.
struct LivingWorldHeadline: View {
    let snapshot: LivingWorldSnapshot

    var body: some View {
        if snapshot.phase == "focusing" || snapshot.phase == "breakTime" {
            HStack(spacing: 4) {
                Text(snapshot.phase == "focusing" ? "Focus" : "Break")
                LivingWorldCountdown(at: snapshot.at, remaining: snapshot.remaining)
            }
        } else {
            Text(snapshot.headline)
        }
    }
}

struct LivingWorldCountdown: View {
    let at: Date
    let remaining: Int

    var body: some View {
        let end = at.addingTimeInterval(TimeInterval(max(remaining, 0)))
        Text(timerInterval: min(at, end)...end, countsDown: true).monospacedDigit()
    }
}

/// Lock Screen layout for the focus Live Activity. The widget extension draws this.
public struct LivingWorldLockScreen: View {
    public var state: HeronLiveActivityState

    public init(state: HeronLiveActivityState) { self.state = state }

    public var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text(state.countsDown ? (state.phase == "focusing" ? "Focus" : "Break") : state.headline).font(.headline)
                Text(state.mood.capitalized).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if state.countsDown {
                LivingWorldCountdown(at: state.at, remaining: state.remaining).font(.title2)
            } else {
                Text(state.clock).font(.title2).monospacedDigit()
            }
        }
        .padding()
    }
}
#endif
