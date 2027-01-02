import SwiftUI
import HeronText
import AppKit
import HeronCore

// MARK: Shared scaffolding

/// A titled screen body: skeleton rows while loading, an empty state, or the content.
struct ScreenScaffold<Empty: View, Content: View>: View {
    let loading: Bool
    let failure: String?
    let isEmpty: Bool
    let empty: Empty
    @ViewBuilder var content: Content
    @Environment(\.heronTheme) private var theme

    var body: some View {
        if let failure {
            EmptyStateView(title: "Couldn't load this", text: failure)
        } else if loading && isEmpty {
            SkeletonRows().frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        } else if isEmpty {
            empty
        } else {
            HScroll { content.padding(.horizontal, Spacing.s6).padding(.top, Spacing.s5).padding(.bottom, Spacing.s6) }
        }
    }
}

extension LoadState {
    var isLoading: Bool { self == .loading }
    var failureText: String? { if case .failed(let m) = self { m } else { nil } }
}

/// Rows in a card, separated by hairlines.
struct RowGroup<Content: View>: View {
    @ViewBuilder var content: Content
    @Environment(\.heronTheme) private var theme
    var body: some View {
        VStack(spacing: 0) { content }
            .background(RoundedRectangle(cornerRadius: Radius.card, style: .continuous).fill(theme.surface))
            .overlay(RoundedRectangle(cornerRadius: Radius.card, style: .continuous).stroke(theme.cardBorder, lineWidth: theme.cardBorderWidth))
            .clipShape(RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
    }
}

struct RowDivider: View {
    @Environment(\.heronTheme) private var theme
    var body: some View { Rectangle().fill(theme.hairline).frame(height: 1) }
}

extension ParkedApproval {
    /// A parked item as an approval request, so the sheet's impact lines can describe it.
    var asRequest: ApprovalRequest {
        ApprovalRequest(id: "parked-\(id)", tool: tool, summary: summary, risk: risk, detail: detail, alwaysRule: nil,
                        canAlways: alwaysText != nil, canSession: false, tainted: tainted, outsideSource: nil, reason: nil, sessionID: sessionID)
    }
}

// MARK: Today

struct TodayView: View {
    @Bindable var model: AppModel
    @Environment(\.heronTheme) private var theme
    @Environment(\.openSettings) private var openSettings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.heronSnapshotMode) private var snapshotMode
    @State private var lake = LakeScene()
    /// Due tasks just finished: crossed out while the heron catches its fish, then gone.
    @State private var finished: Set<Int> = []

    private var today: TodayStore { model.today }

    var body: some View {
        ScreenScaffold(loading: today.loadState.isLoading, failure: today.loadState.failureText, isEmpty: today.summary == nil,
                       empty: EmptyStateView(title: "Nothing to show yet", text: "Today fills in once \(model.agentName) has loaded your calendar and tasks.")) {
            let now = Date()
            VStack(alignment: .leading, spacing: Spacing.s5) {
                LakeView(scene: lake, hour: snapshotMode ? 13 : Calendar.current.component(.hour, from: now), waiting: model.waitingCount > 0,
                         day: model.lake.day, look: model.looks.shown.heron)
                VStack(alignment: .leading, spacing: Spacing.s1) {
                    Text(today.greeting(now: now)).font(HeronFont.large).foregroundStyle(theme.ink).accessibilityAddTraits(.isHeader)
                    Text(today.subtitle(now: now, waiting: model.approvals.waitingCount)).foregroundStyle(theme.ink2)
                }
                if let progress = today.summary?.mailProgress, !progress.isEmpty {
                    VStack(alignment: .leading, spacing: Spacing.s2) {
                        SectionLabel("Mail summary pending")
                        ForEach(Array(progress.enumerated()), id: \.offset) { _, message in
                            Text(verbatim: message).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
                        }
                        Button("Manage accounts") { model.openSettings(.connections); openSettings() }
                            .buttonStyle(HButtonStyle(.link))
                    }
                }
                if let changes = today.summary?.calendarChanges, !changes.isEmpty {
                    VStack(alignment: .leading, spacing: Spacing.s2) {
                        SectionLabel("Since your morning brief")
                        RowGroup {
                            ForEach(Array(changes.enumerated()), id: \.offset) { index, change in
                                if index > 0 { RowDivider() }
                                Text(verbatim: change)
                                    .foregroundStyle(theme.ink)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .padding(.horizontal, Spacing.s4).padding(.vertical, 10)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }
                }
                RecapRow(model: model)
                if let day = model.lake.day { LakePanel(store: model.lake, day: day, agentName: model.agentName) }
                AskBar(model: model)
                OffersPanel(model: model)
                SetupLeftoversPanel(model: model)
                inheritCard
                prepCard
                HStack(alignment: .top, spacing: Spacing.s5) {
                    eventsPanel.frame(maxWidth: .infinity, alignment: .topLeading)
                    VStack(alignment: .leading, spacing: Spacing.s5) { waitingPanel; duePanel }
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                }
            }
        }
        .task { await model.lake.watch() }
        // The time is over, and Heron brings a fish to celebrate.
        .onChange(of: model.lake.finished) { if !reduceMotion { lake.catchFish() } }
    }

    private var inheritCard: some View {
        HStack(spacing: Spacing.s4) {
            Image(systemName: "rectangle.stack").font(HeronFont.plain(.title2)).foregroundStyle(theme.accent).frame(width: 44)
            VStack(alignment: .leading, spacing: Spacing.s1) {
                Text("Import past AI sessions").font(HeronFont.title3).foregroundStyle(theme.ink)
                Text("Find work you started in Claude Code, Codex, Cursor and other tools on this Mac, then continue it here.")
                    .font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: Spacing.s4)
            Button("Import past AI sessions") { model.go(.sessions) }.buttonStyle(HButtonStyle(.secondary))
        }
        .padding(.horizontal, Spacing.s5).padding(.vertical, Spacing.s4)
        .background(RoundedRectangle(cornerRadius: Radius.card, style: .continuous).fill(theme.surface))
        .overlay(RoundedRectangle(cornerRadius: Radius.card, style: .continuous).stroke(theme.cardBorder, lineWidth: theme.cardBorderWidth))
    }

    private var prepCard: some View {
        HStack(spacing: Spacing.s4) {
            AvatarView(style: model.preferences.avatarStyle, state: model.avatar.state, name: model.agentName, size: 44)
            VStack(alignment: .leading, spacing: Spacing.s1) {
                Text("Prep my day").font(HeronFont.title3).foregroundStyle(theme.ink)
                Text("\(model.agentName) reads today's calendar, your due tasks and anything waiting, then suggests an order for the day. It can draft replies and add tasks, and asks before saving any.")
                    .font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: Spacing.s4)
            Button("Prep my day") { Task { await model.prepMyDay() } }.buttonStyle(HButtonStyle(.primary))
        }
        .padding(.horizontal, Spacing.s5).padding(.vertical, Spacing.s4)
        // The tinted card of the approved Today design: the one thing on the page that invites a click.
        .background(RoundedRectangle(cornerRadius: Radius.card, style: .continuous).fill(theme.accentSoft))
        .overlay { if theme.increasedContrast { RoundedRectangle(cornerRadius: Radius.card, style: .continuous).stroke(theme.cardBorder, lineWidth: theme.cardBorderWidth) } }
    }

    private var eventsPanel: some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            SectionLabel("Today's events")
            if let events = today.summary?.events, !events.isEmpty {
                RowGroup {
                    ForEach(Array(events.enumerated()), id: \.element.id) { i, e in
                        if i > 0 { RowDivider() }
                        HStack(alignment: .firstTextBaseline, spacing: Spacing.s3) {
                            Text(Fmt.time(of: e)).font(HeronFont.body).monospacedDigit().foregroundStyle(theme.ink2).frame(width: HeronText.room(54), alignment: .leading)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(e.title).foregroundStyle(theme.ink)
                                if let place = e.place { Text(place).font(HeronFont.callout).foregroundStyle(theme.ink2) }
                            }
                            Spacer()
                        }
                        .padding(.horizontal, Spacing.s4).padding(.vertical, 10)
                        .accessibilityElement(children: .combine)
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: Spacing.s1) {
                    Text("Nothing on the calendar today.").foregroundStyle(theme.ink2)
                    // An empty day and an unconnected calendar look the same here, so offer the way to check.
                    Button("Connect or manage calendars") { model.openSettings(.connections); openSettings() }
                        .buttonStyle(HButtonStyle(.link))
                }
            }
        }
    }

    private var waitingPanel: some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            SectionLabel("Waiting for you")
            if model.approvals.parked.isEmpty && model.approvals.live.isEmpty {
                Text("Nothing is waiting for you.").foregroundStyle(theme.ink2)
            } else {
                RowGroup {
                    ForEach(Array(model.approvals.parked.enumerated()), id: \.element.id) { i, p in
                        if i > 0 { RowDivider() }
                        HStack {
                            Circle().fill(theme.waitingMark).frame(width: 8, height: 8).accessibilityHidden(true)
                            Text(p.summary).foregroundStyle(theme.ink).lineLimit(1)
                            Spacer()
                            Button("Review") { model.review(parked: p.id) }.buttonStyle(HButtonStyle(.link))
                        }
                        .padding(.horizontal, Spacing.s4).padding(.vertical, 10)
                    }
                    ForEach(model.approvals.live) { r in
                        RowDivider()
                        HStack {
                            Circle().fill(theme.waitingMark).frame(width: 8, height: 8).accessibilityHidden(true)
                            Text(r.summary).foregroundStyle(theme.ink).lineLimit(1)
                            Spacer()
                            Button("Review") { model.review(live: r) }.buttonStyle(HButtonStyle(.link))
                        }
                        .padding(.horizontal, Spacing.s4).padding(.vertical, 10)
                    }
                }
            }
        }
    }

    private var duePanel: some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            SectionLabel("Due")
            if let due = today.summary?.dueTasks, !due.isEmpty {
                RowGroup {
                    ForEach(Array(due.enumerated()), id: \.element.id) { i, t in
                        if i > 0 { RowDivider() }
                        HStack {
                            Text(t.title).strikethrough(finished.contains(t.id)).foregroundStyle(finished.contains(t.id) ? theme.ink3 : theme.ink).lineLimit(1)
                            Spacer()
                            HTag(t.overdue ? "Overdue" : "Today", tone: t.overdue ? .danger : .neutral)
                            Button("Done") {
                                Task { await finish(t) }
                            }.buttonStyle(HButtonStyle(.link)).disabled(finished.contains(t.id))
                        }
                        .padding(.horizontal, Spacing.s4).padding(.vertical, 10)
                        if let problem = model.dueProblem, problem.task == t.id {
                            Text(problem.text).font(HeronFont.callout).foregroundStyle(theme.danger).fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, Spacing.s4).padding(.bottom, 10)
                        }
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: Spacing.s1) {
                    Text("No tasks are due.").foregroundStyle(theme.ink2)
                    Button("Open Tasks") { model.selection = .tasks }.buttonStyle(HButtonStyle(.link))
                }
            }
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
}

// MARK: Inbox

struct InboxView: View {
    @Bindable var model: AppModel
    @Environment(\.heronTheme) private var theme

    private var inbox: InboxStore { model.inbox }
    @State private var loadedFollowUps = false

    private var openFollowUps: [FollowUp] {
        guard inbox.includesFollowUps, loadedFollowUps, model.followUps.loadError == nil else { return [] }
        return model.followUps.list.open
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Picker("Filter", selection: Bindable(inbox).filter) {
                    ForEach(InboxStore.Filter.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden().frame(maxWidth: 260)
                Toggle("Group by decision", isOn: Bindable(inbox).byDecision)
                    .toggleStyle(.checkbox)
                    .help("Use local rules to group items. All also includes your open follow-ups.")
                Spacer()
                Button("Mark all as read") { Task { await inbox.markAllRead() } }.buttonStyle(HButtonStyle(.link))
                    .disabled(inbox.unreadCount == 0)
                if inbox.showsDelivered && !inbox.habits.isEmpty {
                    Button { Task { await inbox.loadHabits() } } label: {
                        Label("Refresh suggestions", systemImage: "arrow.clockwise").labelStyle(.iconOnly)
                    }
                    .buttonStyle(HButtonStyle(.link)).help("Refresh suggestions")
                    .disabled(inbox.habitBusy || inbox.loadState.isLoading)
                }
            }
            .padding(.horizontal, Spacing.s4).padding(.vertical, Spacing.s2)
            if inbox.includesFollowUps {
                if !loadedFollowUps {
                    ProgressView("Checking follow-ups…").controlSize(.small)
                } else if model.followUps.loadError != nil {
                    HStack {
                        Text("Couldn’t load follow-ups.").foregroundStyle(theme.danger)
                        Button("Retry") { Task { await loadFollowUps() } }
                    }
                    .padding(.bottom, Spacing.s2)
                }
            }
            if let problem = inbox.approvals.error ?? inbox.approvals.notice ?? inbox.readError {
                Text(problem).font(HeronFont.callout).foregroundStyle(theme.danger).fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, Spacing.s4).padding(.bottom, Spacing.s2)
            }
            if let problem = inbox.loadState.failureText {
                HStack(alignment: .firstTextBaseline) {
                    Text("Couldn't load the Inbox. \(problem)").font(HeronFont.callout).foregroundStyle(theme.danger).fixedSize(horizontal: false, vertical: true)
                    Button("Try again") { Task { await inbox.load() } }.buttonStyle(HButtonStyle(.link))
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, Spacing.s4).padding(.bottom, Spacing.s2)
            }
            if inbox.showsDelivered { habitFeedback }
            Rectangle().fill(theme.hairline).frame(height: 1)
            let sections = inbox.byDecision ? inbox.decisionSections(followUps: openFollowUps) : []
            if inbox.isEmpty && sections.isEmpty && inbox.showsDelivered && inbox.habitBusy {
                SkeletonRows()
            } else if inbox.isEmpty && sections.isEmpty && inbox.showsDelivered && (inbox.habitError != nil || inbox.savedHabitScheduleID != nil || inbox.habitDismissed) {
                Spacer()
            } else if inbox.isEmpty && sections.isEmpty && inbox.loadState.failureText != nil {
                Spacer()
            } else if inbox.hasNothing && sections.isEmpty && (!inbox.includesFollowUps || loadedFollowUps) {
                EmptyStateView(title: "Nothing waiting for you",
                               text: "Approvals \(model.agentName) couldn't ask about, suggestions and schedule results land here.",
                               actionTitle: "New schedule") { model.go(.schedules) }
            } else {
                HStack(spacing: 0) {
                    list(sections).frame(width: 360)
                    Rectangle().fill(theme.hairline).frame(width: 1)
                    detail.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
            }
        }
        .onChange(of: inbox.approvals.parked.map(\.id)) { Task { await inbox.loadSuggestions() } }
        .task(id: inbox.includesFollowUps) {
            loadedFollowUps = false
            if inbox.includesFollowUps { await loadFollowUps() }
        }
    }

    @ViewBuilder private var habitFeedback: some View {
        if let problem = inbox.habitError {
            HStack {
                Text(problem).foregroundStyle(theme.danger).fixedSize(horizontal: false, vertical: true)
                Button("Refresh suggestions") { Task { await inbox.loadHabits() } }
                    .buttonStyle(HButtonStyle(.link)).disabled(inbox.habitBusy)
            }
            .padding(.horizontal, Spacing.s4).padding(.bottom, Spacing.s2)
        }
        if inbox.savedHabitScheduleID != nil {
            HStack {
                Text("Schedule saved. Check Schedules for its current status.")
                    .foregroundStyle(theme.ink).fixedSize(horizontal: false, vertical: true)
                Button("Show in Schedules") { model.go(.schedules) }.buttonStyle(HButtonStyle(.link))
            }
            .padding(.horizontal, Spacing.s4).padding(.bottom, Spacing.s2)
        } else if inbox.habitDismissed {
            Text("Suggestion dismissed. No job was created.")
                .foregroundStyle(theme.ink).padding(.bottom, Spacing.s2)
        }
    }

    private func loadFollowUps() async {
        loadedFollowUps = false
        await model.followUps.load()
        if !Task.isCancelled { loadedFollowUps = true }
    }

    private func list(_ sections: [InboxDecisionSection]) -> some View {
        List(selection: Bindable(inbox).selection) {
            if inbox.byDecision {
                ForEach(sections) { section in
                    Section {
                        ForEach(section.entries) { entry in
                            entryRow(entry).tag(entry.id)
                        }
                    } header: { SectionLabel(section.decision.rawValue) }
                }
            } else {
                if inbox.showsWaiting && (inbox.approvals.waitingCount > 0 || !inbox.waitingWork.isEmpty) {
                    Section {
                        ForEach(inbox.approvals.live) { entryRow(.live($0)).tag(InboxStore.Selection.live($0.id)) }
                        ForEach(inbox.approvals.parked) { entryRow(.parked($0)).tag(InboxStore.Selection.parked($0.id)) }
                        ForEach(inbox.waitingWork) { entryRow(.suggestion($0)).tag(InboxStore.Selection.suggestion($0.id)) }
                    } header: { SectionLabel("Waiting for you") }
                }
                if inbox.showsDelivered && !inbox.habits.isEmpty {
                    Section {
                        ForEach(inbox.habits) { entryRow(.habit($0)).tag(InboxStore.Selection.habit($0.id)) }
                    } header: { SectionLabel("Schedule suggestions") }
                }
                if inbox.showsDelivered && !inbox.offers.isEmpty {
                    Section {
                        ForEach(inbox.offers) { entryRow(.suggestion($0)).tag(InboxStore.Selection.suggestion($0.id)) }
                    } header: { SectionLabel("Suggestions") }
                }
                if inbox.showsDelivered && !inbox.items.isEmpty {
                    Section {
                        ForEach(inbox.items) { entryRow(.delivered($0)).tag(InboxStore.Selection.delivered($0.id)) }
                    } header: { SectionLabel("Delivered") }
                }
            }
        }
        .listStyle(.inset).scrollContentBackground(.hidden)
    }

    private func entryRow(_ entry: InboxEntry) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            switch entry {
            case .live(let r):
                row(title: r.summary, summary: r.reason ?? r.detail, time: nil, dot: theme.waitingMark, tainted: r.tainted)
            case .parked(let p):
                row(title: p.summary, summary: ParkedCopy.from(p), time: Fmt.relative(p.timestamp), dot: theme.waitingMark, tainted: p.tainted)
            case .suggestion(let s):
                row(title: s.title, summary: s.isWaiting ? "A step needs your approval" : s.why, time: Fmt.relative(s.timestamp),
                    dot: s.isWaiting ? theme.waitingMark : s.status == "new" ? theme.accent : nil)
            case .habit(let proposal):
                row(title: proposal.title, summary: proposal.prompt, time: nil, dot: theme.accent)
            case .delivered(let i):
                row(title: i.title, summary: i.body, time: Fmt.relative(i.timestamp), dot: i.read ? nil : theme.accent)
            case .followUp(let f):
                row(title: f.what, summary: f.who, time: f.dueText, dot: f.isDue ? theme.waitingMark : nil, tainted: true)
            }
            if inbox.byDecision {
                Text(entry.choice.reason).font(HeronFont.sub).foregroundStyle(theme.ink2)
                    .fixedSize(horizontal: false, vertical: true).padding(.leading, 8 + Spacing.s2)
            }
        }
    }

    private func row(title: String, summary: String, time: String?, dot: Color?, tainted: Bool = false) -> some View {
        HStack(alignment: .top, spacing: Spacing.s2) {
            Circle().fill(dot ?? .clear).frame(width: 8, height: 8).padding(.top, 6).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(HeronFont.body.weight(.semibold)).foregroundStyle(theme.ink).lineLimit(1)
                Text(summary).font(HeronFont.callout).foregroundStyle(theme.ink2).lineLimit(1)
                if tainted { OutsideContentChip() }
            }
            Spacer(minLength: 0)
            if let time { Text(time).font(HeronFont.sub).foregroundStyle(theme.ink3) }
        }
        .padding(.vertical, 2)
    }

    /// The detail pane is its own page area beside the list, so it gets its own single `HScroll` (parked
    /// approvals, suggestions, delivered items). A live approval is the approval sheet, which scrolls its own
    /// details and keeps its buttons visible, so it is not wrapped again.
    @ViewBuilder private var detail: some View {
        switch inbox.selection {
        case .parked(let id):
            if let p = inbox.approvals.parked.first(where: { $0.id == id }) { HScroll { ParkedApprovalCard(item: p, model: model).padding(Spacing.s6) } } else { placeholder }
        case .live(let id):
            if let r = inbox.approvals.live.first(where: { $0.id == id }) {
                ApprovalSheetView(request: r, avatarStyle: model.preferences.avatarStyle, agentName: model.agentName, passwords: model.passwords) { decision in
                    Task { await inbox.approvals.answer(r, decision) }
                }.padding(Spacing.s6)
            } else { placeholder }
        case .suggestion(let id):
            if let s = inbox.suggestions.first(where: { $0.id == id }) { HScroll { suggestionDetail(s) } } else { placeholder }
        case .habit(let id):
            if inbox.showsDelivered, let proposal = inbox.habits.first(where: { $0.id == id }) {
                HScroll { habitDetail(proposal) }
            } else { placeholder }
        case .delivered(let id):
            if let i = inbox.items.first(where: { $0.id == id }) {
                HScroll {
                    VStack(alignment: .leading, spacing: Spacing.s3) {
                        Text(i.title).font(HeronFont.title2).foregroundStyle(theme.ink)
                        Text(i.body).foregroundStyle(theme.ink)
                    }.padding(Spacing.s6).textSelection(.enabled)
                }
            } else { placeholder }
        case .followUp(let id):
            if let f = openFollowUps.first(where: { $0.id == id && $0.quietUntil == nil }) {
                HScroll { FollowUpCard(model: model, store: model.followUps, item: f, compact: true).padding(Spacing.s4) }
            } else { placeholder }
        case nil: placeholder
        }
    }

    private var placeholder: some View {
        Text("Choose something from the list.").foregroundStyle(theme.ink3).frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func habitDetail(_ proposal: HabitProposal) -> some View {
        VStack(alignment: .leading, spacing: Spacing.s4) {
            Text(proposal.title).font(HeronFont.title2).foregroundStyle(theme.ink)
            Text(verbatim: proposal.prompt).foregroundStyle(theme.ink).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            Text("\(model.agentName) can do this every day at 9 AM. Confirm saves the job in Schedules. It stays off until you turn it on.")
                .foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
            Text("Dismiss stops future suggestions for this request.")
                .font(HeronFont.callout).foregroundStyle(theme.ink2)
            HStack {
                Button("Dismiss") { Task { await inbox.answerHabit(proposal, .dismiss) } }
                    .buttonStyle(HButtonStyle(.secondary))
                Button("Confirm") { Task { await inbox.answerHabit(proposal, .confirm) } }
                    .buttonStyle(HButtonStyle(.primary))
                if inbox.answeringHabit == proposal.id { ProgressView().controlSize(.small) }
            }
            .disabled(inbox.habitBusy)
        }.padding(Spacing.s6)
    }

    private func suggestionDetail(_ s: Suggestion) -> some View {
        VStack(alignment: .leading, spacing: Spacing.s4) {
            Text(s.title).font(HeronFont.title2).foregroundStyle(theme.ink)
            Text(s.why).foregroundStyle(theme.ink2)
            ForEach(Array(s.evidence.enumerated()), id: \.offset) { _, line in
                Label(line, systemImage: "doc.text.magnifyingglass").font(HeronFont.callout).foregroundStyle(theme.ink2)
            }
            if let brief = s.brief {
                VStack(alignment: .leading, spacing: Spacing.s1) {
                    SectionLabel("What it will do")
                    Text(brief).foregroundStyle(theme.ink).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }
            }
            if let error = inbox.answerError {
                Text(error).font(HeronFont.callout).foregroundStyle(theme.danger).fixedSize(horizontal: false, vertical: true)
            }
            if s.isWaiting {
                Text("Heron started this. A step needs your approval, so it is not done yet.")
                    .foregroundStyle(theme.ink).fixedSize(horizontal: false, vertical: true)
                HStack {
                    if let session = s.sessionID {
                        Button("Open the conversation") { Task { await model.openConversation(session) } }.buttonStyle(HButtonStyle(.secondary))
                        if let step = inbox.approvals.parked.first(where: { $0.sessionID == session }) {
                            Button("Review the step") { inbox.selection = .parked(step.id) }.buttonStyle(HButtonStyle(.primary))
                        }
                    }
                }
            } else {
                HStack {
                    DeclineOfferMenu(suggestion: s) { a in Task { await inbox.answer(s, a) } }
                    Button(s.cardClass == "direct" ? "Got it" : "Do it") { Task { await model.approve(s, open: true) } }
                        .buttonStyle(HButtonStyle(.primary))
                }
            }
        }.padding(Spacing.s6)
    }
}

/// Everything about one approval nobody was there to answer, and the buttons that answer it. Inbox and the recap share it, so
/// neither can show less of it than the other.
struct ParkedApprovalCard: View {
    let item: ParkedApproval
    let model: AppModel
    /// Answers it in place of the approvals list, where the page keeps track of the answer.
    var onAnswer: ((ParkedAction) -> Void)?
    @Environment(\.heronTheme) private var theme
    /// The request whose "Always allow" was pressed once: it says what that opens, and asks again.
    @State private var confirmingID: ParkedApproval.ID?
    /// The one that has been asked about for a moment. Before that, a second click of the same press answers nothing for good.
    @State private var settledID: ParkedApproval.ID?

    var body: some View {
        let request = item.asRequest
        VStack(alignment: .leading, spacing: Spacing.s4) {
            HStack(alignment: .firstTextBaseline, spacing: Spacing.s2) {
                Text(ApprovalCopy.title(request)).font(HeronFont.title2).foregroundStyle(theme.ink)
                if item.tainted { OutsideContentChip() }
            }
            Text(verbatim: ParkedCopy.why(item))
                .foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
            Text(item.detail.isEmpty ? item.summary : item.detail).font(HeronFont.mono).foregroundStyle(theme.ink)
                .frame(maxWidth: .infinity, alignment: .leading).padding(Spacing.s3)
                .background(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).fill(theme.raised)).textSelection(.enabled)
            ApprovalCardFacts(tool: item.tool, summary: item.summary, detail: item.detail, risk: item.risk, tainted: item.tainted)
            VStack(alignment: .leading, spacing: Spacing.s2) {
                ForEach(Array(ApprovalCopy.impact(request).enumerated()), id: \.offset) { _, line in
                    Label(line.text, systemImage: line.symbol).foregroundStyle(theme.ink)
                }
                if ApprovalCopy.isIncomplete(request) { Label(ApprovalCopy.incompleteLine, systemImage: "scissors").foregroundStyle(theme.danger) }
                if item.tainted {
                    Label(ApprovalCopy.taintedLine(request), systemImage: "globe").foregroundStyle(theme.outside)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if let text = item.alwaysText, confirmingID == item.id {
                if let choice = item.siteChoice {
                    AlwaysSiteWarning(choice: choice, anyText: text, onSite: { confirm(.alwaysSite) }, onAny: { confirm(.always) })
                    Button("Go back") { confirmingID = nil }.buttonStyle(HButtonStyle(.secondary))
                } else {
                    AlwaysWarning(text: text)
                    HStack {
                        Button("Go back") { confirmingID = nil }.buttonStyle(HButtonStyle(.secondary))
                        Button("Yes, always allow") { confirm(.always) }.buttonStyle(HButtonStyle(.danger))
                    }
                }
            }
            HStack {
                Button("Dismiss") { answer(.dismiss) }.buttonStyle(HButtonStyle(.secondary))
                if item.alwaysText != nil, confirmingID != item.id {
                    Button("Always allow…") { confirmingID = item.id }.buttonStyle(HButtonStyle(.secondary))
                }
                Button(approveTitle) { answer(.approve) }
                    .buttonStyle(HButtonStyle(item.isHighRisk ? .danger : .primary))
                Button {
                    Task {
                        // Opened from Inbox, a recap that still waits to be read stays unread.
                        if model.recap.isOpen { await model.recap.close() }
                        await model.openConversation(item.sessionID)
                    }
                } label: { Text(verbatim: ParkedCopy.openTitle(item)) }.buttonStyle(HButtonStyle(.link))
            }
            Text(ParkedCopy.footer(item))
                .font(HeronFont.callout).foregroundStyle(theme.ink3)
        }
        .task(id: confirmingID) {
            settledID = nil
            guard let asked = confirmingID else { return }
            try? await Task.sleep(for: .seconds(1))
            if !Task.isCancelled { settledID = asked }
        }
    }

    private func confirm(_ action: ParkedAction) {
        if settledID == item.id { answer(action) }
    }

    private func answer(_ action: ParkedAction) {
        if let onAnswer { onAnswer(action) } else { Task { await model.approvals.answerParked(item, action) } }
    }

    private var approveTitle: String {
        let name = ApprovalCopy.primaryTitle(item.asRequest)
        return name == "Allow" ? "Approve" : "Approve and \(name.lowercased())"
    }
}

// MARK: Memory

struct MemoryView: View {
    @Bindable var model: AppModel
    @Environment(\.heronTheme) private var theme
    @Environment(\.openSettings) private var openSettings
    @State private var explanationID: Int?
    @State private var showsExplanation = false
    @State private var editing: Memory?
    @State private var draft = ""
    @State private var savingEdit = false
    @State private var reviewing = false
    @State private var selectedMemory: Memory?
    @FocusState private var searchFocused: Bool

    private var memory: MemoryStore { model.memory }

    var body: some View {
        if model.standIn.isOpen { StandInView(model: model) } else { memories }
    }

    private var memories: some View {
        VStack(spacing: 0) {
            ScreenScaffold(loading: memory.loadState.isLoading, failure: memory.loadState.failureText,
                           isEmpty: memory.isFirstUse || memory.noResults,
                           empty: emptyState) {
                VStack(alignment: .leading, spacing: Spacing.s5) {
                    VStack(alignment: .leading, spacing: Spacing.s2) {
                        Text("What \(model.agentName) knows about you").font(HeronFont.title).foregroundStyle(theme.ink).accessibilityAddTraits(.isHeader)
                        Text("Facts are saved on this Mac. Your AI provider may receive confirmed facts with your question. Use Review to renew expired facts or check new ones.")
                            .foregroundStyle(theme.ink2)
                        Button("How well I know you") { model.standIn.isOpen = true }
                            .buttonStyle(HButtonStyle(.link))
                            .help("See how often \(model.agentName) guesses what you answer.")
                    }
                    controls
                    if !memory.toCheck.isEmpty { section("To check", memory.toCheck, checking: true) }
                    if !memory.confirmed.isEmpty { section("Confirmed", memory.confirmed, checking: false) }
                }
            }
            if let editing, !savingEdit, !memory.loadState.isLoading, !memory.canSaveEdit(editing) {
                MemoryDraftRecovery(text: $draft) { self.editing = nil }
                    .padding(Spacing.s4)
            }
            if let message = memory.actionError {
                Text(message).font(HeronFont.callout).foregroundStyle(theme.danger)
                    .fixedSize(horizontal: false, vertical: true).padding(Spacing.s3)
            }
            if let m = memory.lastForgotten {
                HStack {
                    Text("Forgot “\(m.content.prefix(40))”").foregroundStyle(theme.ink)
                    Spacer()
                    Button("Undo") { Task { await memory.undoForget() } }.buttonStyle(HButtonStyle(.link))
                }
                .padding(Spacing.s3).background(theme.raised).transition(.opacity)
                .task(id: [m.id, memory.failedUndos]) {
                    do { try await Task.sleep(for: .seconds(5)) } catch { return }
                    memory.clearUndo()
                }
            }
        }
        .sheet(isPresented: $reviewing, onDismiss: {
            model.memoryReview.close()
            Task { await memory.load() }
        }) {
            MemoryReviewView(store: model.memoryReview, agentName: model.agentName, onDone: { reviewing = false })
        }
        .sheet(item: $selectedMemory) { entry in
            MemoryImpactSheet(memory: entry, client: memory.client) { action in
                Task { await memory.applied(action, to: entry) }
            }
        }
        .task(id: memory.memories.compactMap(\.validUntil).min()) {
            guard let until = memory.memories.compactMap(\.validUntil).min() else { return }
            do { try await Task.sleep(for: .seconds(max(0, until.timeIntervalSinceNow))) } catch { return }
            await memory.load()
        }
    }

    @ViewBuilder private var emptyState: some View {
        if memory.noResults {
            EmptyStateView(title: "No memories match “\(memory.query)”", text: "Try a shorter word, or clear the search.",
                           actionTitle: "Clear search") { Task { await memory.clearSearch() } }
        } else {
            VStack {
                EmptyStateView(title: "No active memories",
                               text: "Share preferences or review any facts that have reached their end date.",
                               actionTitle: "Tell \(model.agentName) about you") { model.openSettings(.heron); openSettings() }
                Button("Review expired memories…") {
                    model.memoryReview.scope = .expired
                    reviewing = true
                }
                .buttonStyle(HButtonStyle(.secondary))
                Button("How well I know you") { model.standIn.isOpen = true }.buttonStyle(HButtonStyle(.link))
            }
        }
    }

    /// One row, or two where the window is too narrow for one.
    private var controls: some View {
        ViewThatFits(in: .horizontal) {
            HStack { filterPicker; searchAndReview }
            VStack(alignment: .leading, spacing: Spacing.s2) {
                filterPicker
                HStack { searchAndReview }
            }
        }
    }

    private var filterPicker: some View {
        Picker("Filter", selection: Bindable(memory).filter) {
            ForEach(MemoryStore.Filter.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }.pickerStyle(.segmented).labelsHidden()
    }

    @ViewBuilder private var searchAndReview: some View {
        HStack(spacing: Spacing.s1) {
            Image(systemName: "magnifyingglass").foregroundStyle(theme.ink3)
            TextField("Search", text: Bindable(memory).query).textFieldStyle(.plain).focused($searchFocused)
                .onSubmit { Task { await memory.load() } }
                .accessibilityLabel("Search memories")
        }
        .padding(6).frame(width: 180)
        .background(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).fill(theme.raised))
        Button("Search") { searchFocused = true }.keyboardShortcut("f", modifiers: .command).opacity(0).frame(width: 0)
        Button(memory.unconfirmedCount > 0 ? "Review \(memory.unconfirmedCount) waiting…" : "Review…") { reviewing = true }
            .buttonStyle(HButtonStyle(.secondary))
            .help("Review each memory \(model.agentName) keeps. Confirm, reword or forget it.")
    }

    private func section(_ title: String, _ items: [Memory], checking: Bool) -> some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            SectionLabel(title)
            RowGroup {
                ForEach(Array(items.enumerated()), id: \.element.id) { i, m in
                    if i > 0 { RowDivider() }
                    memoryRow(m, checking: checking)
                }
            }
        }
    }

    private func memoryRow(_ m: Memory, checking: Bool) -> some View {
        VStack(alignment: .leading, spacing: Spacing.s1) {
            if let original = editing, m.canApplyEdit(from: original) {
                TextField("Memory", text: $draft, axis: .vertical).textFieldStyle(.roundedBorder)
                    .disabled(savingEdit)
                HStack {
                    Button("Save") {
                        guard !savingEdit else { return }
                        savingEdit = true
                        Task {
                            defer { savingEdit = false }
                            if await memory.edit(original, content: draft) { editing = nil }
                        }
                    }.buttonStyle(HButtonStyle(.primary)).disabled(memory.loadState.isLoading)
                    Button("Cancel") { editing = nil }.buttonStyle(HButtonStyle(.secondary))
                }
                .disabled(savingEdit)
            } else {
                Text(m.content).foregroundStyle(theme.ink).fixedSize(horizontal: false, vertical: true)
                if let until = m.validUntil {
                    Text("Valid through \(until.addingTimeInterval(-1).formatted(date: .long, time: .omitted))")
                        .font(HeronFont.sub).foregroundStyle(theme.ink2)
                }
                if checking, let old = m.corrects {
                    Text("Confirming replaces “\(old)”").font(HeronFont.sub).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: Spacing.s2) {
                    if checking { HTag("Not used until you confirm", tone: .waiting) }
                    Text(sourceLine(m, checking: checking)).font(HeronFont.sub).foregroundStyle(theme.ink3)
                    Spacer()
                    if checking { Button("Confirm") { Task { await memory.confirm(m) } }.buttonStyle(HButtonStyle(.secondary)) }
                    Button("Why?") { explanationID = m.id; showsExplanation = true }
                    Button("Edit…") { draft = m.content; editing = m }.buttonStyle(HButtonStyle(.link)).disabled(editing != nil)
                    Button(checking ? "Forget…" : "End date or forget…") { selectedMemory = m }
                        .buttonStyle(HButtonStyle(.link))
                }
            }
        }
        .padding(.horizontal, Spacing.s4).padding(.vertical, 10)
        .sheet(isPresented: Binding(get: { showsExplanation && explanationID == m.id }, set: { showsExplanation = $0 })) {
            MemoryExplanationView(client: model.client, memoryID: m.id, agentName: model.agentName)
        }
    }

    private func sourceLine(_ m: Memory, checking: Bool) -> String {
        let source = MemoryReviewCopy.source(m, agentName: model.agentName)
        return checking ? "\(source) · \(m.kind) · \(Fmt.relative(m.createdAt))" : "\(source) · used \(m.uses) time\(m.uses == 1 ? "" : "s")"
    }
}

// MARK: Tasks

struct TasksView: View {
    @Bindable var model: AppModel
    @Environment(\.heronTheme) private var theme
    @State private var showDone = false
    @State private var planningTask: Int?
    @State private var showsPlan = false
    @State private var addingSlackTask = false

    private var tasks: TasksStore { model.tasks }

    var body: some View {
        ScreenScaffold(loading: tasks.loadState.isLoading, failure: tasks.loadState.failureText, isEmpty: tasks.tasks.isEmpty && tasks.loadState.isLoading,
                       empty: EmptyView()) {
            let now = Date()
            VStack(alignment: .leading, spacing: Spacing.s5) {
                if let problem = tasks.actionError {
                    Text(problem).font(HeronFont.callout).foregroundStyle(theme.danger).fixedSize(horizontal: false, vertical: true)
                }
                VStack(alignment: .leading, spacing: Spacing.s2) {
                    HStack {
                        SectionLabel("Yours")
                        Spacer()
                        Button("Add from Slack…") { addingSlackTask = true }.buttonStyle(HButtonStyle(.link))
                    }
                    RowGroup {
                        ForEach(Array(tasks.yours.enumerated()), id: \.element.id) { i, t in
                            if i > 0 { RowDivider() }
                            taskRow(t, now: now)
                            TaskArtifacts(taskID: t.id, model: model)
                        }
                        if !tasks.yours.isEmpty { RowDivider() }
                        HStack {
                            Image(systemName: "plus").foregroundStyle(theme.ink3)
                            TextField("Add a task", text: Bindable(tasks).newTitle).textFieldStyle(.plain)
                                .onSubmit { Task { await tasks.add() } }.accessibilityLabel("Add a task")
                        }.padding(.horizontal, Spacing.s4).padding(.vertical, 10)
                    }
                }
                if !tasks.heronDoing.isEmpty {
                    VStack(alignment: .leading, spacing: Spacing.s2) {
                        SectionLabel("\(model.agentName) is doing")
                        RowGroup {
                            ForEach(Array(tasks.heronDoing.enumerated()), id: \.element.id) { i, t in
                                if i > 0 { RowDivider() }
                                HStack {
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(t.title).foregroundStyle(theme.ink)
                                        if let p = t.progress { Text(p).font(HeronFont.callout).foregroundStyle(theme.ink2).monospacedDigit() }
                                    }
                                    Spacer()
                                    SlackTaskButton(task: t, model: model)
                                    HTag("Working", tone: .accent)
                                }.padding(.horizontal, Spacing.s4).padding(.vertical, 10)
                                TaskArtifacts(taskID: t.id, model: model)
                            }
                        }
                    }
                }
                if !tasks.doneThisWeek.isEmpty {
                    VStack(alignment: .leading, spacing: Spacing.s2) {
                        Button { showDone.toggle() } label: {
                            Label("Done this week (\(tasks.doneThisWeek.count))", systemImage: showDone ? "chevron.down" : "chevron.right")
                                .font(HeronFont.subLabel).foregroundStyle(theme.ink3)
                        }.buttonStyle(.plain)
                        if showDone {
                            RowGroup {
                                ForEach(Array(tasks.doneThisWeek.enumerated()), id: \.element.id) { i, t in
                                    if i > 0 { RowDivider() }
                                    HStack {
                                        Button { Task { await tasks.toggle(t) } } label: { Image(systemName: "checkmark.circle.fill").foregroundStyle(theme.ok) }
                                            .buttonStyle(.plain).accessibilityLabel("Mark \(t.title) as not done")
                                        Text(t.title).strikethrough().foregroundStyle(theme.ink3)
                                        Spacer()
                                        SlackTaskButton(task: t, model: model)
                                    }.padding(.horizontal, Spacing.s4).padding(.vertical, 10)
                                }
                            }
                        }
                    }
                }
            }
        }
        .sheet(isPresented: $addingSlackTask) { SlackTaskComposer(tasks: tasks) }
    }

    private func taskRow(_ t: TaskItem, now: Date) -> some View {
        let tag = DueTag.make(due: t.due, now: now)
        return HStack {
            Button { Task { await tasks.toggle(t) } } label: { Image(systemName: "circle").foregroundStyle(theme.ink3) }
                .buttonStyle(.plain).accessibilityLabel("Mark \(t.title) as done")
            Text(t.title).foregroundStyle(theme.ink)
            SlackTaskButton(task: t, model: model)
            Button("Plan…") { planningTask = t.id; showsPlan = true }
            Spacer()
            HTag(tag.title, tone: tag == .overdue ? .danger : tag == .today ? .accent : .neutral)
        }
        .padding(.horizontal, Spacing.s4).padding(.vertical, 10)
        .sheet(isPresented: Binding(get: { showsPlan && planningTask == t.id }, set: { showsPlan = $0 })) {
            SheetStore(model: model) { IntelligenceExecutionView(store: $0, taskID: t.id) }
        }
    }
}

// MARK: Schedules

struct SchedulesView: View {
    @Bindable var model: AppModel
    @Environment(\.heronTheme) private var theme
    @State private var showsRecipes = false
    @State private var showsTrigger = false
    @State private var showsPageWatch = false

    private var schedules: SchedulesStore { model.schedules }
    private var savedHabitID: Int? { schedules.schedules.first(where: { model.inbox.isSavedHabit($0) })?.id }

    var body: some View {
        VStack(spacing: 0) {
            header
            Rectangle().fill(theme.hairline).frame(height: 1)
            ScrollViewReader { proxy in
                content.onChange(of: savedHabitID, initial: true) { _, id in
                    if let id { proxy.scrollTo(id, anchor: .center) }
                }
            }
        }
        .sheet(isPresented: $showsTrigger, onDismiss: { Task { await schedules.load() } }) {
            IntelligenceTriggerView(client: model.client, agentName: model.agentName)
        }
        .sheet(isPresented: $showsPageWatch, onDismiss: { Task { await schedules.load() } }) {
            PageWatchSheet(client: model.client)
        }
        .sheet(isPresented: $showsRecipes, onDismiss: { Task { await schedules.load() } }) {
            RecipesView(store: model.recipes, onDone: { showsRecipes = false })
        }
    }

    private var header: some View {
        HStack {
            Spacer()
            Button("Watch a page…") { showsPageWatch = true }.help("Hear when a web page changes or a price drops.")
            Button("Event trigger…") { showsTrigger = true }
            Button("Recipes…") { showsRecipes = true }.help("Import a shared automation, or start from an example.")
        }
        .buttonStyle(HButtonStyle(.secondary))
        .padding(.horizontal, Spacing.s4).padding(.vertical, Spacing.s2)
    }

    var content: some View {
        ScreenScaffold(loading: schedules.loadState.isLoading, failure: schedules.loadState.failureText, isEmpty: schedules.schedules.isEmpty,
                       empty: EmptyStateView(title: "No schedules yet",
                                             text: "Have \(model.agentName) brief you every morning or watch for an email, without being asked each time.",
                                             actionTitle: "New schedule") { model.newSchedule() }) {
            VStack(alignment: .leading, spacing: Spacing.s5) {
                Text("Things \(model.agentName) does at a set time or when something happens, while Heron is running. Scheduled runs can read and search, and change nothing unless you allow more.")
                    .foregroundStyle(theme.ink2)
                if let problem = schedules.actionError {
                    Text(problem).font(HeronFont.callout).foregroundStyle(theme.danger).fixedSize(horizontal: false, vertical: true)
                }
                group("Active", schedules.active)
                if !schedules.pages.isEmpty {
                    VStack(alignment: .leading, spacing: Spacing.s2) {
                        SectionLabel("Web pages")
                        RowGroup {
                            ForEach(Array(schedules.pages.enumerated()), id: \.element.id) { i, s in
                                if i > 0 { RowDivider() }
                                if let page = s.page { PageWatchRow(model: model, schedule: s, page: page) }
                            }
                        }
                    }
                }
                group("Held", schedules.held)
            }
        }
    }

    @ViewBuilder private func group(_ title: String, _ items: [ScheduleItem]) -> some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: Spacing.s2) {
                SectionLabel(title)
                RowGroup {
                    ForEach(Array(items.enumerated()), id: \.element.id) { i, s in
                        if i > 0 { RowDivider() }
                        row(s).id(s.id)
                        if schedules.dryRunOpenID == s.id {
                            ScheduleDryRunView(schedules: schedules).padding(.horizontal, Spacing.s4).padding(.bottom, Spacing.s3)
                        }
                        if schedules.historyOpenID == s.id {
                            ScheduleHistoryView(model: model, schedule: s).padding(.horizontal, Spacing.s4).padding(.bottom, Spacing.s3)
                        }
                    }
                }
            }
        }
    }

    private func row(_ s: ScheduleItem) -> some View {
        HStack(alignment: .top, spacing: Spacing.s3) {
            VStack(alignment: .leading, spacing: 2) {
                Text(s.name).font(HeronFont.body.weight(.semibold)).foregroundStyle(theme.ink)
                if model.inbox.isSavedHabit(s) {
                    Text("Saved from Inbox · Off").font(HeronFont.callout).foregroundStyle(theme.ink2)
                }
                Text("\(s.trigger) · \(s.permissionsNote)").font(HeronFont.callout).foregroundStyle(theme.ink2)
                ScheduleModelPrivacy(schedule: s, schedules: schedules)
                if let held = s.heldReason { Text(held).font(HeronFont.callout).foregroundStyle(theme.waiting).fixedSize(horizontal: false, vertical: true) }
                HStack(spacing: Spacing.s3) {
                    if let last = s.lastRun { Text("Last: \(Fmt.relative(last))") }
                    if let next = s.nextRun { Text("Next: \(Fmt.format("EEE HH:mm", next))") }
                    if s.tokens > 0 { Text("\(Fmt.tokens(s.tokens)) tokens").monospacedDigit() }
                }.font(HeronFont.sub).foregroundStyle(theme.ink3)
            }
            Spacer()
            if s.hasSteps {
                Button(schedules.dryRunOpenID == s.id ? "Hide dry run" : "Dry run") { Task { await schedules.toggleDryRun(s) } }
                    .buttonStyle(HButtonStyle(.secondary))
                    .help("Shows what each step would do. Nothing runs, nothing is written and nothing is sent.")
            }
            Button(schedules.historyOpenID == s.id ? "Hide history" : "History") { Task { await schedules.toggleHistory(s) } }
                .buttonStyle(HButtonStyle(.secondary))
            if s.enabled {
                Button("Run now") { Task { await schedules.runNow(s) } }.buttonStyle(HButtonStyle(.secondary))
                Button("Pause") { Task { await schedules.setEnabled(s, false) } }.buttonStyle(HButtonStyle(.secondary))
            } else {
                Button("Turn on") { Task { await schedules.setEnabled(s, true) } }.buttonStyle(HButtonStyle(.secondary))
            }
        }
        .padding(.horizontal, Spacing.s4).padding(.vertical, 10)
        .accessibilityElement(children: .contain)
    }
}

/// Schedules › Dry run: what each step of a saved automation would do, and which would stop for the owner.
struct ScheduleDryRunView: View {
    let schedules: SchedulesStore
    @Environment(\.heronTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            SectionLabel("Dry run · nothing was done")
            if let error = schedules.dryRunError {
                Text(error).font(HeronFont.callout).foregroundStyle(theme.danger).fixedSize(horizontal: false, vertical: true)
            } else if let report = schedules.dryRun {
                Text(SchedulesStore.dryRunSummary(report)).font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
                RowGroup {
                    ForEach(report.steps) { step in
                        if step.id > 0 { RowDivider() }
                        row(step)
                    }
                }
            } else {
                Text("Working it out…").font(HeronFont.callout).foregroundStyle(theme.ink3)
            }
        }
    }

    private func row(_ step: ScheduleDryRunStep) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: Spacing.s2) {
                Text(step.stepID).font(HeronFont.mono).foregroundStyle(theme.ink3)
                Text(step.what).font(HeronFont.callout).foregroundStyle(step.decision == .refused ? theme.danger : theme.ink).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if step.decision == .asks { HTag("Asks you") }
                if !step.reached { HTag("Not reached") }
            }
            if let onlyIf = step.onlyIf { Text("Only if \(onlyIf)").font(HeronFont.sub).foregroundStyle(theme.ink3).fixedSize(horizontal: false, vertical: true) }
            if let input = step.input, !input.isEmpty { Text(input).font(HeronFont.mono).foregroundStyle(theme.ink2).lineLimit(3).textSelection(.enabled) }
        }
        .padding(.leading, CGFloat(step.depth) * Spacing.s4)
        .padding(.horizontal, Spacing.s4).padding(.vertical, 8)
        .accessibilityElement(children: .combine)
    }
}

/// Schedules › History: the recent runs of one schedule, each with the conversation it wrote to.
struct ScheduleHistoryView: View {
    @Bindable var model: AppModel
    let schedule: ScheduleItem
    @Environment(\.heronTheme) private var theme

    private var schedules: SchedulesStore { model.schedules }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            SectionLabel("History · \(schedule.name)")
            if schedules.isLoadingHistory(schedule.id) {
                Text("Loading runs…").font(HeronFont.callout).foregroundStyle(theme.ink3)
            } else if let error = schedules.historyError(for: schedule.id) {
                Text(error).font(HeronFont.callout).foregroundStyle(theme.danger)
            } else if schedules.history(for: schedule.id).isEmpty {
                Text("No runs yet.").font(HeronFont.callout).foregroundStyle(theme.ink3)
            } else {
                RowGroup {
                    ForEach(Array(schedules.history(for: schedule.id).enumerated()), id: \.element.id) { i, run in
                        if i > 0 { RowDivider() }
                        row(run)
                    }
                }
            }
        }
    }

    private func row(_ run: ScheduleRun) -> some View {
        HStack(alignment: .top, spacing: Spacing.s3) {
            VStack(alignment: .leading, spacing: 2) {
                Text("\(Fmt.format("EEE d MMM HH:mm", run.startedAt)) · \(run.statusLabel)").font(HeronFont.body).foregroundStyle(theme.ink)
                if !run.note.isEmpty { Text(run.note).font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true) }
                if run.tokens > 0 { Text("\(Fmt.tokens(run.tokens)) tokens").font(HeronFont.sub).foregroundStyle(theme.ink3).monospacedDigit() }
            }
            Spacer()
            if run.canOpenTranscript {
                Button(run.transcriptLabel) { Task { await model.openTranscript(of: run) } }.buttonStyle(HButtonStyle(.secondary))
            } else {
                Text(run.transcriptLabel).font(HeronFont.callout).foregroundStyle(theme.ink3)
            }
        }
        .padding(.horizontal, Spacing.s4).padding(.vertical, 10)
        .accessibilityElement(children: .combine)
    }
}

// MARK: Activity

struct ActivityView: View {
    @Bindable var model: AppModel
    @Environment(\.heronTheme) private var theme
    @State private var showsAskRules = false
    @State private var showsExecutions = false

    private var activity: ActivityStore { model.activity }

    private var filterPicker: some View {
        Picker("Filter", selection: Bindable(activity).filter) {
            ForEach(ActivityStore.Filter.allCases, id: \.self) { filter in
                Text(filter == .runs ? "\(model.agentName)'s runs" : filter.rawValue).tag(filter)
            }
        }.pickerStyle(.segmented).labelsHidden()
    }

    /// Words that are never broken: with larger text they take a row of their own.
    private var rules: some View {
        HStack {
            Button("Executions…") { showsExecutions = true }
            Button("Always ask…") { showsAskRules = true }
                .buttonStyle(HButtonStyle(.secondary))
                .help("Rules that make one action ask every time, in every mode.")
            if activity.logIntact == true { Label("Log intact", systemImage: "checkmark.seal").font(HeronFont.sub).foregroundStyle(theme.ok) }
            else if activity.logIntact == false { Label("Log was changed", systemImage: "exclamationmark.triangle").font(HeronFont.sub).foregroundStyle(theme.danger) }
        }
        .fixedSize()
    }

    var body: some View {
        VStack(spacing: 0) {
            ViewThatFits(in: .horizontal) {
                HStack {
                    filterPicker.frame(minWidth: HeronText.room(380), maxWidth: HeronText.room(440))
                    Spacer()
                    rules
                }
                VStack(alignment: .leading, spacing: Spacing.s2) {
                    filterPicker.frame(maxWidth: HeronText.room(440))
                    HStack { rules; Spacer(minLength: 0) }
                }
            }
            .padding(.horizontal, Spacing.s4).padding(.vertical, Spacing.s2)
            Rectangle().fill(theme.hairline).frame(height: 1)
            if activity.filter == .changes {
                ChangesTimeline(store: model.changes)
                    .task(id: activity.generation) { await model.changes.load() }
            } else {
                actions
            }
        }
        .task(id: activity.generation) { await activity.load() }
        .sheet(isPresented: $showsExecutions) { SheetStore(model: model) { IntelligenceExecutionView(store: $0) } }
        .sheet(isPresented: $showsAskRules) {
            AskRulesSheet(store: model.askRules, onDone: { showsAskRules = false })
        }
    }

    private var actions: some View {
            ScreenScaffold(loading: activity.loadState.isLoading, failure: activity.failure, isEmpty: activity.isEmpty,
                           empty: emptyState) {
                VStack(alignment: .leading, spacing: 0) {
                    if activity.filter == .network {
                        ForEach(activity.egress) { connectionRow($0) }
                    } else {
                        if !activity.visibleRuns.isEmpty {
                            SectionLabel("\(model.agentName)'s own runs").padding(.horizontal, Spacing.s4).padding(.top, Spacing.s3).padding(.bottom, Spacing.s1)
                            ForEach(activity.visibleRuns) { runRow($0) }
                        }
                        if activity.filter == .all, !activity.visibleRuns.isEmpty, !activity.entries.isEmpty {
                            SectionLabel("Every action").padding(.horizontal, Spacing.s4).padding(.top, Spacing.s4).padding(.bottom, Spacing.s1)
                        }
                        ForEach(Array(activity.entries.enumerated()), id: \.element.id) { index, entry in
                            timelineRow(entry, last: index == activity.entries.count - 1)
                        }
                    }
                }
            }
    }

    private var emptyState: EmptyStateView {
        switch activity.filter {
        case .network: EmptyStateView(title: "No connections yet", text: "Sites that tools connect to or are blocked from reaching appear here.")
        case .runs: EmptyStateView(title: "No runs yet", text: "Scheduled jobs, automations and work \(model.agentName) starts by itself are listed here.")
        case .all, .changes, .refused: EmptyStateView(title: "No activity yet", text: "Each action is listed here with its agent and who allowed it.")
        }
    }

    /// One run nobody typed for. Opens its whole conversation.
    private func runRow(_ run: SessionSummary) -> some View {
        Button { Task { await model.openConversation(run.id) } } label: {
            HStack(spacing: Spacing.s3) {
                Text(Fmt.format("d MMM HH:mm", run.updatedAt)).monospacedDigit().foregroundStyle(theme.ink3)
                Text(ActivityStore.runTitle(run)).foregroundStyle(theme.ink).lineLimit(1)
                Spacer(minLength: Spacing.s2)
                HTag(ActivityStore.runKind(run, agentName: model.agentName), tone: .neutral)
                Image(systemName: "chevron.right").font(HeronFont.sub).foregroundStyle(theme.ink3).accessibilityHidden(true)
            }
            .padding(.horizontal, Spacing.s4).padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("Opens the conversation")
    }

    private func connectionRow(_ e: EgressEntry) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Spacing.s3) {
            Text(Fmt.time(e.timestamp)).monospacedDigit().foregroundStyle(theme.ink3)
            VStack(alignment: .leading, spacing: 2) {
                Text(ActivityStore.egressDetail(e)).font(HeronFont.mono).foregroundStyle(theme.ink).lineLimit(1).truncationMode(.middle)
                Text(ActivityStore.egressSource(e)).font(HeronFont.sub).foregroundStyle(theme.ink2)
            }
            Spacer(minLength: Spacing.s2)
            HTag(e.isDenied ? "Blocked" : "Sent", tone: e.isDenied ? .danger : .neutral)
        }
        .padding(.horizontal, Spacing.s4)
        .padding(.vertical, 8)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(e.isDenied ? "Blocked" : "Sent") \(e.host). \(ActivityStore.egressSource(e)).")
    }

    private func timelineRow(_ entry: AuditEntry, last: Bool) -> some View {
        HStack(alignment: .top, spacing: Spacing.s3) {
            VStack(spacing: 0) {
                StepDot(state: StepState.audit(entry)).padding(.top, 6)
                if !last { Rectangle().fill(theme.hairline).frame(width: 1).frame(maxHeight: .infinity) }
            }
            .frame(width: 12)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: Spacing.s2) {
                    Text(Fmt.time(entry.timestamp)).monospacedDigit().foregroundStyle(theme.ink3)
                    Text(entry.agentName).font(HeronFont.body.weight(.semibold)).foregroundStyle(theme.ink)
                    if entry.tainted { OutsideContentChip() }
                    Spacer(minLength: Spacing.s2)
                    HTag(ActivityStore.decisionLabel(entry), tone: StepState.audit(entry).tone)
                }
                Text(ActivityStore.sentence(entry)).foregroundStyle(theme.ink).lineLimit(2)
                if !entry.result.isEmpty {
                    Text(entry.result).font(HeronFont.sub).foregroundStyle(theme.ink2).lineLimit(2)
                }
                if !entry.provider.isEmpty {
                    Text("\(entry.provider)\(entry.cliVersion.isEmpty ? "" : " \(entry.cliVersion)")").font(HeronFont.mono).foregroundStyle(theme.ink3)
                }
            }
        }
        .padding(.horizontal, Spacing.s4)
        .padding(.vertical, 8)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(entry.agentName). \(ActivityStore.sentence(entry)). \(ActivityStore.decisionLabel(entry)).\(entry.tainted ? " \(ApprovalCardCopy.outsideChip)." : "")")
    }
}

// MARK: Runs

struct RunsView: View {
    @Bindable var model: AppModel
    @Environment(\.heronTheme) private var theme

    private var runs: RunsStore { model.runs }

    var body: some View {
        Group {
            if let failure = runs.loadState.failureText, runs.runs.isEmpty {
                EmptyStateView(title: "Couldn't load this", text: failure)
            } else if runs.loadState.isLoading && runs.runs.isEmpty {
                SkeletonRows().frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            } else if runs.runs.isEmpty {
                EmptyStateView(title: "No runs yet", text: "Runs appear here with the files, memories, schedules and commands they changed.")
            } else {
                HStack(alignment: .top, spacing: 0) {
                    List(runs.runs, selection: Bindable(runs).selectedID) { run in
                        let state = StepState.run(run.status)
                        HStack(alignment: .top, spacing: Spacing.s2) {
                            StepDot(state: state).padding(.top, 6)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(run.title.isEmpty ? "Untitled run" : run.title).foregroundStyle(theme.ink).lineLimit(1)
                                HStack(spacing: Spacing.s2) {
                                    HTag(state.label, tone: state.tone)
                                    Text(Fmt.time(run.started)).font(HeronFont.sub).monospacedDigit().foregroundStyle(theme.ink3)
                                }
                            }
                        }
                        .tag(run.id)
                        .accessibilityElement(children: .combine)
                        .accessibilityLabel("\(run.title.isEmpty ? "Untitled run" : run.title), \(state.label)")
                    }
                    .frame(minWidth: 220, idealWidth: 260, maxWidth: 320)
                    detail
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .task { await runs.load() }
    }

    @ViewBuilder private var detail: some View {
        if let run = runs.selected {
            ScrollView {
                VStack(alignment: .leading, spacing: Spacing.s4) {
                    Text(run.title.isEmpty ? "Untitled run" : run.title).font(HeronFont.title3).foregroundStyle(theme.ink)
                    Text(run.id).font(HeronFont.mono).foregroundStyle(theme.ink3).textSelection(.enabled)
                    group("Files", run.files)
                    fileChanges(run)
                    group("Memories", run.memories)
                    group("Schedules", run.schedules)
                    group("Shell", run.shell)
                    if run.canUndoFiles {
                        Button("Undo file edits") { Task { await runs.undo(restoreAnyway: false) } }
                            .buttonStyle(HButtonStyle(.secondary))
                            .help("Puts this run's files back through the same undo as heron undo-run.")
                    }
                    if let confirm = runs.undoConfirm {
                        Button("Restore anyway") { Task { await runs.undo(restoreAnyway: true) } }
                            .buttonStyle(HButtonStyle(.secondary))
                            .help(confirm)
                    }
                    if let message = runs.undoMessage {
                        Text(message).font(HeronFont.sub).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(Spacing.s5)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        } else {
            Text("Select a run").foregroundStyle(theme.ink3).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    /// What the run did to each file, read from the run's saved copies, before the owner decides to undo.
    @ViewBuilder private func fileChanges(_ run: RunSummary) -> some View {
        Group {
            if !run.files.isEmpty {
                VStack(alignment: .leading, spacing: Spacing.s2) {
                    SectionLabel("What changed")
                    if runs.diffRunID != run.id {
                        Text("Loading the changes…").font(HeronFont.sub).foregroundStyle(theme.ink3)
                    } else if let failure = runs.diffFailure {
                        Text("Couldn't load the changes: \(failure)").font(HeronFont.sub).foregroundStyle(theme.ink2)
                            .fixedSize(horizontal: false, vertical: true)
                    } else if runs.diffs.isEmpty {
                        Text("No saved copies to compare for this run.").font(HeronFont.sub).foregroundStyle(theme.ink3)
                    } else {
                        ForEach(runs.diffs) { RunDiffCard(diff: $0) }
                    }
                }
            }
        }
        .task(id: run.id) { await runs.loadDiff() }
    }

    @ViewBuilder private func group(_ title: String, _ changes: [RunChange]) -> some View {
        if !changes.isEmpty {
            VStack(alignment: .leading, spacing: Spacing.s2) {
                SectionLabel(title)
                RowGroup {
                    ForEach(Array(changes.enumerated()), id: \.offset) { i, change in
                        if i > 0 { RowDivider() }
                        VStack(alignment: .leading, spacing: 2) {
                            Text(change.tool).font(HeronFont.subLabel).foregroundStyle(theme.ink3)
                            Text(change.summary).foregroundStyle(theme.ink).lineLimit(3)
                        }
                        .padding(.horizontal, Spacing.s4)
                        .padding(.vertical, 8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
        }
    }
}

/// One file's diff in the Runs screen: the path, the size of the change, then the lines in a monospaced,
/// selectable block that scrolls sideways for long lines. Removed lines are red, added lines green.
struct RunDiffCard: View {
    let diff: RunFileDiff
    @Environment(\.heronTheme) private var theme
    /// The tallest the line block gets before it scrolls.
    static let maxHeight: CGFloat = 320

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            HStack(alignment: .firstTextBaseline, spacing: Spacing.s2) {
                Text(diff.path).font(HeronFont.mono).foregroundStyle(theme.ink).lineLimit(1).truncationMode(.head)
                    .help(diff.path)
                Spacer(minLength: Spacing.s2)
                HTag(RunsStore.diffStat(diff), tone: .neutral)
            }
            if let note = diff.note {
                Text(note).font(HeronFont.sub).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
            }
            if !diff.lines.isEmpty {
                ScrollView([.vertical, .horizontal]) {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(diff.lines.enumerated()), id: \.offset) { _, line in
                            Text(line.isEmpty ? " " : line)
                                .font(HeronFont.mono)
                                .foregroundStyle(color(line))
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(background(line))
                        }
                    }
                    .padding(Spacing.s2)
                    .textSelection(.enabled)
                }
                .frame(maxHeight: Self.maxHeight)
                .background(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).fill(theme.raised))
                .accessibilityLabel("Changes to \(diff.path): \(diff.added) lines added, \(diff.removed) removed")
            }
            if diff.truncated {
                Text("Only the first part of this change is shown.").font(HeronFont.sub).foregroundStyle(theme.ink3)
            }
        }
        .padding(Spacing.s3)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: Radius.card, style: .continuous).fill(theme.surface))
        .overlay(RoundedRectangle(cornerRadius: Radius.card, style: .continuous).stroke(theme.cardBorder, lineWidth: theme.cardBorderWidth))
    }

    private func color(_ line: String) -> Color {
        if line.hasPrefix("@@") { return theme.ink3 }
        if line.hasPrefix("+") { return theme.ok }
        if line.hasPrefix("-") { return theme.danger }
        return theme.ink
    }

    private func background(_ line: String) -> Color {
        if line.hasPrefix("@@") { return .clear }
        if line.hasPrefix("+") { return theme.okSoft }
        if line.hasPrefix("-") { return theme.dangerSoft }
        return .clear
    }
}
