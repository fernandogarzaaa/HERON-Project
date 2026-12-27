import Foundation
import Observation
import HeronCore

/// Sensed limitations, evolution candidates, and the one Accept the owner gives on this Mac.
/// Also the v2 studio: timelines, consolidation and skill proposals, revisions, scorecards, and desktop passes.
@MainActor
@Observable
public final class EvolutionStore {
    public private(set) var signals: [LimitationSignal] = []
    public private(set) var candidates: [EvolutionCandidate] = []
    public private(set) var history: [EvolutionCandidate] = []
    public private(set) var loadState: LoadState = .idle
    public private(set) var actionError: String?
    public private(set) var progress: String = ""
    public private(set) var notices: [EvolutionReadyNotice] = []

    public private(set) var evolutionTimeline: [EvolutionTimelineItem] = []
    public private(set) var memoryTimeline: [EvolutionTimelineItem] = []
    public private(set) var memoryProposals: [MemoryEvolutionProposal] = []
    public private(set) var skillProposals: [SkillEvolutionProposal] = []
    public private(set) var revisions: [SkillEvolutionRevision] = []
    public private(set) var scorecards: [SkillEvolutionScorecard] = []
    public private(set) var organismRuns: [StudioOrganismRun] = []
    public var timelineFilter: TimelineStudioFilter = .all
    public var organismGoal: String = ""
    public private(set) var inFlight: String?
    public private(set) var studioNote: String = ""
    public private(set) var studioLoadError: String?
    /// Desktop passes stay available even when every list is empty.
    public var desktopControlsAvailable: Bool { loadState.failureText == nil }

    public var readyCount: Int { candidates.filter { $0.status == "ReadyForReview" }.count }
    public var pendingProposalCount: Int {
        memoryProposals.filter(\.isPending).count + skillProposals.filter(\.isPending).count
    }

    public var studioIsEmpty: Bool {
        evolutionTimeline.isEmpty && memoryTimeline.isEmpty && memoryProposals.isEmpty && skillProposals.isEmpty
            && revisions.isEmpty && scorecards.isEmpty && organismRuns.isEmpty
    }

    public var filteredTimeline: [EvolutionTimelineItem] {
        var seen = Set<String>()
        var items: [EvolutionTimelineItem] = []
        for item in (evolutionTimeline + memoryTimeline).sorted(by: { $0.at == $1.at ? $0.id < $1.id : $0.at > $1.at }) {
            let key = item.id.isEmpty ? "\(item.kind):\(item.at):\(item.title)" : item.id
            guard seen.insert(key).inserted else { continue }
            items.append(item)
        }
        switch timelineFilter {
        case .all: return items
        case .memory: return items.filter(\.isMemory)
        case .evolution: return items.filter(\.isEvolution)
        }
    }

    private let fetch: @Sendable (EvolutionRequest) async throws -> Data
    private let poster: (any NotificationPosting)?
    private var announced: Set<String> = []

    public init(fetch: @escaping @Sendable (EvolutionRequest) async throws -> Data, poster: (any NotificationPosting)? = nil) {
        self.fetch = fetch
        self.poster = poster
    }

    public convenience init(client: any CoreClientProtocol, poster: (any NotificationPosting)? = nil) {
        self.init(fetch: { try await client.evolution($0) }, poster: poster)
    }

    public func load() async {
        if loadState != .loaded { loadState = .loading }
        do {
            signals = try EvolutionWire.signals(await fetch(.signals))
            candidates = try EvolutionWire.candidates(await fetch(.candidates))
            history = try EvolutionWire.history(await fetch(.history))
            announceReady()
            await loadStudio()
            loadState = .loaded
            actionError = studioLoadError
        } catch {
            loadState = .failed(describe(error))
        }
    }

    public func refresh() async { await load() }

    public func diagnose() async {
        progress = "Looking at what is missing…"
        do {
            _ = try await fetch(.diagnose)
            progress = ""
            await load()
        } catch {
            progress = ""
            actionError = describe(error)
        }
    }

    public func accept(_ candidate: EvolutionCandidate) async {
        guard candidate.isReady else { return }
        progress = "Checking the diff, then building…"
        actionError = nil
        do {
            _ = try await fetch(.accept(EvolutionAccept(candidate: candidate)))
            progress = "Heron is restarting with the upgrade."
            await load()
        } catch {
            progress = ""
            actionError = describe(error)
        }
    }

    public func reject(_ candidate: EvolutionCandidate) async {
        do {
            _ = try await fetch(.reject(candidate.id))
            await load()
        } catch {
            actionError = describe(error)
        }
    }

    public func approveMemory(_ proposal: MemoryEvolutionProposal, keepId: Int64? = nil) async {
        let chosen = keepId ?? proposal.keepId
        if proposal.needsKeepChoice && chosen == nil {
            actionError = "Choose which memory to keep."
            return
        }
        if let chosen, !proposal.memoryIds.isEmpty, !proposal.memoryIds.contains(chosen), !proposal.members.contains(where: { $0.id == chosen }) {
            actionError = "That memory is not in this proposal."
            return
        }
        await decide(id: proposal.id, request: .approveProposal(id: proposal.id, keepId: chosen), note: "Approved.")
    }

    public func approveSkill(_ proposal: SkillEvolutionProposal) async {
        await decide(id: proposal.id, request: .approveProposal(id: proposal.id, keepId: nil), note: "Approved.")
    }

    public func rejectMemory(_ proposal: MemoryEvolutionProposal) async {
        await decide(id: proposal.id, request: .rejectProposal(proposal.id), note: "Rejected.")
    }

    public func rejectSkill(_ proposal: SkillEvolutionProposal) async {
        await decide(id: proposal.id, request: .rejectProposal(proposal.id), note: "Rejected.")
    }

    public func rollback(_ revision: SkillEvolutionRevision) async {
        guard !revision.isRolledBack else { return }
        await decide(id: revision.id, request: .rollbackRevision(revision.id), note: "Rolled back.")
    }

    public func runIdlePass() async {
        await control(.idlePass, busy: "idle-pass", note: "Idle pass finished.")
    }

    public func runConsolidate() async {
        await control(.consolidate, busy: "consolidate", note: "Consolidation finished.")
    }

    public func runDistill() async {
        await control(.distill, busy: "distill", note: "Distillation finished.")
    }

    public func startOrganismRun() async {
        let goal = organismGoal.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !goal.isEmpty else {
            actionError = "Write a goal for the run."
            return
        }
        await control(.createOrganismRun(goal: goal), busy: "organism", note: "Run started.")
    }

    private func loadStudio() async {
        var failures: [String] = []
        do { evolutionTimeline = try SelfEvolutionWire.timeline(await fetch(.timeline)) }
        catch { failures.append(describe(error)) }
        do { memoryTimeline = try SelfEvolutionWire.timeline(await fetch(.memoryTimeline)) }
        catch { failures.append(describe(error)) }
        do {
            let list = try SelfEvolutionWire.proposals(await fetch(.proposals))
            memoryProposals = list.memory
            skillProposals = list.skills
        } catch { failures.append(describe(error)) }
        do { revisions = try SelfEvolutionWire.revisions(await fetch(.revisions)) }
        catch { failures.append(describe(error)) }
        do { scorecards = try SelfEvolutionWire.scorecards(await fetch(.scorecards)) }
        catch { failures.append(describe(error)) }
        do { organismRuns = try SelfEvolutionWire.organismRuns(await fetch(.organismRuns)) }
        catch { failures.append(describe(error)) }
        studioLoadError = failures.first
    }

    private func decide(id: String, request: EvolutionRequest, note: String) async {
        guard inFlight == nil else { return }
        inFlight = id
        actionError = nil
        studioNote = ""
        do {
            _ = try await fetch(request)
            studioNote = note
            await load()
        } catch {
            actionError = describe(error)
        }
        inFlight = nil
    }

    private func control(_ request: EvolutionRequest, busy: String, note: String) async {
        guard inFlight == nil else { return }
        inFlight = busy
        actionError = nil
        studioNote = ""
        progress = "Working…"
        do {
            _ = try await fetch(request)
            studioNote = note
            progress = ""
            await load()
        } catch {
            progress = ""
            actionError = describe(error)
        }
        inFlight = nil
    }

    private func announceReady() {
        var fresh: [EvolutionReadyNotice] = []
        for candidate in candidates {
            guard let notice = EvolutionReadyNotice.from(candidate: candidate), announced.insert(candidate.id).inserted else { continue }
            fresh.append(notice)
            poster?.post(title: notice.title, body: notice.body, identifier: notice.identifier)
        }
        if !fresh.isEmpty { notices = fresh }
    }
}
