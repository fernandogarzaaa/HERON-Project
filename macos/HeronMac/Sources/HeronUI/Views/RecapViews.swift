import SwiftUI
import AppKit
import HeronAvatar
import HeronCore
import HeronLake
import HeronPlaces

/// Tells the core when the owner is really using Heron, and shows the year's sheet.
struct RecapPresence: ViewModifier {
    let model: AppModel

    func body(content: Content) -> some View {
        content
            .task {
                while !Task.isCancelled {
                    await beat()
                    try? await Task.sleep(for: .seconds(60))
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in Task { await beat() } }
            .sheet(isPresented: Bindable(model.recap).showsYear) { YearView(model: model) }
    }

    private func beat() async {
        guard model.hasBootstrapped else { return }
        let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
        // On a call, or with the camera on, others may see this screen: the recap then waits as a row on Today.
        let mayOpen = model.recapMayOpen && model.recap.recap == nil && !model.link.othersMaySeeTheScreen()
        await model.recap.beat(active: NSApplication.shared.isActive, idle: idle, mayOpen: mayOpen)
        if model.recap.isOpen { await model.approvals.load() }
    }
}

/// The line on Today while a recap waits to be read.
struct RecapRow: View {
    let model: AppModel
    @Environment(\.heronTheme) private var theme

    var body: some View {
        if let recap = model.recap.recap, !model.recap.isOpen {
            HStack(spacing: Spacing.s3) {
                AgentPortrait(look: model.looks.shown.heron, size: 36)
                VStack(alignment: .leading, spacing: 1) {
                    Text("While you were away").font(HeronFont.title3).foregroundStyle(theme.ink)
                    Text(RecapWords.headline(recap)).font(HeronFont.callout).foregroundStyle(theme.ink2)
                }
                Spacer(minLength: Spacing.s4)
                Button("Not now") { Task { await model.recap.close() } }.buttonStyle(HButtonStyle(.link))
                Button("Show me") { Task { await model.recap.openNow() } }.buttonStyle(HButtonStyle(.secondary))
            }
            .heronCard()
        }
    }
}

// MARK: While you were away

/// What the agents did while the owner was gone: told by the characters on the left, and complete as a list on the right.
/// What waits for an answer comes after it, one full card at a time.
struct RecapView: View {
    let model: AppModel
    @Environment(\.heronTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.heronSnapshotMode) private var snapshotMode
    @State private var answering = false

    private var store: RecapStore { model.recap }
    private var items: [Recap.Item] { store.recap?.items ?? [] }
    private var shown: [Recap.Item] { Array(items.prefix(snapshotMode ? items.count : store.told)) }
    private var isTelling: Bool { store.isTelling && !snapshotMode }

    var body: some View {
        HStack(spacing: 0) {
            RecapStage(model: model, item: shown.last, answering: answering)
                .frame(minWidth: 320, maxWidth: .infinity, maxHeight: .infinity)
            VStack(alignment: .leading, spacing: 0) {
                header
                HScroll {
                    Group { if answering { waiting } else { list } }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, Spacing.s5).padding(.bottom, Spacing.s5)
                }
                .frame(maxHeight: .infinity, alignment: .top)
                footer
            }
            .frame(width: 568)
            .background(theme.surface)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(theme.surface)
        .task(id: store.told) { await tell() }
        .onExitCommand { Task { await store.close() } }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("While you were away")
    }

    /// Each piece of work has a moment of its own. Without motion, and with VoiceOver, everything is there at once.
    private func tell() async {
        guard store.isTelling else { return }
        if reduceMotion || voiceOver { store.tellAll(); return }
        try? await Task.sleep(for: .seconds(store.told == 0 ? RecapStage.flight : 2.6))
        guard !Task.isCancelled else { return }
        withAnimation(Motion.slow) { store.tellNext() }
    }

    private var header: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: Spacing.s1) {
                Text(answering ? "Waiting for you" : "While you were away").font(HeronFont.title).foregroundStyle(theme.ink)
                    .accessibilityAddTraits(.isHeader)
                if answering {
                    Text(model.approvals.waitingCount == 0 ? "Nothing needs your answer." : model.approvals.waitingCount == 1 ? "One thing needs your answer." : "\(model.approvals.waitingCount) things need your answer.")
                        .foregroundStyle(model.approvals.waitingCount == 0 ? theme.ink2 : theme.waiting)
                } else if let recap = store.recap {
                    Text(RecapWords.headline(recap) + ".").foregroundStyle(theme.ink2)
                }
            }
            Spacer()
            if isTelling && !answering {
                Button("Skip") { withAnimation(Motion.std) { store.tellAll() } }.buttonStyle(HButtonStyle(.link))
            }
        }
        .padding(Spacing.s5)
    }

    private var list: some View {
        VStack(alignment: .leading, spacing: Spacing.s3) {
            ForEach(shown) { item in
                RecapItemRow(model: model, item: item).transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
            }
            if let recap = store.recap, !isTelling {
                if recap.more > 0 {
                    Text("And \(recap.more) before these. Activity has all of them.").font(HeronFont.callout).foregroundStyle(theme.ink2)
                }
                if items.isEmpty {
                    Text("Your agents had nothing to do. Give \(model.agentName) a job before you go, and you'll find it here.").foregroundStyle(theme.ink2)
                }
            }
        }
    }

    /// One thing that waits, whole. It stays until the owner asks for the next one, and no key answers it.
    @ViewBuilder private var waiting: some View {
        VStack(alignment: .leading, spacing: Spacing.s4) {
            if store.answering == .answered {
                Label(waitingLeft > 0 ? "Answered. There is more." : "Answered. Nothing else is waiting for you.", systemImage: "checkmark").foregroundStyle(theme.ok)
            } else if let card = store.card {
                if store.answering == .reading && !store.stands(in: model.approvals) {
                    Label("This was answered somewhere else, or it changed. Nothing was sent from here.", systemImage: "info.circle")
                        .foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
                } else {
                    whole(card).disabled(store.answering == .sending)
                }
            } else {
                Text("That's everything. Nothing is waiting for you.").foregroundStyle(theme.ink2)
            }
            if let notice = model.approvals.notice {
                Text(verbatim: notice).font(HeronFont.callout).foregroundStyle(theme.danger).fixedSize(horizontal: false, vertical: true)
            }
            if let error = model.approvals.error, store.answering == .reading {
                Text(verbatim: error).font(HeronFont.callout).foregroundStyle(theme.danger).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder private func whole(_ card: WaitingCard) -> some View {
        switch card {
        case .live(let request):
            ApprovalSheetView(request: request, avatarStyle: model.preferences.avatarStyle, agentName: model.agentName, answersKeys: false, passwords: model.passwords) { decision in
                Task { await store.answer(live: decision, in: model.approvals) }
            }
            // A new request starts with its own choices, never with the last one's.
            .id(request.id)
        case .parked(let item):
            ParkedApprovalCard(item: item, model: model) { action in Task { await store.answer(parked: action, in: model.approvals) } }.id(item.id)
        }
    }

    /// What waits besides the card that is shown.
    private var waitingLeft: Int {
        model.approvals.waitingCount - (store.stands(in: model.approvals) ? 1 : 0)
    }

    private var offersNext: Bool {
        answering && waitingLeft > 0 && store.answering != .sending && !store.stands(in: model.approvals)
    }

    private var footer: some View {
        HStack(spacing: Spacing.s4) {
            if answering {
                Button("Back to the recap") { answering = false }.buttonStyle(HButtonStyle(.link))
            } else {
                if !isTelling, !items.isEmpty, !reduceMotion { Button("Play again") { store.replay() }.buttonStyle(HButtonStyle(.link)) }
                Button("Your year") { store.showsYear = true }.buttonStyle(HButtonStyle(.link))
            }
            Spacer()
            if !answering, model.approvals.waitingCount > 0 {
                Button("Close") { Task { await store.close() } }.buttonStyle(HButtonStyle(.secondary))
                Button("See what needs you (\(model.approvals.waitingCount))") {
                    store.tellAll()
                    store.showNext(from: model.approvals)
                    answering = true
                }
                .buttonStyle(HButtonStyle(.primary))
            } else {
                Button("Done") { Task { await store.close() } }
                    .buttonStyle(HButtonStyle(answering && model.approvals.waitingCount > 0 ? .secondary : .primary))
                if offersNext { Button("Next") { store.showNext(from: model.approvals) }.buttonStyle(HButtonStyle(.primary)) }
            }
        }
        .padding(.horizontal, Spacing.s5).padding(.vertical, Spacing.s4)
        .overlay(alignment: .top) { Rectangle().fill(theme.hairline).frame(height: 1) }
    }
}

/// One piece of work: who did it, how it ended, what the records count, and what the agent said about it.
private struct RecapItemRow: View {
    let model: AppModel
    let item: Recap.Item
    @Environment(\.heronTheme) private var theme
    @State private var showsSteps = false

    var body: some View {
        HStack(alignment: .top, spacing: Spacing.s3) {
            AgentPortrait(look: model.looks.shown.look(id: item.agent.id) ?? AgentLook(), size: 36)
            VStack(alignment: .leading, spacing: Spacing.s1) {
                HStack(alignment: .firstTextBaseline, spacing: Spacing.s2) {
                    Text(verbatim: item.title).font(HeronFont.body.weight(.semibold)).foregroundStyle(theme.ink).lineLimit(2)
                    Spacer(minLength: Spacing.s2)
                    if item.outside { OutsideContentChip() }
                    HTag(item.ok ? "Finished" : "Didn't work out", tone: item.ok ? .ok : .danger, symbol: item.ok ? "checkmark" : "xmark")
                }
                Text(verbatim: "\(item.agent.name) · \(Fmt.time(Date(timeIntervalSince1970: TimeInterval(item.ended))))")
                    .font(HeronFont.sub).foregroundStyle(theme.ink3)
                let line = RecapWords.line(item)
                if !line.isEmpty { Text(verbatim: line).font(HeronFont.callout).foregroundStyle(theme.ink2).monospacedDigit() }
                if let said = item.said {
                    Text(verbatim: "“\(said)”").font(HeronFont.callout).foregroundStyle(item.outside ? theme.outside : theme.ink2)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityLabel("\(item.agent.name) said: \(said)")
                }
                HStack(spacing: Spacing.s4) {
                    if !item.steps.isEmpty {
                        Button(showsSteps ? "Hide steps" : "Show steps") { showsSteps.toggle() }.buttonStyle(HButtonStyle(.link))
                    }
                    Button("Open") {
                        Task {
                            await model.recap.close()
                            await model.openConversation(item.sessionID)
                        }
                    }
                    .buttonStyle(HButtonStyle(.link))
                    .accessibilityLabel("Open “\(item.title)”")
                }
                if showsSteps { steps }
            }
        }
        .heronCard(padding: Spacing.s3)
    }

    private var steps: some View {
        VStack(alignment: .leading, spacing: 3) {
            ForEach(Array(item.steps.enumerated()), id: \.offset) { _, step in
                HStack(alignment: .firstTextBaseline, spacing: Spacing.s2) {
                    Text(Fmt.time(Date(timeIntervalSince1970: TimeInterval(step.ts)))).monospacedDigit().foregroundStyle(theme.ink3)
                    Text(step.tool).foregroundStyle(theme.ink)
                    Text(verbatim: step.args).foregroundStyle(theme.ink2).lineLimit(1).truncationMode(.middle)
                    if !step.ok { Text(step.decision.hasPrefix("allowed") || step.decision.hasPrefix("approved") ? "failed" : "not done").foregroundStyle(theme.danger) }
                }
            }
            if item.moreSteps > 0 { Text("And \(item.moreSteps) more in Activity.").foregroundStyle(theme.ink3) }
        }
        .font(HeronFont.sub)
        .padding(.top, Spacing.s1)
    }
}

/// The lake with Heron, who flies in, and the agent whose work is being told.
private struct RecapStage: View {
    /// How long Heron takes to come down.
    static let flight = 1.6

    let model: AppModel
    let item: Recap.Item?
    let answering: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.heronSnapshotMode) private var snapshotMode
    @State private var landed = false
    /// The 3D lake once it is drawn. The last one stays while another hour's is on its way.
    @State private var drawn: CGImage?

    private var still: Bool { reduceMotion || snapshotMode }
    private var isHerons: Bool { item?.agent.id == NamedAgent.defaultID }

    var body: some View {
        GeometryReader { geo in
            let height = min(geo.size.height * 0.5, 340)
            // A snapshot has no second look, so it draws at once. On screen the body never draws the place.
            let lake = snapshotMode ? RecapLake.behindRecap(place) : RecapLake.behindRecap(place, keptOnly: true) ?? drawn
            ZStack(alignment: .bottom) {
                if let lake {
                    Color.clear.overlay { Image(decorative: lake, scale: 2).resizable().scaledToFill() }.clipped()
                } else {
                    painted
                }
                HStack(alignment: .bottom, spacing: 0) {
                    figure(model.looks.shown.heron, heronsMood, lit: lake != nil)
                        .offset(x: landed || still ? 0 : geo.size.width * 0.7, y: landed || still ? 0 : -geo.size.height * 0.7)
                    if let item, !answering, !isHerons {
                        figure(model.looks.shown.look(id: item.agent.id) ?? AgentLook(), item.ok ? .done : .error, lit: lake != nil)
                            .id(item.id)
                            .transition(reduceMotion ? .opacity : .move(edge: .trailing).combined(with: .opacity))
                    }
                }
                .frame(height: height)
                .padding(.bottom, geo.size.height * 0.1)
                if let item, !answering {
                    Text(verbatim: item.ok ? "\(item.agent.name) finished “\(item.title)”" : "\(item.agent.name) couldn't finish “\(item.title)”")
                        .font(HeronFont.title3).multilineTextAlignment(.center).lineLimit(3)
                        .foregroundStyle(.white)
                        .padding(.horizontal, Spacing.s3).padding(.vertical, Spacing.s2)
                        .background(.black.opacity(0.58), in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
                        .padding(.horizontal, Spacing.s5)
                        .frame(maxHeight: .infinity, alignment: .top)
                        .padding(.top, geo.size.height * 0.14)
                }
            }
        }
        .clipped()
        .onAppear { withAnimation(.easeOut(duration: Self.flight)) { landed = true } }
        .task(id: place.hour + place.colors.joined()) {
            guard !snapshotMode else { return }
            // The painted lake is on the screen until then, and the recap opens without waiting.
            drawn = await RecapLake.behindRecapSoon(place)
        }
        // The list beside it says all of this.
        .accessibilityHidden(true)
    }

    private var heronsMood: AvatarMood {
        if answering { return model.approvals.waitingCount > 0 ? .waiting : .done }
        if let item, isHerons { return item.ok ? .done : .error }
        return .idle
    }

    private var hour: Int { snapshotMode ? 13 : Calendar.current.component(.hour, from: .now) }
    private var place: AvatarScenery { RecapLake.place(hour: hour) }

    /// The flat lake, where the 3D one can't be drawn.
    private var painted: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: still)) { context in
            let painter = TodayLakePainter(palette: LakeSky.at(hour: hour).palette, hour: hour, now: context.date, still: still, rings: [],
                                      lookedAt: nil, caughtAt: nil, legRing: .white, showsHeron: false)
            Canvas { ctx, size in painter.draw(ctx, size) }
        }
    }

    /// `lit`: by the lake behind, so the two are one picture.
    @ViewBuilder private func figure(_ look: AgentLook, _ mood: AvatarMood, lit: Bool) -> some View {
        if snapshotMode {
            if let picture = lit ? PlacePicture.figureNow(look: look, mood: mood, in: place, pixels: 512)
                : AvatarPicture.image(look: look, mood: mood, framing: .full, pixels: 512) {
                Image(decorative: picture, scale: 2).resizable().scaledToFit()
            }
        } else if lit {
            PlaceLitFigure(look: look, mood: mood, in: place)
        } else {
            AvatarFigure(look: look, mood: mood, framing: .full)
        }
    }
}

/// The 3D lake as a still picture behind the recap and on the year's picture. Each is drawn once and kept.
@MainActor
enum RecapLake {
    static func place(hour: Int) -> AvatarScenery {
        let sky = LakeSky.at(hour: hour)
        return AvatarScenery(scene: HeronPlace.lake, hour: sky.rawValue, colors: LakeStage3D.colors(sky: sky, day: nil))
    }

    /// The year's picture is always by night.
    static var night: AvatarScenery { place(hour: 23) }

    /// Horizon and water lie where the characters' own cameras put them. A view narrower than the picture loses the sides.
    static func behindRecap(_ place: AvatarScenery, keptOnly: Bool = false) -> CGImage? {
        PlacePicture.backdrop(of: place, width: 1400, height: 1200, horizon: 0.53, feet: 0.88, tall: 0.42, keptOnly: keptOnly)
    }

    /// The same without holding up the recap while it opens.
    static func behindRecapSoon(_ place: AvatarScenery) async -> CGImage? {
        await PlacePicture.backdropSoon(of: place, width: 1400, height: 1200, horizon: 0.53, feet: 0.88, tall: 0.42)
    }

    /// The size the year's picture is shared at.
    static var behindYear: CGImage? { year(keptOnly: false) }

    /// The same without holding up the page while it opens.
    static func behindYearSoon() async -> CGImage? {
        await PlacePicture.backdropSoon(of: night, width: 1080, height: 1350, horizon: 0.74, feet: 0.95, tall: 0.22)
    }

    /// `behindYear` if it is already drawn.
    static var keptYear: CGImage? { year(keptOnly: true) }

    private static func year(keptOnly: Bool) -> CGImage? {
        PlacePicture.backdrop(of: night, width: 1080, height: 1350, horizon: 0.74, feet: 0.95, tall: 0.22, keptOnly: keptOnly)
    }
}
