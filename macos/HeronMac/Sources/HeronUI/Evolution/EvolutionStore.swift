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

    @ObservationIgnored private var evolutionExpiry: Task<Void, Never>?
    public private(set) var evolutionTimeline: [EvolutionTimelineItem] = []
    public private(set) var memoryTimeline: [EvolutionTimelineItem] = []
    public private(set) var memoryProposals: [MemoryEvolutionProposal] = []
    public private(set) var skillProposals: [SkillEvolutionProposal] = []
    public private(set) var revisions: [SkillEvolutionRevision] = []
    public private(set) var scorecards: [SkillEvolutionScorecard] = []
    public private(set) var organismRuns: [StudioOrganismRun] = []
    public var timelineFilter: TimelineStudioFilter = .all
    public var organismGoal = ""
    public var organismSample = ""
    public var organismPhrase = ""
    var textCheck: EvolutionTextCheck? {
        EvolutionTextCheck(goal: organismGoal, sample: organismSample, phrase: organismPhrase)
    }
    public private(set) var inFlight: String?
    public private(set) var studioNote: String = ""
    enum Section: String, CaseIterable {
        case timeline = "Evolution timeline"
        case memoryTimeline = "Memory timeline"
        case proposals = "Proposals"
        case revisions = "Revisions"
        case scorecards = "Scorecards"
        case runs = "Persistent runs"
        case signals = "Sensed limitations"
        case candidates = "Evolution candidates"
        case history = "History"
    }

    @ObservationIgnored private var loadID = UUID()
    @ObservationIgnored private var reloadAfterAction = false
    private(set) var loadErrors: [Section: String] = [:]
    public var studioLoadError: String? {
        Section.allCases.compactMap { loadErrors[$0] }.first
    }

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

    func expireStudioMemories(at now: Date = .now) {
        evolutionExpiry?.cancel()
        evolutionExpiry = nil
        var next: TimeInterval?
        func expired(_ until: Int64?) -> Bool {
            guard let until else { return false }
            let delay = Double(until) - now.timeIntervalSince1970
            if delay <= 0 { return true }
            next = min(next ?? delay, delay)
            return false
        }
        evolutionTimeline.removeAll { expired($0.validUntil) }
        memoryTimeline.removeAll { expired($0.validUntil) }
        memoryProposals.removeAll { expired($0.validUntil) }
        guard let delay = next else { return }
        evolutionExpiry = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(min(delay, 31_536_000))) }
            catch { return }
            guard !Task.isCancelled else { return }
            self?.expireStudioMemories()
        }
    }

    public func load() async {
        guard inFlight == nil else {
            reloadAfterAction = true
            return
        }
        await reload()
    }

    public func refresh() async {
        guard inFlight == nil else { return }
        actionError = nil
        studioNote = ""
        await reload()
    }

    private func reload() async {
        reloadAfterAction = false
        let id = UUID()
        loadID = id
        if loadState != .loaded { loadState = .loading }
        var errors: [Section: String] = [:]

        func read<T>(_ section: Section, _ request: EvolutionRequest, _ decode: (Data) throws -> T) async -> T? {
            guard loadID == id, !Task.isCancelled else { return nil }
            do { return try decode(await fetch(request)) }
            catch { if !calledOff(error) { errors[section] = describe(error) }; return nil }
        }

        let signals = await read(.signals, .signals, EvolutionWire.signals)
        let candidates = await read(.candidates, .candidates, EvolutionWire.candidates)
        let history = await read(.history, .history, EvolutionWire.history)
        let timeline = await read(.timeline, .timeline, SelfEvolutionWire.timeline)
        let memories = await read(.memoryTimeline, .memoryTimeline, SelfEvolutionWire.timeline)
        let proposals = await read(.proposals, .proposals, SelfEvolutionWire.proposals)
        let revisions = await read(.revisions, .revisions, SelfEvolutionWire.revisions)
        let scorecards = await read(.scorecards, .scorecards, SelfEvolutionWire.scorecards)
        let runs = await read(.runs, .organismRuns, SelfEvolutionWire.organismRuns)
        guard loadID == id else { return }
        guard !Task.isCancelled else {
            if loadState == .loading { loadState = .idle }
            return
        }
        self.signals = signals ?? []
        self.candidates = candidates ?? []
        self.history = history ?? []
        evolutionTimeline = (timeline ?? []).filter { $0.kind != "memory" }
        memoryTimeline = (memories ?? []).filter { $0.kind == "memory" }
        memoryProposals = proposals?.memory ?? []
        expireStudioMemories()
        skillProposals = proposals?.skills ?? []
        self.revisions = revisions ?? []
        self.scorecards = scorecards ?? []
        organismRuns = runs ?? []
        loadErrors = errors
        if errors.count == Section.allCases.count, let problem = studioLoadError {
            loadState = .failed(problem)
        } else {
            loadState = .loaded
            announceReady()
        }
    }

    public func diagnose() async {
        await perform(.diagnose, busy: "diagnose", progress: "Looking at what is missing…")
    }

    public func accept(_ candidate: EvolutionCandidate) async {
        guard candidate.isReady, current(candidates.contains(candidate)) else { return }
        await perform(.accept(EvolutionAccept(candidate: candidate)), busy: candidate.id,
                      progress: "Checking the diff, then building…")
    }

    public func reject(_ candidate: EvolutionCandidate) async {
        guard current(candidates.contains(candidate)) else { return }
        await perform(.reject(candidate.id), busy: candidate.id)
    }

    public func approveMemory(_ proposal: MemoryEvolutionProposal, keepId: Int64? = nil) async {
        expireStudioMemories()
        guard current(proposal.isPending && memoryProposals.contains(proposal)) else { return }
        guard let chosen = keepId ?? proposal.keepId else {
            actionError = "Choose which memory to keep."
            return
        }
        guard proposal.canKeep(chosen) else {
            actionError = "Refresh and review all the memories before choosing one to keep."
            return
        }
        await perform(.approveProposal(id: proposal.id, keepId: chosen), busy: "approve:\(proposal.id)", note: "Approved.")
    }

    public func approveSkill(_ proposal: SkillEvolutionProposal) async {
        guard current(proposal.isPending && skillProposals.contains(proposal)) else { return }
        await perform(.approveProposal(id: proposal.id, keepId: nil), busy: "approve:\(proposal.id)", note: "Approved.")
    }

    public func rejectMemory(_ proposal: MemoryEvolutionProposal) async {
        expireStudioMemories()
        guard current(proposal.isPending && memoryProposals.contains(proposal)) else { return }
        await perform(.rejectProposal(proposal.id), busy: "reject:\(proposal.id)", note: "Rejected.")
    }

    public func rejectSkill(_ proposal: SkillEvolutionProposal) async {
        guard current(proposal.isPending && skillProposals.contains(proposal)) else { return }
        await perform(.rejectProposal(proposal.id), busy: "reject:\(proposal.id)", note: "Rejected.")
    }

    public func rollback(_ revision: SkillEvolutionRevision) async {
        guard current(!revision.isRolledBack && revisions.contains(revision)) else { return }
        await perform(.rollbackRevision(revision.id), busy: revision.id, note: "Rolled back.")
    }

    public func runIdlePass() async {
        await perform(.idlePass, busy: "idle-pass", note: "Finished. Anything found waits below.", progress: "Working…")
    }

    public func runConsolidate() async {
        await perform(.consolidate, busy: "consolidate", note: "Memories checked. Anything found waits below.", progress: "Working…")
    }

    public func runDistill() async {
        await perform(.distill, busy: "distill", note: "Skills checked. Anything found waits below.", progress: "Working…")
    }

    public func startOrganismRun() async {
        guard inFlight == nil else { return }
        guard let textCheck else {
            studioNote = ""
            actionError = "Enter a name, sample text and the phrase to look for."
            return
        }
        await perform(.createOrganismRun(textCheck), busy: "organism", note: "Text check submitted. Refresh to see its result.")
    }

    private func current(_ available: Bool) -> Bool {
        guard inFlight == nil else { return false }
        studioNote = ""
        guard available else {
            actionError = "This item has changed. Refresh and review it again."
            return false
        }
        return true
    }

    private func perform(_ request: EvolutionRequest, busy: String, note: String = "", progress: String = "") async {
        guard inFlight == nil else { return }
        loadID = UUID()
        inFlight = busy
        self.progress = progress
        actionError = nil
        studioNote = ""
        do {
            let reply = try await fetch(request)
            self.progress = ""
            if (try? confirmed(request, reply)) == true {
                studioNote = note
                if case .createOrganismRun(let plan) = request, textCheck == plan {
                    (organismGoal, organismSample, organismPhrase) = ("", "", "")
                }
            } else {
                actionError = "The computer did not confirm this change. Review the latest status before trying again."
            }
            await reload()
        } catch {
            actionError = describe(error)
        }
        inFlight = nil
        self.progress = ""
        if reloadAfterAction { await reload() }
    }

    private func confirmed(_ request: EvolutionRequest, _ reply: Data) throws -> Bool {
        switch request {
        case .approveProposal(let id, let keep):
            let result = try SelfEvolutionWire.decidedProposal(reply)
            if let keep {
                return result.kind == "memory" && result.memory?.id == id
                    && result.memory?.status == "approved" && result.memory?.keepId == keep
            }
            return result.kind == "skill" && result.skill?.id == id && result.skill?.status == "applied"
        case .rejectProposal(let id):
            let result = try SelfEvolutionWire.decidedProposal(reply)
            return (result.kind == "memory" && result.memory?.id == id && result.memory?.status == "rejected")
                || (result.kind == "skill" && result.skill?.id == id && result.skill?.status == "rejected")
        case .rollbackRevision(let id):
            let revision = try SelfEvolutionWire.revision(reply)
            return revision.id == id && revision.isRolledBack
        case .createOrganismRun(let plan):
            let run = try SelfEvolutionWire.organismRun(reply)
            return !run.id.isEmpty && run.status == "active" && run.textCheck == plan
        default: return true
        }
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
