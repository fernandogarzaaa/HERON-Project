#if os(iOS)
import HeronAvatar
import HeronGlance
import HeronPlaces
import QuartzCore
import SwiftUI

/// The whole app after pairing: Heron and the bots on their lake, and what they are really doing. Everything else comes up over it.
struct LakeHome: View {
    /// What the panel at the bottom shows.
    enum Panel: Equatable { case bot(String), ask(String), outfits(String), voice(String), caught(PhoneModel.Catch), hat(PhoneModel.Catch), book, everyone, place, newBot, mind(String), team(String), gather, travel, dressUp, feed }
    /// What opens over the lake.
    enum Page: String, Identifiable {
        case conversation, settings, point, kept, jobs, pages, sessions
        var id: String { rawValue }
    }

    let model: PhoneModel
    let call: PhoneCall
    let cards: CardKeeper
    @Binding var page: Page?
    /// A tapped notification asked to see what is waiting.
    @Binding var showsNeeds: Bool

    @State private var world: LakeWorld?
    @State private var sky = LakeSky.now
    @State private var panel: Panel?
    /// A task whose words may not be the owner's. They read all of it before Heron starts.
    @State private var foreign: Today.Due?
    /// A place or a look that is only tried, until it is kept or the panel goes.
    @State private var tried: HeronPlace?
    @State private var fitting: Dressed?
    @State private var visitPlace = VisitPlace.lake
    @State private var triedVisit: VisitPlace?
    @State private var wardrobe = StageWardrobe()
    @State private var triedWardrobe: StageWardrobe?
    @State private var care = VisitCare()
    @State private var feedTick = 0
    @State private var lastTreat: VisitTreat?
    /// Who is picked for a new team, and the name of the bot in a team's chat that the next message is for.
    @State private var picked: [String] = []
    @State private var called: String?
    @State private var words = ""
    @State private var said: (text: String, by: String)?
    @State private var hushes: Task<Void, Never>?
    @State private var size = CGSize.zero
    /// Where the part at the bottom begins. It moves with every frame of an animation, so it is kept where SwiftUI doesn't
    /// watch: the whole screen would be worked out again each time.
    @State private var foothold = Foothold()
    @State private var feathers: Feathers.Fall?
    @State private var flight: CGPoint?
    @State private var bump = false
    @State private var quip = 0
    @State private var warmsUp = false
    @FocusState private var typing: Bool
    @Environment(\.accessibilityReduceMotion) private var still
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var typeSize

    private final class Foothold { var top: CGFloat = 0 }

    private var inCall: Bool { call.isOn && !call.isSmall }

    private struct Dressed: Equatable { var id: String, look: AgentLook }

    private var place: HeronPlace { tried ?? model.place }
    private var shownVisit: VisitPlace { triedVisit ?? visitPlace }
    private var shownWardrobe: StageWardrobe {
        var next = triedWardrobe ?? wardrobe
        if let fitting, fitting.id == "heron" { next.look = fitting.look }
        return StageWardrobe.clean(next)
    }
    /// The hour the place shows: the real one, unless the owner chose another.
    private var hour: LakeSky { LakeSky(rawValue: place.hour) ?? sky }
    private var isDark: Bool { hour.isDark || PlaceBook.shared.scenes[place.scene]?.dark == true }
    private func look(of id: String) -> AgentLook { fitting?.id == id ? fitting?.look ?? model.look(of: id) : model.look(of: id) }

    /// The panel has a box for words of its own.
    private var isMaking: Bool {
        switch panel {
        case .outfits, .place, .newBot, .mind, .gather, .travel, .dressUp, .feed: true
        default: false
        }
    }

    /// Whom the panel is about.
    private var focus: String? {
        switch panel {
        case .bot(let id), .ask(let id), .outfits(let id), .voice(let id), .mind(let id): id
        case .caught(let done), .hat(let done): done.job.agent
        case .dressUp: "heron"
        case .book, .everyone, .place, .newBot, .team, .gather, .travel, .feed, nil: nil
        }
    }

    /// The chat of several bots that is open.
    private var team: TeamChat? { if case .team(let id) = panel { model.team(id) } else { nil } }

    /// Whoever stands together behind Heron: the bots of the open chat, or those picked for a new one. Nil is everyone at home.
    private var circle: [LakeBot]? {
        if panel == .gather { return picked.filter { $0 != "heron" }.map { LakeBot(id: $0, look: look(of: $0), mood: .listening) } }
        guard let team else { return nil }
        var seen: Set<String> = ["heron"]
        return team.members.filter { seen.insert($0.character).inserted }.map { LakeBot(id: $0.character, look: $0.look, mood: mood($0, in: team)) }
    }

    private func mood(_ member: TeamChat.Member, in team: TeamChat) -> LakeMood {
        guard model.status == .awake else { return .away }
        guard team.speaker?.character == member.character else { return team.busy ? .listening : .idle }
        if model.needs.contains(where: { $0.sessionId == team.id }) { return .waiting }
        guard let live = model.live[team.id] else { return .thinking }
        return live.doing != nil ? .working : live.text.isEmpty ? .thinking : .talking
    }

    private var bots: [Worker] { model.workers.filter { $0.id != "heron" && $0.saved } }

    var body: some View {
        lakeSheets
    }

    private var lakeLook: some View {
        lake
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .foregroundStyle(Look.ink)
            .preferredColorScheme(isDark ? .dark : .light)
            .animation(still ? nil : .easeInOut(duration: 0.28), value: typing)
    }

    private var lakeLife: some View {
        lakeLook
            .onAppear(perform: open)
            .task { await warmPanel() }
            .onChange(of: scenePhase, initial: true) { _, phase in
                guard phase == .active else { return }
                PhoneFocus.shared.becameActive()
            }
            .task(id: scenePhase) {
                if scenePhase == .active { await followHour() }
            }
            .onChange(of: call.isOn && animatesVisit, initial: true) { _, active in
                if !active { VisitVoice.setVoiceAmplitude(0) }
            }
            .onDisappear { VisitVoice.setVoiceAmplitude(0) }
    }

    private var lakeVisitChanges: some View {
        lakeLife
            .onChange(of: shown) { sync() }
            .onChange(of: panel) { old, _ in closePanel(old) }
            .onChange(of: shownVisit) { sync() }
            .onChange(of: shownWardrobe) { sync() }
            .onChange(of: model.visitRecord) { _, record in applyVisit(record) }
            .onChange(of: model.looks) { _, _ in wardrobe.look = model.look(of: "heron") }
            .onChange(of: typing) { typingChanged() }
            .onChange(of: page) { pageChanged() }
    }

    private var lakeCallChanges: some View {
        lakeVisitChanges
            .onChange(of: inCall) { aim(); sync(); next() }
            .onChange(of: call.isOn) { _, on in callChanged(on) }
            .onChange(of: call.note) { _, note in callNoteChanged(note) }
            .onChange(of: call.agent) { aim() }
            .onChange(of: model.catches, initial: true) { next() }
            .onChange(of: model.needs) { checkPanel() }
            .onChange(of: model.chosen) { computerChanged() }
    }

    private var lakeTalkChanges: some View {
        lakeCallChanges
            .onChange(of: model.reply) { _, reply in replyArrived(reply) }
            .onChange(of: PhoneFocus.shared.deliveryProblem, initial: true) { previous, problem in
                if model.problem == nil || model.problem == previous { model.problem = problem }
            }
            .onChange(of: model.pages.arrived) { _, made in pageArrived(made) }
            .onChange(of: model.teamSaid) { _, now in teamSaid(now) }
            .onChange(of: showsNeeds, initial: true) { _, now in needsShown(now) }
    }

    private var lakeSheets: some View {
        lakeTalkChanges
            .sheet(item: $page) { page in
                pageSheet(page)
                    .safeAreaInset(edge: .top, spacing: 0) {
                        if UnrestrictedNotice.isVisible(model.unrestricted) { unrestrictedBanner }
                    }
            }
    }

    /// Split out of `body` so the iOS compiler can type-check the lake, visit stage, and chrome separately.
    private var lake: some View {
        ZStack(alignment: .bottom) {
            warmupPanel
            lakeStage
            visitStage
            lakeChrome
            flightOverlay
            feathersOverlay
        }
    }

    @ViewBuilder private var warmupPanel: some View {
        // The first panel takes a moment to be laid out. That happens here, behind the lake, and not while the camera moves.
        if warmsUp { PanelView(model: model, panel: .bot("heron"), most: size.height * 0.5, act: { _ in }).accessibilityHidden(true) }
    }

    private var lakeStage: some View {
        LakeStage(world: world, sky: hour, place: place, still: still, visit: shownVisit, tapped: tapped)
            .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0; aim() }
    }

    @ViewBuilder private var visitStage: some View {
        if shownVisit.usesReality {
            RealityVisitStage(visit: shownVisit, wardrobe: shownWardrobe, night: isDark, still: still, typing: typing, sheet: panel != nil, feedTick: feedTick, treat: lastTreat,
                              weather: model.lakeWeather ?? (place.air == "rain" ? "rain" : place.air == "snow" ? "snow" : nil),
                              speechLevel: { [live = call.isOn, animated = animatesVisit] in
                                  VisitSpeechPoll.amplitude(callIsOn: live, visitUsesReality: animated, level: visitSpeechLevel)
                              }, tapped: { tapped(nil) }, onProp: runOfficeProp)
                .ignoresSafeArea()
                .transition(.opacity)
        }
    }

    @ViewBuilder private var lakeChrome: some View {
        if !inCall {
            if panel == nil, LakeKeyboard.showsMarks(typing: typing) {
                marks
                let floating = model.pages.floating
                if !floating.isEmpty { sails(floating) }
            } else if let circle { tags(circle) }
            bubble
            foot
            VStack(spacing: 8) {
                hud
                if UnrestrictedNotice.isVisible(model.unrestricted) { unrestrictedBanner }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        } else {
            VStack(spacing: 8) {
                if UnrestrictedNotice.isVisible(model.unrestricted) { unrestrictedBanner }
                CallView(call: call, needs: model.needs(of: call.agent).count) { openAsk(call.agent) }
            }
        }
    }

    private var unrestrictedBanner: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.shield.fill").foregroundStyle(Look.danger)
            Text(UnrestrictedNotice.text(until: model.unrestrictedUntil)).font(.subheadline.weight(.semibold)).foregroundStyle(Look.ink).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Button("Settings") { page = .settings }.font(.subheadline.weight(.semibold))
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .background(Look.dangerSoft, in: .rect(cornerRadius: 14))
        .padding(.horizontal, 8)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(UnrestrictedNotice.text(until: model.unrestrictedUntil))
        .accessibilityHint("Opens settings")
        .accessibilityAddTraits(.isButton)
        .onTapGesture { page = .settings }
    }

    @ViewBuilder private var flightOverlay: some View {
        if let flight { PageFlight(from: flight, to: CGPoint(x: 44, y: 90)).ignoresSafeArea().allowsHitTesting(false) }
    }

    @ViewBuilder private var feathersOverlay: some View {
        if let feathers { Feathers(fall: feathers).id(feathers.id).ignoresSafeArea().allowsHitTesting(false).accessibilityHidden(true) }
    }

    private func warmPanel() async {
        try? await Task.sleep(for: .seconds(1.5))
        warmsUp = true
        try? await Task.sleep(for: .seconds(1))
        warmsUp = false
    }

    private func followHour() async {
        // The sky follows the hour.
        while !Task.isCancelled {
            if sky != .now { sky = .now }
            try? await Task.sleep(for: .seconds(60))
        }
    }

            // The Reality visit stage samples speech on its own frame tick, so this poll must not overwrite it.
    private var animatesVisit: Bool {
        scenePhase == .active && !still && shownVisit.usesReality
    }

    private func closePanel(_ old: Panel?) {
        if old == .travel {
            visitPlace = VisitTravel.kept(saved: visitPlace, tried: triedVisit)
            persistVisit()
        }
        (tried, fitting, called, picked, triedVisit, triedWardrobe) = (nil, nil, nil, [], nil, nil)
        // What was said on the lake stays behind when it changes.
        if team != nil { said = nil }
        aim(); sync(); next()
    }

    private func typingChanged() {
        next()
        aim()
    }

    private func pageChanged() {
        world?.isCovered = page != nil
        if page != .pages { model.pages.first = nil }
        next()
    }

    private func callChanged(_ on: Bool) {
        Buzz.tap()
        if !on, let note = call.note { model.problem = note }
    }

    private func callNoteChanged(_ note: String?) {
        // A call that never began says why here, because its screen never came up.
        if let note, !call.isOn { model.problem = note }
    }

    private func computerChanged() {
        (panel, said) = (nil, nil)
        if let id = model.chosen {
            visitPlace = VisitStore.loadVisit(computer: id, settings: AppGroup.settings)
            wardrobe = VisitStore.loadWardrobe(computer: id, settings: AppGroup.settings)
            care = VisitStore.loadCare(computer: id, settings: AppGroup.settings)
        }
        Task { await pullVisit() }
    }

    private func persistVisit() {
        guard let id = model.chosen else { return }
        let record = VisitRecord(visit: visitPlace, finish: wardrobe.finish, care: care)
        VisitStore.saveVisit(visitPlace, computer: id, settings: AppGroup.settings)
        VisitStore.saveWardrobe(wardrobe, computer: id, settings: AppGroup.settings)
        VisitStore.saveCare(care, computer: id, settings: AppGroup.settings)
        Task {
            if await !model.keepVisit(record) { return }
            visitPlace = model.visitRecord.visit
            wardrobe.finish = model.visitRecord.finish
            care = model.visitRecord.care
        }
    }

    private func pullVisit() async {
        await model.pullVisit()
        applyVisit(model.visitRecord)
    }

    /// A live `visit_changed` updates the lake copies the stage actually draws.
    private func applyVisit(_ record: VisitRecord) {
        visitPlace = record.visit
        wardrobe = VisitSync.wardrobe(look: wardrobe, record: record)
        wardrobe.look = model.look(of: "heron")
        wardrobe.finish = record.finish
        care = record.care
    }

    private func replyArrived(_ reply: PhoneModel.Reply?) {
        guard let reply, !inCall else { return }
        say(reply.text, by: reply.agent, for: nil)
        world?.greet(reply.agent)
    }

    private func pageArrived(_ made: LittlePage?) {
        guard made != nil, page == nil, !inCall else { return }
        Buzz.joy()
        say(Self.ready, by: "heron", for: 8)
    }

    private func teamSaid(_ now: PhoneModel.TeamSaid?) {
        guard let now, !inCall, panel == .team(now.session) else { return }
        say(now.text, by: now.character, for: nil)
    }

    private func needsShown(_ now: Bool) {
        guard now else { return }
        showsNeeds = false
        let asked = model.needs.first { $0.id == model.askedFor }
        model.askedFor = nil
        if let need = asked ?? model.needs.first { openAsk(model.asker(need)?.id ?? "heron") }
    }

    @ViewBuilder private func pageSheet(_ page: Page) -> some View {
        switch page {
        case .conversation: ConversationView(model: model)
        case .settings: SettingsView(model: model, cards: cards, read: read)
        case .pages: PagesView(model: model, read: read)
        case .sessions: InheritView(model: model, read: read)
        case .jobs: JobsView(model: model, read: read, ask: openAsk)
        case .kept: KeptView(model: model)
        case .point:
            let id = focus ?? "heron"
            PointView(model: model, agent: id) {
                self.page = nil
                panel = .bot(id)
                if model.reply == nil { say("Let me look.", by: id) }
            }
        }
    }

    // MARK: The stage

    private func open() {
        guard world == nil else { return }
        let made = LakeWorld(heron: model.look(of: "heron"), sky: hour)
        made.voice = call
        made.onSplash = { Buzz.splash() }
        if size != .zero { made.fit(size) }
        world = made
        call.onAsk = { agent in openAsk(agent) }
        if let id = model.chosen {
            visitPlace = VisitStore.loadVisit(computer: id, settings: AppGroup.settings)
            wardrobe = VisitStore.loadWardrobe(computer: id, settings: AppGroup.settings)
            care = VisitStore.loadCare(computer: id, settings: AppGroup.settings)
            if wardrobe.look == AgentLook() { wardrobe.look = model.look(of: "heron") }
        }
        Task { await pullVisit() }
        sync()
        aim()
    }

    /// Everything the 3D part shows. A change of it is drawn.
    private struct Shown: Equatable {
        var workers: [Worker], looks: [String: AgentLook], fitting: Dressed?, sky: LakeSky, place: HeronPlace, status: PhoneModel.Status, phase: PhoneCall.Phase?, agent: String
        var waiting: [String], circle: [LakeBot]?, heron: LakeMood, talker: String?, boats: [LakeBoat]
    }

    private var shown: Shown {
        Shown(workers: model.workers, looks: model.looks, fitting: fitting, sky: hour, place: place, status: model.status, phase: call.isOn ? call.phase : nil, agent: call.agent, waiting: model.needs.map(\.id),
              circle: circle, heron: heronMood, talker: team?.speaker?.character, boats: boats)
    }

    private var heronMood: LakeMood {
        if let team, let me = team.members.first(where: { $0.character == "heron" }) { return mood(me, in: team) }
        return mood(model.workers.first { $0.id == "heron" }, id: "heron")
    }

    private var boats: [LakeBoat] { model.pages.floating.map { LakeBoat(id: $0.id, isDone: $0.ticks.map { $0.done == $0.of } ?? false) } }

    private func sync() {
        guard let world else { return }
        world.talker = team?.speaker?.character
        if let circle {
            world.show(sky: hour, place: place, heron: look(of: "heron"), mood: heronMood, bots: circle, gathered: true)
            world.stageGround = VisitCatalog.ground(visit: shownVisit, place: place)
            world.float([])
            (world.speaker, world.waiting, world.isStale) = (nil, nil, true)
            return
        }
        let onLake = bots.filter { bot in world.here.contains(bot.id) }
        // Whoever stands there stays, unless someone who works or waits needs the place.
        let order = bots.filter(\.isBusy) + onLake.filter { !$0.isBusy } + bots.filter { bot in !bot.isBusy && !onLake.contains(bot) }
        world.show(sky: hour, place: place, heron: look(of: "heron"), mood: heronMood,
                   bots: order.prefix(LakeWorld.most).map { LakeBot(id: $0.id, look: look(of: $0.id), mood: mood($0, id: $0.id)) })
        world.stageGround = VisitCatalog.ground(visit: shownVisit, place: place)
        world.float(boats)
        world.speaker = call.isOn ? call.agent : nil
        world.waiting = if case .ask(let id) = panel { id } else { nil }
        world.isStale = true
    }

    /// Speech openness for the visit-stage beak. The lake mouth already follows the same call.
    private var visitSpeechLevel: Float {
        let level: Float
        if call.phase == .speaking, let mouth = call.mouth(at: CACurrentMediaTime()) { level = mouth.open }
        else if call.phase == .hearing || call.phase == .listening { level = call.ownerLevel ?? 0 }
        else { level = 0 }
        return VisitSpeechPoll.amplitude(callIsOn: call.isOn, visitUsesReality: shownVisit.usesReality, level: level)
    }

    private func mood(_ worker: Worker?, id: String) -> LakeMood {
        if call.isOn, call.agent == id {
            return switch call.phase {
            case .speaking: .talking
            case .thinking: .thinking
            case .connecting, .listening, .hearing, .muted: .listening
            }
        }
        guard model.status == .awake else {
            // Heron naps while the computer can't be reached. Nobody knows what the others do.
            return id != "heron" ? .away : model.status == .connecting ? .idle : .asleep
        }
        return switch worker?.state {
        case .waiting: .waiting
        // Heron looks for the answer in the water.
        case .working: id == "heron" ? .fishing : .working
        case .talking: .talking
        case .thinking: .thinking
        case .listening: .listening
        case .error: .upset
        case .done, .idle, nil: .idle
        }
    }

    /// Points the camera at whoever it is about, in the part of the screen that is free.
    private func aim() {
        guard let world, size.height > 0 else { return }
        let free = LakeKeyboard.free(screen: size.height, foothold: foothold.top)
        if inCall { world.face(call.agent, free: size.height * 0.8) } else if LakeKeyboard.framesHeron(typing: typing, panelOpen: panel != nil, inCall: inCall) { world.lookWhileTyping(free: free) } else if let focus { world.look(at: focus, free: free) } else if circle != nil { world.lookAtCircle(free: max(140, foothold.top + 24)) } else if panel == .place || panel == .newBot { world.lookAtAll(free: max(140, foothold.top + 24)) } else { world.lookAtAll() }
        world.isStale = true
    }

    private func tapped(_ who: String?) {
        guard !inCall else { return }
        switch LakeKeyboard.tap(who: who, typing: typing) {
        case .dismissKeyboard:
            typing = false
            return
        case .background:
            if let panel, case .bot = panel { close() }
            return
        case .character(let who):
            Buzz.tap()
            if let id = LakeBoat.page(who) { return openPages(id) }
            if panel == .gather {
                // A tap on someone who came sends them home again.
                return picked.removeAll { $0 == who }
            }
            if let team {
                let name = team.members.first { $0.character == who }?.name
                called = called == name ? nil : name
                if name != nil { world?.greet(who) }
                return
            }
            if focus == who { return hello(who) }
            visit(who)
        }
    }

    private static let ready = "Your page is ready. Tap to open it."

    private func openPages(_ id: Int?) {
        model.pages.first = id
        (said, typing) = (nil, false)
        page = .pages
    }

    private func visit(_ id: String) {
        said = nil
        if !model.needs(of: id).isEmpty { return openAsk(id) }
        panel = .bot(id)
        world?.greet(id)
    }

    private static let hellos = ["Hello, you.", "The water is lovely today.", "I was just watching a fish.", "Good to see you."]

    private func hello(_ id: String) {
        world?.greet(id)
        guard id == "heron", model.status == .awake else { return }
        say(Self.hellos[quip % Self.hellos.count], by: id)
        quip += 1
    }

    private func openAsk(_ id: String) {
        call.isSmall = true
        (page, said, typing) = (nil, nil, false)
        panel = .ask(id)
    }

    /// A question of the one on screen takes its place there, and one that was answered elsewhere leaves.
    private func checkPanel() {
        if case .bot(let id) = panel, !model.needs(of: id).isEmpty { return openAsk(id) }
        guard case .ask(let id) = panel, model.needs(of: id).isEmpty else { return }
        panel = .bot(id)
    }

    // MARK: Finished jobs

    /// Shows the next job that really finished, once nothing else is going on.
    private func next() {
        guard let done = model.catches.first, page == nil, !typing, !inCall else { return }
        switch panel {
        case nil: break
        case .bot(let id) where id == done.job.agent: break
        default: return
        }
        let agent = done.job.agent
        panel = .caught(done)
        if agent == "heron" { world?.dive() } else { world?.celebrate(agent) }
        Task {
            // Heron is under water for a moment first.
            if agent == "heron", !still { try? await Task.sleep(for: .seconds(1.4)) }
            Buzz.joy()
            UIAccessibility.post(notification: .announcement, argument: "\(model.name(of: agent)) finished \(done.job.title)")
            guard !still else { return }
            let fall = Feathers.Fall(colors: agent == "heron" ? [0x3F7CAC, 0x8FC1E3, 0xFFFAF1, 0xCC7650] : [0xCC7650, 0x2F9A93, 0xFFFAF1])
            feathers = fall
            try? await Task.sleep(for: .seconds(6))
            if feathers?.id == fall.id { feathers = nil }
        }
    }

    /// The page goes into the book.
    private func keep(_ done: PhoneModel.Catch) {
        let from = world?.spot(done.job.agent, up: 1.2) ?? CGPoint(x: size.width / 2, y: size.height / 2)
        world?.letGo()
        model.shown(done)
        panel = done.hat == nil ? nil : .hat(done)
        guard !still else { return }
        flight = from
        Task {
            try? await Task.sleep(for: .seconds(0.8))
            flight = nil
            bump = true
            Buzz.tap()
            try? await Task.sleep(for: .seconds(0.25))
            bump = false
        }
    }

    private func close() {
        said = nil
        if case .caught(let done) = panel { return keep(done) }
        panel = nil
    }

    // MARK: Talking

    private func say(_ text: String, by id: String, for seconds: Double? = 2.6) {
        hushes?.cancel()
        withAnimation(.bouncy) { said = (text, id) }
        guard let seconds else { return }
        hushes = Task {
            try? await Task.sleep(for: .seconds(seconds))
            if !Task.isCancelled { withAnimation { said = nil } }
        }
    }

    private func give(_ job: String, to id: String, outside: Bool = false) {
        typing = false
        Buzz.tap()
        let shown = panel
        Task {
            if await model.give(job, to: id, outside: outside) {
                // The owner may have gone on to something else meanwhile.
                if panel == shown { panel = .bot(id) }
                if model.reply == nil { say("On it!", by: id) }
            } else if words.isEmpty, !outside { words = job }
        }
    }

    private func write(_ text: String, in team: TeamChat) {
        typing = false
        Buzz.tap()
        let name = called
        called = nil
        Task {
            if await !model.write(text, in: team.id, to: name), words.isEmpty { (words, called) = (text, name) }
        }
    }

    private func read(_ session: String) {
        page = .conversation
        Task { await model.open(session) }
    }

    // MARK: Over the lake

    private var hud: some View {
        HStack(spacing: 6) {
            // An iPad shows an iPhone app in a window, with the window's buttons over this corner.
            if UIDevice.current.model.hasPrefix("iPad") { Color.clear.frame(width: 44, height: 1) }
            Button { panel = .book } label: {
                HStack(spacing: 4) {
                    Image(systemName: "book.pages").foregroundStyle(Look.ok)
                    Text("\(model.finished.total)").monospacedDigit().contentTransition(.numericText())
                }
                .hudChip()
            }
            .scaleEffect(bump ? 1.2 : 1).animation(.bouncy, value: bump).animation(.default, value: model.finished.total)
            .accessibilityLabel("Catch book, \(model.finished.total) finished jobs")
            Button { panel = panel == .place ? nil : .place } label: { Image(systemName: "mountain.2").hudIcon() }
                .accessibilityLabel("Change the place").accessibilityValue(PlaceBook.shared.scenes[place.scene]?.name ?? "")
            Button { panel = panel == .travel ? nil : .travel } label: { Image(systemName: "airplane").hudIcon() }
                .accessibilityLabel("Take it somewhere").accessibilityValue(shownVisit.title)
            Button { panel = panel == .dressUp ? nil : .dressUp } label: { Image(systemName: "tshirt").hudIcon() }
                .accessibilityLabel("Dress it up")
            Button { panel = panel == .feed ? nil : .feed } label: { Image(systemName: "fork.knife").hudIcon() }
                .accessibilityLabel("Feed treat")
            Button { toggleFocus() } label: { Image(systemName: "timer").hudIcon() }
                .accessibilityLabel(PhoneFocus.shared.session.phase == .focusing ? "Pause focus" : "Start focus")
            Button { speakBriefing() } label: { Image(systemName: "sun.max").hudIcon() }
                .accessibilityLabel("Voice Morning Briefing")
            Spacer(minLength: 4)
            if call.isOn {
                Button { call.isSmall = false; panel = nil } label: {
                    HStack(spacing: 6) { Image(systemName: "phone.fill").foregroundStyle(Look.ok); Text(call.name).lineLimit(1).truncationMode(.tail); Text(call.startedAt, style: .timer).monospacedDigit() }.hudChip()
                }
                .layoutPriority(-1)
                .accessibilityLabel("Back to the call with \(call.name)")
            } else {
                Button { page = .settings } label: { StatusPill(model: model) }
                    .layoutPriority(-1)
                    .accessibilityHint("Shows your computers and settings")
            }
            Button { page = .settings } label: { Image(systemName: "gearshape").hudIcon() }
                .accessibilityLabel("Settings")
        }
        .frame(maxWidth: .infinity)
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .padding(.horizontal, 8).padding(.top, 6)
    }

    private struct Placed: Identifiable, Equatable {
        let bot: Worker, at: CGPoint
        var id: String { bot.id }
    }

    /// Lake spots come from the SceneKit camera. On a RealityKit visit those spots land on Heron's face, so the pills sit above the framed head instead.
    private func markPoint(_ id: String, up: Float) -> CGPoint {
        if shownVisit.usesReality {
            let head = size.height * (panel == nil ? 0.18 : 0.13)
            return CGPoint(x: size.width * (id == "heron" ? 0.50 : 0.28), y: head)
        }
        return world?.spot(id, up: up) ?? .zero
    }

    private var animatedLake: LakeWorld? {
        scenePhase == .active && page == nil && !shownVisit.usesReality ? world : nil
    }

    /// Names and real work above the bots. They follow the camera.
    private var marks: some View {
        LakePaced(world: animatedLake, still: still) {
            // The places are part of what is listed. SwiftUI doesn't work a row out again when only the world behind it moved.
            let here = Set(world?.here ?? []), placed = bots.filter { here.contains($0.id) }.map { Placed(bot: $0, at: markPoint($0.id, up: 1.55)) }
            if shownVisit.usesReality {
                VStack(spacing: 0) {
                    Color.clear.frame(height: 112)
                    VisitPillFlow(spacing: 8) {
                        Group { if model.needs(of: "heron").isEmpty { mark(model.name(of: "heron"), "heron", nil) } else { waits(model.name(of: "heron"), "heron") } }
                        ForEach(placed) { one in mark(one.bot) }
                    }
                    .padding(.horizontal, 16)
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            } else {
                ZStack {
                    ForEach(placed) { one in
                        mark(one.bot).position(x: min(max(one.at.x, 84), max(84, size.width - 84)), y: one.at.y - 16)
                    }
                    if let at = world?.spot("heron", up: 1.98) {
                        Group { if model.needs(of: "heron").isEmpty { mark(model.name(of: "heron"), "heron", nil) } else { waits(model.name(of: "heron"), "heron") } }.position(x: at.x, y: at.y - 16)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .ignoresSafeArea()
        .ignoresSafeArea(.keyboard)
    }

    /// The names of the kept pages, above their sails.
    private func sails(_ floating: [LittlePage]) -> some View {
        LakePaced(world: animatedLake, still: still) {
            ZStack {
                ForEach(floating.filter { world?.afloat.contains("page-\($0.id)") == true }) { one in
                    let at = world?.spot("page-\(one.id)", up: 0.42) ?? .zero
                    Button { tapped("page-\(one.id)") } label: {
                        HStack(spacing: 5) {
                            Text(one.title).lineLimit(1).frame(maxWidth: 84).fixedSize(horizontal: true, vertical: false)
                            if let ticks = one.ticks { Text("\(ticks.done)/\(ticks.of)").monospacedDigit().foregroundStyle(ticks.done == ticks.of ? Look.ok : Look.ink2) }
                        }
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 9).padding(.vertical, 5)
                        .background(Look.window.opacity(0.92), in: .capsule)
                        .frame(minHeight: 44).contentShape(.rect)
                    }
                    .accessibilityLabel(one.ticks.map { "\(one.title), \($0.done) of \($0.of) done" } ?? one.title).accessibilityHint("Opens this page")
                    .position(x: min(max(at.x, 72), max(72, size.width - 72)), y: at.y - 56)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    /// Names above the bots that stand together. A tap says whom the next message is for.
    private func tags(_ all: [LakeBot]) -> some View {
        LakePaced(world: animatedLake, still: still) {
            if shownVisit.usesReality {
                VStack(spacing: 0) {
                    Color.clear.frame(height: 112)
                    VisitPillFlow(spacing: 8) {
                        ForEach(all.filter { $0.id != said?.by }) { bot in
                            let member = team?.members.first { $0.character == bot.id }, name = member?.name ?? model.name(of: bot.id)
                            Button { tapped(bot.id) } label: {
                                Text(name).font(.footnote.weight(.semibold)).lineLimit(1)
                                    .padding(.horizontal, 10).padding(.vertical, 6)
                                    .foregroundStyle(called == name ? Look.onAccent : Look.ink).background(called == name ? Look.accent : Look.window, in: .capsule)
                                    .frame(minHeight: 44).contentShape(.rect)
                            }
                            .accessibilityHint(team == nil ? "Sends \(name) home" : "Your next message is for \(name)")
                        }
                    }
                    .padding(.horizontal, 16)
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            } else {
                ZStack {
                    ForEach(all.filter { $0.id != said?.by }) { bot in
                        let member = team?.members.first { $0.character == bot.id }, name = member?.name ?? model.name(of: bot.id), at = markPoint(bot.id, up: 1.72)
                        Button { tapped(bot.id) } label: {
                            Text(name).font(.footnote.weight(.semibold)).lineLimit(1).frame(maxWidth: 110).fixedSize(horizontal: true, vertical: false)
                                .padding(.horizontal, 10).padding(.vertical, 6)
                                .foregroundStyle(called == name ? Look.onAccent : Look.ink).background(called == name ? Look.accent : Look.window, in: .capsule)
                                .frame(minHeight: 44).contentShape(.rect)
                        }
                        .accessibilityHint(team == nil ? "Sends \(name) home" : "Your next message is for \(name)")
                        .position(x: min(max(at.x, 56), max(56, size.width - 56)), y: at.y - 14)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .ignoresSafeArea()
        .ignoresSafeArea(.keyboard)
    }

    @ViewBuilder
    private func mark(_ bot: Worker) -> some View {
        if !model.needs(of: bot.id).isEmpty { waits(bot.name, bot.id) } else { mark(bot.name, bot.id, bot.isBusy ? bot.detail ?? "Working" : nil) }
    }

    private func mark(_ name: String, _ id: String, _ work: String?) -> some View {
        Button { tapped(id) } label: {
            Text(work ?? name)
                .font(.footnote.weight(.semibold)).lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .padding(.horizontal, 10).padding(.vertical, 7)
                .background(Look.window, in: .capsule)
                .frame(minHeight: 44).contentShape(.rect)
        }
        .accessibilityLabel(work.map { "\(name): \($0)" } ?? name).accessibilityHint("Shows what you can do with \(name)")
    }

    private func waits(_ name: String, _ id: String) -> some View {
        Button { openAsk(id) } label: {
            Label(name, systemImage: "exclamationmark").font(.subheadline.weight(.bold))
                .padding(.horizontal, 12).padding(.vertical, 8)
                .foregroundStyle(Color(hex: 0x2B1F00)).background(Color(hex: 0xEDB92B), in: .capsule)
                .frame(minHeight: 44).contentShape(.rect)
        }
        // Worked out from the time, like the place. An animation of its own would also slow down the way to a new place.
        .offset(y: still || shownVisit.usesReality ? 0 : 3.5 * (cos(Date.now.timeIntervalSinceReferenceDate * .pi / 0.8) - 1))
        .accessibilityLabel("\(name) needs your answer")
    }

    @ViewBuilder
    private var bubble: some View {
        if let said {
            LakePaced(world: animatedLake, still: still) {
                let at = world?.spot(said.by, up: said.by == "heron" ? 2.05 : 1.75) ?? .zero
                Above(at: CGPoint(x: min(max(at.x, 140), max(140, size.width - 140)), y: at.y), below: 114) {
                    Button {
                        if said.text == Self.ready, let made = model.pages.arrived { return openPages(made.id) }
                        if let team { return read(team.id) }
                        guard let reply = model.reply, reply.text == said.text else { return }
                        (self.said, model.reply) = (nil, nil)
                        read(reply.session)
                    } label: {
                        Text(said.text).font(.callout).lineLimit(6).multilineTextAlignment(.leading)
                            .padding(.horizontal, 15).padding(.vertical, 10)
                            .background(Look.window, in: .rect(cornerRadius: 19))
                    }
                }
            }
            .ignoresSafeArea()
            .ignoresSafeArea(.keyboard)
            .transition(.scale(scale: 0.7).combined(with: .opacity))
        }
    }

    // MARK: The bottom

    private var foot: some View {
        VStack(spacing: 0) {
            if let panel {
                PanelView(model: model, panel: panel, most: size.height * (typing ? 0.3 : typeSize.isAccessibilitySize ? 0.7 : panel == .travel || panel == .dressUp || panel == .feed ? 0.52 : 0.5), called: called, picked: picked, visit: visitPlace, wardrobe: shownWardrobe, care: care, onVisitStage: shownVisit.usesReality, act: act).id(panel == .gather || team != nil ? "team" : focus ?? "none")
                    .frame(maxWidth: .infinity)
                    // The old one is gone at once, so two panels are never read through each other.
                    .transition(still ? .opacity : .asymmetric(insertion: .move(edge: .bottom).combined(with: .opacity), removal: .opacity.animation(.easeOut(duration: 0.1))))
            } else if model.status != .awake, model.status != .connecting {
                VStack(alignment: .leading, spacing: 9) {
                    if !model.kept.isEmpty { keptQuest }
                    AwayNote(model: model)
                }
                .padding(.horizontal, 14).padding(.bottom, 10)
            } else if !typing { quests }
            if isMaking { Color.clear.frame(height: 8) } else { writing }
        }
        .frame(maxWidth: .infinity)
        .background(alignment: .bottom) { if panel != nil { Look.window.padding(.top, 60).ignoresSafeArea() } }
        .animation(still ? nil : .snappy(duration: 0.4), value: panel)
        .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: {
            foothold.top = $0
            aim()
        }
    }

    private var writing: some View {
        let to = focus ?? "heron", empty = words.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return HStack(alignment: .bottom, spacing: 10) {
            TextField(team == nil ? "Give \(model.name(of: to)) a job" : called.map { "Ask \($0)" } ?? "Write to all of them", text: $words, axis: .vertical)
                .lineLimit(1...5).focused($typing)
                .padding(.leading, 17).padding(.trailing, empty && team == nil ? 46 : 17).padding(.vertical, 12)
                .background(Look.window, in: .rect(cornerRadius: 24))
                .overlay { RoundedRectangle(cornerRadius: 24).stroke(Look.hairline) }
                // Inside the field, and gone while something is typed, so the words keep all the room. A picture goes to one agent.
                .overlay(alignment: .trailing) {
                    if empty, team == nil {
                        Button { page = .point } label: { Image(systemName: "camera").foregroundStyle(Look.ink2).frame(width: 48, height: 48).contentShape(.rect) }
                            .accessibilityLabel("Point at something and ask")
                    }
                }
            Button {
                let job = words
                words = ""
                if let team { write(job, in: team) } else { give(job, to: to) }
            } label: {
                Image(systemName: "arrow.up").font(.body.weight(.bold)).frame(width: 48, height: 48)
                    .foregroundStyle(empty ? Look.ink2 : Look.onAccent).background(empty ? Look.window : Look.accent, in: .circle)
            }
            .disabled(empty || model.status != .awake || model.sending != nil)
            .accessibilityLabel("Send")
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
    }

    /// What waits today, all of it real. A tap starts it.
    private var quests: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 9) {
                ForEach(waiting, id: \.id) { one in quest("\(one.name) has a question", one.about) { openAsk(one.id) } }
                if !model.kept.isEmpty { keptQuest }
                if let heron = model.workers.first(where: { $0.id == "heron" }), heron.isBusy, model.needs(of: "heron").isEmpty {
                    quest(model.title(of: heron.sessionId) ?? heron.detail ?? "Working", PhoneModel.onIt(heron.name)) { visit("heron") }
                }
                if let next = model.jobs?.next.first(where: { $0.next != nil }), let at = next.next {
                    quest("Your jobs", "\(next.name), \(JobWords.moment(at))") { page = .jobs }
                }
                ForEach((model.teams ?? []).filter { $0.busy || $0.status == .waiting }.prefix(3)) { team in
                    quest(team.title ?? "Working together", team.busy ? "\(team.names) are on it" : "They wait for you") { panel = .team(team.id) }
                }
                ForEach(model.today.dueTasks.prefix(3), id: \.id) { task in
                    quest(task.title, task.overdue ? "Overdue" : "Due today") { if task.isOwn { give(task.ask, to: "heron") } else { foreign = task } }
                }
                if !model.today.events.isEmpty {
                    quest("Plan my day", model.today.events.count == 1 ? model.today.events[0].title : "\(model.today.events.count) meetings") { give("Help me plan my day around the meetings I have today.", to: "heron") }
                }
                if model.today.newMail > 0 {
                    quest("Look at my mail", model.today.newMail == 1 ? "1 new email" : "\(model.today.newMail) new emails") { give("Tell me what matters in the new emails since yesterday.", to: "heron") }
                }
                if model.pages.isLoaded, model.pages.all.isEmpty { quest("Make a little page", "A list or plan to keep") { openPages(nil) } }
                quest("Add someone", "Make a new bot") { panel = .newBot }
                quest("Import past AI sessions", "Continue work from other tools") { page = .sessions }
                if model.teams != nil, !bots.isEmpty { quest("Bring bots together", "Two to four on one job") { panel = .gather } }
                if bots.count > LakeWorld.most { quest("Everyone", "\(bots.count + 1) agents") { panel = .everyone } }
            }
            .padding(.horizontal, 14).padding(.bottom, 8)
        }
        .scrollClipDisabled()
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .alert("Start this task?", isPresented: Binding { foreign != nil } set: { if !$0 { foreign = nil } }, presenting: foreign) { task in
            Button("Start") { give(task.ask, to: "heron", outside: true) }
            Button("Cancel", role: .cancel) {}
        } message: { task in
            Text("“\(task.title)”\n\nThese may not be your words. Heron treats them as coming from outside and asks before it changes or sends anything.")
        }
    }

    private var keptQuest: some View {
        quest(model.kept.count == 1 ? "1 thing you shared waits" : "\(model.kept.count) things you shared wait", "Send or remove") { page = .kept }
    }

    private var waiting: [(id: String, name: String, about: String)] {
        (["heron"] + bots.map(\.id)).compactMap { id in model.needs(of: id).first.map { (id, model.name(of: id), $0.summary) } }
    }

    private func quest(_ title: String, _ more: String, action: @escaping () -> Void) -> some View {
        Button {
            Buzz.tap()
            action()
        } label: {
            VStack(alignment: .leading, spacing: 1) {
                Text(title).fontWeight(.semibold)
                Text(more).font(.subheadline).foregroundStyle(Look.ink2)
            }
            .lineLimit(1).frame(maxWidth: 230, alignment: .leading)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, 16).padding(.vertical, 10)
            .background(Look.window, in: .rect(cornerRadius: 18))
        }
        .disabled(model.sending != nil)
    }

    private func act(_ what: PanelView.Act) {
        switch what {
        case .close: close()
        // A sample would come out in the middle of the call.
        case .show(.voice) where call.isOn: model.problem = "End your call first, then choose a voice."
        case .show(let next): panel = next
        case .open(let next): page = next
        case .call(let id):
            panel = nil
            Task { await call.start(id) }
        case .read(let session): read(session)
        case .keep(let done): keep(done)
        case .readCatch(let done):
            world?.letGo()
            model.shown(done)
            panel = done.hat == nil ? nil : .hat(done)
            if let session = done.job.sessionId { read(session) }
        case .wear(let look, let id):
            Task { if await model.wear(look, agent: id) { Buzz.joy() } }
        case .tryOn(let look, let id): fitting = Dressed(id: id, look: look)
        case .keepLook(let look, let id):
            Task {
                guard await model.wear(look, agent: id) else { return }
                Buzz.joy()
                if panel == .outfits(id) { panel = .bot(id) }
            }
        case .tryPlace(let new):
            Buzz.tap()
            tried = new
        case .keepPlace(let new):
            Task {
                guard await model.settle(in: new) else { return }
                Buzz.joy()
                if panel == .place { panel = nil }
            }
        case .tryVisit(let next):
            Buzz.tap()
            triedVisit = next
        case .keepVisit(let next):
            visitPlace = VisitCatalog.clean(next)
            triedVisit = nil
            persistVisit()
            Buzz.joy()
            if panel == .travel { panel = nil }
        case .tryWardrobe(let next):
            triedWardrobe = next
            fitting = Dressed(id: "heron", look: next.look)
        case .keepWardrobe(let next):
            wardrobe = StageWardrobe.clean(next)
            triedWardrobe = nil
            fitting = nil
            Task {
                _ = await model.wear(wardrobe.look, agent: "heron")
                persistVisit()
            }
            Buzz.joy()
            if panel == .dressUp { panel = nil }
        case .feed(let treat):
            lastTreat = treat
            feedTick += 1
            Task {
                if await model.feedHeron(treat) {
                    care = model.visitRecord.care
                    Buzz.joy()
                }
            }
            if panel == .feed { panel = nil }
        case .callOn(let name): called = name
        case .gather(let who): picked = who
        case .hire(let bot, let pick):
            Task {
                guard let id = await model.add(bot) else { return }
                if pick != ModelPick() { await model.switchModel(of: id, to: pick) }
                Buzz.joy()
                if panel == .newBot { visit(id) }
            }
        }
    }

    private func runOfficeProp(_ action: OfficePropAction) {
        switch action {
        case .newChat, .quickAsk:
            openAsk("heron")
        case .focusTimer:
            toggleFocus()
        case .takeBreak:
            PhoneFocus.shared.takeBreak()
            say("Take a short break.", by: "heron")
        case .inbox:
            openAsk("heron")
        case .schedules:
            page = .jobs
        case .morningBriefing:
            speakBriefing()
        }
    }

    private func toggleFocus() {
        let focus = PhoneFocus.shared
        switch focus.session.phase {
        case .idle, .finished: focus.start()
        case .focusing, .breakTime: focus.pause()
        case .paused: focus.resume()
        }
        focus.publish(waiting: model.needs.count)
        say(focus.session.phase == .focusing ? "Focus with me. \(focus.session.clock)" : focus.session.clock, by: "heron")
    }

    private func speakBriefing() {
        let words = PhoneBriefing.compose(model: model)
        PhoneFocus.shared.publish(briefing: words, waiting: model.needs.count)
        say(words, by: "heron", for: 8)
        PhoneSpeech.say(words)
    }
}

private extension View {
    func hudIcon() -> some View {
        font(.subheadline.weight(.semibold)).frame(width: 36, height: 36)
            .foregroundStyle(Look.ink).background(Look.window.opacity(0.92), in: .capsule)
    }

    func hudChip() -> some View {
        font(.subheadline.weight(.semibold)).lineLimit(1).padding(.horizontal, 8).frame(height: 36)
            .foregroundStyle(Look.ink).background(Look.window.opacity(0.92), in: .capsule)
    }
}

/// Wraps visit-stage pills onto the next line so none are clipped at the screen edge.
private struct VisitPillFlow: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 320
        var x: CGFloat = 0, y: CGFloat = 0, row: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width {
                x = 0
                y += row + spacing
                row = 0
            }
            x += size.width + spacing
            row = max(row, size.height)
        }
        return CGSize(width: width, height: y + row)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, row: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > bounds.minX, x + size.width > bounds.maxX {
                x = bounds.minX
                y += row + spacing
                row = 0
            }
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            row = max(row, size.height)
        }
    }
}

/// Stands its one view with the bottom middle on a point.
private struct Above: Layout {
    let at: CGPoint
    /// The top edge stays under this, so a long text never runs over what is up there.
    var below: CGFloat?

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize { proposal.replacingUnspecifiedDimensions() }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let room = ProposedViewSize(width: 260, height: nil)
        for one in subviews {
            let y = below.map { max(at.y, $0 + one.sizeThatFits(room).height) } ?? at.y
            one.place(at: CGPoint(x: bounds.minX + at.x, y: bounds.minY + y), anchor: .bottom, proposal: room)
        }
    }
}
#endif
