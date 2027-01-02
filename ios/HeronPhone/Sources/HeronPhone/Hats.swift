import HeronAvatar

/// A hat an agent offers after so many jobs that really finished. Every hat can be worn without that too, as on the Mac.
public struct Hat: Equatable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var jobs: Int
}

public enum Hats {
    private static let names = ["cap": "Cap", "beanie": "Beanie", "headphones": "Headphones", "party": "Party hat", "flower": "Flower", "tophat": "Top hat", "crown": "Crown", "wizard": "Wizard hat", "cowboy": "Cowboy hat", "hardhat": "Hard hat", "chef": "Chef hat", "graduate": "Mortarboard", "santa": "Santa hat"]
    private static let steps = [5, 10, 25, 50]
    private static let sets = [["beanie", "cowboy", "hardhat", "crown"], ["flower", "beanie", "chef", "tophat"], ["cap", "party", "headphones", "graduate"], ["cap", "headphones", "wizard", "crown"]]

    /// An agent's own four for its milestones, always the same ones.
    public static func of(_ agent: String) -> [Hat] {
        zip(sets[OfficeHash.of(agent) % sets.count], steps).map { Hat(id: $0, name: names[$0] ?? $0, jobs: $1) }
    }
}
