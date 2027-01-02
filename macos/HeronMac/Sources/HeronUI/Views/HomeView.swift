import SwiftUI
import HeronAvatar
import HeronCore
import HeronText
import HeronVisit

/// Times and sums as Home says them.
enum HomeWords {
    /// "14:00" today, "tomorrow 08:00", "Mon 08:00" this week, else "5 Jan".
    static func moment(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        if calendar.isDate(date, inSameDayAs: now) { return Fmt.time(date) }
        if let next = calendar.date(byAdding: .day, value: 1, to: now), calendar.isDate(date, inSameDayAs: next) { return "tomorrow \(Fmt.time(date))" }
        if date > now, date.timeIntervalSince(now) < 6 * 86_400 { return Fmt.format("EEE HH:mm", date) }
        return Fmt.format("d MMM", date)
    }

    /// Under the greeting: the day, then what waits, else what was done.
    static func line(now: Date, waiting: Int, running: Int, done: Int, agent: String) -> String {
        let day = Fmt.format("EEEE, MMMM d", now)
        if waiting > 0 { return "\(day). \(count(waiting).capitalizedFirst) \(waiting == 1 ? "thing needs" : "things need") you." }
        if running > 0 { return "\(day). Nothing needs you. \(count(running).capitalizedFirst) \(running == 1 ? "thing is" : "things are") running." }
        if done > 0 { return "\(day). Nothing needs you. \(agent) finished \(count(done)) \(done == 1 ? "thing" : "things") today." }
        return "\(day). Nothing needs you."
    }

    private static func count(_ n: Int) -> String {
        let words = ["no", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten"]
        return words.indices.contains(n) ? words[n] : "\(n)"
    }

    /// The same words without the sums, for a screen others can see.
    static func bill(_ bill: Bill, hidesAmounts: Bool, now: Date = Date()) -> String? {
        guard var event = bill.events.first ?? bill.next else { return nil }
        if hidesAmounts { event.amount = nil; event.before = nil }
        return "\(bill.name). \(event.text(now: now))"
    }
}

private extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}

/// Home: what needs the owner, what runs, what is done, and the day beside it. Everything else is one click away.
struct HomeView: View {
    @Bindable var model: AppModel
    @Environment(\.heronTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.heronSnapshotMode) private var snapshotMode
    @State private var lake = LakeScene()
    /// Due tasks just finished: crossed out while the heron catches its fish, then gone.
    @State private var finished: Set<Int> = []
    @State private var showsOffers = false

    private var today: TodayStore { model.today }
    private var runs: RunsStore { model.runs }

    /// What ended today, the newest first, the ones that failed too.
    private var ended: [RunSummary] {
        let calendar = Calendar.current, now = Date()
        return runs.runs.filter { run in run.status != "running" && run.status != "waiting" && run.ended.map { calendar.isDate($0, inSameDayAs: now) } == true }
            .sorted { ($0.ended ?? $0.started) > ($1.ended ?? $1.started) }
    }
    private var waiting: Int { model.approvals.waitingCount + model.inbox.waitingWork.count }

    var body: some View {
        HScroll {
            VStack(spacing: 0) {
                LakeView(scene: lake, hour: snapshotMode ? 13 : Calendar.current.component(.hour, from: Date()), waiting: model.waitingCount > 0,
                         day: model.lake.day, look: model.looks.shown.heron, edgeToEdge: true)
                VStack(alignment: .leading, spacing: Spacing.s5) {
                    greeting
                    HomeAskBar(model: model)
                    notices
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .top, spacing: Spacing.s6) {
                            work.frame(minWidth: HeronText.room(330), idealWidth: HeronText.room(330), maxWidth: .infinity, alignment: .topLeading)
                            day.frame(width: HeronText.room(296), alignment: .topLeading)
                        }
                        VStack(alignment: .leading, spacing: Spacing.s5) { work; day }
                    }
                    SetupLeftoversPanel(model: model)
                }
                .frame(maxWidth: 1080)
                .padding(.horizontal, Spacing.s6).padding(.top, Spacing.s5).padding(.bottom, Spacing.s6)
            }
        }
        // The lake runs to the edge of the window, so no bar beside it.
        .scrollIndicators(.never)
        .task { await model.lake.watch() }
        .task { await keepFresh() }
        // The time is over, and Heron brings a fish to celebrate.
        .onChange(of: model.lake.finished) { celebrate() }
        // A piece of work that ran while Home was open is done.
        .onChange(of: runs.running.map(\.id)) { before, now in
            let gone = Set(before).subtracting(now)
            if runs.runs.contains(where: { gone.contains($0.id) && $0.status == "done" }) { celebrate() }
        }
    }

    private func celebrate() { if !reduceMotion { lake.catchFish() } }

    /// What runs is read again every few seconds while Home is open: the core says when work ends, not when it begins.
    private func keepFresh() async {
        // A step that is offered under "When you have time" goes when it is done: an iPhone is paired in Settings or the guide.
        if model.preferences.setupLeftovers.contains(.phone) { await model.phones.load() }
        await model.followUps.load()
        await model.bills.load()
        await model.crypto.load()
        repeat {
            await runs.load()
            if !runs.running.isEmpty || waiting > 0 { await model.office.load() }
            if snapshotMode { return }
            try? await Task.sleep(for: .seconds(10))
        } while !Task.isCancelled
    }

    private var greeting: some View {
        HStack(alignment: .bottom, spacing: Spacing.s4) {
            VStack(alignment: .leading, spacing: Spacing.s1) {
                Text(today.greeting(now: Date())).font(HeronFont.large).foregroundStyle(theme.ink).accessibilityAddTraits(.isHeader)
                Text(HomeWords.line(now: Date(), waiting: waiting, running: runs.running.count, done: ended.filter { $0.status == "done" }.count, agent: model.agentName))
                    .foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: Spacing.s3)
            Button { Task { await model.prepMyDay() } } label: { Label("Plan my day", systemImage: "calendar") }
                .buttonStyle(HButtonStyle(.secondary)).fixedSize()
                .help("\(model.agentName) reads your calendar, your due to-dos and what waits, and suggests an order for the day. It asks before it saves or sends anything.")
        }
    }

    /// What comes only now and then: a recap, news about mail and the calendar.
    @ViewBuilder private var notices: some View {
        RecapRow(model: model)
        if let progress = today.summary?.mailProgress, !progress.isEmpty {
            VStack(alignment: .leading, spacing: Spacing.s2) {
                SectionLabel("Mail summary pending")
                ForEach(Array(progress.enumerated()), id: \.offset) { _, message in
                    Text(verbatim: message).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
                }
                Button("Manage accounts") { model.openSettings(.connections) }.buttonStyle(HButtonStyle(.link))
            }
        }
        if let changes = today.summary?.calendarChanges, !changes.isEmpty {
            VStack(alignment: .leading, spacing: Spacing.s2) {
                SectionLabel("Since your morning brief")
                RowGroup {
                    ForEach(Array(changes.enumerated()), id: \.offset) { index, change in
                        if index > 0 { RowDivider() }
                        Text(verbatim: change).foregroundStyle(theme.ink).fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, Spacing.s4).padding(.vertical, 10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
        }
    }

    // MARK: Work

    private var work: some View {
        VStack(alignment: .leading, spacing: Spacing.s5) {
            if waiting > 0 { needsYou }
            if !runs.running.isEmpty { running }
            done
        }
    }

    private func heading(_ title: String, _ link: String? = nil, action: @escaping () -> Void = {}) -> some View {
        HStack {
            SectionLabel(title)
            Spacer()
            if let link { Button(link, action: action).buttonStyle(HButtonStyle(.link)) }
        }
    }

    private var needsYou: some View {
        let live = model.approvals.live, parked = model.approvals.parked, work = model.inbox.waitingWork
        return VStack(alignment: .leading, spacing: Spacing.s2) {
            heading("Needs you", "Inbox") { model.go(.inbox) }
            ForEach(live) { r in
                need(PlainLine.command(r.summary), r.reason ?? r.detail, session: r.sessionID, outside: r.tainted) { model.review(live: r) }
            }
            ForEach(parked.prefix(max(0, 5 - live.count))) { p in
                need(PlainLine.command(p.summary), ParkedCopy.from(p), session: p.sessionID, outside: p.tainted) { model.review(parked: p.id) }
            }
            ForEach(work.prefix(max(0, 5 - live.count - parked.count))) { s in
                need(s.title, "A step needs your yes", session: s.sessionID, outside: false) { model.review(suggestion: s.id) }
            }
            if waiting > max(5, live.count) { Button("See all \(waiting)") { model.go(.inbox) }.buttonStyle(HButtonStyle(.link)) }
        }
    }

    /// One thing that waits. Gold means only this.
    private func need(_ title: String, _ text: String, session: String?, outside: Bool, review: @escaping () -> Void) -> some View {
        HStack(spacing: Spacing.s3) {
            AgentPortrait(look: face(session), size: 32)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(HeronFont.body.weight(.semibold)).foregroundStyle(theme.ink).lineLimit(2)
                if !text.isEmpty { Text(text).font(HeronFont.callout).foregroundStyle(theme.ink2).lineLimit(1) }
                if outside { OutsideContentChip() }
            }
            Spacer(minLength: Spacing.s2)
            Button("Review", action: review).buttonStyle(HButtonStyle(.secondary)).accessibilityLabel("Review: \(title)")
        }
        .padding(.horizontal, Spacing.s4).padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: Radius.card, style: .continuous).fill(theme.surface))
        .overlay(RoundedRectangle(cornerRadius: Radius.card, style: .continuous).stroke(theme.waitingMark, lineWidth: 1))
    }

    /// Who works in that conversation now. Heron, when the office doesn't know.
    private func agent(_ session: String?) -> OfficeNow.Agent? { session.flatMap { id in model.office.now.agents.first { $0.sessionID == id } } }
    private func face(_ session: String?) -> AgentLook { agent(session)?.look ?? model.looks.shown.heron }

    private var running: some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            heading("Running")
            RowGroup {
                ForEach(Array(runs.running.prefix(5).enumerated()), id: \.element.id) { i, run in
                    if i > 0 { RowDivider() }
                    HomeRow(title: title(run), text: agent(run.sessionID)?.name ?? model.agentName, end: "Started \(HomeWords.moment(run.started))") { open(run) } icon: {
                        AgentPortrait(look: face(run.sessionID), size: 28).modifier(Breathing())
                    }
                }
            }
            if runs.running.count > 5 { Button("See all \(runs.running.count)") { model.go(.runs) }.buttonStyle(HButtonStyle(.link)) }
        }
    }

    private var done: some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            heading("Done today", "All activity") { model.go(.activity) }
            if let problem = runs.loadState.failureText, runs.runs.isEmpty {
                Text(problem).font(HeronFont.callout).foregroundStyle(theme.danger).fixedSize(horizontal: false, vertical: true)
            }
            let unread = model.inbox.items.filter { !$0.read }
            if ended.isEmpty && unread.isEmpty {
                Text(runs.runs.isEmpty ? "Ask for something above, and it shows here when it is done." : "Nothing finished yet today.").foregroundStyle(theme.ink2)
            } else {
                RowGroup {
                    if let newest = unread.first {
                        HomeRow(title: unread.count == 1 ? PlainLine.markdown(newest.title) : "\(unread.count) new results to read", text: unread.count == 1 ? "New in your Inbox" : PlainLine.markdown(newest.title), end: HomeWords.moment(newest.timestamp)) {
                            if unread.count == 1 { model.inbox.selection = .delivered(newest.id) }
                            model.go(.inbox)
                        } icon: { mark("envelope", theme.accent) }
                        if !ended.isEmpty { RowDivider() }
                    }
                    ForEach(Array(ended.prefix(6).enumerated()), id: \.element.id) { i, run in
                        if i > 0 { RowDivider() }
                        let state = StepState.run(run.status)
                        HomeRow(title: title(run), text: state == .done ? changed(run) : state.label, end: HomeWords.moment(run.ended ?? run.started)) { open(run) } icon: {
                            mark(state == .failed ? "exclamationmark" : state == .stopped ? "stop" : "checkmark", state == .failed ? theme.danger : theme.ink2)
                        }
                    }
                }
            }
            if !ended.isEmpty { Button("Replay my day") { Task { await model.recap.openNow() } }.buttonStyle(HButtonStyle(.link)) }
        }
        .animation(Motion.animation(Motion.settle, reduceMotion: reduceMotion), value: ended.map(\.id))
    }

    private func mark(_ symbol: String, _ color: Color) -> some View { Image(systemName: symbol).foregroundStyle(color).frame(width: HeronText.room(28)).accessibilityHidden(true) }
    private func title(_ run: RunSummary) -> String { run.title.isEmpty ? "Untitled work" : run.title }

    private func changed(_ run: RunSummary) -> String {
        let parts = [(run.files.count, "file", "files"), (run.memories.count, "memory", "memories"), (run.schedules.count, "schedule", "schedules")]
            .filter { $0.0 > 0 }.map { "\($0.0) \($0.0 == 1 ? $0.1 : $0.2)" }
        return parts.isEmpty ? "" : "Changed \(parts.formatted(.list(type: .and)))"
    }

    /// The conversation, or what it changed when there is none.
    private func open(_ run: RunSummary) {
        if run.sessionID.isEmpty { runs.selectedID = run.id; model.go(.runs) } else { Task { await model.openConversation(run.sessionID) } }
    }

    // MARK: The day

    private var day: some View {
        VStack(alignment: .leading, spacing: Spacing.s5) {
            agenda
            money
            offers
            if let day = model.lake.day { LakePanel(store: model.lake, day: day, agentName: model.agentName) }
        }
    }

    private var agenda: some View {
        let events = today.summary?.events ?? [], due = today.summary?.dueTasks ?? []
        let owed = model.followUps.theirs.count
        return VStack(alignment: .leading, spacing: Spacing.s2) {
            heading("Today")
            VStack(alignment: .leading, spacing: Spacing.s3) {
                if let problem = today.loadState.failureText {
                    Text("Couldn't load your day. \(problem)").font(HeronFont.callout).foregroundStyle(theme.danger).fixedSize(horizontal: false, vertical: true)
                    Button("Try again") { Task { await today.load() } }.buttonStyle(HButtonStyle(.link))
                } else if events.isEmpty {
                    Text(today.summary == nil ? "Loading your day…" : "Nothing on the calendar.").foregroundStyle(theme.ink2)
                    // An empty day and an unconnected calendar look the same here, so offer the way to check.
                    if today.summary != nil { Button("Connect a calendar") { model.openSettings(.connections) }.buttonStyle(HButtonStyle(.link)) }
                }
                ForEach(events) { e in
                    HStack(alignment: .firstTextBaseline, spacing: Spacing.s3) {
                        Text(Fmt.time(of: e)).monospacedDigit().foregroundStyle(theme.ink2)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(e.title).foregroundStyle(theme.ink)
                            if let place = e.place { Text(place).font(HeronFont.callout).foregroundStyle(theme.ink2) }
                        }
                        Spacer(minLength: 0)
                    }
                    .accessibilityElement(children: .combine)
                }
                if !due.isEmpty { RowDivider() }
                ForEach(due) { task($0) }
                RowDivider()
                HStack {
                    Button("All to-dos") { model.go(.tasks) }
                    Spacer(minLength: Spacing.s2)
                    Button(owed == 0 ? "Waiting on others" : "Waiting on others (\(owed))") { model.go(.followUps) }
                }
                .buttonStyle(HButtonStyle(.link)).lineLimit(1)
            }
            .heronCard()
        }
    }

    @ViewBuilder private func task(_ t: DueTask) -> some View {
        let isDone = finished.contains(t.id)
        HStack(spacing: Spacing.s2) {
            Button { Task { await finish(t) } } label: {
                Image(systemName: isDone ? "checkmark.circle.fill" : "circle").font(HeronFont.title3).foregroundStyle(isDone ? theme.accent : theme.ink3)
                    .contentTransition(.symbolEffect(.replace)).contentShape(Circle())
            }
            .buttonStyle(.plain).disabled(isDone).accessibilityLabel("Done: \(t.title)").help("Mark as done")
            Text(t.title).strikethrough(isDone).foregroundStyle(isDone ? theme.ink3 : theme.ink).lineLimit(1).layoutPriority(1).help(t.title)
            Spacer(minLength: Spacing.s1)
            if t.overdue { HTag("Overdue", tone: .danger) }
        }
        if let problem = model.dueProblem, problem.task == t.id {
            Text(problem.text).font(HeronFont.callout).foregroundStyle(theme.danger).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func finish(_ task: DueTask) async {
        guard await model.finishDueTask(task.id) else { await model.today.load(); return }
        if !reduceMotion {
            withAnimation(Motion.spring) { _ = finished.insert(task.id) }
            lake.catchFish()
            try? await Task.sleep(for: .seconds(1))
        }
        await model.today.load()
        finished.remove(task.id)
    }

    // MARK: Money and ideas

    private var hides: Bool { model.preferences.hidesAmounts }

    private var money: some View {
        let account = model.bills.list.statements?.accounts.first { !$0.months.isEmpty }
        let coins = model.crypto.total
        let next = model.bills.near.first.flatMap { HomeWords.bill($0, hidesAmounts: hides) }
        return VStack(alignment: .leading, spacing: Spacing.s2) {
            HStack {
                SectionLabel("Money")
                Spacer()
                if account != nil || next != nil || coins != nil {
                    Button { model.preferences.hidesAmounts.toggle() } label: {
                        Image(systemName: hides ? "eye.slash" : "eye").foregroundStyle(theme.ink2).contentTransition(.symbolEffect(.replace)).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).help(hides ? "Show amounts" : "Hide amounts").accessibilityLabel(hides ? "Show amounts" : "Hide amounts")
                }
            }
            Button { model.go(.bills) } label: {
                HStack(spacing: Spacing.s2) {
                    VStack(alignment: .leading, spacing: Spacing.s1) {
                        if let account, let month = account.months.first {
                            Text("\(account.name), \(month.title)").font(HeronFont.callout).foregroundStyle(theme.ink2).lineLimit(1)
                            Text(hides ? "••••••" : "\(account.text(month.moneyOut)) out").font(HeronFont.title3).monospacedDigit().foregroundStyle(theme.ink).lineLimit(1).minimumScaleFactor(0.7)
                                .contentTransition(.numericText())
                            if !hides { Text("\(account.text(month.moneyIn)) in").font(HeronFont.callout).monospacedDigit().foregroundStyle(theme.ink2) }
                        }
                        if let coins {
                            HStack(alignment: .firstTextBaseline) {
                                Text("Crypto").foregroundStyle(theme.ink2)
                                Spacer(minLength: Spacing.s2)
                                Text(hides ? "••••••" : coins.formatted(.currency(code: "USD"))).monospacedDigit().foregroundStyle(theme.ink).contentTransition(.numericText())
                            }
                            .font(HeronFont.callout)
                        }
                        if let next { Text(next).font(HeronFont.callout).foregroundStyle(theme.ink2).lineLimit(1).help(next) }
                        if account == nil && next == nil && coins == nil { Text("Bills, subscriptions, statements and crypto").foregroundStyle(theme.ink) }
                    }
                    Spacer(minLength: Spacing.s2)
                    Image(systemName: "chevron.right").font(HeronFont.sub).foregroundStyle(theme.ink3).accessibilityHidden(true)
                }
                .heronCard().contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .animation(Motion.animation(Motion.settle, reduceMotion: reduceMotion), value: hides)
            .accessibilityHint("Opens Money")
        }
    }

    private var offers: some View {
        let count = model.inbox.offers.count
        return VStack(alignment: .leading, spacing: Spacing.s3) {
            Button { withAnimation(Motion.animation(Motion.settle, reduceMotion: reduceMotion)) { showsOffers.toggle() } } label: {
                HStack(spacing: Spacing.s2) {
                    Image(systemName: "sparkles").foregroundStyle(theme.accent).accessibilityHidden(true)
                    Text(count == 0 ? "What \(model.agentName) may look at for ideas" : "\(model.agentName) has \(count) \(count == 1 ? "idea" : "ideas") for you")
                        .foregroundStyle(theme.ink).lineLimit(2).multilineTextAlignment(.leading)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right").font(HeronFont.sub).foregroundStyle(theme.ink3).rotationEffect(.degrees(showsOffers ? 90 : 0)).accessibilityHidden(true)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain).accessibilityValue(showsOffers ? "Open" : "Closed")
            // An idea that was started, or an answer that failed, is never out of sight.
            if showsOffers || !model.startedOffers.isEmpty || model.inbox.answerError != nil { OffersPanel(model: model) }
        }
    }
}

/// One line of Home that opens what it names.
private struct HomeRow<Icon: View>: View {
    let title: String
    let text: String
    let end: String
    let action: () -> Void
    @ViewBuilder let icon: Icon
    @Environment(\.heronTheme) private var theme
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: Spacing.s3) {
                icon
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(HeronFont.body.weight(.medium)).foregroundStyle(theme.ink).lineLimit(1)
                    if !text.isEmpty { Text(text).font(HeronFont.callout).foregroundStyle(theme.ink2).lineLimit(1) }
                }
                Spacer(minLength: Spacing.s2)
                Text(end).font(HeronFont.callout).monospacedDigit().foregroundStyle(theme.ink2).lineLimit(1).fixedSize()
                Image(systemName: "chevron.right").font(HeronFont.sub).foregroundStyle(theme.ink3).accessibilityHidden(true)
            }
            .padding(.horizontal, Spacing.s4).padding(.vertical, 10)
            .background(theme.ink.opacity(hovering ? 0.03 : 0))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(Motion.fast, value: hovering)
    }
}

/// Work goes on behind this face.
private struct Breathing: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.heronSnapshotMode) private var snapshotMode
    @Environment(\.scenesRest) private var rests
    @Environment(\.heronTheme) private var theme
    @State private var out = false

    func body(content: Content) -> some View {
        content
            .overlay {
                if !reduceMotion && !snapshotMode && !rests {
                    Circle().stroke(theme.accent, lineWidth: 1.5).scaleEffect(out ? 1.3 : 1).opacity(out ? 0 : 0.7)
                        .onAppear { withAnimation(.easeOut(duration: 1.8).repeatForever(autoreverses: false)) { out = true } }
                        .onDisappear { out = false }
                }
            }
    }
}

/// The box on Home: what is typed or said here goes on in Chat.
struct HomeAskBar: View {
    @Bindable var model: AppModel
    @State private var words = ""
    @FocusState private var typing: Bool
    @Environment(\.heronTheme) private var theme

    private var canAsk: Bool { !words.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private var isListening: Bool { model.voice.microphoneIsOn }

    var body: some View {
        HStack(spacing: Spacing.s3) {
            TextField("What do you want done?", text: $words, prompt: Text("What do you want done?").foregroundStyle(theme.ink2))
                .textFieldStyle(.plain).font(HeronFont.title3.weight(.regular)).foregroundStyle(theme.ink)
                .focused($typing)
                .onSubmit(ask)
                .accessibilityLabel("What do you want done?")
            Button {
                if !isListening { model.selection = .chat }
                Task { await model.voice.toggle() }
            } label: {
                Image(systemName: isListening ? "stop.circle" : "mic").font(HeronFont.title3).foregroundStyle(isListening ? theme.danger : theme.ink2)
                    .frame(width: HeronText.room(24), height: HeronText.room(24)).contentShape(Rectangle())
            }
            .buttonStyle(.plain).help(isListening ? "End Talk" : "Talk (\(TalkHotKey.label))").accessibilityLabel(isListening ? "End Talk" : "Talk")
            Button("Start") { if canAsk { ask() } else { typing = true } }.buttonStyle(HButtonStyle(.primary))
        }
        .padding(.leading, Spacing.s4).padding(.trailing, Spacing.s2).padding(.vertical, Spacing.s2)
        .background(RoundedRectangle(cornerRadius: Radius.sheet, style: .continuous).fill(theme.surface))
        .overlay(RoundedRectangle(cornerRadius: Radius.sheet, style: .continuous).stroke(theme.cardBorder, lineWidth: theme.cardBorderWidth))
    }

    private func ask() {
        guard canAsk else { return }
        let asked = words
        words = ""
        Task { await model.ask(asked) }
    }
}
