import SwiftUI
import HeronCore

/// Sensed limitations, the candidates Heron drafted from them, and the upgrades that landed or rolled back.
/// Also the Memory & Evolution studio: timelines, proposals, revisions, scorecards, and desktop passes.
struct EvolutionView: View {
    @Bindable var model: AppModel
    @Environment(\.heronTheme) private var theme
    @State private var rollback: SkillEvolutionRevision?
    @State private var keepChoices: [String: Int64] = [:]

    private var store: EvolutionStore { model.evolution }

    var body: some View {
        ScreenScaffold(loading: store.loadState.isLoading, failure: store.loadState.failureText,
                       isEmpty: false,
                       empty: EmptyStateView(title: "Nothing to evolve yet", text: "When Heron hits a limit it can't get past, it shows up here with a diagnosis. You accept it on this Mac.")) {
            VStack(alignment: .leading, spacing: Spacing.s5) {
                if !store.progress.isEmpty {
                    Text(store.progress).font(HeronFont.callout).foregroundStyle(theme.ink2)
                }
                if let error = store.studioLoadError ?? store.actionError {
                    Text(error).font(HeronFont.callout).foregroundStyle(theme.danger).fixedSize(horizontal: false, vertical: true)
                }
                if !store.studioNote.isEmpty {
                    Text(store.studioNote).font(HeronFont.callout).foregroundStyle(theme.ok)
                }
                studioControls
                if store.signals.isEmpty && store.candidates.isEmpty && store.history.isEmpty && store.studioIsEmpty {
                    Text("Nothing on the timeline yet. Use the desktop controls to look over waiting memories or propose skills.")
                        .font(HeronFont.callout).foregroundStyle(theme.ink3)
                }
                timeline
                proposals
                revisionsAndScorecards
                section("Sensed limitations") { signals }
                section("Evolution candidates") { candidates }
                section("History") { history }
            }
        }
        .task { await store.load() }
        .confirmationDialog("Roll back this skill revision?", isPresented: Binding(get: { rollback != nil }, set: { if !$0 { rollback = nil } }), titleVisibility: .visible) {
            Button("Roll back", role: .destructive) {
                if let revision = rollback { Task { await store.rollback(revision) } }
                rollback = nil
            }
            Button("Cancel", role: .cancel) { rollback = nil }
        } message: {
            Text("The previous skill text comes back. A newer revision of the same skill has to be rolled back first.")
        }
    }

    private var studioControls: some View {
        section("Desktop controls") {
            VStack(alignment: .leading, spacing: Spacing.s3) {
                Text("Idle pass, consolidation, distillation, and starting a run stay on this Mac.")
                    .font(HeronFont.sub).foregroundStyle(theme.ink3)
                HStack(spacing: Spacing.s2) {
                    controlButton("Idle pass", busy: "idle-pass") { await store.runIdlePass() }
                    controlButton("Consolidate", busy: "consolidate") { await store.runConsolidate() }
                    controlButton("Distill", busy: "distill") { await store.runDistill() }
                    Spacer()
                    Button("Refresh") { Task { await store.refresh() } }
                        .buttonStyle(HButtonStyle(.secondary))
                        .disabled(store.inFlight != nil)
                }
                HStack(spacing: Spacing.s2) {
                    TextField("Goal for a persistent run", text: Bindable(store).organismGoal)
                        .textFieldStyle(.roundedBorder)
                    controlButton("Start run", busy: "organism") { await store.startOrganismRun() }
                }
                if !store.organismRuns.isEmpty {
                    ForEach(Array(store.organismRuns.prefix(5))) { run in
                        Text("\(run.goal.isEmpty ? run.id : run.goal) · \(run.status)")
                            .font(HeronFont.sub).foregroundStyle(theme.ink3)
                    }
                }
            }
            .heronCard()
        }
    }

    private var timeline: some View {
        section("Memory & Evolution timeline") {
            Picker("Filter", selection: Bindable(store).timelineFilter) {
                ForEach(TimelineStudioFilter.allCases) { filter in
                    Text(filter.title).tag(filter)
                }
            }
            .pickerStyle(.segmented)
            .frame(maxWidth: 320)
            if store.filteredTimeline.isEmpty {
                Text("No timeline events yet.").foregroundStyle(theme.ink3)
            }
            ForEach(store.filteredTimeline) { item in
                VStack(alignment: .leading, spacing: Spacing.s1) {
                    HStack {
                        Text(item.title.isEmpty ? item.kind : item.title).foregroundStyle(theme.ink).fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: Spacing.s2)
                        Text(Fmt.relative(Date(timeIntervalSince1970: TimeInterval(item.at)))).font(HeronFont.sub).foregroundStyle(theme.ink3)
                    }
                    Text("\(label(item.kind)) · \(item.status)").font(HeronFont.sub).foregroundStyle(theme.ink3)
                    if item.tainted { badge("Outside content", color: theme.outside, soft: theme.outsideSoft) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .heronCard()
            }
        }
    }

    private var proposals: some View {
        section("Proposals") {
            if store.memoryProposals.isEmpty && store.skillProposals.isEmpty {
                Text("No proposals waiting.").foregroundStyle(theme.ink3)
            }
            ForEach(store.memoryProposals) { proposal in
                memoryProposalCard(proposal)
            }
            ForEach(store.skillProposals) { proposal in
                proposalCard(title: proposal.title.isEmpty ? proposal.name : proposal.title, meta: "\(proposal.kind) · \(proposal.status)", diff: proposal.diff, rationale: proposal.body, pending: proposal.isPending, tainted: proposal.originTainted, id: proposal.id) {
                    Task { await store.approveSkill(proposal) }
                } reject: {
                    Task { await store.rejectSkill(proposal) }
                }
            }
        }
    }

    private var revisionsAndScorecards: some View {
        VStack(alignment: .leading, spacing: Spacing.s5) {
            section("Revisions") {
                if store.revisions.isEmpty {
                    Text("No skill revisions yet.").foregroundStyle(theme.ink3)
                }
                ForEach(store.revisions) { revision in
                    VStack(alignment: .leading, spacing: Spacing.s2) {
                        HStack {
                            Text(revision.name).font(HeronFont.title3).foregroundStyle(theme.ink)
                            Spacer()
                            Text(revision.isRolledBack ? "Rolled back" : "Applied").font(HeronFont.sub).foregroundStyle(revision.isRolledBack ? theme.danger : theme.ink3)
                        }
                        if !revision.diff.isEmpty { DiffBlock(diff: revision.diff) }
                        if !revision.isRolledBack {
                            Button(store.inFlight == revision.id ? "Rolling back…" : "Rollback") { rollback = revision }
                                .buttonStyle(HButtonStyle(.secondary))
                                .disabled(store.inFlight != nil)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .heronCard()
                }
            }
            section("Scorecards") {
                if store.scorecards.isEmpty {
                    Text("No scorecards yet.").foregroundStyle(theme.ink3)
                }
                ForEach(store.scorecards) { card in
                    VStack(alignment: .leading, spacing: Spacing.s1) {
                        Text(card.name).foregroundStyle(theme.ink)
                        Text("Uses \(card.uses) · passed \(card.doneCheckPass) · failed \(card.doneCheckFail) · undo \(card.undoCount)")
                            .font(HeronFont.sub).foregroundStyle(theme.ink3)
                        Text(String(format: "Done-check pass rate %.0f%%", card.doneCheckPassRate * 100))
                            .font(HeronFont.sub).foregroundStyle(theme.ink3)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .heronCard()
                }
            }
        }
    }

    private func memoryProposalCard(_ proposal: MemoryEvolutionProposal) -> some View {
        let chosen = keepChoices[proposal.id] ?? proposal.keepId
        return VStack(alignment: .leading, spacing: Spacing.s2) {
            Text(proposal.summary.isEmpty ? "Memory proposal" : proposal.summary)
                .font(HeronFont.title3).foregroundStyle(theme.ink).fixedSize(horizontal: false, vertical: true)
            Text("\(proposal.kind) · \(proposal.status)").font(HeronFont.sub).foregroundStyle(theme.ink3)
            if proposal.originTainted || proposal.outside {
                badge("Outside content", color: theme.outside, soft: theme.outsideSoft)
            }
            if proposal.members.isEmpty {
                Text("No member memories were listed.").font(HeronFont.sub).foregroundStyle(theme.ink3)
            }
            ForEach(proposal.members) { member in
                let keeping = chosen == member.id
                VStack(alignment: .leading, spacing: Spacing.s1) {
                    HStack {
                        Text(member.content.isEmpty ? "Memory \(member.id)" : member.content)
                            .foregroundStyle(theme.ink).fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: Spacing.s2)
                        Text(keeping ? "Keep" : "Retire").font(HeronFont.subLabel)
                            .foregroundStyle(keeping ? theme.ok : theme.ink3)
                    }
                    Text("\(member.source)\(member.confirmed ? " · confirmed" : " · waiting")")
                        .font(HeronFont.sub).foregroundStyle(theme.ink3)
                    if member.outside { badge("Outside content", color: theme.outside, soft: theme.outsideSoft) }
                    if proposal.isPending && proposal.needsKeepChoice {
                        Button(keeping ? "Keeping this wording" : "Keep this wording") {
                            keepChoices[proposal.id] = member.id
                        }
                        .buttonStyle(HButtonStyle(keeping ? .primary : .secondary))
                        .disabled(store.inFlight != nil)
                    }
                }
                .padding(Spacing.s2)
                .background(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).fill(theme.raised))
            }
            if proposal.isPending {
                HStack(spacing: Spacing.s2) {
                    Button(store.inFlight == proposal.id ? "Approving…" : "Approve") {
                        Task { await store.approveMemory(proposal, keepId: chosen) }
                    }
                    .buttonStyle(HButtonStyle(.primary))
                    .disabled(store.inFlight != nil || (proposal.needsKeepChoice && chosen == nil))
                    Button(store.inFlight == proposal.id ? "Rejecting…" : "Reject") {
                        Task { await store.rejectMemory(proposal) }
                    }
                    .buttonStyle(HButtonStyle(.secondary))
                    .disabled(store.inFlight != nil)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .heronCard()
    }

    private func proposalCard(title: String, meta: String, diff: String, rationale: String, pending: Bool, tainted: Bool, id: String, approve: @escaping () -> Void, reject: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            Text(title.isEmpty ? "Proposal" : title).font(HeronFont.title3).foregroundStyle(theme.ink).fixedSize(horizontal: false, vertical: true)
            Text(meta).font(HeronFont.sub).foregroundStyle(theme.ink3)
            if tainted { badge("Outside content", color: theme.outside, soft: theme.outsideSoft) }
            if !rationale.isEmpty && rationale != title {
                Text(rationale).font(HeronFont.sub).foregroundStyle(theme.ink2).lineLimit(6).fixedSize(horizontal: false, vertical: true)
            }
            if !diff.isEmpty { DiffBlock(diff: diff) }
            if pending {
                HStack(spacing: Spacing.s2) {
                    Button(store.inFlight == id ? "Approving…" : "Approve", action: approve)
                        .buttonStyle(HButtonStyle(.primary))
                        .disabled(store.inFlight != nil)
                    Button(store.inFlight == id ? "Rejecting…" : "Reject", action: reject)
                        .buttonStyle(HButtonStyle(.secondary))
                        .disabled(store.inFlight != nil)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .heronCard()
    }

    private func controlButton(_ title: String, busy: String, action: @escaping () async -> Void) -> some View {
        Button(store.inFlight == busy ? "Working…" : title) { Task { await action() } }
            .buttonStyle(HButtonStyle(.secondary))
            .disabled(store.inFlight != nil)
    }

    private func label(_ kind: String) -> String {
        switch kind {
        case "memory": "Memory"
        case "memory_proposal": "Memory proposal"
        case "skill_proposal": "Skill proposal"
        case "evolution_signal": "Limitation"
        case "evolution_candidate": "Candidate"
        default: kind.isEmpty ? "Event" : kind
        }
    }

    private var signals: some View {
        VStack(alignment: .leading, spacing: Spacing.s3) {
            if store.signals.isEmpty {
                Text("No limitations sensed.").foregroundStyle(theme.ink3)
            }
            ForEach(store.signals) { signal in
                VStack(alignment: .leading, spacing: Spacing.s1) {
                    HStack {
                        Text(signal.summary).foregroundStyle(theme.ink).fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: Spacing.s2)
                        Text("×\(signal.count)").font(HeronFont.sub).monospacedDigit().foregroundStyle(theme.ink3)
                    }
                    Text("\(signal.kind) · \(signal.location)").font(HeronFont.sub).foregroundStyle(theme.ink3)
                    if signal.originTainted { badge("Outside content", color: theme.outside, soft: theme.outsideSoft) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .heronCard()
            }
        }
    }

    private var candidates: some View {
        VStack(alignment: .leading, spacing: Spacing.s4) {
            if store.candidates.isEmpty {
                Text("No candidates yet.").foregroundStyle(theme.ink3)
            }
            ForEach(store.candidates) { candidate in
                candidateCard(candidate)
            }
        }
    }

    private func candidateCard(_ candidate: EvolutionCandidate) -> some View {
        VStack(alignment: .leading, spacing: Spacing.s3) {
            HStack(alignment: .firstTextBaseline) {
                Text(candidate.title).font(HeronFont.title3).foregroundStyle(theme.ink)
                Spacer(minLength: Spacing.s2)
                badge(candidate.fence.title, color: candidate.fence.allowsAccept ? theme.ok : theme.danger, soft: candidate.fence.allowsAccept ? theme.okSoft : theme.dangerSoft)
            }
            Text(candidate.diagnosis).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
            if candidate.researchTainted {
                badge("Research is outside content", color: theme.outside, soft: theme.outsideSoft)
            }
            if !candidate.references.isEmpty {
                Text("Sources & references").font(HeronFont.subLabel).foregroundStyle(theme.ink)
                ForEach(candidate.references) { reference in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(reference.title).foregroundStyle(theme.ink)
                        Text(reference.url).font(HeronFont.sub).foregroundStyle(theme.accent).textSelection(.enabled)
                        if !reference.summary.isEmpty {
                            Text(reference.summary).font(HeronFont.sub).foregroundStyle(theme.ink3).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
            if !candidate.regressionTestSummary.isEmpty {
                Text(candidate.regressionTestSummary).font(HeronFont.sub).foregroundStyle(theme.ink3).fixedSize(horizontal: false, vertical: true)
            }
            DiffBlock(diff: candidate.diffPatch)
            HStack(spacing: Spacing.s2) {
                if candidate.isReady {
                    Button("Accept & Upgrade") { Task { await store.accept(candidate) } }
                        .buttonStyle(HButtonStyle(.primary))
                        .accessibilityLabel("Accept and upgrade \(candidate.title)")
                }
                Button("Reject") { Task { await store.reject(candidate) } }
                    .buttonStyle(HButtonStyle(.secondary))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .heronCard()
    }

    private var history: some View {
        VStack(alignment: .leading, spacing: Spacing.s3) {
            if store.history.isEmpty {
                Text("No upgrades yet.").foregroundStyle(theme.ink3)
            }
            ForEach(store.history) { item in
                VStack(alignment: .leading, spacing: Spacing.s1) {
                    Text(item.title).foregroundStyle(theme.ink)
                    Text(item.status).font(HeronFont.sub).foregroundStyle(item.status == "RolledBack" ? theme.danger : theme.ink3)
                    if !item.rollbackReason.isEmpty {
                        Text(item.rollbackReason).font(HeronFont.sub).foregroundStyle(theme.danger).fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .heronCard()
            }
        }
    }

    private func section<Content: View>(_ title: String, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: Spacing.s3) {
            Text(title).font(HeronFont.title3).foregroundStyle(theme.ink)
            content()
        }
    }

    private func badge(_ text: String, color: Color, soft: Color) -> some View {
        Text(text).font(HeronFont.subLabel).foregroundStyle(color)
            .padding(.horizontal, 8).padding(.vertical, 2)
            .background(Capsule().fill(soft))
    }
}

/// A unified diff, added lines in the ok colour and removed lines in the danger colour.
struct DiffBlock: View {
    let diff: String
    @Environment(\.heronTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(diff.split(separator: "\n", omittingEmptySubsequences: false).enumerated()), id: \.offset) { _, line in
                Text(String(line))
                    .font(HeronFont.foot.monospaced())
                    .foregroundStyle(color(String(line)))
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(Spacing.s2)
        .background(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).fill(theme.raised))
        .accessibilityLabel("Proposed diff")
    }

    private func color(_ line: String) -> Color {
        if line.hasPrefix("+"), !line.hasPrefix("+++") { return theme.ok }
        if line.hasPrefix("-"), !line.hasPrefix("---") { return theme.danger }
        return theme.ink3
    }
}
