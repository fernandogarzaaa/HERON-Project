#if (os(iOS) || os(watchOS)) && canImport(WidgetKit) && canImport(SwiftUI)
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

struct LivingWorldEntry: TimelineEntry {
    let date: Date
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
        completion(Timeline(entries: [entry], policy: .after(.now.addingTimeInterval(60))))
    }
}

public struct LivingWorldWidgetView: View {
    let entry: LivingWorldEntry

    public init(entry: LivingWorldEntry) { self.entry = entry }

    public var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Heron").font(.caption).foregroundStyle(.secondary)
            Text(entry.snapshot.headline).font(.headline)
            Text(entry.snapshot.mood.capitalized).font(.caption)
            if !entry.snapshot.briefing.isEmpty {
                Text(entry.snapshot.briefing).font(.caption2).lineLimit(3)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .padding()
    }
}

/// Lock Screen layout for the focus Live Activity. The widget extension draws this.
public struct LivingWorldLockScreen: View {
    public var state: HeronLiveActivityState

    public init(state: HeronLiveActivityState) { self.state = state }

    public var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text(state.headline).font(.headline)
                Text(state.mood.capitalized).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Text(state.clock).font(.title2).monospacedDigit()
        }
        .padding()
    }
}
#endif
