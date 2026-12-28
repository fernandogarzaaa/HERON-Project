import XCTest
@testable import HeronPhone

@MainActor
final class EvolutionOrderingTests: XCTestCase {
    func testLateFailureCannotHideANewerTimeline() async {
        let link = TimelineLink()
        let model = studio(link)
        await link.beforeFirstReply(failing: true) { await model.loadEvolutionStudio() }
        await model.loadEvolutionStudio()
        XCTAssertTrue(model.evolutionLoaded)
        XCTAssertNil(model.evolutionProblem)
        XCTAssertEqual(model.evolutionStudioItems.map(\.title), ["Current"])
    }

    func testLateSuccessCannotReplaceANewerTimeline() async {
        let link = TimelineLink()
        let model = studio(link)
        await link.beforeFirstReply { await model.loadEvolutionStudio() }
        await model.loadEvolutionStudio()
        XCTAssertNil(model.evolutionProblem)
        XCTAssertEqual(model.evolutionStudioItems.map(\.title), ["Current"])
    }

    func testChangingComputerDropsThePendingReplyEvenIfTheLinkIsReused() async {
        let link = TimelineLink()
        let model = studio(link)
        await link.beforeFirstReply { await model.choose("two") }
        await model.loadEvolutionStudio()
        XCTAssertFalse(model.evolutionLoaded)
        XCTAssertTrue(model.evolutionStudioItems.isEmpty)
        XCTAssertNil(model.evolutionProblem)
        await model.loadEvolutionStudio()
        XCTAssertEqual(model.evolutionStudioItems.map(\.title), ["Current"])
    }

    private let suite = "heron-evolution-\(UUID().uuidString)"

    override func tearDown() async throws {
        UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
    }

    private func studio(_ link: TimelineLink) -> PhoneModel {
        let computers = ["one", "two"].map { Computer(id: $0, name: $0, hosts: [], port: 7879, fingerprint: $0, key: "k") }
        return PhoneModel(vault: MemoryVault(computers),
                          settings: UserDefaults(suiteName: suite)!,
                          connect: { _ in link })
    }
}

private actor TimelineLink: HeronLink {
    private var action: (@Sendable () async -> Void)?
    private var fail = false

    func beforeFirstReply(failing: Bool = false, _ action: @escaping @Sendable () async -> Void) {
        self.action = action
        fail = failing
    }

    func evolutionTimeline() async throws -> [EvolutionTimelineItem] {
        let old = action != nil
        if let first = action {
            action = nil
            await first()
            if fail { throw LinkError.unreachable }
        }
        let title = old ? "Old" : "Current"
        return try EvolutionStudioWire.timeline(Data(#"{"items":[{"id":"memory:1","kind":"memory","title":"\#(title)"}]}"#.utf8))
    }

    func memoryTimeline() -> [EvolutionTimelineItem] { [] }
    func evolutionProposals() -> EvolutionProposalList { EvolutionProposalList() }
    func evolutionRevisions() -> [SkillEvolutionRevision] { [] }
    func evolutionScorecards() -> [SkillEvolutionScorecard] { [] }

    func hello() throws -> Hello { throw LinkError.unreachable }
    func today() throws -> Today { throw LinkError.unreachable }
    func workers() throws -> [Worker] { throw LinkError.unreachable }
    func conversations() throws -> [Conversation] { throw LinkError.unreachable }
    func transcript(_ id: String) throws -> Transcript { throw LinkError.unreachable }
    func needs() throws -> [Need] { throw LinkError.unreachable }
    func answer(_ need: Need, allow: Bool) throws { throw LinkError.unreachable }
    func send(_ message: Outgoing) throws -> String { throw LinkError.unreachable }
    func stop(_ session: String) throws { throw LinkError.unreachable }
    func notify(at address: PushAddress?) throws { throw LinkError.unreachable }
    nonisolated func events(since: Int?) -> AsyncThrowingStream<HeronEvent, Error> { AsyncThrowingStream { $0.finish() } }
}
