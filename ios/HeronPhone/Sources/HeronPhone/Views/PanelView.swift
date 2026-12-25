#if os(iOS)
import HeronAvatar
import SwiftUI

/// What comes up from the bottom of the lake: a bot, its question, its outfits, a finished job, or the book of them.
struct PanelView: View {
    enum Act {
        case close, show(LakeHome.Panel), open(LakeHome.Page), call(String), read(String), keep(PhoneModel.Catch), readCatch(PhoneModel.Catch), wear(AgentLook, String)
    }

    let model: PhoneModel
    let panel: LakeHome.Panel
    /// Never so tall that nobody can be seen on the lake.
    let most: CGFloat
    let act: (Act) -> Void

    var body: some View {
        AsTallAsNeeded(most: most) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) { content }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(EdgeInsets(top: 20, leading: 20, bottom: 8, trailing: 20))
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .clipShape(.rect(topLeadingRadius: 28, topTrailingRadius: 28))
        .background(Look.window, in: .rect(topLeadingRadius: 28, topTrailingRadius: 28))
        .overlay(alignment: .topTrailing) {
            Button { act(.close) } label: { Image(systemName: "xmark").fontWeight(.semibold).frame(width: 44, height: 44).background(Look.raised, in: .circle) }
                .accessibilityLabel("Back to the lake").padding(13)
        }
    }

    @ViewBuilder
    private var content: some View {
        switch panel {
        case .bot(let id): bot(id)
        case .ask(let id): ask(id)
        case .outfits(let id): Outfits(model: model, agent: id) { act(.wear($0, id)) }
        case .caught(let done): caught(done)
        case .hat(let done): hat(done)
        case .book: book
        case .everyone: everyone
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
        if model.status == .awake, worker?.isBusy == true {
            if steps.isEmpty { StepRow(text: worker?.detail ?? "Working", state: .doing, last: true) } else {
                let last = Array(steps.suffix(5))
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(last.enumerated()), id: \.offset) { i, step in StepRow(text: step.text, state: step.state, last: i == last.count - 1) }
                }
            }
        }
        meter(id)
        SideBySide {
            Button { act(.call(id)) } label: { Label("Call", systemImage: "phone") }.buttonStyle(WideButton()).disabled(model.status != .awake)
            Button { act(.show(.outfits(id))) } label: { Label("Outfits", systemImage: "tshirt") }.buttonStyle(WideButton(quiet: true)).disabled(model.status != .awake)
        }
        if let job { Button("Read along") { act(.read(job)) }.fontWeight(.semibold).frame(maxWidth: .infinity, minHeight: 44) }
    }

    @ViewBuilder
    private func meter(_ id: String) -> some View {
        let done = model.finished.byAgent[id] ?? 0
        if let next = Hats.next(id, after: done) {
            VStack(alignment: .leading, spacing: 6) {
                ProgressView(value: Double(done), total: Double(next.jobs)).tint(Look.ok).accessibilityHidden(true)
                Text("\(jobs(done)) finished. \(next.name) at \(next.jobs).").font(.subheadline).foregroundStyle(Look.ink2)
            }
        } else { Text("\(jobs(done)) finished.").font(.subheadline).foregroundStyle(Look.ink2) }
    }

    private func jobs(_ n: Int) -> String { n == 1 ? "1 job" : "\(n) jobs" }

    // MARK: A question

    @ViewBuilder
    private func ask(_ id: String) -> some View {
        let needs = model.needs(of: id)
        head("\(model.name(of: id)) needs your answer", needs.first.flatMap { model.title(of: $0.sessionId) } ?? "The work waits until you answer.")
        ForEach(needs) { NeedCard(model: model, need: $0) }
    }

    // MARK: A finished job

    @ViewBuilder
    private func caught(_ done: PhoneModel.Catch) -> some View {
        head(done.job.agent == "heron" ? "Caught it!" : "\(model.name(of: done.job.agent)) is done!", "This job is finished.")
        HStack(spacing: 16) {
            Image(systemName: "book.pages").font(.system(size: 40)).foregroundStyle(Look.ok)
                .frame(width: 72, height: 88).background(Look.paper, in: .rect(cornerRadius: 6)).shadow(color: .black.opacity(0.18), radius: 5, y: 3).rotationEffect(.degrees(-4))
            Text(done.job.title).font(.headline)
        }
        .padding(.vertical, 6)
        HStack(spacing: 10) {
            if done.job.sessionId != nil { Button("Read it") { act(.readCatch(done)) }.buttonStyle(WideButton(quiet: true)) }
            Button("Keep it") { act(.keep(done)) }.buttonStyle(WideButton())
        }
    }

    @ViewBuilder
    private func hat(_ done: PhoneModel.Catch) -> some View {
        if let hat = done.hat {
            let id = done.job.agent, look = model.look(of: id).with(hat: hat.id)
            head("\(model.name(of: id)) earned a hat!", "\(jobs(model.finished.byAgent[id] ?? hat.jobs)) finished.")
            HStack(spacing: 16) {
                AvatarStill(look: look, framing: .portrait, pixels: 300).frame(width: 96, height: 96).background(Look.raised, in: .rect(cornerRadius: 24)).accessibilityHidden(true)
                Text(hat.name).font(.headline)
            }
            HStack(spacing: 10) {
                Button("Not today") { act(.close) }.buttonStyle(WideButton(quiet: true))
                Button("Put it on") {
                    act(.wear(look, id))
                    act(.show(.bot(id)))
                }
                .buttonStyle(WideButton())
            }
        }
    }

    // MARK: The book

    @ViewBuilder
    private var book: some View {
        head("Catch book", model.finished.latest.isEmpty ? "Every page will be a job that really finished." : "Every page is a job that really finished.")
        placeRow("Your pages", model.pages.all.isEmpty ? "Lists and plans Heron makes for you" : model.pages.all.prefix(2).map(\.title).joined(separator: ", "), "checklist") { act(.open(.pages)) }
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 3), spacing: 16) {
            ForEach(Array(model.finished.latest.enumerated()), id: \.element) { i, job in
                Button { if let session = job.sessionId { act(.read(session)) } } label: {
                    VStack(alignment: .leading) {
                        Text(job.title).font(.caption.weight(.semibold)).multilineTextAlignment(.leading).lineLimit(5)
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
                .accessibilityLabel("\(job.title), by \(model.name(of: job.agent))")
            }
        }
        .padding(.vertical, 8)
    }

    /// The way to a place with a page of its own.
    private func placeRow(_ title: String, _ detail: String, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: symbol).font(.title3).foregroundStyle(Look.accent).frame(width: 44, height: 44).background(Look.raised, in: .rect(cornerRadius: 12))
                VStack(alignment: .leading) {
                    Text(title).fontWeight(.semibold)
                    Text(detail).font(.subheadline).foregroundStyle(Look.ink2).lineLimit(1)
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
        head("Everyone", "Five at a time stand on the lake, whoever works first.")
        ForEach(model.workers.filter(\.saved)) { worker in
            Button { act(.show(model.needs(of: worker.id).isEmpty ? .bot(worker.id) : .ask(worker.id))) } label: {
                HStack(spacing: 12) {
                    Face(look: model.look(of: worker.id), size: 44)
                    VStack(alignment: .leading) {
                        Text(worker.name).fontWeight(.semibold)
                        Text(!model.needs(of: worker.id).isEmpty ? "Needs your answer" : worker.isBusy ? worker.detail ?? "Working" : "Free for a new job").font(.subheadline).foregroundStyle(Look.ink2).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .frame(minHeight: 48).contentShape(.rect)
            }
            .buttonStyle(.plain)
        }
    }
}

/// Two buttons next to each other, or below each other when the text is too large for that.
struct SideBySide<Content: View>: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @ViewBuilder let content: Content

    var body: some View {
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 10)) : AnyLayout(HStackLayout(alignment: .top, spacing: 10))
        layout { content }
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
                Image(systemName: symbol).foregroundStyle(color).font(.body.weight(.semibold)).frame(width: 20, height: 22)
                if !last { Rectangle().fill(Look.hairline).frame(width: 2).frame(maxHeight: .infinity) }
            }
            Text(text).fontWeight(state == .doing ? .semibold : .regular).foregroundStyle(state == .doing ? Look.ink : Look.ink2).lineLimit(2).padding(.bottom, last ? 0 : 12)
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

/// The hats an agent earned, and looks made from the owner's words.
private struct Outfits: View {
    let model: PhoneModel
    let agent: String
    let wear: (AgentLook) -> Void
    @State private var words = ""
    @State private var making = false
    @State private var fitting: Fitting?
    @FocusState private var writes: Bool

    var body: some View {
        let look = model.look(of: agent), done = model.finished.byAgent[agent] ?? 0
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                Text("\(model.name(of: agent))'s outfits").font(Look.panelTitle).accessibilityAddTraits(.isHeader)
                Text("Hats are earned with finished jobs. There are \(done) so far.").foregroundStyle(Look.ink2)
            }
            .padding(.trailing, 48)
            if let fitting {
                HStack(spacing: 14) {
                    AvatarStill(look: fitting.look, framing: .full, pixels: 420).frame(width: 120, height: 140).background(Look.raised, in: .rect(cornerRadius: 20)).accessibilityLabel("The new look")
                    VStack(spacing: 8) {
                        if let note = fitting.note, !note.isEmpty { Text(note).font(.footnote).foregroundStyle(Look.ink2).frame(maxWidth: .infinity, alignment: .leading) }
                        Button("Wear it") {
                            wear(fitting.look)
                            self.fitting = nil
                        }
                        .buttonStyle(WideButton())
                        Button("No, thanks") { self.fitting = nil }.buttonStyle(WideButton(quiet: true))
                    }
                }
            } else {
                HStack(alignment: .top, spacing: 10) {
                    ForEach(Hats.of(agent)) { hat in
                        let earned = done >= hat.jobs, on = look.hat == hat.id
                        Button { wear(look.with(hat: on ? "none" : hat.id)) } label: {
                            VStack(spacing: 5) {
                                AvatarStill(look: look.with(hat: hat.id), framing: .portrait, pixels: 240)
                                    .aspectRatio(1, contentMode: .fit)
                                    .saturation(earned ? 1 : 0).opacity(earned ? 1 : 0.3)
                                    .background(Look.raised, in: .rect(cornerRadius: 18))
                                    .overlay { if on { RoundedRectangle(cornerRadius: 18).stroke(Look.accent, lineWidth: 2.5) } }
                                Text(earned ? hat.name : "At \(hat.jobs) jobs").font(.footnote).foregroundStyle(Look.ink2).multilineTextAlignment(.center)
                            }
                        }
                        .buttonStyle(.plain).disabled(!earned)
                        .accessibilityLabel(earned ? hat.name : "\(hat.name), at \(hat.jobs) jobs").accessibilityAddTraits(on ? .isSelected : [])
                    }
                }
            }
            HStack(alignment: .bottom, spacing: 10) {
                TextField("Describe a new look", text: $words, axis: .vertical).lineLimit(1...3).focused($writes)
                    .padding(.horizontal, 16).padding(.vertical, 12)
                    .background(Look.raised, in: .rect(cornerRadius: 22))
                Button { make() } label: {
                    Group { if making { ProgressView() } else { Image(systemName: "wand.and.stars") } }.frame(width: 46, height: 46).background(Look.raised, in: .circle)
                }
                .disabled(making || words.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty).accessibilityLabel("Make this look")
            }
        }
    }

    private func make() {
        making = true
        // The new look needs the room that the keyboard takes.
        writes = false
        Task {
            if let made = await model.describe(words, agent: agent) { (fitting, words) = (made, "") }
            making = false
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
