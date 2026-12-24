import XCTest
@testable import HeronPhone

final class MemoryVault: ComputerVault, @unchecked Sendable {
    private let lock = NSLock()
    private var kept: [Computer]
    init(_ kept: [Computer] = []) { self.kept = kept }
    func load() -> [Computer] { lock.withLock { kept } }
    func save(_ computers: [Computer]) { lock.withLock { kept = computers } }
}

@MainActor
final class PhoneModelTests: XCTestCase {
    private func computer(_ id: String, _ sha: String = "A") -> Computer {
        Computer(id: id, name: id, hosts: ["\(id).local"], port: 7879, fingerprint: sha, key: "k")
    }

    /// Waits for something the model does by itself, up to five seconds.
    private func until(_ what: String, _ done: () -> Bool) async {
        for _ in 0..<500 where !done() { try? await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(done(), what)
    }

    private func demo() async -> PhoneModel {
        let model = PhoneModel(vault: MemoryVault())
        model.choose(PhoneModel.demoID)
        model.resume()
        await until("connected") { model.status == .awake }
        return model
    }

    func testAComputerPairedAgainReplacesItselfAndAnotherIsAdded() throws {
        let vault = MemoryVault()
        let model = PhoneModel(vault: vault)
        XCTAssertNil(model.chosen)
        try model.keep(computer("one"))
        try model.keep(computer("two", "B"))
        try model.keep(computer("one-again"))
        XCTAssertEqual(vault.load().map(\.id), ["one-again", "two"])
        XCTAssertEqual(model.chosen, "one-again")
        model.forget("one-again")
        XCTAssertEqual(model.chosen, "two")
        model.forget("two")
        XCTAssertNil(model.chosen)
        XCTAssertTrue(vault.load().isEmpty)
    }

    func testTheAppOpensTheComputerChosenLast() throws {
        let vault = MemoryVault([computer("one"), computer("two", "B"), computer("three", "C")])
        let model = PhoneModel(vault: vault)
        XCTAssertEqual(model.chosen, "one")
        model.choose("three")
        XCTAssertEqual(PhoneModel(vault: vault).chosen, "three")
        model.choose(PhoneModel.demoID)
        XCTAssertEqual(vault.load().map(\.id), ["three", "one", "two"], "looking at the demo changes nothing")
    }

    func testAMessageStartsAConversationAndTheReplyArrives() async {
        let model = await demo()
        let sent = await model.send("  Sort my photos ")
        XCTAssertTrue(sent)
        XCTAssertNotNil(model.openID)
        await until("the reply") { model.transcript?.lines.count == 2 && model.transcript?.busy == false }
        XCTAssertEqual(model.transcript?.lines.first?.text, "Sort my photos")
        XCTAssertNil(model.live[model.openID ?? ""], "the saved reply replaces the one that came in")
        let nothing = await model.send("   ")
        XCTAssertFalse(nothing)
    }

    func testYesNeedsTheOwnerAndNoDoesNot() async throws {
        let model = await demo()
        let may = try XCTUnwrap(model.needs.first(where: \.phoneMayAllow))
        let mayNot = try XCTUnwrap(model.needs.first { !$0.phoneMayAllow })
        await model.answer(may, allow: true) { false }
        XCTAssertEqual(model.needs.count, 2, "not confirmed, so nothing was sent")
        await model.answer(mayNot, allow: true) { XCTFail("the phone may not allow this"); return true }
        XCTAssertEqual(model.needs.count, 2)
        await model.answer(may, allow: true) { true }
        await model.answer(mayNot, allow: false) { XCTFail("no needs no face"); return false }
        XCTAssertTrue(model.needs.isEmpty)
    }

    func testAPhoneTheComputerRemovedSaysSoAndStopsTrying() async {
        let model = PhoneModel(vault: MemoryVault([computer("one")])) { _ in RemovedLink() }
        model.resume()
        await until("told") { model.status == .notPaired("Pair it again.") }
        XCTAssertEqual(model.computers.count, 1, "the owner decides whether to forget it")
    }
}

private final class RemovedLink: HeronLink {
    private let no = LinkError.notPaired("Pair it again.")
    func hello() async throws -> Hello { throw no }
    func today() async throws -> Today { throw no }
    func workers() async throws -> [Worker] { throw no }
    func conversations() async throws -> [Conversation] { throw no }
    func transcript(_ id: String) async throws -> Transcript { throw no }
    func needs() async throws -> [Need] { throw no }
    func answer(_ need: Need, allow: Bool) async throws { throw no }
    func send(_ text: String, session: String?, agent: String?) async throws -> String { throw no }
    func stop(_ session: String) async throws { throw no }
    func notify(at address: PushAddress?) async throws { throw no }
    func events(since: Int?) -> AsyncThrowingStream<HeronEvent, Error> { AsyncThrowingStream { $0.finish(throwing: no) } }
}
