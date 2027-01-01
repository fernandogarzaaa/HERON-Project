#if os(iOS) || os(watchOS)
import SwiftUI
import WidgetKit

public struct GlanceEntry: TimelineEntry {
    public let date: Date
    let glance: Glance?
    let store: GlanceStore?

    var news: Glance.News { glance?.news(at: date) ?? .old }
}

/// Reads what the app left. It asks no computer anything.
struct GlanceProvider: TimelineProvider {
    private static let sample = Glance(computer: "", at: .now, waiting: 1, working: 2, agents: [
        .init(id: "1", name: "Willow", state: .waiting), .init(id: "2", name: "Reed", state: .working), .init(id: "3", name: "Mango", state: .working),
    ])

    private func entry(_ date: Date = .now) -> GlanceEntry {
        let store = GlanceStore()
        return GlanceEntry(date: date, glance: store?.read(), store: store)
    }

    func placeholder(in context: Context) -> GlanceEntry { GlanceEntry(date: .now, glance: Self.sample, store: nil) }

    func getSnapshot(in context: Context, completion: @escaping (GlanceEntry) -> Void) {
        let now = entry()
        completion(context.isPreview && now.glance == nil ? placeholder(in: context) : now)
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<GlanceEntry>) -> Void) {
        let now = entry()
        // Later pictures without waking up: when the numbers get too old, and when the sky changes.
        let hours = [5, 9, 17, 21].compactMap { Calendar.current.nextDate(after: now.date, matching: DateComponents(hour: $0), matchingPolicy: .nextTime) }
        let later = (hours + [now.glance?.ends].compactMap { $0 }).filter { $0 > now.date }.sorted()
        completion(Timeline(entries: [now] + later.map { GlanceEntry(date: $0, glance: now.glance, store: now.store) }, policy: .atEnd))
    }
}

/// Numbers and nothing else, for the Lock Screen and the watch face.
public struct NumbersWidget: Widget {
    public init() {}

    public var body: some WidgetConfiguration {
        StaticConfiguration(kind: "numbers", provider: GlanceProvider()) { NumbersView(entry: $0) }
            .configurationDisplayName("What needs you")
            .description("How many questions wait for you, and how many agents work. No names and no jobs.")
            .supportedFamilies([.accessoryInline, .accessoryCircular, .accessoryRectangular])
    }
}

struct NumbersView: View {
    let entry: GlanceEntry
    @Environment(\.widgetFamily) private var family
    @Environment(\.isLuminanceReduced) private var dim
    @Environment(\.widgetRenderingMode) private var mode

    /// All of it in a sentence, for the line above the clock and for VoiceOver.
    private var line: String {
        guard let glance = entry.glance, entry.news != .old else { return "Open \(GlanceLook.app)" }
        return switch entry.news {
        case .needs: glance.working > 0 ? "\(glance.needsWords), \(glance.workingWords)" : glance.needsWords
        case .working: glance.workingWords
        case .quiet, .old: "All quiet"
        }
    }

    var body: some View {
        Group {
            switch family {
            case .accessoryInline: Text(line)
            case .accessoryCircular: circle
            default: rectangle
            }
        }
        .containerBackground(for: .widget) { Color.clear }
        .widgetURL(entry.news == .needs ? GlanceLink.needs : nil)
    }

    /// Without a number nothing waits.
    private var circle: some View {
        ZStack {
            AccessoryWidgetBackground()
            VStack(spacing: 1) {
                HeronGlyph().frame(width: 28, height: 28).widgetAccentable()
                if let glance = entry.glance, entry.news == .needs { Text("\(glance.waiting)").font(.system(.body, design: .rounded, weight: .bold)).minimumScaleFactor(0.6) }
            }
            .padding(4)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(line)
    }

    private var rectangle: some View {
        HStack(spacing: 8) {
            #if os(watchOS)
            if entry.news != .old, !dim, let agent = entry.glance?.agents.first(where: { $0.state == .waiting }), agent.face != nil {
                GlanceFace(agent, in: entry.store, size: 36).privacySensitive()
            } else { HeronGlyph().frame(width: 32, height: 36).widgetAccentable() }
            #endif
            VStack(alignment: .leading, spacing: 1) {
                if let glance = entry.glance, entry.news != .old {
                    if entry.news == .needs {
                        Label(glance.needsWords, systemImage: "exclamationmark.circle.fill").labelStyle(.titleAndIcon).font(.headline)
                            .foregroundStyle(mode == .fullColor && !dim ? GlanceLook.gold : .primary).widgetAccentable()
                    }
                    Text(glance.working > 0 ? glance.workingWords : entry.news == .needs ? "None working" : "All quiet").font(entry.news == .needs ? .body : .headline)
                    Text("\(GlanceLook.app), \(glance.at, style: .time)").font(.caption).foregroundStyle(.secondary)
                } else {
                    Text("Open to update").font(.headline)
                    Text(GlanceLook.app).font(.caption).foregroundStyle(.secondary)
                }
            }
            .lineLimit(1).minimumScaleFactor(0.8)
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }
}
#endif

#if os(iOS)
/// The lake, small: who needs you, or Heron at work or asleep.
public struct LakeWidget: Widget {
    public init() {}

    public var body: some WidgetConfiguration {
        StaticConfiguration(kind: "lake", provider: GlanceProvider()) { LakeWidgetView(entry: $0) }
            .configurationDisplayName("The lake")
            .description("See at a glance whether something needs you.")
            .supportedFamilies([.systemSmall])
            .contentMarginsDisabled()
    }
}

struct LakeWidgetView: View {
    let entry: GlanceEntry
    @Environment(\.widgetRenderingMode) private var mode
    @Environment(\.showsWidgetContainerBackground) private var hasGround
    @Environment(\.redactionReasons) private var redaction

    /// The 3D picture is the whole ground. Where the system tints the widget, takes the ground away or hides what is
    /// private, the flat lake and the cut-out character serve.
    private var scene: GlanceScene? {
        guard mode == .fullColor, hasGround, !redaction.contains(.privacy) else { return nil }
        return GlanceScene(entry.glance?.figure(at: entry.date), at: entry.date, in: entry.store)
    }

    private var words: (title: String, more: String?) {
        guard let glance = entry.glance else { return ("Open to update", nil) }
        return switch entry.news {
        case .needs: (glance.needsWords, glance.working > 0 ? glance.workingWords : nil)
        case .working: (glance.workingWords, "Nothing needs you")
        case .quiet: ("All quiet", glance.finishedWords)
        case .old: ("Open to update", "Last heard \(glance.at.formatted(date: Calendar.current.isDate(glance.at, inSameDayAs: entry.date) ? .omitted : .abbreviated, time: .shortened))")
        }
    }

    var body: some View {
        GeometryReader { box in
            ZStack(alignment: .bottomLeading) {
                if let scene {
                    scene.frame(width: box.size.width, height: box.size.height).clipped()
                        .overlay(GlanceLook.deep.opacity(entry.news == .old ? 0.45 : 0))
                        .privacySensitive()
                } else {
                    GlancePicture(entry.glance?.figure(at: entry.date), in: entry.store)
                        .frame(width: box.size.height * 0.72, height: box.size.height * 0.72)
                        .opacity(entry.news == .old ? 0.5 : 1)
                        .privacySensitive()
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                        .padding(.top, 8)
                }
                // The foot of the character goes under the dark, as on the lake.
                LinearGradient(colors: [GlanceLook.deep.opacity(0), GlanceLook.deep.opacity(0.88)], startPoint: UnitPoint(x: 0.5, y: 0.5), endPoint: UnitPoint(x: 0.5, y: 0.82))
                    .opacity(mode == .fullColor ? 1 : 0)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 5) {
                        if entry.news == .needs { Image(systemName: "exclamationmark.circle.fill") }
                        Text(words.title)
                    }
                    .font(.headline)
                    .foregroundStyle(entry.news == .needs ? GlanceLook.gold : .white).widgetAccentable()
                    if let more = words.more { Text(more).font(.footnote.weight(.medium)).foregroundStyle(.white.opacity(0.92)) }
                }
                .lineLimit(1).minimumScaleFactor(0.75)
                .padding(.horizontal, 14).padding(.bottom, 13)
            }
        }
        .accessibilityElement(children: .combine)
        .containerBackground(for: .widget) { GlanceLake(date: entry.date) }
        .widgetURL(entry.news == .needs ? GlanceLink.needs : nil)
    }
}

/// Up to three agents and what they do. Names, but no jobs.
public struct TeamWidget: Widget {
    public init() {}

    public var body: some WidgetConfiguration {
        StaticConfiguration(kind: "team", provider: GlanceProvider()) { TeamWidgetView(entry: $0) }
            .configurationDisplayName("Your team")
            .description("Who needs you and who is at work.")
            .supportedFamilies([.systemMedium])
    }
}

struct TeamWidgetView: View {
    let entry: GlanceEntry

    var body: some View {
        Group {
            if let glance = entry.glance, entry.news != .old, !glance.agents.isEmpty { list(glance) } else { summary }
        }
        .foregroundStyle(GlanceLook.ink)
        .containerBackground(for: .widget) { GlanceLook.ground }
        .widgetURL(entry.news == .needs ? GlanceLink.needs : nil)
    }

    private func list(_ glance: Glance) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(glance.agents.prefix(3)) { agent in
                HStack(spacing: 10) {
                    GlanceFace(agent, in: entry.store, size: 34).privacySensitive()
                    Text(agent.name).font(.callout.weight(.semibold)).privacySensitive()
                    Spacer(minLength: 8)
                    Text(agent.state.words).font(.subheadline).foregroundStyle(agent.state == .waiting ? GlanceLook.gold : GlanceLook.ink2)
                    mark(agent.state).frame(width: 20)
                }
                .lineLimit(1)
                .accessibilityElement(children: .combine)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: glance.agents.count < 3 ? .topLeading : .leading)
    }

    @ViewBuilder
    private func mark(_ state: Glance.State) -> some View {
        switch state {
        case .waiting: Image(systemName: "exclamationmark.circle.fill").foregroundStyle(GlanceLook.gold).widgetAccentable()
        case .working: Circle().fill(GlanceLook.accent).frame(width: 10, height: 10)
        case .resting: Circle().stroke(GlanceLook.ink2, lineWidth: 2).frame(width: 9, height: 9)
        }
    }

    /// When only the numbers are known, or nothing new.
    private var summary: some View {
        HStack(spacing: 14) {
            HeronGlyph().frame(width: 54, height: 58).foregroundStyle(GlanceLook.ink2)
            VStack(alignment: .leading, spacing: 3) {
                if let glance = entry.glance, entry.news != .old {
                    if entry.news == .needs { Text(glance.needsWords).font(.title3.weight(.semibold)).foregroundStyle(GlanceLook.gold).widgetAccentable() }
                    Text(glance.working > 0 ? glance.workingWords : entry.news == .needs ? "None working" : "All quiet").font(.headline)
                } else {
                    Text("Open to update").font(.title3.weight(.semibold))
                    Text("\(GlanceLook.app) shows your team here.").font(.subheadline).foregroundStyle(GlanceLook.ink2)
                }
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }
}
#endif
