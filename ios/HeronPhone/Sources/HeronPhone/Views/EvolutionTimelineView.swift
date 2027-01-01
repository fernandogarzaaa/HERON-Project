#if os(iOS)
import SwiftUI

/// Read-only Memory and Evolution timeline for a paired phone. Approvals and rollbacks happen on the Mac.
struct EvolutionTimelineView: View {
    let model: PhoneModel
    @State private var filter = Filter.all
    @Environment(\.scenePhase) private var phase

    private struct Load: Equatable {
        let computer: String?
        let revision: UUID
    }

    private enum Filter: String, CaseIterable, Identifiable {
        case all, memory, evolution
        var id: String { rawValue }
        var title: String {
            switch self {
            case .all: "All"
            case .memory: "Memory"
            case .evolution: "Evolution"
            }
        }
    }

    var body: some View {
        List {
            Section {
                Text("Approvals, rejections, and rollbacks happen on your Mac.")
                    .font(.footnote)
                    .foregroundStyle(Look.ink2)
            }
            if let problem = model.evolutionProblem {
                Section {
                    Text(problem).foregroundStyle(Look.danger)
                    Button("Try again") { Task { await model.loadEvolutionStudio() } }
                }
            } else if !model.evolutionLoaded {
                Section { ProgressView().frame(maxWidth: .infinity) }
            } else {
                timeline
                proposals
                revisions
                scorecards
            }
        }
        .navigationTitle("Memory & Evolution")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: phase == .active ? Load(computer: model.chosen, revision: model.evolutionRefreshID) : nil) {
            guard !Task.isCancelled else { return }
            if phase == .active { await model.loadEvolutionStudio() }
            else { model.clearEvolutionStudio() }
        }
        .refreshable { await model.loadEvolutionStudio() }
    }

    private var items: [EvolutionTimelineItem] {
        switch filter {
        case .all: model.evolutionStudioItems
        case .memory: model.evolutionStudioItems.filter(\.isMemory)
        case .evolution: model.evolutionStudioItems.filter(\.isEvolution)
        }
    }

    private var timeline: some View {
        Section {
            Picker("Filter", selection: $filter) {
                ForEach(Filter.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            if items.isEmpty {
                Text("Nothing on the timeline yet.").foregroundStyle(Look.ink2)
            }
            ForEach(items) { item in
                VStack(alignment: .leading, spacing: 4) {
                    Text(item.title.isEmpty ? item.kind : item.title).foregroundStyle(Look.ink)
                    Text("\(label(item.kind)) · \(item.status) · \(when(item.at))")
                        .font(.footnote).foregroundStyle(Look.ink2)
                    if item.tainted {
                        Text("Outside content").font(.caption).foregroundStyle(Look.outside)
                    }
                }
            }
        } header: { Text("Timeline") }
    }

    private var proposals: some View {
        Section {
            if model.evolutionProposals.memory.isEmpty && model.evolutionProposals.skills.isEmpty {
                Text("No proposals.").foregroundStyle(Look.ink2)
            }
            ForEach(model.evolutionProposals.memory) { proposal in
                VStack(alignment: .leading, spacing: 4) {
                    Text(proposal.summary.isEmpty ? "Memory proposal" : proposal.summary).foregroundStyle(Look.ink)
                    Text("\(proposal.kind) · \(proposal.status)").font(.footnote).foregroundStyle(Look.ink2)
                    if proposal.originTainted || proposal.outside {
                        Text("Outside content").font(.caption).foregroundStyle(Look.outside)
                    }
                    if proposal.members.isEmpty {
                        Text("Memory details are unavailable.").font(.footnote).foregroundStyle(Look.ink2)
                    }
                    ForEach(proposal.members) { member in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(member.content.isEmpty ? "Memory \(member.id)" : member.content)
                                .font(.footnote).foregroundStyle(Look.ink)
                            let source = member.source.isEmpty ? "Unknown source" : member.source
                            Text("\(source) · \(member.confirmed ? "confirmed" : "waiting")")
                                .font(.caption).foregroundStyle(Look.ink2)
                            if member.outside {
                                Text("Outside content").font(.caption).foregroundStyle(Look.outside)
                            }
                            if let decision = proposal.disposition(of: member) {
                                Text(decision).font(.caption.bold()).foregroundStyle(Look.ink2)
                            }
                        }
                        .padding(.top, 4)
                    }
                }
            }
            ForEach(model.evolutionProposals.skills) { proposal in
                VStack(alignment: .leading, spacing: 4) {
                    Text(proposal.title.isEmpty ? proposal.name : proposal.title).foregroundStyle(Look.ink)
                    Text("\(proposal.kind) · \(proposal.status)").font(.footnote).foregroundStyle(Look.ink2)
                    if proposal.originTainted {
                        Text("Outside content").font(.caption).foregroundStyle(Look.outside)
                    }
                    if !proposal.body.isEmpty && proposal.body != proposal.title {
                        Text(verbatim: proposal.body).font(.footnote).foregroundStyle(Look.ink2)
                    }
                    if !proposal.diff.isEmpty { changes(proposal.diff) }
                }
            }
        } header: { Text("Proposals") }
    }

    private var revisions: some View {
        Section {
            if model.evolutionRevisions.isEmpty {
                Text("No skill revisions.").foregroundStyle(Look.ink2)
            }
            ForEach(model.evolutionRevisions) { revision in
                VStack(alignment: .leading, spacing: 4) {
                    Text(revision.name.isEmpty ? revision.id : revision.name).foregroundStyle(Look.ink)
                    Text("Applied · \(when(revision.appliedAt))").font(.footnote).foregroundStyle(Look.ink2)
                    if revision.isRolledBack {
                        Text("Rolled back · \(when(revision.rolledBackAt))").font(.footnote).foregroundStyle(Look.danger)
                    }
                    if !revision.diff.isEmpty { changes(revision.diff) }
                }
            }
        } header: { Text("Revisions") }
    }

    private var scorecards: some View {
        Section {
            if model.evolutionScorecards.isEmpty {
                Text("No scorecards.").foregroundStyle(Look.ink2)
            }
            ForEach(model.evolutionScorecards) { card in
                VStack(alignment: .leading, spacing: 4) {
                    Text(card.name).foregroundStyle(Look.ink)
                    Text("Uses \(card.uses) · passed \(card.doneCheckPass) · failed \(card.doneCheckFail) · undo \(card.undoCount)")
                        .font(.footnote).foregroundStyle(Look.ink2)
                    Text(card.checkSummary).font(.footnote).foregroundStyle(Look.ink2)
                }
            }
        } header: { Text("Scorecards") }
    }

    private func changes(_ diff: String) -> some View {
        DisclosureGroup("View changes") {
            Text(verbatim: diff)
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(Look.ink2)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
        .font(.footnote)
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

    private func when(_ at: Int64) -> String {
        guard at > 0 else { return "Unknown time" }
        return Date(timeIntervalSince1970: TimeInterval(at)).formatted(date: .abbreviated, time: .shortened)
    }
}
#endif
