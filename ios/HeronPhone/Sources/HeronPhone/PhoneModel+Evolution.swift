import Foundation

extension PhoneModel {
    func invalidateEvolutionStudio() {
        clearEvolutionStudio()
        evolutionRefreshID = UUID()
    }

    func clearEvolutionStudio() {
        evolutionExpiry?.cancel()
        evolutionExpiry = nil
        evolutionLoadID = UUID()
        (evolutionTimeline, memoryTimeline, evolutionProposals, evolutionRevisions, evolutionScorecards) = ([], [], EvolutionProposalList(), [], [])
        (evolutionLoaded, evolutionProblem) = (false, nil)
    }

    /// Load the read-only Evolution and Memory studio. Mutations are not offered on a paired phone.
    func loadEvolutionStudio() async {
        guard let link = line else {
            clearEvolutionStudio()
            evolutionProblem = Self.describe(LinkError.unreachable)
            evolutionLoaded = true
            return
        }
        let request = UUID()
        evolutionLoadID = request
        if evolutionProblem != nil { (evolutionLoaded, evolutionProblem) = (false, nil) }
        do {
            async let timeline = link.evolutionTimeline()
            async let proposals = link.evolutionProposals()
            async let revisions = link.evolutionRevisions()
            async let scorecards = link.evolutionScorecards()
            let loaded = try await (timeline, proposals, revisions, scorecards)
            guard evolutionLoadID == request, isCurrent(link), !Task.isCancelled else { return }
            evolutionTimeline = loaded.0.filter { !$0.isMemory }
            memoryTimeline = loaded.0.filter(\.isMemory)
            evolutionProposals = loaded.1
            evolutionRevisions = loaded.2
            evolutionScorecards = loaded.3
            expireStudioMemories()
            evolutionProblem = nil
            evolutionLoaded = true
        } catch {
            guard evolutionLoadID == request, isCurrent(link), !Task.isCancelled else { return }
            clearEvolutionStudio()
            evolutionProblem = Self.describe(error)
            evolutionLoaded = true
        }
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
        evolutionProposals.memory.removeAll { expired($0.validUntil) }
        guard let delay = next else { return }
        evolutionExpiry = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(min(delay, 31_536_000))) }
            catch { return }
            guard !Task.isCancelled else { return }
            self?.expireStudioMemories()
        }
    }

    var evolutionStudioItems: [EvolutionTimelineItem] {
        var seen = Set<String>()
        var items: [EvolutionTimelineItem] = []
        for item in (evolutionTimeline + memoryTimeline).sorted(by: { $0.at == $1.at ? $0.id < $1.id : $0.at > $1.at }) {
            let key = item.id.isEmpty ? "\(item.kind):\(item.at):\(item.title)" : item.id
            guard seen.insert(key).inserted else { continue }
            items.append(item)
        }
        return items
    }
}
