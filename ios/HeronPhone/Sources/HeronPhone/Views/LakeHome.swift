import HeronPlaces

enum PhoneOffice: Equatable {
    case conversation, ask(String), jobs, briefing(String), note(String)
    /// The room has answered the tap itself.
    case nothing

    @MainActor
    static func run(_ action: OfficePropAction, model: PhoneModel, focus: PhoneFocus) async -> Self {
        let selection = model.visitSelection
        switch action {
        case .newChat, .quickAsk:
            guard await model.startOfficeChat() else { return .note("Wait for your message to send.") }
            return .conversation
        case .inbox:
            guard model.status == .awake, await model.loadNeeds(), model.status == .awake,
                  selection == model.visitSelection else {
                return .note("Couldn’t check your inbox. Try again when your computer is connected.")
            }
            if model.needs.isEmpty, model.jobs == nil { return .note("Nothing needs your answer.") }
            guard model.needs.count == 1, let need = model.needs.first else { return .jobs }
            if case .job = need.kind { return .jobs }
            return .ask(model.asker(need)?.id ?? "heron")
        case .schedules:
            return .jobs
        case .morningBriefing:
            guard let words = await model.freshBriefing(), selection == model.visitSelection else {
                return .note("Couldn’t get your briefing. Try again when your computer is connected.")
            }
            focus.publish(briefing: "Morning briefing", waiting: model.focusWaiting)
            return .briefing(words)
        case .lamp:
            return .nothing
        case .focusTimer, .takeBreak:
            if action == .takeBreak {
                focus.takeBreak()
            } else {
                switch focus.session.phase {
                case .idle, .finished: focus.start()
                case .focusing, .breakTime: focus.pause()
                case .paused: focus.resume()
                }
            }
            focus.publish(waiting: model.focusWaiting)
            let session = focus.session
            switch session.phase {
            case .focusing: return .note("Focus with me. \(session.clock)")
            case .breakTime: return .note("Break. \(session.clock)")
            case .paused: return .note("Paused. \(session.clock)")
            case .idle, .finished: return .note("Focus finished.")
            }
        }
    }
}

extension PhoneFocus {
    var toggleLabel: String {
        switch session.phase {
        case .idle, .finished: "Start focus"
        case .focusing: "Pause focus"
        case .breakTime: "Pause break"
        case .paused: session.pausedFrom == .breakTime ? "Resume break" : "Resume focus"
        }
    }
}

#if os(iOS)
import HeronAvatar
import HeronGlance
import QuartzCore
import SwiftUI

/// The whole app after pairing: Heron and the bots on their lake, and what they are really doing. Everything else comes up over it.
struct LakeHome: View {
    /// What the panel at the bottom shows.
    enum Panel: Equatable { case bot(String), ask(String, first: Need? = nil), outfits(String), voice(String), caught(PhoneModel.Catch), hat(PhoneModel.Catch), book, everyone, place, newBot, mind(String), team(String), gather, travel, dressUp, feed }
    /// What opens over the lake.
    enum Page: String, Identifiable {
        case conversation, settings, point, kept, jobs, pages, sessions, practice
        var id: String { rawValue }
    }

    let model: PhoneModel
    let call: PhoneCall
    let cards: CardKeeper
    @Binding var page: Page?
    /// A tapped notification asked to see what is waiting.
    @Binding var showsNeeds: Bool
    var idleAllowed = true

    @State private var world: LakeWorld?
    @State private var isOpening = false
    /// Where the pills went in the frame before. A class, so that writing it while drawing asks for no new drawing.
    @State private var markMemory = MarkMemory()
    /// Where everyone's head is in a room or on an outdoor floor.
    @State private var visitMarks = VisitMarks()
    /// The office with everyone in it.
    @State private var teamRoom = TeamRoomHandle()
    /// The main agent eats a treat given on this phone, so the camera stays close to it.
    @State private var eating: UUID?
    /// Where the top bar and the notice under it end. Names stay below.
    @State private var hudEnd: CGFloat = 0
    @State private var sky = LakeSky.now
    @State private var panel: Panel?
    /// A task whose words may not be the owner's. They read all of it before Heron starts.
    @State private var foreign: Today.Due?
    @State private var showingCalendarChanges = false
    @State private var showingMailProgress = false
    /// A place or a look that is only tried, until it is kept or the panel goes.
    @State private var tried: HeronPlace?
    @State private var fitting: Dressed?
    @State private var travel = TravelTrial()
    @State private var triedWardrobe: VisitDraft<StageWardrobe>?
    @State private var savingOutfit: UUID?
    @State private var checkingNotice = false
    @State private var snack: (tick: Int, treat: VisitTreat)?
    /// Who is picked for a new team, and the name of the bot in a team's chat that the next message is for.
    @State private var picked: [String] = []
    @State private var called: String?
    @State private var drafts = PhoneDrafts()
    @State private var said: (text: String, by: String)?
    @State private var hushes: Task<Void, Never>?
    @State private var officeTask: Task<Void, Never>?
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
    /// Also while the call is being put through.
    private var facesCaller: Bool { inCall || call.isConnecting && panel == nil }

    private struct Dressed: Equatable { var id: String, look: AgentLook }

    private var place: HeronPlace { tried ?? model.place }
    /// Where the owner went, also while a call or a fitting shows somewhere else.
    private var chosenVisit: VisitPlace {
        travel.draft?.preview(on: model.visitSelection, saved: model.visitRecord.visit) ?? model.visitRecord.visit
    }
    private var shownVisit: VisitPlace {
        Self.stage(chosenVisit, caller: inCall ? call.agent : nil, mainBody: shownWardrobe.look.body, panel: panel)
    }

    /// The main agent alone fills the screen in an office room: in a call with it, for its clothes and while it eats.
    private var isCloseUp: Bool {
        Self.isCloseUp(shownVisit, caller: facesCaller ? call.agent : nil, panel: panel, eats: eating != nil)
    }
    /// The office with everyone at their own desk is what the owner sees.
    private var showsTeam: Bool { shownVisit.kind == .office && !isCloseUp }

    static func isCloseUp(_ visit: VisitPlace, caller: String?, panel: Panel?, eats: Bool) -> Bool {
        guard visit.kind == .office else { return false }
        if caller == "heron" || eats { return true }
        return panel == .dressUp || panel == .feed
    }

    static func stage(_ visit: VisitPlace, caller: String?, mainBody: String, panel: Panel?) -> VisitPlace {
        if let caller {
            return caller == "heron" && mainBody == "heron" ? visit : .lake
        }
        if case .outfits = panel { return .lake }
        return visit
    }
    private var shownWardrobe: StageWardrobe {
        var next = triedWardrobe?.preview(on: model.visitSelection, saved: model.visitWardrobe) ?? model.visitWardrobe
        if let fitting, fitting.id == "heron" { next.look = fitting.look }
        return StageWardrobe.clean(next)
    }
    /// The hour the place shows: the real one, unless the owner chose another.
    private var hour: LakeSky { LakeSky(rawValue: place.hour) ?? sky }
    private var isDark: Bool { hour.isDark || PlaceBook.shared.scenes[place.scene]?.dark == true }
    private func look(of id: String) -> AgentLook {
        if id == "heron" { return shownWardrobe.look }
        if let fitting, fitting.id == id { return fitting.look }
        return model.look(of: id)
    }

    /// The panel has a box for words of its own.
    private var isMaking: Bool {
        switch panel {
        case .outfits, .place, .newBot, .mind, .gather, .travel, .dressUp, .feed: true
        default: false
        }
    }

    /// Whom the panel is about.
    private var focus: String? { Self.subject(of: panel) }

    /// Whom a panel is about, which is whom the camera keeps in the free part of the screen.
    /// Clothes, a trip and a treat are the main character's.
    static func subject(of panel: Panel?) -> String? {
        switch panel {
        case .bot(let id), .ask(let id, _), .outfits(let id), .voice(let id), .mind(let id): id
        case .caught(let done), .hat(let done): done.job.agent
        case .dressUp, .travel, .feed: "heron"
        case .book, .everyone, .place, .newBot, .team, .gather, nil: nil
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

    /// Who has a name over the head. In the office that is also a guest who only came for a team chat.
    private var named: [Worker] { showsTeam ? model.workers.filter { $0.id != "heron" } : bots }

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
            .onDisappear(perform: stopOffice)
            .onChange(of: model.usesVoices || call.isConnecting) { _, busy in if busy { stopOffice() } }
            .task(id: model.noticeWindow) { [window = model.noticeWindow] in
                if let window { await model.checkNotice(window) }
            }
            .task { await warmPanel() }
            .onChange(of: scenePhase, initial: true) { _, phase in
                guard phase == .active else { return }
                PhoneFocus.shared.becameActive()
            }
            .task(id: scenePhase) {
                if scenePhase == .active { await followHour() }
            }
            .task(id: followsOffice) {
                while followsOffice, !Task.isCancelled {
                    await model.refreshOffice()
                    try? await Task.sleep(for: .seconds(20))
                }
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
            .onChange(of: shownVisit) {
                if !shownVisit.usesReality { (snack, eating) = (nil, nil) }
                markMemory = MarkMemory()
                sync()
            }
            .onChange(of: shownWardrobe) { sync() }
            .onChange(of: model.visitRecord.visit) { travel = TravelTrial() }
            .onChange(of: model.visitWardrobe) { triedWardrobe = nil }
            .onChange(of: model.visitFeedTick) {
                guard let treat = VisitTreat(rawValue: model.visitRecord.favoriteTreat) else { return }
                // A treat given on the Mac is no reason to leave the others. Heron eats among them.
                if showsTeam { return teamRoom.feed("heron", treat.model) }
                if shownVisit.usesReality { snack = (model.visitFeedTick, treat) } else { world?.feed(treat.model) }
            }
            .onChange(of: typing) { typingChanged() }
            .onChange(of: page) { pageChanged() }
            .onChange(of: isCloseUp) { markMemory = MarkMemory() }
            .onChange(of: hudEnd) { aim() }
    }

    private var lakeCallChanges: some View {
        lakeVisitChanges
            .onChange(of: inCall) { sync(); aim(); next() }
            .onChange(of: call.isOn) { _, on in callChanged(on) }
            .onChange(of: call.isConnecting) { sync(); aim() }
            .onChange(of: call.note) { _, note in callNoteChanged(note) }
            .onChange(of: call.agent) { sync(); aim() }
            .onChange(of: model.catches, initial: true) { next() }
            .onChange(of: model.needs) { checkPanel() }
            .onChange(of: model.visitSelection) { computerChanged() }
            .onChange(of: model.status) {
                if case .notPaired = model.status {
                    if page == .conversation { page = nil }
                    computerChanged()
                }
            }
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
                        if model.showsNotice { unrestrictedBanner }
                    }
            }
    }

    /// Split out of `body` so the iOS compiler can type-check the lake, visit stage, and chrome separately.
    private var lake: some View {
        ZStack(alignment: .bottom) {
            warmupPanel
            lakeStage
            officeStage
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

    private var idleStage: TimedStage? {
        guard StageReport.shared.isEnabled, idleAllowed, panel == nil, foreign == nil, !typing, !model.isPracticing,
              !showingMailProgress, !showingCalendarChanges, !model.asksAI,
              model.reach.question == nil, model.missedJob == nil, model.ringing == nil else { return nil }
        switch shownVisit.kind {
        case .office: return .office
        case .outdoor: return .outdoors
        case .lake: return world == nil ? nil : .lake
        }
    }

    /// The lake has the day's rain or snow, as on the computer, unless something else was chosen for its air.
    private var dayPlace: HeronPlace {
        var place = place
        if place.scene == "lake", place.air == "none", let weather = model.lakeWeather, ["rain", "snow"].contains(weather) { place.air = weather }
        return place
    }

    private var lakeStage: some View {
        MeasuredStage(scene: shownVisit.usesReality ? nil : idleStage) { meter in
            LakeStage(world: world, sky: hour, place: dayPlace, still: still, visit: shownVisit, meter: meter, tapped: tapped)
                .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0; aim() }
        }
    }

    private var visitWeather: String? { model.lakeWeather ?? (place.air == "rain" ? "rain" : place.air == "snow" ? "snow" : nil) }

    /// The office is on the screen, so who works and what they say to each other is asked for now and then.
    private var followsOffice: Bool { scenePhase == .active && page == nil && showsTeam && model.status == .awake }

    private var officeNow: OfficeNow {
        var voices: [String: AgentVoiceState] = [:]
        if call.isOn { voices[call.agent] = call.phase == .speaking ? .speaking : .listening }
        return TeamRoom.now(workers: model.workers, office: model.office, mainName: model.mainName, look: look(of:),
                            asking: Set(model.workers.map(\.id).filter { !model.needs(of: $0).isEmpty }),
                            teams: model.teams ?? [], voices: voices, awake: model.status == .awake)
    }

    /// It stays while a call or a fitting covers it, so the way back takes no time. Nothing is drawn then.
    @ViewBuilder private var officeStage: some View {
        if chosenVisit.kind == .office {
            MeasuredStage(scene: showsTeam ? idleStage : nil) { meter in
                TeamRoomStage(now: officeNow, plan: TeamRoom.plan(model.officePlan, style: chosenVisit.id), night: isDark, still: still,
                              away: model.status != .awake && model.status != .connecting, subject: focus ?? (facesCaller ? call.agent : nil),
                              covered: !showsTeam || page != nil, weather: visitWeather, marks: visitMarks, handle: teamRoom, meter: meter,
                              named: tappedName, tapped: tapped, onProp: runOfficeProp)
            }
                .ignoresSafeArea()
                .opacity(showsTeam ? 1 : 0)
                .allowsHitTesting(showsTeam)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(chosenVisit.title)
                .accessibilityHidden(!showsTeam)
                .accessibilityActions {
                    Button("New chat") { runOfficeProp(.newChat) }
                    Button("Inbox") { runOfficeProp(.inbox) }
                    Button("Schedules") { runOfficeProp(.schedules) }
                }
                .transition(.opacity)
        }
    }

    @ViewBuilder private var visitStage: some View {
        if shownVisit.usesReality, !showsTeam {
            MeasuredStage(scene: shownVisit.kind == .outdoor ? idleStage : nil) { meter in
                RealityVisitStage(visit: shownVisit, wardrobe: shownWardrobe, night: isDark, still: still,
                                  guests: guests, subject: focus, marks: visitMarks, meter: meter,
                                  typing: typing, sheet: panel != nil, call: inCall, feedTick: snack?.tick ?? 0, treat: snack?.treat,
                                  weather: visitWeather,
                                  speechLevel: { [live = call.isOn, animated = animatesVisit] in
                                      VisitSpeechPoll.amplitude(callIsOn: live, visitUsesReality: animated, level: visitSpeechLevel)
                                  }, tapped: { tapped(nil) }, tappedGuest: { tapped($0) }, onProp: runOfficeProp)
            }
                .ignoresSafeArea()
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(shownVisit.title)
                .accessibilityHidden(shownVisit.kind != .office || inCall)
                .accessibilityActions {
                    Button("New chat") { runOfficeProp(.newChat) }
                    Button("Inbox") { runOfficeProp(.inbox) }
                    Button("Schedules") { runOfficeProp(.schedules) }
                }
                .transition(.opacity)
        }
    }

    private var showsNames: Bool { !inCall && panel == nil && !call.isConnecting && LakeKeyboard.showsMarks(typing: typing) }

    @ViewBuilder private var lakeChrome: some View {
        if !inCall {
            if showsNames {
                marks
                let floating = model.pages.floating
                // The boats stay on the lake.
                if !floating.isEmpty, !shownVisit.usesReality { sails(floating) }
            } else if let circle { tags(circle) }
            bubble
            foot
            VStack(spacing: 8) {
                hud
                if model.showsNotice { unrestrictedBanner }
            }
            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).maxY } action: { hudEnd = $0 }
            .background(alignment: .top) { if shownVisit.usesReality { StatusBarShade() } }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        } else {
            VStack(spacing: 8) {
                if model.showsNotice { unrestrictedBanner }
                CallView(call: call, needs: model.needs(of: call.agent).count) { openAsk(call.agent) }
            }
        }
    }

    @ViewBuilder private var unrestrictedBanner: some View {
        if model.noticeUnavailable {
            notice(UnrestrictedNotice.unavailable(wasOn: model.unrestricted), action: checkingNotice ? "Checking…" : "Try again") {
                checkingNotice = true
                Task {
                    await model.refreshNotice()
                    checkingNotice = false
                }
            }
            .disabled(checkingNotice)
        } else if let end = model.unrestrictedUntil {
            TimelineView(.everyMinute) { tick in
                notice(UnrestrictedNotice.text(until: end, now: tick.date), action: "Settings") { page = .settings }
            }
        } else {
            notice(UnrestrictedNotice.text(), action: "Settings") { page = .settings }
        }
    }

    private func notice(_ words: String, action: String, tap: @escaping () -> Void) -> some View {
        Button(action: tap) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "exclamationmark.shield.fill").foregroundStyle(Look.danger).accessibilityHidden(true)
                Text(words).foregroundStyle(Look.ink).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                Text(action).foregroundStyle(Look.accent)
            }
            .font(.subheadline.weight(.semibold))
            .padding(.horizontal, 12).padding(.vertical, 10)
            .background(Look.dangerSoft, in: .rect(cornerRadius: 14))
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 8)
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
        switch old {
        case .dressUp, .hat: savingOutfit = nil
        default: break
        }
        (tried, fitting, called, picked, triedWardrobe) = (nil, nil, nil, [], nil)
        travel.panelClosed()
        // What was said on the lake stays behind when it changes.
        if team != nil { said = nil }
        sync(); aim(); next()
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
        if on { stopOffice() }
        if !on, let note = call.note { model.problem = note }
    }

    private func callNoteChanged(_ note: String?) {
        // A call that never began says why here, because its screen never came up.
        if let note, !call.isOn { model.problem = note }
    }

    private func computerChanged() {
        stopOffice()
        drafts = PhoneDrafts()
        foreign = nil
        (panel, said, fitting, triedWardrobe, savingOutfit, snack) = (nil, nil, nil, nil, nil, nil)
        eating = nil
        travel = TravelTrial()
    }

    private func keepOutfit(_ outfit: StageWardrobe) {
        guard panel == .dressUp, savingOutfit == nil else { return }
        let selection = model.visitSelection, original = model.visitWardrobe, save = UUID()
        guard outfit == shownWardrobe else { return }
        savingOutfit = save
        Task {
            guard selection == model.visitSelection else { return }
            let kept = await model.keepWardrobe(outfit, from: original)
            guard savingOutfit == save else { return }
            savingOutfit = nil
            guard kept else { return }
            Buzz.joy()
            if panel == .dressUp { panel = nil }
        }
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
        let requested = model.askedFor
        model.askedFor = nil
        guard let need = model.needs.first(where: { requested == nil || $0.id == requested }) else { return }
        if case .job = need.kind { page = .jobs; return }
        openAsk(model.asker(need)?.id ?? "heron")
    }

    @ViewBuilder private func pageSheet(_ page: Page) -> some View {
        switch page {
        case .conversation: ConversationView(model: model, drafts: drafts)
        case .settings: SettingsView(model: model, cards: cards, read: read) { self.page = $0 }
        case .pages: PagesView(model: model, read: read)
        case .sessions: InheritView(model: model, read: read)
        case .jobs:
            JobsView(model: model, read: read) { question in
                openAsk(question.agent, first: question.need)
            }
        case .kept: KeptView(model: model)
        case .practice: PhonePracticeView(model: model)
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
        guard world == nil, !isOpening else { return }
        isOpening = true
        let place = self.place, hour = self.hour
        // The place is built first, away from the main thread, so the screen answers to taps from the start.
        Task {
            let built = await LakeScenery.made(place, hour: hour.rawValue)
            isOpening = false
            guard world == nil else { return }
            stand(LakeWorld(heron: model.look(of: "heron"), sky: hour, place: place, made: built, soon: true))
        }
    }

    private func stand(_ made: LakeWorld) {
        made.voice = call
        made.onSplash = { Buzz.splash() }
        if size != .zero { made.fit(size) }
        world = made
        call.onAsk = { agent in openAsk(agent) }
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
        if !inCall, let team, let me = team.members.first(where: { $0.character == "heron" }) { return mood(me, in: team) }
        return mood(model.workers.first { $0.id == "heron" }, id: "heron")
    }

    private var boats: [LakeBoat] { model.pages.floating.map { LakeBoat(id: $0.id, isDone: $0.ticks.map { $0.done == $0.of } ?? false) } }

    /// Who stands around the main agent on an outdoor floor: the same ones as on the lake. In the office everyone has a desk.
    private var guests: [VisitGuest] {
        guard shownVisit.kind == .outdoor else { return [] }
        if let circle {
            return circle.map { VisitGuest(id: $0.id, wardrobe: StageWardrobe(look: $0.look), isBusy: [.working, .thinking].contains($0.mood)) }
        }
        return Self.visibleBots(bots, here: world?.here ?? [], selected: focus).prefix(VisitCrowd.most)
            .map { VisitGuest(id: $0.id, wardrobe: StageWardrobe(look: look(of: $0.id)), isBusy: model.status == .awake && $0.isBusy) }
    }

    static func visibleBots(_ bots: [Worker], here: [String], selected: String?) -> [Worker] {
        let onLake = bots.filter { here.contains($0.id) }
        var order = bots.filter(\.isBusy) + onLake.filter { !$0.isBusy } + bots.filter { bot in !bot.isBusy && !onLake.contains(bot) }
        if let selected, let index = order.firstIndex(where: { $0.id == selected }) {
            let chosen = order.remove(at: index)
            order.insert(chosen, at: 0)
        }
        return Array(order.prefix(LakeWorld.most))
    }

    private func sync() {
        guard let world else { return }
        world.talker = team?.speaker?.character
        if let circle, !facesCaller {
            world.show(sky: hour, place: place, heron: look(of: "heron"), mood: heronMood, bots: circle, gathered: true)
            world.stageGround = VisitCatalog.ground(visit: shownVisit, place: place)
            world.float([])
            (world.speaker, world.waiting, world.isStale) = (nil, nil, true)
            return
        }
        let order = Self.visibleBots(bots, here: world.here, selected: facesCaller ? call.agent : focus)
        // Whoever stands there stays, unless someone who works or waits needs the place.
        world.show(sky: hour, place: place, heron: look(of: "heron"), mood: heronMood,
                   bots: order.map { LakeBot(id: $0.id, look: look(of: $0.id), mood: mood($0, id: $0.id)) })
        world.stageGround = VisitCatalog.ground(visit: shownVisit, place: place)
        world.float(boats)
        world.speaker = call.isOn ? call.agent : nil
        world.waiting = if case .ask(let id, _) = panel { id } else { nil }
        world.isStale = true
    }

    /// Speech openness for the visit-stage beak. The lake mouth already follows the same call.
    private var visitSpeechLevel: Float {
        Self.visitLevel(agent: call.isOn ? call.agent : nil, phase: call.phase, voice: call, visit: shownVisit)
    }

    static func visitLevel(agent: String?, phase: PhoneCall.Phase, voice: any AvatarVoice, visit: VisitPlace) -> Float {
        guard agent == "heron", phase == .speaking, visit.usesReality else { return 0 }
        // The picture is seen about a frame from now.
        return voice.mouth(at: CACurrentMediaTime() + 1 / 60)?.open ?? 0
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
        // Free, so it keeps the owner company while they focus.
        case .done, .idle, nil: id == "heron" && PhoneFocus.shared.session.phase == .focusing ? .reading : .idle
        }
    }

    /// Points the camera at whoever it is about, in the part of the screen that is free.
    private func aim() {
        if size.height > 0 { teamRoom.cover(top: hudEnd, bottom: size.height - foothold.top) }
        guard let world, size.height > 0 else { return }
        // A panel that leaves only sky free shows who it is about itself. Framed there, they would stand above the horizon.
        let free = LakeKeyboard.free(foothold: foothold.top)
        if facesCaller { world.face(call.agent, free: size.height * 0.8) } else if LakeKeyboard.framesHeron(typing: typing, panelOpen: panel != nil, inCall: inCall) { world.lookWhileTyping(free: free) } else if let focus, free > size.height * 0.3 { world.look(at: focus, free: free) } else if circle != nil { world.lookAtCircle(free: max(140, foothold.top + 24)) } else if panel == .place || panel == .newBot { world.lookAtAll(free: max(140, foothold.top + 24)) } else { world.lookAtAll() }
        world.isStale = true
    }

    /// The names over the office let every touch through to the room, so a finger that starts on one still moves it.
    /// The room asks here whether a tap meant a name.
    private func tappedName(_ at: CGPoint) -> Bool {
        guard showsNames, let id = markMemory.pills.first(where: { $0.value.contains(at) })?.key else { return false }
        if model.needs(of: id).isEmpty { tapped(id) } else { openAsk(id) }
        return true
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
        // A guest can't be written to alone. It is here for its team chat.
        if let guest = model.workers.first(where: { $0.id == id }), !guest.saved {
            guard let session = guest.sessionId else { return }
            if model.team(session) == nil { read(session) } else { panel = .team(session) }
            return
        }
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

    private func openAsk(_ id: String, first: Need? = nil) {
        call.isSmall = true
        (page, said, typing) = (nil, nil, false)
        panel = .ask(id, first: first)
    }

    /// A question of the one on screen takes its place there, and one that was answered elsewhere leaves.
    private func checkPanel() {
        guard !model.isPracticing else { return }
        if case .bot(let id) = panel, !model.needs(of: id).isEmpty { return openAsk(id) }
        guard case .ask(let id, _) = panel, model.needs(of: id).isEmpty else { return }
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
        if showsTeam { teamRoom.cheer(agent) }
        Task {
            // Heron is under water for a moment first.
            if agent == "heron", !still, !showsTeam { try? await Task.sleep(for: .seconds(1.4)) }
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
        Task { [selection = model.visitSelection, drafts] in
            guard selection == model.visitSelection else { return }
            let sent = await model.give(job, to: id, outside: outside)
            guard selection == model.visitSelection else { return }
            if sent {
                // The owner may have gone on to something else meanwhile.
                if panel == shown { panel = .bot(id) }
                if model.reply == nil { say("On it!", by: id) }
            } else { drafts.giveBack(job, to: .agent(id), outside: outside) }
        }
    }

    private func write(_ text: String, in team: TeamChat, to name: String?) {
        typing = false
        Buzz.tap()
        Task { [selection = model.visitSelection, drafts] in
            guard selection == model.visitSelection else { return }
            guard await !model.write(text, in: team.id, to: name) else { return }
            let isShown = selection == model.visitSelection && panel == .team(team.id)
            if drafts.giveBack(text, to: .team(team.id), name: name, canName: isShown && called == nil), isShown, let name { called = name }
        }
    }

    /// Words that did not go out and found their field taken.
    private var unsent: some View {
        ForEach(drafts.unsent) { one in
            switch one.target {
            case .agent(let id):
                UnsentCard(one: one, to: model.name(of: id), off: model.status != .awake || model.sending != nil) {
                    if drafts.take(one) != nil { give(one.words, to: id, outside: one.outside) }
                } discard: { drafts.take(one) }
            case .team(let id):
                let team = model.team(id)
                UnsentCard(one: one, to: team?.names, off: team == nil || model.status != .awake || model.sending != nil) {
                    if let team, drafts.take(one) != nil { write(one.words, in: team, to: one.name) }
                } discard: { drafts.take(one) }
            // It shows in its conversation.
            case .conversation: EmptyView()
            }
        }
        .padding(.horizontal, 14).padding(.bottom, 8)
    }

    private func read(_ session: String) {
        page = .conversation
        Task { await model.open(session) }
    }

    // MARK: Over the lake

    /// Everything in a row where it fits. On a narrow phone, or with large words, the smaller things go into a menu, so the
    /// computer's name and the settings keep their room.
    private var hud: some View {
        ViewThatFits(in: .horizontal) {
            hudRow(isShort: false)
            hudRow(isShort: true)
        }
        .frame(maxWidth: .infinity)
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .padding(.horizontal, 8).padding(.top, 6)
    }

    private func toggle(_ next: Panel) { panel = panel == next ? nil : next }

    private var hudMenu: some View {
        Menu {
            Button("Change the place", systemImage: "mountain.2") { toggle(.place) }
            Button("Take it somewhere", systemImage: "airplane") { toggle(.travel) }
            Button("Dress it up", systemImage: "tshirt") { toggle(.dressUp) }
            Button("Feed treat", systemImage: "fork.knife") { toggle(.feed) }
            Button("Voice Morning Briefing", systemImage: "sun.max") { runOfficeProp(.morningBriefing) }
                .disabled(call.isOn || call.isConnecting || model.usesVoices)
        } label: { Image(systemName: "ellipsis").hudIcon() }
        .accessibilityLabel("More things to do")
    }

    private func hudRow(isShort: Bool) -> some View {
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
            if isShort { hudMenu } else {
                Button { toggle(.place) } label: { Image(systemName: "mountain.2").hudIcon() }
                    .accessibilityLabel("Change the place").accessibilityValue(PlaceBook.shared.scenes[place.scene]?.name ?? "")
                Button { toggle(.travel) } label: { Image(systemName: "airplane").hudIcon() }
                    .accessibilityLabel("Take it somewhere").accessibilityValue(shownVisit.title)
                Button { toggle(.dressUp) } label: { Image(systemName: "tshirt").hudIcon() }
                    .accessibilityLabel("Dress it up")
                Button { toggle(.feed) } label: { Image(systemName: "fork.knife").hudIcon() }
                    .accessibilityLabel("Feed treat")
            }
            OfficeTimerButton(focus: .shared, run: runOfficeProp) {
                PhoneFocus.shared.reset()
                say("Focus reset.", by: "heron")
            }
            if !isShort {
                Button { runOfficeProp(.morningBriefing) } label: { Image(systemName: "sun.max").hudIcon() }
                    .accessibilityLabel("Voice Morning Briefing")
                    .disabled(call.isOn || call.isConnecting || model.usesVoices)
            }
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
    }

    private struct Placed: Identifiable, Equatable {
        let bot: Worker, at: CGPoint
        var id: String { bot.id }
    }

    private var animatedLake: LakeWorld? {
        scenePhase == .active && page == nil && !shownVisit.usesReality ? world : nil
    }

    /// Names and real work above the bots. They follow the camera.
    private var marks: some View {
        LakePaced(world: animatedLake, still: still) {
            // The places are part of what is listed. SwiftUI doesn't work a row out again when only the world behind it moved.
            let placed = named.compactMap { bot in head(bot.id).map { Placed(bot: bot, at: $0.crown) } }
            let spots = markSpots(placed)
            ZStack {
                ForEach(placed) { one in
                    if let at = spots[one.id] { mark(one.bot).position(at) }
                }
                if let at = spots["heron"] {
                    Group { if model.needs(of: "heron").isEmpty { mark(model.name(of: "heron"), "heron", nil) } else { waits(model.name(of: "heron"), "heron") } }.position(at)
                }
                if showsTeam, said == nil, let speech = visitMarks.speech, let at = spots[speech.id], visitMarks.heads[speech.id]?.away == nil {
                    smallTalk(speech.says, over: at)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .allowsHitTesting(!showsTeam)
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .ignoresSafeArea()
        .ignoresSafeArea(.keyboard)
    }

    /// Where somebody's head is on the screen now. Nil when they aren't there, or not yet.
    private func head(_ id: String) -> VisitMarks.Head? {
        if shownVisit.usesReality { return visitMarks.heads[id] }
        guard let world, id == "heron" || world.here.contains(id), world.hasArrived(id) else { return nil }
        let top = world.crown(id)
        return .init(crown: world.spot(id, up: top), chin: world.spot(id, up: top * 0.55))
    }

    /// Where each pill is drawn, after `LakeMarks` moved those that covered another pill or somebody's face.
    private func markSpots(_ placed: [Placed]) -> [String: CGPoint] {
        var wants: [LakeMarks.Want] = [], faces: [String: CGRect] = [:]
        func want(_ id: String, _ head: VisitMarks.Head, _ pill: CGSize) {
            // The top bar and the notice would hide it.
            let lift: CGFloat = head.away == nil ? 16 : 0, wide = head.away == nil ? pill : CGSize(width: pill.width + Self.arrowWidth, height: pill.height)
            wants.append(.init(id: id, at: CGPoint(x: head.crown.x, y: max(head.crown.y - lift, hudEnd + pill.height / 2 + 4)), size: wide, atEdge: head.away != nil || (showsTeam && head.crown.y > foothold.top - 44)))
            guard head.away == nil else { return }
            let tall = max(0, head.chin.y - head.crown.y)
            faces[id] = CGRect(x: head.crown.x - tall / 2, y: head.crown.y, width: tall, height: tall)
        }
        if let at = head("heron") { want("heron", at, markSize(model.name(of: "heron"), asks: !model.needs(of: "heron").isEmpty)) }
        // A question comes before plain names, so it is the one that keeps its place.
        for one in placed.sorted(by: { !model.needs(of: $0.id).isEmpty && model.needs(of: $1.id).isEmpty }) {
            guard let at = head(one.id) else { continue }
            let asks = !model.needs(of: one.id).isEmpty
            want(one.id, at, markSize(asks || at.away != nil ? one.bot.name : one.bot.isBusy ? words(one.bot.name, one.bot.detail ?? "Working") : one.bot.name, asks: asks))
        }
        let spots = settled(wants, faces: faces)
        // As tall as a finger needs.
        markMemory.pills = Dictionary(wants.compactMap { want in
            spots[want.id].map { (want.id, CGRect(x: $0.x - want.size.width / 2, y: $0.y - 22, width: want.size.width, height: 44)) }
        }, uniquingKeysWith: { first, _ in first })
        return spots
    }

    /// The same for the names of those who stand together in a room. On the lake they have room enough.
    private func tagSpots(_ all: [LakeBot]) -> [String: CGPoint] {
        var faces: [String: CGRect] = [:]
        let wants = all.compactMap { bot -> LakeMarks.Want? in
            guard let at = head(bot.id) else { return nil }
            let name = team?.members.first { $0.character == bot.id }?.name ?? model.name(of: bot.id)
            let text = markSize(name, asks: false), pill = CGSize(width: min(text.width, 130), height: text.height), tall = max(0, at.chin.y - at.crown.y)
            faces[bot.id] = CGRect(x: at.crown.x - tall / 2, y: at.crown.y, width: tall, height: tall)
            return .init(id: bot.id, at: CGPoint(x: at.crown.x, y: max(at.crown.y - 16, hudEnd + pill.height / 2 + 4)), size: pill)
        }
        return settled(wants, faces: faces)
    }

    private func settled(_ wants: [LakeMarks.Want], faces: [String: CGRect]) -> [String: CGPoint] {
        var faces = faces
        faces[Self.topBar] = CGRect(x: 0, y: 0, width: size.width, height: hudEnd)
        let moved = LakeMarks.settle(wants, faces: faces, width: size.width, floor: foothold.top > 0 ? foothold.top - 4 : .infinity, last: markMemory.last)
        markMemory.last = moved
        // A pill that just appeared starts where it belongs. One that is there glides. A room draws its names only when somebody moved,
        // so there they go at once.
        let shown = Dictionary(uniqueKeysWithValues: moved.map { ($0.key, LakeMarks.glide(from: markMemory.shown[$0.key], to: $0.value, still: still || shownVisit.usesReality)) })
        markMemory.shown = shown
        return Dictionary(wants.map { ($0.id, CGPoint(x: $0.at.x + (shown[$0.id]?.width ?? 0), y: $0.at.y + (shown[$0.id]?.height ?? 0))) }, uniquingKeysWith: { first, _ in first })
    }

    /// What one agent says to another. Nobody has to read it, so VoiceOver leaves it out.
    private func smallTalk(_ words: String, over at: CGPoint) -> some View {
        Above(at: CGPoint(x: min(max(at.x, 110), max(110, size.width - 110)), y: at.y - 20), below: hudEnd + 6) {
            Text(words).font(.footnote).lineLimit(4).multilineTextAlignment(.leading)
                .frame(maxWidth: 190).fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(Look.window.opacity(0.94), in: .rect(cornerRadius: 15))
        }
        .allowsHitTesting(false).accessibilityHidden(true)
    }

    /// The arrow in a name at the edge, which says where in the office they are.
    private static let arrowWidth: CGFloat = 18
    private func arrow(to id: String) -> String? {
        guard showsTeam else { return nil }
        return switch visitMarks.heads[id]?.away {
        case .left: "arrow.left"
        case .right: "arrow.right"
        case .above: "arrow.up"
        case .below: "arrow.down"
        case nil: nil
        }
    }

    /// Not the name of an agent: those have no space.
    private static let topBar = "top bar"

    /// The drawn size of a pill, from its text, which grows no further than the pill does. `mark` and `waits` set the fonts and paddings this repeats.
    /// What someone does. In the office a whole team is at work, so it says who.
    private func words(_ name: String, _ work: String) -> String { showsTeam ? "\(name): \(work)" : work }

    private func markSize(_ words: String, asks: Bool) -> CGSize {
        let style: UIFont.TextStyle = asks ? .subheadline : .footnote
        let font = UIFont.systemFont(ofSize: UIFont.preferredFont(forTextStyle: style, compatibleWith: .init(preferredContentSizeCategory: min(UIApplication.shared.preferredContentSizeCategory.comfortable, .extraExtraExtraLarge))).pointSize, weight: asks ? .bold : .semibold)
        let text = (words as NSString).size(withAttributes: [.font: font])
        return CGSize(width: text.width.rounded(.up) + (asks ? 24 + 22 : 20), height: text.height.rounded(.up) + (asks ? 16 : 14))
    }

    /// The names of the kept pages, above their sails.
    private func sails(_ floating: [LittlePage]) -> some View {
        // The widest title, and half of the widest sign around it.
        let widest: CGFloat = typeSize.isLarge ? 116 : 84, half = widest / 2 + 30
        return LakePaced(world: animatedLake, still: still) {
            ZStack {
                ForEach(floating.filter { world?.afloat.contains("page-\($0.id)") == true }) { one in
                    let at = world?.spot("page-\(one.id)", up: 0.42) ?? .zero
                    Button { tapped("page-\(one.id)") } label: {
                        HStack(spacing: 5) {
                            Text(one.title).lineLimit(1).frame(maxWidth: widest).fixedSize(horizontal: true, vertical: false)
                            if let ticks = one.ticks { Text("\(ticks.done)/\(ticks.of)").monospacedDigit().foregroundStyle(ticks.done == ticks.of ? Look.ok : Look.ink2) }
                        }
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 9).padding(.vertical, 5)
                        .background(Look.window.opacity(0.92), in: .capsule)
                        .frame(minHeight: 44).contentShape(.rect)
                    }
                    .accessibilityLabel(one.ticks.map { "\(one.title), \($0.done) of \($0.of) done" } ?? one.title).accessibilityHint("Opens this page")
                    .position(x: min(max(at.x, half), max(half, size.width - half)), y: at.y - 56)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .fixedPlace()
    }

    /// Names above the bots that stand together. A tap says whom the next message is for.
    private func tags(_ all: [LakeBot]) -> some View {
        LakePaced(world: animatedLake, still: still) {
            let spots = shownVisit.usesReality ? tagSpots(all) : [:]
            ZStack {
                ForEach(all.filter { $0.id != said?.by }) { bot in
                    let member = team?.members.first { $0.character == bot.id }, name = member?.name ?? model.name(of: bot.id)
                    if let at = shownVisit.usesReality ? spots[bot.id] : world?.spot(bot.id, up: 1.72) {
                        Button { tapped(bot.id) } label: {
                            Text(name).font(.footnote.weight(.semibold)).lineLimit(1).frame(maxWidth: 110).fixedSize(horizontal: true, vertical: false)
                                .padding(.horizontal, 10).padding(.vertical, 6)
                                .foregroundStyle(called == name ? Look.onAccent : Look.ink).background(called == name ? Look.accent : Look.window, in: .capsule)
                                .frame(minHeight: 44).contentShape(.rect)
                        }
                        .accessibilityHint(team == nil ? "Sends \(name) home" : "Your next message is for \(name)")
                        .position(x: min(max(at.x, 56), max(56, size.width - 56)), y: shownVisit.usesReality ? at.y : at.y - 14)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .fixedPlace()
        .ignoresSafeArea()
        .ignoresSafeArea(.keyboard)
    }

    @ViewBuilder
    private func mark(_ bot: Worker) -> some View {
        if !model.needs(of: bot.id).isEmpty { waits(bot.name, bot.id) } else { mark(bot.name, bot.id, bot.isBusy ? bot.detail ?? "Working" : nil) }
    }

    private func mark(_ name: String, _ id: String, _ work: String?) -> some View {
        Button { tapped(id) } label: {
            HStack(spacing: 4) {
                if let arrow = arrow(to: id) { Image(systemName: arrow).imageScale(.small).foregroundStyle(Look.ink2) }
                // Out of sight, the name says more than the work.
                Text(arrow(to: id) == nil ? work.map { words(name, $0) } ?? name : name)
            }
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
            HStack(spacing: 4) {
                if let arrow = arrow(to: id) { Image(systemName: arrow).imageScale(.small) }
                Label(name, systemImage: "exclamationmark")
            }
                .font(.subheadline.weight(.bold))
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
                let at = shownVisit.usesReality ? visitMarks.heads[said.by].map { CGPoint(x: $0.crown.x, y: $0.crown.y - 8) } ?? CGPoint(x: size.width / 2, y: size.height * 0.35)
                    : world?.spot(said.by, up: said.by == "heron" ? 2.05 : 1.75) ?? .zero
                Above(at: CGPoint(x: min(max(at.x, 140), max(140, size.width - 140)), y: at.y), below: max(114, hudEnd + 6)) {
                    Button {
                        if said.text == Self.ready, let made = model.pages.arrived { return openPages(made.id) }
                        if let team, model.teamSaid?.session == team.id, model.teamSaid?.text == said.text { return read(team.id) }
                        guard let reply = model.reply, reply.text == said.text else {
                            self.said = nil
                            PhoneSpeech.stop()
                            return
                        }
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


    private var panelFraction: CGFloat {
        if case .outfits = panel { return typing ? 0.48 : 0.78 }
        if typing { return 0.3 }
        // A question's buttons stay on the screen, or near its edge.
        if typeSize.isLarge, case .ask = panel { return 0.74 }
        if typeSize.isAccessibilitySize { return 0.7 }
        if typeSize.isLarge { return 0.62 }
        return panel == .travel || panel == .dressUp || panel == .feed ? 0.52 : 0.5
    }

    // MARK: The bottom
    private var foot: some View {
        VStack(spacing: 0) {
            if let panel {
                PanelView(model: model, panel: panel, most: size.height * panelFraction, called: called, picked: picked, visit: shownVisit, wardrobe: shownWardrobe, savingOutfit: savingOutfit != nil, act: act).id(panel == .gather || team != nil ? "team" : focus ?? "none")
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
            if !isMaking { unsent }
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
        @Bindable var current = drafts
        let to = focus ?? "heron", team = self.team
        let target = team.map { PhoneDrafts.Target.team($0.id) } ?? .agent(to)
        let empty = current[target].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return HStack(alignment: .bottom, spacing: 10) {
            TextField(team == nil ? "Give \(model.name(of: to)) a job" : called.map { "Ask \($0)" } ?? "Write to all of them", text: $current[target], axis: .vertical)
                .lineLimit(1...5).focused($typing)
                .padding(.leading, 17).padding(.trailing, empty && team == nil ? 46 : 17).padding(.vertical, 12)
                .background(Look.window, in: .rect(cornerRadius: 24))
                .overlay { RoundedRectangle(cornerRadius: 24).stroke(Look.hairline) }
                // Inside the field, and gone while something is typed, so the words keep all the room. A picture goes to one agent.
                .overlay(alignment: .trailing) {
                    if empty, team == nil {
                        Button { page = .point } label: { Image(systemName: "camera").foregroundStyle(Look.ink2).frame(width: 48, height: 48).fixedPlace().contentShape(.rect) }
                            .accessibilityLabel("Point at something and ask")
                    }
                }
            Button {
                guard current === drafts else { return }
                let job = current[target]
                current[target] = ""
                if let team {
                    let name = called
                    called = nil
                    write(job, in: team, to: name)
                } else { give(job, to: to) }
            } label: {
                Image(systemName: "arrow.up").font(.body.weight(.bold)).frame(width: 48, height: 48).fixedPlace()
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
                quest("Practice", "Interview, pitch or hard talk") { page = .practice }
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
                if let changes = model.today.calendarChanges, !changes.isEmpty {
                    quest("Since your morning brief", changes.count == 1 ? "1 calendar change" : "\(changes.count) calendar changes") {
                        showingCalendarChanges = true
                    }
                }
                if !model.today.events.isEmpty {
                    quest("Plan my day", model.today.events.count == 1 ? model.today.events[0].title : "\(model.today.events.count) meetings") { give("Help me plan my day around the meetings I have today.", to: "heron") }
                }
                if let progress = model.today.mailProgress, !progress.isEmpty {
                    quest("Mail summary pending", "Check progress") { showingMailProgress = true }
                } else if model.today.newMail > 0 {
                    quest("Look at my mail", MorningBriefing.mailPreviewCount(model.today.newMail)) {
                        give("Tell me what matters in the available mail previews since yesterday.", to: "heron")
                    }
                }
                if model.pages.isLoaded, model.pages.all.isEmpty { quest("Make a little page", "A list or plan to keep") { openPages(nil) } }
                quest("Add someone", "Make a new bot") { panel = .newBot }
                quest("Import past AI sessions", "Continue work from other tools") { page = .sessions }
                if model.teams != nil, !bots.isEmpty { quest("Bring bots together", "Two to four on one job") { panel = .gather } }
                if bots.count > mostHere { quest("Everyone", "\(bots.count + 1) agents") { panel = .everyone } }
            }
            .padding(.horizontal, 14).padding(.bottom, 8)
        }
        .scrollClipDisabled()
        // The row goes on past the screen. Its ends fade, so a card there reads as "more this way" and not as cut off.
        .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.03),
                                     .init(color: .black, location: 0.88), .init(color: .clear, location: 1)],
                             startPoint: .leading, endPoint: .trailing).padding(.vertical, -24))
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .sheet(isPresented: $showingMailProgress) {
            NavigationStack {
                List(Array((model.today.mailProgress ?? []).enumerated()), id: \.offset) { _, text in
                    Text(verbatim: text)
                }
                .navigationTitle("Mail progress")
                .toolbar { Button("Done") { showingMailProgress = false } }
            }
        }
        .sheet(isPresented: $showingCalendarChanges) {
            NavigationStack {
                List(Array((model.today.calendarChanges ?? []).enumerated()), id: \.offset) { _, text in
                    Text(verbatim: text)
                }
                .navigationTitle("Since your brief")
                .toolbar { Button("Done") { showingCalendarChanges = false } }
            }
        }
        .alert("Start this task?", isPresented: Binding { foreign != nil } set: { if !$0 { foreign = nil } }, presenting: foreign) { task in
            Button("Start") { give(task.ask, to: "heron", outside: true) }
            Button("Cancel", role: .cancel) {}
        } message: { task in
            Text("“\(task.title)”\n\nThese may not be your words. \(model.mainName) treats them as coming from outside and asks before it changes or sends anything.")
        }
    }

    /// How many agents beside the main one the place has room for. The others are in the list of everyone.
    private var mostHere: Int {
        switch shownVisit.kind {
        case .lake: LakeWorld.most
        case .office: OfficeStage.most - 1
        case .outdoor: VisitCrowd.most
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
            // Together, so the camera goes straight to whoever is called.
            Task {
                panel = nil
                await call.start(id)
            }
        case .read(let session): read(session)
        case .keep(let done): keep(done)
        case .readCatch(let done):
            world?.letGo()
            model.shown(done)
            panel = done.hat == nil ? nil : .hat(done)
            if let session = done.job.sessionId { read(session) }
        case .wear(let done, let draft):
            guard panel == .hat(done), draft.selection == model.visitSelection,
                  draft.choice.hat == done.hat?.id, savingOutfit == nil else { return }
            let save = UUID()
            savingOutfit = save
            Task {
                guard savingOutfit == save else { return }
                let kept = await model.wearHat(draft, agent: done.job.agent)
                guard savingOutfit == save else { return }
                savingOutfit = nil
                guard kept, panel == .hat(done), draft.selection == model.visitSelection else { return }
                Buzz.joy()
                panel = .bot(done.job.agent)
            }
        case .tryOn(let look, let id):
            if panel == .outfits(id) { fitting = Dressed(id: id, look: look) }
        case .lookSaved(let id):
            if panel == .outfits(id) {
                Buzz.joy()
                panel = .bot(id)
            }
        case .tryPlace(let new):
            guard panel == .place else { return }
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
            travel.show(VisitDraft(selection: model.visitSelection, original: model.visitRecord.visit, choice: next))
        case .keepVisit(let next):
            guard panel == .travel, next == shownVisit else { return }
            travel.stay(VisitDraft(selection: model.visitSelection, original: model.visitRecord.visit, choice: next))
            panel = nil
            Task {
                if await model.travel(to: next) { Buzz.joy() }
                travel.answered()
            }
        case .tryWardrobe(let next):
            triedWardrobe = VisitDraft(selection: model.visitSelection, original: model.visitWardrobe, choice: next)
        case .keepWardrobe(let next):
            keepOutfit(next)
        case .feed(let treat):
            guard panel == .feed else { return }
            let meal = UUID()
            if shownVisit.kind == .office { eating = meal }
            panel = nil
            Task { [selection = model.visitSelection] in
                guard selection == model.visitSelection else { return }
                if await model.feedHeron(treat) { Buzz.joy() }
            }
            Task {
                // As long as the treat takes. Then the camera is back with everyone.
                try? await Task.sleep(for: .seconds(7))
                if eating == meal { (eating, snack) = (nil, nil) }
            }
        case .callOn(let name): called = name
        case .gather(let who): picked = who
        case .hired(let id):
            guard panel == .newBot else { return }
            Buzz.joy()
            visit(id)
        }
    }

    private func runOfficeProp(_ action: OfficePropAction) {
        guard !typing else { typing = false; return }
        guard !inCall, !call.isConnecting, !model.usesVoices else { return }
        if action == .morningBriefing, call.isOn {
            return say("End the call first to hear your briefing.", by: "heron")
        }
        officeTask?.cancel()
        officeTask = Task { [selection = model.visitSelection] in
            guard !Task.isCancelled, selection == model.visitSelection, page == nil else { return }
            let destination = await PhoneOffice.run(action, model: model, focus: .shared)
            guard !Task.isCancelled, selection == model.visitSelection, page == nil, !call.isConnecting, !model.usesVoices else { return }
            switch destination {
            case .conversation: page = .conversation
            case .ask(let id): openAsk(id)
            case .jobs: page = .jobs
            case .briefing(let words):
                guard !call.isOn else { return }
                say(words, by: "heron", for: 8)
                PhoneSpeech.say(words)
            case .nothing: break
            case .note(let words):
                say(words, by: "heron")
                UIAccessibility.post(notification: .announcement, argument: words)
            }
        }
    }

    private func stopOffice() {
        officeTask?.cancel()
        PhoneSpeech.stop()
    }
}

private struct OfficeTimerButton: View {
    let focus: PhoneFocus
    let run: (OfficePropAction) -> Void
    let reset: () -> Void

    var body: some View {
        Button { run(.focusTimer) } label: {
            Image(systemName: focus.session.phase == .paused ? "play.fill" : "timer").hudIcon()
        }
        .accessibilityLabel(focus.toggleLabel)
        .accessibilityValue(focus.session.clock)
        .accessibilityHint("Touch and hold for timer options.")
        .contextMenu { options }
        .accessibilityActions { options }
    }

    @ViewBuilder private var options: some View {
        let phase = focus.session.phase
        if phase == .idle || phase == .focusing {
            Button("Take a break") { run(.takeBreak) }
        }
        if phase != .idle {
            Button("Reset focus", action: reset)
        }
    }
}

private final class MarkMemory {
    var last: [String: CGSize] = [:]
    /// Where each pill is drawn now, on its way to `last`.
    var shown: [String: CGSize] = [:]
    /// Where the names over the office can be touched.
    var pills: [String: CGRect] = [:]
}

private extension View {
    func hudIcon() -> some View {
        font(.subheadline.weight(.semibold)).frame(width: 36, height: 36).fixedPlace()
            .foregroundStyle(Look.ink).background(Look.window.opacity(0.92), in: .capsule)
    }

    func hudChip() -> some View {
        font(.subheadline.weight(.semibold)).lineLimit(1).padding(.horizontal, 8).frame(height: 36)
            .foregroundStyle(Look.ink).background(Look.window.opacity(0.92), in: .capsule)
    }
}

/// The clock and the battery are dark by day and light at night, whatever wall is behind them. A soft haze of the bar's own colour keeps them readable.
private struct StatusBarShade: View {
    var body: some View {
        LinearGradient(stops: [.init(color: Look.window.opacity(0.62), location: 0), .init(color: Look.window.opacity(0.62), location: 0.55),
                               .init(color: Look.window.opacity(0), location: 1)], startPoint: .top, endPoint: .bottom)
            .ignoresSafeArea(edges: .top)
            .frame(height: 24)
            .allowsHitTesting(false).accessibilityHidden(true)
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
