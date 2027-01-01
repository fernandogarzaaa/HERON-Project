import HeronAvatar

/// A hat an agent earns with jobs that really finished.
public struct Hat: Equatable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var jobs: Int
}

public enum Hats {
    private static let names = ["cap": "Cap", "beanie": "Beanie", "headphones": "Headphones", "party": "Party hat", "flower": "Flower", "tophat": "Top hat", "crown": "Crown", "wizard": "Wizard hat", "cowboy": "Cowboy hat", "hardhat": "Hard hat", "chef": "Chef hat", "graduate": "Mortarboard", "santa": "Santa hat"]
    private static let steps = [5, 10, 25, 50]
    private static let sets = [["beanie", "cowboy", "hardhat", "crown"], ["flower", "beanie", "chef", "tophat"], ["cap", "party", "headphones", "graduate"], ["cap", "headphones", "wizard", "crown"]]

    /// An agent's own four, always the same ones.
    public static func of(_ agent: String) -> [Hat] {
        zip(sets[OfficeHash.of(agent) % sets.count], steps).map { Hat(id: $0, name: names[$0] ?? $0, jobs: $1) }
    }

    static func choices(for agent: String, jobs: Int, saved: String) -> [CreatorHat] {
        let rewards = of(agent)
        return AgentLook.hats.map { id in
            if id == "none" || id == saved { return CreatorHat(id) }
            guard let hat = rewards.first(where: { $0.id == id }) else {
                return CreatorHat(id, requirement: "Choose on Mac")
            }
            return CreatorHat(id, requirement: jobs < hat.jobs ? "At \(hat.jobs) jobs" : nil)
        }
    }

    public static func next(_ agent: String, after jobs: Int) -> Hat? { of(agent).first { $0.jobs > jobs } }
}
