import SwiftUI
import HeronText
import HeronCore

/// Heron's own code and what it is changing about itself, then what waits for the owner. Everything
/// else is under Details: the timeline, revisions, scorecards, sensed limitations and manual passes.
struct EvolutionView: View {
    @Bindable var model: AppModel
    @Environment(\.heronTheme) private var theme
    @State private var rollback: SkillEvolutionRevision?
    @State private var keepChoices: [String: Int64] = [:]

    @State private var showsDetails = false

    private var store: EvolutionStore { model.evolution }

    var body: some View {
        let loading = store.loadState == .idle || store.loadState.isLoading
        ScreenScaffold(loading: loading, failure: nil, isEmpty: loading, empty: EmptyView()) {
            VStack(alignment: .leading, spacing: Spacing.s5) {
                OwnCodeView(store: model.ownCode) { id in Task { await model.openTeam(id) } }
                if let failure = store.loadState.failureText {
                    Text("Couldn’t load Memory & Evolution. \(failure)")
                        .foregroundStyle(theme.danger).fixedSize(horizontal: false, vertical: true)
                    Button("Try again") { Task { await store.refresh() } }
                        .buttonStyle(HButtonStyle(.secondary))
                        .disabled(store.inFlight != nil)
                } else {
                    if store.studioLoadError != nil {
                        Text("Some sections couldn’t load. Refresh to try again.")
                            .font(HeronFont.callout).foregroundStyle(theme.danger)
                    }
                    if store.pendingProposalCount > 0 || store.loadErrors[.proposals] != nil { proposals }
                    if store.readyCount > 0 { section("Changes ready for you", source: .candidates) { candidates(store.candidates.filter(\.isReady)) } }
                    DisclosureGroup(isExpanded: $showsDetails) {
                        VStack(alignment: .leading, spacing: Spacing.s5) {
                            studioControls
                            timeline
                            decidedProposals
                            revisionsAndScorecards
                            section("Sensed limitations", source: .signals) { signals }
                            section("Evolution candidates", source: .candidates) { candidates(store.candidates.filter { !$0.isReady }) }
                            section("History", source: .history) { history }
                        }
                        .padding(.top, Spacing.s4)
                    } label: {
                        Text("Details").font(HeronFont.title3).foregroundStyle(theme.ink)
                    }
                }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if let error = store.actionError {
                HStack {
                    Text(error).font(HeronFont.callout).foregroundStyle(theme.danger)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button("Refresh") { Task { await store.refresh() } }
                        .buttonStyle(HButtonStyle(.secondary))
                        .disabled(store.inFlight != nil)
                }
                .padding(Spacing.s3)
                .background(theme.surface)
            } else if !store.progress.isEmpty || !store.studioNote.isEmpty {
                Text(store.progress.isEmpty ? store.studioNote : store.progress)
                    .font(HeronFont.callout)
                    .foregroundStyle(store.progress.isEmpty ? theme.ok : theme.ink2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(Spacing.s3)
                    .background(theme.surface)
            }
        }
        .task {
            await model.ownCode.load()
            await store.load()
        }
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
        section("Look for improvements now") {
            VStack(alignment: .leading, spacing: Spacing.s3) {
                Text("Heron does both by itself when it has nothing else to do. Everything it finds waits here for your yes.")
                    .font(HeronFont.sub).foregroundStyle(theme.ink3)
                HStack(spacing: Spacing.s2) {
                    controlButton("Do both", busy: "idle-pass") { await store.runIdlePass() }
                        .help("Reads new AI sessions if you allowed that, then tidies memories and suggests skills.")
                    controlButton("Tidy memories", busy: "consolidate") { await store.runConsolidate() }
                        .help("Finds memories that say the same thing or disagree, and asks which wording to keep.")
                    controlButton("Suggest skills", busy: "distill") { await store.runDistill() }
                        .help("Turns something that went wrong more than once into a skill you can accept.")
                    Spacer()
                    Button("Refresh") { Task { await store.refresh() } }
                        .buttonStyle(HButtonStyle(.secondary))
                        .disabled(store.inFlight != nil)
                }
                DisclosureGroup("Check sample text in a persistent run") {
                    VStack(alignment: .leading, spacing: Spacing.s2) {
                        Text("This checks for an exact phrase, including capital letters. It runs no tools. Use made-up text. Your Mac saves it and may add it as an unconfirmed memory.")
                            .font(HeronFont.sub).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
                        TextField("Name for this check", text: Bindable(store).organismGoal)
                        TextField("Sample text", text: Bindable(store).organismSample, axis: .vertical)
                            .lineLimit(2...5)
                        TextField("Phrase to find", text: Bindable(store).organismPhrase)
                        controlButton("Start text check", busy: "organism") { await store.startOrganismRun() }
                            .disabled(store.textCheck == nil)
                    }
                    .padding(.top, Spacing.s2)
                    .textFieldStyle(.roundedBorder)
                    .disabled(store.inFlight == "organism")
                }
                if let error = store.loadErrors[.runs] {
                    unavailable(.runs, error)
                } else if !store.organismRuns.isEmpty {
                    Text("Recent runs").font(HeronFont.subLabel).foregroundStyle(theme.ink)
                    ForEach(Array(store.organismRuns.prefix(5))) { run in
                        VStack(alignment: .leading, spacing: Spacing.s1) {
                            Text("\(run.goal.isEmpty ? run.id : run.goal) · \(run.statusText)")
                                .font(HeronFont.sub).foregroundStyle(theme.ink2)
                            if !run.stopReason.isEmpty {
                                Text(run.stopReason).font(HeronFont.sub).foregroundStyle(theme.ink3)
                            }
                        }
                    }
                }
            }
            .heronCard()
        }
    }

    private var timeline: some View {
        section("Memory & Evolution timeline") {
            HSegments("Filter", selection: Bindable(store).timelineFilter, TimelineStudioFilter.allCases, showsTitle: true, name: \.title)
            if let error = store.loadErrors[.timeline] { unavailable(.timeline, error) }
            if let error = store.loadErrors[.memoryTimeline] { unavailable(.memoryTimeline, error) }
            if store.filteredTimeline.isEmpty && store.loadErrors[.timeline] == nil && store.loadErrors[.memoryTimeline] == nil {
                Text("No timeline events yet.").foregroundStyle(theme.ink3)
            }
            ForEach(store.filteredTimeline) { item in
                VStack(alignment: .leading, spacing: Spacing.s1) {
                    HStack {
                        Text(item.title.isEmpty ? label(item.kind) : PlainLine.markdown(item.title)).foregroundStyle(theme.ink).fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: Spacing.s2)
                        Text(Fmt.relative(Date(timeIntervalSince1970: TimeInterval(item.at)))).font(HeronFont.sub).foregroundStyle(theme.ink3).lineLimit(1).fixedSize()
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
        section("Waiting for you", source: .proposals) {
            proposalCards(memory: store.memoryProposals.filter(\.isPending), skills: store.skillProposals.filter(\.isPending))
        }
    }

    private var decidedProposals: some View {
        section("Answered proposals", source: .proposals) {
            let (memory, skills) = (store.memoryProposals.filter { !$0.isPending }, store.skillProposals.filter { !$0.isPending })
            if memory.isEmpty && skills.isEmpty { Text("None yet.").foregroundStyle(theme.ink3) }
            proposalCards(memory: memory, skills: skills)
        }
    }

    private func proposalCards(memory: [MemoryEvolutionProposal], skills: [SkillEvolutionProposal]) -> some View {
        Group {
            ForEach(memory) { proposal in
                memoryProposalCard(proposal)
            }
            ForEach(skills) { proposal in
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
            section("Revisions", source: .revisions) {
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
            section("Scorecards", source: .scorecards) {
                if store.scorecards.isEmpty {
                    Text("No scorecards yet.").foregroundStyle(theme.ink3)
                }
                ForEach(store.scorecards) { card in
                    VStack(alignment: .leading, spacing: Spacing.s1) {
                        Text(card.name).foregroundStyle(theme.ink)
                        Text("Uses \(card.uses) · passed \(card.doneCheckPass) · failed \(card.doneCheckFail) · undo \(card.undoCount)")
                            .font(HeronFont.sub).foregroundStyle(theme.ink3)
                        Text(card.checkSummary)
                            .font(HeronFont.sub).foregroundStyle(theme.ink3)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .heronCard()
                }
            }
        }
    }

    private func memoryProposalCard(_ proposal: MemoryEvolutionProposal) -> some View {
        let chosen = proposal.isPending ? (keepChoices[proposal.id] ?? proposal.keepId) : proposal.keepId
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
                        Text(member.visibleContent ?? "Memory \(member.id) · wording unavailable")
                            .foregroundStyle(theme.ink).fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: Spacing.s2)
                        if let chosen, proposal.members.contains(where: { $0.id == chosen }) {
                            if proposal.canKeep(chosen) {
                                Text(keeping ? "Keep" : "Retire").font(HeronFont.subLabel)
                                    .foregroundStyle(keeping ? theme.ok : theme.ink3)
                            } else if proposal.status == "approved" {
                                Text(keeping ? "Kept" : "Retired").font(HeronFont.subLabel)
                                    .foregroundStyle(keeping ? theme.ok : theme.ink3)
                            }
                        }
                    }
                    let state = member.confirmed.map { $0 ? "confirmed" : "waiting" } ?? "status unavailable"
                    Text([member.source, state].filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(HeronFont.sub).foregroundStyle(theme.ink3)
                    if member.outside { badge("Outside content", color: theme.outside, soft: theme.outsideSoft) }
                    if proposal.canKeep(member.id) && proposal.needsKeepChoice {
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
                if !proposal.canKeep(chosen) {
                    Text("Choose which wording to keep. If any wording or status is missing, or a memory is already confirmed, refresh before deciding.")
                        .font(HeronFont.sub).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: Spacing.s2) {
                    Button(store.inFlight == "approve:\(proposal.id)" ? "Approving…" : "Approve") {
                        Task { await store.approveMemory(proposal, keepId: chosen) }
                    }
                    .buttonStyle(HButtonStyle(.primary))
                    .disabled(store.inFlight != nil || !proposal.canKeep(chosen))
                    Button(store.inFlight == "reject:\(proposal.id)" ? "Rejecting…" : "Reject") {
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
                Text(rationale).font(HeronFont.sub).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
            }
            if !diff.isEmpty { DiffBlock(diff: diff) }
            if pending {
                HStack(spacing: Spacing.s2) {
                    Button(store.inFlight == "approve:\(id)" ? "Approving…" : "Approve", action: approve)
                        .buttonStyle(HButtonStyle(.primary))
                        .disabled(store.inFlight != nil)
                    Button(store.inFlight == "reject:\(id)" ? "Rejecting…" : "Reject", action: reject)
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

    private func candidates(_ shown: [EvolutionCandidate]) -> some View {
        VStack(alignment: .leading, spacing: Spacing.s4) {
            if shown.isEmpty {
                Text("No candidates yet.").foregroundStyle(theme.ink3)
            }
            ForEach(shown) { candidate in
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
            .disabled(store.inFlight != nil)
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

    private func section<Content: View>(_ title: String, source: EvolutionStore.Section? = nil,
                                        @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: Spacing.s3) {
            Text(title).font(HeronFont.title3).foregroundStyle(theme.ink)
            if let source, let error = store.loadErrors[source] {
                unavailable(source, error)
            } else {
                content()
            }
        }
    }

    private func unavailable(_ source: EvolutionStore.Section, _ error: String) -> some View {
        Text("Couldn’t load \(source.rawValue). \(error)")
            .font(HeronFont.callout).foregroundStyle(theme.danger).fixedSize(horizontal: false, vertical: true)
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
        LazyVStack(alignment: .leading, spacing: 0) {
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
