import HeronGlance
import SwiftUI

@main
struct WatchApp: App {
    @State private var model = WatchModel()

    var body: some Scene {
        WindowGroup {
            WatchRoot(model: model)
        }
    }
}

struct WatchRoot: View {
    let model: WatchModel
    @Environment(\.isLuminanceReduced) private var dim

    var body: some View {
        NavigationStack { HomeView(model: model) }
            .foregroundStyle(GlanceLook.ink)
            // With the wrist down others can see it, so names and questions are covered.
            .redacted(reason: dim ? .privacy : [])
    }
}

/// The lake: who needs you, or Heron at work or asleep.
struct HomeView: View {
    let model: WatchModel
    @Environment(\.isLuminanceReduced) private var dim

    var body: some View {
        // What it shows gets old by itself, and the sky changes.
        TimelineView(.everyMinute) { context in
            let glance = model.glance, news = glance?.news(at: context.date) ?? .old
            // Read so that a picture that arrives is looked for again.
            let _ = model.pictures
            let scene = dim ? nil : GlanceScene(glance?.figure(at: context.date), at: context.date, in: model.store)
            VStack(spacing: 4) {
                if dim { HeronGlyph().foregroundStyle(GlanceLook.ink2).frame(width: 64, height: 68).frame(maxHeight: .infinity) } else if scene != nil {
                    // The character is part of the picture behind.
                    Color.clear.frame(maxHeight: .infinity)
                } else {
                    GlancePicture(glance?.figure(at: context.date), in: model.store).id(model.pictures)
                        .opacity(news == .old ? 0.5 : 1)
                        .frame(maxHeight: .infinity)
                }
                VStack(spacing: 2) { words(glance, news) }
                    .frame(maxWidth: .infinity).padding(.bottom, 12)
            }
            // The corners below are empty, and the character needs the room.
            .ignoresSafeArea(edges: .bottom)
            .containerBackground(for: .navigation) {
                if dim { Color.black } else if let scene {
                    WatchLake(scene: scene, isOld: news == .old)
                } else {
                    GlanceLake(date: context.date)
                        // Behind the clock and the name, which are white by day too.
                        .overlay(alignment: .top) { LinearGradient(colors: [GlanceLook.deep.opacity(0.6), GlanceLook.deep.opacity(0)], startPoint: .top, endPoint: .bottom).frame(height: 90) }
                }
            }
        }
        .navigationTitle { Text(GlanceLook.app).foregroundStyle(GlanceLook.ink).frame(maxWidth: .infinity, alignment: .leading) }
        .toolbar {
            // Without a computer there is nobody to talk to.
            if let glance = model.glance {
                ToolbarItem(placement: .topBarTrailing) {
                    NavigationLink { TalkView(model: model, agent: "heron") } label: { Image(systemName: "mic.fill") }.accessibilityLabel(dim ? "Talk to your main assistant" : glance.mainTalkLabel)
                }
            }
        }
    }

    @ViewBuilder
    private func words(_ glance: Glance?, _ news: Glance.News) -> some View {
        if let glance, news != .old {
            if news == .needs {
                NavigationLink { AsksView(model: model) } label: {
                    // Lower than the system's button, which would leave no room for the character.
                    Text(glance.needsWords).font(.headline).foregroundStyle(GlanceLook.onGold)
                        .frame(maxWidth: .infinity, minHeight: 40).background(GlanceLook.gold, in: .capsule).contentShape(.capsule)
                }
                .buttonStyle(.plain).padding(.horizontal, 12)
            }
            NavigationLink { TeamView(model: model) } label: {
                VStack(spacing: 0) {
                    Text(glance.working > 0 ? glance.workingWords : news == .needs ? "None working" : "All quiet").font(.headline)
                    if news == .quiet, let finished = glance.finishedWords { Text(finished).font(.footnote).foregroundStyle(GlanceLook.ink2) }
                }
                .frame(maxWidth: .infinity, minHeight: 32).contentShape(.rect)
            }
            .buttonStyle(.plain).accessibilityHint("Shows your team")
        } else {
            Text("Open \(GlanceLook.app) on your iPhone").font(.headline).multilineTextAlignment(.center)
            if let glance { Text("Last heard \(glance.at.formatted(date: .omitted, time: .shortened))").font(.footnote).foregroundStyle(GlanceLook.ink2) }
        }
    }
}

/// The 3D lake with its character in the upper part of the screen, fading into deep water where the words are.
private struct WatchLake: View {
    let scene: GlanceScene
    let isOld: Bool

    var body: some View {
        GeometryReader { box in
            ZStack(alignment: .top) {
                GlanceLook.deep
                scene.frame(width: box.size.width, height: box.size.width).clipped()
                    .overlay(GlanceLook.deep.opacity(isOld ? 0.45 : 0))
                    .overlay {
                        // Dark at the top for the clock and the name, and into the water at the foot.
                        LinearGradient(stops: [.init(color: GlanceLook.deep, location: 0), .init(color: GlanceLook.deep.opacity(0.35), location: 0.08),
                                               .init(color: GlanceLook.deep.opacity(0), location: 0.2), .init(color: GlanceLook.deep.opacity(0), location: 0.62),
                                               .init(color: GlanceLook.deep, location: 1)], startPoint: .top, endPoint: .bottom)
                    }
                    .offset(y: box.size.height * 0.04)
            }
        }
        .ignoresSafeArea()
    }
}

struct TeamView: View {
    let model: WatchModel

    var body: some View {
        List(model.glance?.agents ?? []) { agent in
            NavigationLink { TalkView(model: model, agent: agent.id) } label: {
                HStack(spacing: 10) {
                    GlanceFace(agent, in: model.store, size: 38).id(model.pictures)
                    VStack(alignment: .leading) {
                        Text(agent.name).font(.headline)
                        Text(agent.state.words).font(.footnote).foregroundStyle(agent.state == .waiting ? GlanceLook.gold : GlanceLook.ink2)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "mic.fill").foregroundStyle(GlanceLook.ink2)
                }
            }
            .privacySensitive()
            .accessibilityElement(children: .combine)
            .accessibilityHint("Talks to this agent")
        }
        .overlay { if model.glance?.agents.isEmpty ?? true { OnPhone(text: "Open \(GlanceLook.app) on your iPhone to see who it is") } }
        .navigationTitle("Your team")
    }
}

/// What waits. One question is shown at once, several as a list.
struct AsksView: View {
    let model: WatchModel

    var body: some View {
        let asks = model.glance?.asks ?? []
        // Another question starts anew, also when it takes the place of one that was sent to the phone.
        if asks.count == 1 { AskView(model: model, ask: asks[0]).id("\(model.glance?.computer ?? "")|\(asks[0].id)") } else {
            List(asks) { ask in
                NavigationLink { AskView(model: model, ask: ask) } label: { Text(ask.words).privacySensitive() }
            }
            .overlay { if asks.isEmpty { OnPhone(text: "Open \(GlanceLook.app) on your iPhone to see the question") } }
            .navigationTitle("Needs you")
        }
    }
}

/// A question without its details. It is answered on the iPhone, where all of it can be read.
struct AskView: View {
    let model: WatchModel
    let ask: Glance.Ask
    @State private var sent = false
    @State private var changed = false
    /// The iPhone mark shown once the answer is sent, 44 points at the standard text size.
    @ScaledMetric(relativeTo: .largeTitle) private var phoneMarkSize: CGFloat = 44

    private var agent: Glance.Agent? { model.glance?.agents.first { $0.id == ask.agent } }

    var body: some View {
        ScrollView {
            if sent {
                VStack(spacing: 10) {
                    Image(systemName: "iphone").font(.system(size: phoneMarkSize)).foregroundStyle(GlanceLook.gold)
                    Text("Open \(GlanceLook.app) on your iPhone").font(.headline)
                    Text("Check that computer’s pending questions.").font(.footnote).foregroundStyle(GlanceLook.ink2)
                }
            } else {
                VStack(spacing: 8) {
                    if let agent { GlanceFace(agent, in: model.store, size: 52).id(model.pictures) }
                    Text(ask.words).font(.headline)
                    Text("See it all on your iPhone").font(.footnote).foregroundStyle(GlanceLook.ink2)
                    let computer = model.glance?.computer
                    if changed {
                        Text("This question has changed. Check your iPhone.").font(.footnote)
                    }
                    Button {
                        sent = model.show(ask, from: computer)
                        changed = !sent
                    } label: { Text("Answer on iPhone").font(.headline) }
                        .buttonStyle(.borderedProminent).tint(GlanceLook.accent).foregroundStyle(GlanceLook.onAccent)
                }
                .privacySensitive()
            }
        }
        .multilineTextAlignment(.center)
        .navigationTitle(agent?.name ?? "Question")
    }
}

/// When a notification brought only the numbers.
struct OnPhone: View {
    let text: String
    var body: some View { Text(text).font(.callout).multilineTextAlignment(.center).foregroundStyle(GlanceLook.ink2).padding() }
}
