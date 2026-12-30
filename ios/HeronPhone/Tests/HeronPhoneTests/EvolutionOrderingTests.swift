import XCTest
@testable import HeronPhone

@MainActor
final class EvolutionOrderingTests: XCTestCase {
    func testPhoneDiscardsExpiredProposalsAndCannotResurrectAForgottenMemoryFromAnotherRead() async {
        let model = studio(TimelineLink(expiring: true))
        await model.loadEvolutionStudio()
        XCTAssertNil(model.evolutionProblem)
        XCTAssertEqual(model.evolutionStudioItems.map(\.title), ["Current"])
        XCTAssertEqual(model.evolutionProposals.memory.map(\.id), ["keep"])
        XCTAssertTrue(model.evolutionProposals.memory.flatMap(\.members).isEmpty)
        model.expireStudioMemories(at: Date(timeIntervalSince1970: 4_102_444_800))
        XCTAssertTrue(model.evolutionStudioItems.isEmpty)
        XCTAssertTrue(model.evolutionProposals.memory.isEmpty)
    }

    func testForgetNoticeClearsTheTimelineAndRejectsAnOlderReply() async {
        let link = TimelineLink()
        let model = studio(link)
        await model.loadEvolutionStudio()
        XCTAssertEqual(model.evolutionStudioItems.map(\.title), ["Current"])
        await link.beforeFirstReply { await model.take(HeronEvent("memory_changed")) }
        await model.loadEvolutionStudio()
        XCTAssertTrue(model.evolutionStudioItems.isEmpty)
        XCTAssertFalse(model.evolutionLoaded)
        XCTAssertNil(model.evolutionProblem)
    }

    func testForgottenFactAndProposalCannotStayOnAnOpenPhone() async {
        let model = studio(TimelineLink(expiring: true))
        await model.loadEvolutionStudio()
        XCTAssertEqual(model.evolutionProposals.memory.map(\.id), ["keep"])
        let revision = model.evolutionRefreshID
        await model.take(HeronEvent("memory_changed"))
        XCTAssertNotEqual(model.evolutionRefreshID, revision)
        XCTAssertTrue(model.evolutionStudioItems.isEmpty)
        XCTAssertTrue(model.evolutionProposals.memory.isEmpty)
        XCTAssertNil(model.evolutionExpiry)
    }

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
    private let expiring: Bool

    init(expiring: Bool = false) { self.expiring = expiring }
    private var fail = false

    func beforeFirstReply(failing: Bool = false, _ action: @escaping @Sendable () async -> Void) {
        self.action = action
        fail = failing
    }

    func evolutionTimeline() async throws -> [EvolutionTimelineItem] {
        if expiring {
            return try EvolutionStudioWire.timeline(Data(#"{"items":[{"kind":"memory","id":"memory:1","title":"Expired","valid_until":1},{"kind":"memory","id":"memory:3","title":"Current","valid_until":4102444800},{"kind":"memory_proposal","id":"memory_proposal:old","title":"Old proposal","valid_until":1}]}"#.utf8))
        }
        let old = action != nil
        if let first = action {
            action = nil
            await first()
            if fail { throw LinkError.unreachable }
        }
        let title = old ? "Old" : "Current"
        return try EvolutionStudioWire.timeline(Data(#"{"items":[{"id":"memory:1","kind":"memory","title":"\#(title)"}]}"#.utf8))
    }

    func memoryTimeline() throws -> [EvolutionTimelineItem] {
        guard expiring else { return [] }
        return try EvolutionStudioWire.timeline(Data(#"{"items":[{"kind":"memory","id":"memory:2","title":"Forgotten"}]}"#.utf8))
    }

    func evolutionProposals() throws -> EvolutionProposalList {
        guard expiring else { return EvolutionProposalList() }
        return try EvolutionStudioWire.proposals(Data(#"{"memory":[{"id":"old","status":"pending","valid_until":1,"detail":{"members":[{"id":1,"content":"Expired correction"}]}},{"id":"keep","status":"pending","valid_until":4102444800}]}"#.utf8))
    }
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
