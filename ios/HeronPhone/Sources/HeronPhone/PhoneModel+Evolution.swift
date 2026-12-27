import Foundation

extension PhoneModel {
    /// Load the read-only Evolution and Memory studio. Mutations are not offered on a paired phone.
    func loadEvolutionStudio() async {
        guard let link = line else {
            evolutionProblem = "Your computer doesn't answer. Check that it is awake and online, and that Heron is open there."
            evolutionLoaded = true
            return
        }
        do {
            async let evolution = link.evolutionTimeline()
            async let memory = link.memoryTimeline()
            async let proposals = link.evolutionProposals()
            async let revisions = link.evolutionRevisions()
            async let scorecards = link.evolutionScorecards()
            let loaded = try await (evolution, memory, proposals, revisions, scorecards)
            guard isCurrent(link) else { return }
            evolutionTimeline = loaded.0
            memoryTimeline = loaded.1
            evolutionProposals = loaded.2
            evolutionRevisions = loaded.3
            evolutionScorecards = loaded.4
            evolutionProblem = nil
            evolutionLoaded = true
        } catch {
            guard isCurrent(link) else { return }
            evolutionProblem = Self.describe(error)
            evolutionLoaded = true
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
