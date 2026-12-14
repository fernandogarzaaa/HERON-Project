import SwiftUI
import HeronCore

/// What the Activity screen shows beside its timeline: what is waiting for the owner, and what will
/// run next. Waiting items are answered here, through the same approval stores the sheet and the
/// Inbox use, so an answer here is the same answer as anywhere else.
enum ActivityOverview {
    /// The enabled schedules that have a next run, soonest first.
    static func upcoming(_ schedules: [ScheduleItem], limit: Int = 5) -> [ScheduleItem] {
        Array(schedules.filter { $0.enabled && $0.nextRun != nil }.sorted { ($0.nextRun ?? .distantFuture) < ($1.nextRun ?? .distantFuture) }.prefix(limit))
    }

    /// "Nothing is waiting for you." / "2 things are waiting for you."
    static func waitingLine(_ count: Int) -> String {
        switch count {
        case 0: "Nothing is waiting for you."
        case 1: "One thing is waiting for you."
        default: "\(count) things are waiting for you."
        }
    }
}

struct ActivitySidePane: View {
    @Bindable var model: AppModel
    @Environment(\.heronTheme) private var theme

    private var approvals: ApprovalsStore { model.approvals }

    var body: some View {
        HScroll {
            VStack(alignment: .leading, spacing: Spacing.s5) {
                waiting
                scheduled
            }
            .padding(Spacing.s4)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .task {
            await approvals.load()
            await model.schedules.load()
        }
    }

    // MARK: Waiting for you

    private var waiting: some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            SectionLabel("Waiting for you")
            Text(ActivityOverview.waitingLine(approvals.waitingCount)).font(HeronFont.callout).foregroundStyle(theme.ink2)
            if let error = approvals.error {
                Text(error).font(HeronFont.sub).foregroundStyle(theme.danger).fixedSize(horizontal: false, vertical: true)
            }
            if approvals.waitingCount > 0 {
                RowGroup {
                    ForEach(Array(approvals.live.enumerated()), id: \.element.id) { i, r in
                        if i > 0 { RowDivider() }
                        liveRow(r)
                    }
                    ForEach(Array(approvals.parked.enumerated()), id: \.element.id) { i, p in
                        if i > 0 || !approvals.live.isEmpty { RowDivider() }
                        parkedRow(p)
                    }
                }
            }
        }
    }

    /// A live approval: a run is waiting on it now. "Details" opens the full sheet in the Inbox, with
    /// the choice of how long to allow it.
    private func liveRow(_ r: ApprovalRequest) -> some View {
        VStack(alignment: .leading, spacing: Spacing.s1) {
            Text(ApprovalCopy.title(r)).font(HeronFont.body.weight(.semibold)).foregroundStyle(theme.ink)
            Text(r.detail.isEmpty ? r.summary : r.detail).font(HeronFont.mono).foregroundStyle(theme.ink2).lineLimit(4).textSelection(.enabled)
            if r.tainted { OutsideContentChip() }
            HStack(spacing: Spacing.s2) {
                Button("Details") {
                    model.inbox.selection = .live(r.id)
                    model.go(.inbox)
                }.buttonStyle(HButtonStyle(.link))
                Spacer(minLength: 0)
                Button("Don't allow") { Task { await approvals.answer(r, .deny) } }.buttonStyle(HButtonStyle(.secondary))
                Button(ApprovalCopy.primaryTitle(r) == "Allow" ? "Allow once" : ApprovalCopy.primaryTitle(r)) {
                    Task { await approvals.answer(r, .once) }
                }
                .buttonStyle(HButtonStyle(r.isHighRisk ? .danger : .primary))
            }
        }
        .padding(.horizontal, Spacing.s3).padding(.vertical, Spacing.s2)
        .accessibilityElement(children: .contain)
    }

    /// A parked approval: the run carried on without it. Approving runs that one step now.
    private func parkedRow(_ p: ParkedApproval) -> some View {
        VStack(alignment: .leading, spacing: Spacing.s1) {
            Text(ApprovalCopy.title(p.asRequest)).font(HeronFont.body.weight(.semibold)).foregroundStyle(theme.ink)
            Text(p.detail.isEmpty ? p.summary : p.detail).font(HeronFont.mono).foregroundStyle(theme.ink2).lineLimit(4).textSelection(.enabled)
            Text("From “\(p.origin)” · \(Fmt.relative(p.timestamp))").font(HeronFont.sub).foregroundStyle(theme.ink3)
            if p.tainted { OutsideContentChip() }
            HStack(spacing: Spacing.s2) {
                Spacer(minLength: 0)
                Button("Dismiss") { Task { await approvals.answerParked(p, .dismiss) } }.buttonStyle(HButtonStyle(.secondary))
                Button("Approve") { Task { await approvals.answerParked(p, .approve) } }
                    .buttonStyle(HButtonStyle(p.isHighRisk ? .danger : .primary))
                    .help("Runs this one step now, with the job's permissions.")
            }
        }
        .padding(.horizontal, Spacing.s3).padding(.vertical, Spacing.s2)
        .accessibilityElement(children: .contain)
    }

    // MARK: Scheduled

    private var scheduled: some View {
        let next = ActivityOverview.upcoming(model.schedules.schedules)
        return VStack(alignment: .leading, spacing: Spacing.s2) {
            HStack {
                SectionLabel("Scheduled")
                Spacer()
                Button("All schedules") { model.go(.schedules) }.buttonStyle(HButtonStyle(.link))
            }
            if next.isEmpty {
                Text("Nothing is scheduled to run.").font(HeronFont.callout).foregroundStyle(theme.ink2)
            } else {
                RowGroup {
                    ForEach(Array(next.enumerated()), id: \.element.id) { i, s in
                        if i > 0 { RowDivider() }
                        HStack(alignment: .firstTextBaseline, spacing: Spacing.s2) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(s.name).foregroundStyle(theme.ink).lineLimit(1)
                                Text(s.permissionsNote).font(HeronFont.sub).foregroundStyle(theme.ink3).lineLimit(1)
                            }
                            Spacer(minLength: Spacing.s2)
                            if let when = s.nextRun {
                                Text(Fmt.format("EEE HH:mm", when)).font(HeronFont.sub).monospacedDigit().foregroundStyle(theme.ink2)
                            }
                        }
                        .padding(.horizontal, Spacing.s3).padding(.vertical, Spacing.s2)
                        .accessibilityElement(children: .combine)
                    }
                }
            }
        }
    }
}
