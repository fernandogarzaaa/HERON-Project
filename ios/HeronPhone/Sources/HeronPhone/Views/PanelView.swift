#if os(iOS)
import HeronAvatar
import HeronPlaces
import SwiftUI

/// What comes up from the bottom of the lake: a bot, its question, its outfits, a finished job, or the book of them.
struct PanelView: View {
    enum Act {
        case close, show(LakeHome.Panel), open(LakeHome.Page), call(String), read(String), keep(PhoneModel.Catch), readCatch(PhoneModel.Catch)
        case wear(PhoneModel.Catch, VisitDraft<AgentLook>)
        case tryOn(AgentLook, String), lookSaved(String), tryPlace(HeronPlace), keepPlace(HeronPlace), hired(String)
        case tryVisit(VisitPlace), keepVisit(VisitPlace), tryWardrobe(StageWardrobe), keepWardrobe(StageWardrobe), feed(VisitTreat)
        /// Whom the next message in a team's chat is for, and who is picked for a new one.
        case callOn(String?), gather([String])
    }

    let model: PhoneModel
    let panel: LakeHome.Panel
    /// Never so tall that nobody can be seen on the lake.
    let most: CGFloat
    /// In a team's chat, the name of the bot that is called.
    var called: String?
    /// Who is picked for a new team.
    var picked: [String] = []
    var visit = VisitPlace.lake
    var wardrobe = StageWardrobe()
    var savingOutfit = false
    let act: (Act) -> Void
    @Environment(\.dynamicTypeSize) private var typeSize
    /// The book drawn beside a finished job's name, 40 points at the standard text size.
    @ScaledMetric(relativeTo: .largeTitle) private var bookSize: CGFloat = 40
    @ScaledMetric(relativeTo: .largeTitle) private var bookWidth: CGFloat = 72
    @ScaledMetric(relativeTo: .largeTitle) private var bookHeight: CGFloat = 88

    private var selectedQuestionID: String? {
        if case .ask(_, let selected) = panel { selected?.id } else { nil }
    }

    var body: some View {
        AsTallAsNeeded(most: most) {
            if panel == .travel {
                TravelPanel(visit: model.visitRecord.visit, chosen: visit, weather: model.today.lakeWhy, retry: model.visitRetry.travel,
                            localOnly: model.visitsLocalOnly, show: { act(.tryVisit($0)) }, keep: { act(.keepVisit($0)) }, most: most)
            } else if panel == .dressUp {
                DressUpPanel(wardrobe: model.visitWardrobe, worn: wardrobe, retry: model.visitRetry.wardrobe(over: model.visitWardrobe),
                             localOnly: model.visitsLocalOnly, onVisitStage: visit.usesReality, most: most, saving: savingOutfit,
                             tryOn: { act(.tryWardrobe($0)) }, keep: { act(.keepWardrobe($0)) })
                    .disabled(savingOutfit)
            } else if panel == .feed {
                FeedPanel(care: model.visitRecord.care, name: model.mainName,
                          localOnly: model.visitsLocalOnly || model.visitRetry.careIsLocal, most: most, feed: { act(.feed($0)) })
            } else if editingLook {
                VStack(spacing: 0) {
                    HStack {
                        Text("Look").font(.headline).accessibilityAddTraits(.isHeader)
                        Spacer()
                        closeButton
                    }
                    .padding(.leading, 16).padding(.trailing, 13).padding(.vertical, 5)
                    Divider()
                    scrollingContent.keepLookDescriptionVisible()
                }
            } else {
                scrollingContent
            }
        }
        .frame(maxWidth: .infinity)
        .clipShape(.rect(topLeadingRadius: 28, topTrailingRadius: 28))
        .background(Look.window, in: .rect(topLeadingRadius: 28, topTrailingRadius: 28))
        .overlay(alignment: .topTrailing) {
            if !editingLook { closeButton.padding(13) }
        }
    }

    private var editingLook: Bool {
        if case .outfits = panel { return true }
        return false
    }

    private var closeButton: some View {
        Button { act(.close) } label: {
            Image(systemName: "xmark").fontWeight(.semibold).frame(width: 44, height: 44).fixedPlace().background(Look.raised, in: .circle)
        }
        .accessibilityLabel("Back to the lake")
    }

    private var scrollingContent: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) { content }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(EdgeInsets(top: 20, leading: 16, bottom: 8, trailing: 16))
        }
        .scrollBounceBehavior(.basedOnSize)
        .id(selectedQuestionID)
    }

    @ViewBuilder
    private var content: some View {
        switch panel {
        case .bot(let id): bot(id)
        case .ask(let id, let selected): ask(id, first: selected)
        case .voice(let id): VoicePicker(model: model, agent: id)
        case .outfits(let id): LookEditor(model: model, agent: id, tryOn: { act(.tryOn($0, id)) }, didSave: { act(.lookSaved(id)) })
        case .caught(let done): caught(done)
        case .hat(let done): hat(done)
        case .book: book
        case .everyone: everyone
        case .place: PlacePanel(model: model, show: { act(.tryPlace($0)) }, keep: { act(.keepPlace($0)) })
        case .newBot: NewBot(model: model) { act(.hired($0)) }
        case .mind(let id): ModelPanel(model: model, agent: id) { act(.show(.bot(id))) }
        case .team(let id):
            if let team = model.team(id) { TeamPanel(model: model, team: team, called: called, call: { act(.callOn($0)) }, read: { act(.read(id)) }) } else {
                PanelHead("Working together", "This chat is no longer on your computer.")
            }
        case .gather: GatherPanel(model: model, picked: picked, pick: { act(.gather($0)) }, show: { act(.show(.team($0))) })
        case .travel: EmptyView()
        case .dressUp: EmptyView()
        case .feed: EmptyView()
        }
    }

    private func head(_ title: String, _ more: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(Look.panelTitle).accessibilityAddTraits(.isHeader)
            Text(more).foregroundStyle(Look.ink2)
        }
        .padding(.trailing, 48)
    }

    // MARK: A bot

    @ViewBuilder
    private func bot(_ id: String) -> some View {
        let worker = model.workers.first { $0.id == id }, job = worker?.isBusy == true ? worker?.sessionId : nil
        let steps = job.flatMap { model.steps[$0] } ?? []
        head(model.name(of: id), model.status != .awake ? "Your computer doesn't answer now." : worker?.isBusy == true ? model.title(of: job) ?? worker?.detail ?? "Working" : id == "heron" ? "Resting on one leg, mostly." : "Free for a new job")
        RuleOfferCard(model: model)
        if model.status == .awake, worker?.isBusy == true {
            if steps.isEmpty { StepRow(text: worker?.detail ?? "Working", state: .doing, last: true) } else {
                let last = Array(steps.suffix(5))
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(last.enumerated()), id: \.offset) { i, step in StepRow(text: step.text, state: step.state, last: i == last.count - 1) }
                }
            }
        }
        meter(id)
        ModelLine(model: model, agent: id) { act(.show(.mind(id))) }
        SideBySide {
            Button { act(.call(id)) } label: { Label("Call", systemImage: "phone") }.buttonStyle(WideButton()).disabled(model.status != .awake)
            Button { act(.show(.outfits(id))) } label: { Label("Change look", systemImage: "tshirt") }.buttonStyle(WideButton(quiet: true)).disabled(model.status != .awake)
        }
        Button { act(.show(.voice(id))) } label: { Label(model.voice(of: id).map { "Voice: \($0.title)" } ?? "Voice", systemImage: "waveform") }.buttonStyle(WideButton(quiet: true)).disabled(model.status != .awake)
        if let job { Button("Read along") { act(.read(job)) }.fontWeight(.semibold).frame(maxWidth: .infinity, minHeight: 44) }
    }

    @ViewBuilder
    private func meter(_ id: String) -> some View {
        let done = model.finished.byAgent[id] ?? 0
        Text("\(jobs(done)) finished.").font(.subheadline).foregroundStyle(Look.ink2)
    }

    private func jobs(_ n: Int) -> String { n == 1 ? "1 job" : "\(n) jobs" }

    // MARK: A question

    @ViewBuilder
    private func ask(_ id: String, first selected: Need?) -> some View {
        let questions = model.questions(of: id, first: selected)
        if let questions {
            head("\(model.name(of: id)) needs your answer", questions.first.flatMap { model.title(of: $0.sessionId) } ?? "The work waits until you answer.")
        } else {
            head("That question changed or was answered", "These are the current questions from \(model.name(of: id)).")
        }
        ForEach(questions ?? model.needs(of: id)) { NeedCard(model: model, need: $0) }
        RuleOfferCard(model: model)
    }

    // MARK: A finished job

    @ViewBuilder
    private func caught(_ done: PhoneModel.Catch) -> some View {
        head(done.job.agent == "heron" ? "Caught it!" : "\(model.name(of: done.job.agent)) is done!", "This job is finished.")
        HStack(spacing: 16) {
            Image(systemName: "book.pages").font(.system(size: bookSize)).foregroundStyle(Look.ok)
                .frame(width: bookWidth, height: bookHeight).background(Look.paper, in: .rect(cornerRadius: 6)).shadow(color: .black.opacity(0.18), radius: 5, y: 3).rotationEffect(.degrees(-4))
            Text(PageWish.short(done.job.title)).font(.headline)
        }
        .padding(.vertical, 6)
        SideBySide {
            if done.job.sessionId != nil { Button("Read it") { act(.readCatch(done)) }.buttonStyle(WideButton(quiet: true)) }
            Button("Keep it") { act(.keep(done)) }.buttonStyle(WideButton())
        }
    }

    @ViewBuilder
    private func hat(_ done: PhoneModel.Catch) -> some View {
        if let hat = done.hat {
            let id = done.job.agent, original = model.look(of: id)
            let draft = VisitDraft(selection: model.visitSelection, original: original, choice: original.with(hat: hat.id))
            head("\(jobs(model.finished.byAgent[id] ?? hat.jobs)) finished!", "\(model.name(of: id)) would like a new hat.")
            HStack(spacing: 16) {
                AvatarStill(look: draft.choice, framing: .portrait, pixels: 300).frame(width: 96, height: 96).background(Look.raised, in: .rect(cornerRadius: 24)).accessibilityHidden(true)
                Text(hat.name).font(.headline)
            }
            SideBySide {
                Button("Not today") { act(.close) }.buttonStyle(WideButton(quiet: true))
                Button(savingOutfit ? "Saving…" : "Put it on") { act(.wear(done, draft)) }
                    .buttonStyle(WideButton())
            }
            .disabled(savingOutfit)
        }
    }

    // MARK: The book

    @ViewBuilder
    private var book: some View {
        head("Catch book", model.finished.latest.isEmpty ? "Every page will be a job that really finished." : "Every page is a job that really finished.")
        placeRow("Practice", "Rehearse or read your feedback", "bubble.left.and.bubble.right") { act(.open(.practice)) }
        if let jobs = model.jobs { placeRow("Your jobs", jobs.next.isEmpty ? "What goes on, and what comes next" : jobs.next.count == 1 ? "1 is planned" : "\(jobs.next.count) are planned", "clock") { act(.open(.jobs)) } }
        placeRow("Your pages", model.pages.all.isEmpty ? "Lists and plans \(model.mainName) makes for you" : model.pages.all.prefix(2).map(\.title).joined(separator: ", "), "checklist") { act(.open(.pages)) }
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: typeSize.isAccessibilitySize ? 1 : typeSize.isLarge ? 2 : 3), spacing: 16) {
            ForEach(Array(model.finished.latest.enumerated()), id: \.element) { i, job in
                Button { if let session = job.sessionId { act(.read(session)) } } label: {
                    VStack(alignment: .leading) {
                        Text(PageWish.short(job.title)).font(.caption.weight(.semibold)).multilineTextAlignment(.leading).lineLimit(5)
                        Spacer(minLength: 6)
                        Face(look: model.look(of: job.agent), size: 28).frame(maxWidth: .infinity, alignment: .trailing)
                    }
                    .padding(EdgeInsets(top: 16, leading: 9, bottom: 6, trailing: 6))
                    .frame(maxWidth: .infinity, minHeight: 116, alignment: .topLeading)
                    .foregroundStyle(Color(hex: 0x221C19)).background(Look.paper, in: .rect(cornerRadius: 4))
                    .overlay(alignment: .top) { Circle().fill(Look.pin).frame(width: 12, height: 12).offset(y: -5) }
                    .shadow(color: .black.opacity(0.18), radius: 4, y: 3)
                    .rotationEffect(.degrees([-2, 1.5, -1, 2, -1.5, 1][i % 6]))
                }
                .buttonStyle(.plain).disabled(job.sessionId == nil)
                .accessibilityLabel("\(PageWish.short(job.title)), by \(model.name(of: job.agent))")
            }
        }
        .padding(.vertical, 8)
    }

    /// The way to a place with a page of its own.
    private func placeRow(_ title: String, _ detail: String, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: symbol).font(.title3).foregroundStyle(Look.accent).frame(width: 44, height: 44).fixedPlace().background(Look.raised, in: .rect(cornerRadius: 12))
                VStack(alignment: .leading) {
                    Text(title).fontWeight(.semibold)
                    Text(detail).font(.subheadline).foregroundStyle(Look.ink2).lines(1)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Look.ink2)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain).accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var everyone: some View {
        head("Everyone", "Five at a time stand around \(model.mainName), whoever works first.")
        Button { act(.show(.newBot)) } label: { Label("Add someone", systemImage: "person.badge.plus") }.buttonStyle(WideButton(quiet: true)).disabled(model.status != .awake)
        if model.teams != nil, model.friends.count > 1 { Button { act(.show(.gather)) } label: { Label("Bring bots together", systemImage: "person.3") }.buttonStyle(WideButton(quiet: true)).disabled(model.status != .awake) }
        ForEach(model.workers.filter(\.saved)) { worker in
            Button { act(.show(model.needs(of: worker.id).isEmpty ? .bot(worker.id) : .ask(worker.id))) } label: {
                HStack(spacing: 12) {
                    Face(look: model.look(of: worker.id), size: 44)
                    VStack(alignment: .leading) {
                        Text(worker.name).fontWeight(.semibold)
                        Text(!model.needs(of: worker.id).isEmpty ? "Needs your answer" : worker.isBusy ? worker.detail ?? "Working" : "Free for a new job").font(.subheadline).foregroundStyle(Look.ink2).lines(1)
                    }
                    Spacer(minLength: 0)
                }
                .frame(minHeight: 48).contentShape(.rect)
            }
            .buttonStyle(.plain)
        }
    }
}

/// Two buttons next to each other and equally tall, or below each other when the text is too large for that.
struct SideBySide<Content: View>: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @ViewBuilder let content: Content

    var body: some View {
        let layout = typeSize.isLarge ? AnyLayout(VStackLayout(spacing: 10)) : AnyLayout(HStackLayout(alignment: .top, spacing: 10))
        layout { content }
            .environment(\.fillsHeight, !typeSize.isLarge)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// As tall as what is in it, up to a limit. The height is right from the first frame, so a panel comes up in one movement.
private struct AsTallAsNeeded: Layout {
    let most: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let whole = subviews.first?.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil)) ?? .zero
        return CGSize(width: proposal.width ?? whole.width, height: max(0, min(whole.height, most, proposal.height ?? .infinity)))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}

/// One thing done, with a line to the next.
private struct StepRow: View {
    let text: String
    let state: PhoneModel.Step.State
    let last: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(spacing: 0) {
                Image(systemName: symbol).foregroundStyle(color).font(.body.weight(.semibold)).frame(width: 20, height: 22).fixedPlace()
                if !last { Rectangle().fill(Look.hairline).frame(width: 2).frame(maxHeight: .infinity) }
            }
            Text(text).fontWeight(state == .doing ? .semibold : .regular).foregroundStyle(state == .doing ? Look.ink : Look.ink2).lines(2).padding(.bottom, last ? 0 : 12)
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(state == .done ? "Done: \(text)" : state == .failed ? "Did not work: \(text)" : "Now: \(text)")
    }

    private var symbol: String {
        switch state {
        case .doing: "circle.dotted"
        case .done: "checkmark.circle.fill"
        case .failed: "xmark.circle"
        }
    }

    private var color: Color {
        switch state {
        case .doing: Look.accent
        case .done: Look.ok
        case .failed: Look.danger
        }
    }
}

extension AgentLook {
    func with(hat: String) -> AgentLook {
        var look = self
        look.hat = hat
        return look
    }
}

/// Feathers that drift down over the whole screen when a job has finished.
struct Feathers: View {
    struct Fall: Equatable {
        struct One: Equatable { var x: Double, y: Double, size: Double, turn: Double, sway: Double, speed: Double, color: UInt32 }
        let id = UUID()
        let from = Date.now
        let all: [One]

        init(colors: [UInt32]) {
            all = (0..<34).map {
                One(x: .random(in: 0...1), y: .random(in: -230 ... -20), size: .random(in: 9...22), turn: .random(in: 0...6), sway: .random(in: 1...2.4), speed: .random(in: 105...190), color: colors[$0 % colors.count])
            }
        }
    }

    let fall: Fall

    var body: some View {
        TimelineView(.animation) { context in
            let t = context.date.timeIntervalSince(fall.from)
            Canvas { ctx, size in
                for one in fall.all {
                    let y = one.y + one.speed * 0.85 * t + sin(t * one.sway * 2 + one.turn) * 9
                    guard y < size.height + 30 else { continue }
                    var g = ctx
                    g.translateBy(x: one.x * size.width + sin(t * one.sway + one.turn) * 28, y: y)
                    g.rotate(by: .radians(cos(t * one.sway + one.turn) * 0.9 + 1.2))
                    g.opacity = max(0, min(1, (size.height - y) / 120))
                    let s = one.size
                    var vane = Path()
                    vane.move(to: CGPoint(x: -s, y: 0))
                    vane.addQuadCurve(to: CGPoint(x: s, y: 0), control: CGPoint(x: 0, y: -s * 0.62))
                    vane.addQuadCurve(to: CGPoint(x: -s, y: 0), control: CGPoint(x: 0, y: s * 0.5))
                    g.fill(vane, with: .color(Color(hex: one.color)))
                    var quill = Path()
                    quill.move(to: CGPoint(x: -s * 1.35, y: 0))
                    quill.addLine(to: CGPoint(x: s * 0.8, y: 0))
                    g.stroke(quill, with: .color(Color(hex: 0x17293A).opacity(0.35)), lineWidth: 1)
                }
            }
        }
    }
}

/// A kept page flies into the book.
struct PageFlight: View {
    let from: CGPoint
    let to: CGPoint
    @State private var there = false

    var body: some View {
        RoundedRectangle(cornerRadius: 5).fill(Look.paper).frame(width: 46, height: 60).shadow(color: .black.opacity(0.3), radius: 6, y: 4)
            .modifier(Arc(part: there ? 1 : 0, from: from, to: to))
            .onAppear { withAnimation(.easeInOut(duration: 0.8)) { there = true } }
            .accessibilityHidden(true)
    }

    private struct Arc: ViewModifier, Animatable {
        var part: Double
        let from: CGPoint, to: CGPoint
        var animatableData: Double { get { part } set { part = newValue } }

        func body(content: Content) -> some View {
            let top = CGPoint(x: (from.x + to.x) / 2 - 30, y: from.y - 190), a = (1 - part) * (1 - part), b = 2 * part * (1 - part), c = part * part
            content.scaleEffect(1 - 0.6 * part).rotationEffect(.degrees(8 - 32 * part))
                .position(x: a * from.x + b * top.x + c * to.x, y: a * from.y + b * top.y + c * to.y)
        }
    }
}
#endif
