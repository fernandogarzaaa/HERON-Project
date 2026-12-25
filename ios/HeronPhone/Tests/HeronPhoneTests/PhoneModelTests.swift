import CryptoKit
import HeronAvatar
import HeronPlaces
import XCTest
@testable import HeronPhone

final class MemoryVault: ComputerVault, @unchecked Sendable {
    private let lock = NSLock()
    private var kept: [Computer]
    init(_ kept: [Computer] = []) { self.kept = kept }
    func load() -> [Computer] { lock.withLock { kept } }
    func save(_ computers: [Computer]) { lock.withLock { kept = computers } }
}

/// Signs without asking anyone, and counts.
final class OpenSigner: Signer, @unchecked Sendable {
    private let lock = NSLock()
    private var keys: [String: P256.Signing.PrivateKey] = [:]
    let isAvailable = true
    var stops = false
    func publicKey(for computer: String) -> Data? { lock.withLock { keys[computer]?.publicKey.x963Representation } }
    func make(for computer: Computer) throws -> SigningKey? {
        let key = P256.Signing.PrivateKey(), open = key.publicKey.x963Representation
        lock.withLock { keys[computer.id] = key }
        return SigningKey(publicKey: open, proof: try key.signature(for: SigningKey.message(publicKey: open, computer: computer)).derRepresentation)
    }
    func sign(_ message: Data, for computer: String, why: String) throws -> Data? { stops ? nil : try lock.withLock { keys[computer] }?.signature(for: message).derRepresentation }
    func forget(_ computer: String) { lock.withLock { keys[computer] = nil } }
}

/// What a test's computer doesn't say, nobody answers.
extension HeronLink {
    func offer(_ key: SigningKey) async throws { throw LinkError.unreachable }
    func card(for need: Need) async throws -> ApprovalCard { throw LinkError.unreachable }
    func allow(_ card: ApprovalCard, signature: Data) async throws { throw LinkError.unreachable }
    func finished() async throws -> Finished { throw LinkError.unreachable }
    func looks() async throws -> [String: AgentLook] { throw LinkError.unreachable }
    func wear(_ look: AgentLook, agent: String) async throws { throw LinkError.unreachable }
    func describe(_ words: String, agent: String, from look: AgentLook) async throws -> Fitting { throw LinkError.unreachable }
    func place() async throws -> HeronPlace { throw LinkError.unreachable }
    func settle(in place: HeronPlace) async throws { throw LinkError.unreachable }
    func imagine(_ words: String, from place: HeronPlace) async throws -> ImaginedPlace { throw LinkError.unreachable }
    func starters() async throws -> [Starter] { throw LinkError.unreachable }
    func drawUp(_ words: String, from draft: BotDraft?) async throws -> DrawnBot { throw LinkError.unreachable }
    func add(_ bot: BotDraft) async throws -> String { throw LinkError.unreachable }
    func teams() async throws -> [TeamChat] { throw LinkError.unreachable }
    func startTeam(_ job: String, bots: [String]) async throws -> String { throw LinkError.unreachable }
    func models() async throws -> ModelMenu { throw LinkError.unreachable }
    func models(of account: String) async throws -> [String] { throw LinkError.unreachable }
    func switchModel(of bot: String, to pick: ModelPick) async throws { throw LinkError.unreachable }
    func speak(_ text: String, agent: String) async throws -> Data? { throw LinkError.unreachable }
    func say(_ said: Said) async throws -> AsyncThrowingStream<HeronEvent, Error> { throw LinkError.unreachable }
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
        let need = try XCTUnwrap(model.needs.first)
        XCTAssertEqual(model.needs(of: "willow"), [need])
        await model.answer(need, allow: true) { false }
        XCTAssertEqual(model.needs.count, 1, "not confirmed, so nothing was sent")
        await model.answer(need, allow: false) { XCTFail("no needs no face"); return false }
        XCTAssertTrue(model.needs.isEmpty)
    }

    private func signing(_ link: SigningLink, _ signer: OpenSigner) async -> PhoneModel {
        let settings = UserDefaults(suiteName: "heron-tests-\(UUID().uuidString)")!
        let model = PhoneModel(vault: MemoryVault([computer("one", String(repeating: "AB", count: 32))]), signer: signer, settings: settings, connect: { _ in link })
        model.resume()
        await until("connected") { model.status == .awake }
        return model
    }

    func testAYesIsSignedForExactlyWhatTheCardSays() async throws {
        let link = SigningLink(), signer = OpenSigner()
        let model = await signing(link, signer)
        await model.startApproving()
        XCTAssertEqual(model.approving, .waiting)
        let digits = await link.digits
        XCTAssertEqual(model.digits, digits, "both sides show the same six numbers")
        let need = try XCTUnwrap(model.needs.first)
        await model.answer(need, allow: true) { XCTFail("a passcode is not enough for this"); return true }
        XCTAssertEqual(model.needs.count, 1)
        let drawn = await model.card(for: need)
        let card = try XCTUnwrap(drawn)
        signer.stops = true
        let stopped = await model.allow(need, card)
        XCTAssertFalse(stopped, "the owner closed Face ID")
        signer.stops = false
        let taken = await model.allow(need, card)
        XCTAssertTrue(taken)
        XCTAssertTrue(model.needs.isEmpty)
    }

    func testNothingIsWrittenToAnAIBeforeTheOwnerAllowedIt() async {
        let model = await signing(SigningLink(), OpenSigner())
        XCTAssertTrue(model.asksAI)
        XCTAssertEqual(model.aiToAllow, ["Anthropic"])
        model.asksAI = false
        let sent = await model.send("Hello")
        XCTAssertFalse(sent)
        XCTAssertTrue(model.asksAI, "asked again")
        model.allowAI()
        XCTAssertFalse(model.asksAI)
        let after = await model.send("Hello")
        XCTAssertTrue(after)
    }

    func testTheYesToAnAICanBeTakenBack() async {
        let model = await signing(SigningLink(), OpenSigner())
        let unasked = await model.send("Hello")
        XCTAssertFalse(unasked)
        model.allowAI()
        XCTAssertEqual(model.aiAllowed, ["Anthropic"])
        model.stopAI()
        XCTAssertTrue(model.aiAllowed.isEmpty)
        let stopped = await model.send("Hello")
        XCTAssertFalse(stopped, "nothing goes out after the yes was taken back")
        XCTAssertTrue(model.asksAI)
    }

    func testAFinishedJobIsCaughtOnceWithTheHatItEarned() async throws {
        let model = await demo()
        XCTAssertTrue(model.catches.isEmpty, "jobs from before the app opened are only in the book")
        await model.answer(try XCTUnwrap(model.needs.first), allow: true)
        await until("caught") { !model.catches.isEmpty }
        let done = try XCTUnwrap(model.catches.first)
        XCTAssertEqual(done.job.agent, "willow")
        XCTAssertEqual(done.hat, Hats.of("willow").first { $0.jobs == 25 })
        model.shown(done)
        XCTAssertTrue(model.catches.isEmpty)
    }

    func testTwoComputersWithOneNameAreToldApart() {
        var one = computer("one"), two = computer("two", "B")
        (one.name, two.name) = ("Mac", "Mac")
        let model = PhoneModel(vault: MemoryVault([one, two, computer("three", "C")]))
        XCTAssertEqual(model.computers.map(model.label), ["Mac (one.local)", "Mac (two.local)", "three"])
    }

    func testAPhoneTheComputerRemovedSaysSoAndStopsTrying() async {
        let model = PhoneModel(vault: MemoryVault([computer("one")]), connect: { _ in RemovedLink() })
        model.resume()
        await until("told") { model.status == .notPaired("Pair it again.") }
        XCTAssertEqual(model.computers.count, 1, "the owner decides whether to forget it")
    }

    func testThePlaceIsKeptOnTheComputerAndHere() async {
        let model = await demo()
        XCTAssertEqual(model.place, HeronPlace())
        let made = await model.imagine("a beach", from: model.place)
        XCTAssertNotNil(made)
        XCTAssertEqual(model.place, HeronPlace(), "it is only tried")
        var beach = HeronPlace().moved(to: "beach")
        beach.hour = "dusk"
        let kept = await model.settle(in: beach)
        XCTAssertTrue(kept)
        await model.refresh()
        XCTAssertEqual(model.place, beach)
    }

    func testANewBotJoinsTheTeamOnce() async {
        let model = await demo(), count = model.workers.count
        guard var draft = await model.drawUp("someone for my bills", from: nil)?.draft else { return XCTFail("no draft") }
        XCTAssertEqual(model.workers.count, count, "a draft is nobody yet")
        draft.name = "Penny"
        let id = await model.add(draft)
        XCTAssertEqual(model.workers.first { $0.id == id }?.name, "Penny")
        XCTAssertEqual(id.map(model.look), draft.look)
        let twice = await model.add(draft)
        XCTAssertNil(twice)
        XCTAssertNotNil(model.problem)
    }

    func testBotsBroughtTogetherTalkInOneChatAndTheOneCalledAnswers() async throws {
        let model = await demo()
        XCTAssertEqual(model.teams, [])
        let alone = await model.startTeam("Write the news", bots: ["willow"])
        XCTAssertNil(alone)
        XCTAssertNotNil(model.problem)
        let made = await model.startTeam("Write the news", bots: ["willow", "reed"])
        let id = try XCTUnwrap(made)
        await until("the first one has the word") { model.team(id)?.speaker?.name == "Willow" }
        await until("the others hear it") { model.teamSaid?.session == id }
        XCTAssertEqual(model.teamSaid?.character, "willow")
        await until("the next one answers") { model.team(id)?.speaker?.name == "Reed" }

        // Written while they work, and only for one of them.
        let sent = await model.write("make it shorter", in: id, to: "Reed")
        XCTAssertTrue(sent)
        XCTAssertEqual(model.openID, id)
        XCTAssertEqual(model.transcript?.lines.last?.text, "@Reed make it shorter")
        await until("the called one answers") { model.transcript?.lines.last.flatMap { model.team(id)?.post($0.text) }?.name == "Reed" }
        await model.stop(id)
        await until("they stopped") { model.team(id)?.busy == false }
        XCTAssertEqual(model.team(id)?.status, .stopped)
    }

    func testAComputerWithoutTeamsOffersNone() async {
        let model = await signing(SigningLink(), OpenSigner())
        XCTAssertNil(model.teams)
    }

    func testABotMovesToAnotherModel() async {
        let model = await demo(), pick = ModelPick(account: "chatgpt", model: "gpt-6-astra")
        let kept = await model.switchModel(of: "reed", to: pick)
        XCTAssertTrue(kept)
        let menu = await model.models()
        XCTAssertEqual(menu?.pick(of: "reed"), pick)
        XCTAssertEqual(menu?.words(pick), "ChatGPT, gpt-6-astra")
        XCTAssertEqual(menu.map { $0.pick(of: "heron") }, ModelPick())
        XCTAssertNil(menu?.words(ModelPick(account: "gone")))
    }

    /// The computer decides what a bot may do, so nothing about that is sent.
    func testABotDraftSaysOnlyWhoItIsAndHowItLooks() throws {
        let sent = try JSONSerialization.jsonObject(with: JSONEncoder().encode(BotDraft(name: "Penny", title: "Money watcher", starter: "planner"))) as? [String: Any]
        XCTAssertEqual(sent.map { Set($0.keys) }, ["name", "identity", "look", "starter"])
        let answer = #"{"draft": {"name": "Max", "identity": {"title": "Cook", "personality": "", "expertise": ["soup"]}, "look": {"body": "bear"}}, "note": ""}"#
        let read = try Wire.decode(DrawnBot.self, Data(answer.utf8)).draft
        XCTAssertEqual([read.name, read.title, read.look.body, read.look.wear], ["Max", "Cook", "bear", "none"])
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

/// A computer with one question that needs a signed yes. It checks the signature as the real one does.
private actor SigningLink: HeronLink {
    private var key: Data?
    private var waits = true
    private(set) var digits: String?
    private let me = Computer(id: "one", name: "one", hosts: ["one.local"], port: 7879, fingerprint: String(repeating: "AB", count: 32), key: "k")

    func hello() -> Hello { Hello(computer: "one", hosts: [], ready: true, ai: ["Anthropic"]) }
    func today() -> Today { Today() }
    func workers() -> [Worker] { [] }
    func conversations() -> [Conversation] { [] }
    func transcript(_ id: String) -> Transcript { Transcript(id: id, title: "", messages: [], busy: false, team: false) }
    func needs() -> [Need] { waits ? [Need(kind: .parked(4), tool: "shell", summary: "rm old.txt", phoneMayAllow: false, phoneMaySign: true)] : [] }
    func answer(_ need: Need, allow: Bool) throws { throw LinkError.refused("Only with a signature.") }
    func send(_ text: String, session: String?, agent: String?) -> String { "s" }
    func stop(_ session: String) {}
    func notify(at address: PushAddress?) {}
    nonisolated func events(since: Int?) -> AsyncThrowingStream<HeronEvent, Error> { AsyncThrowingStream { _ in } }

    func offer(_ key: SigningKey) { (self.key, digits) = (key.publicKey, SigningKey.digits(publicKey: key.publicKey, computer: me)) }
    func card(for need: Need) throws -> ApprovalCard {
        let said: [String: Any] = ["v": 2, "computer": me.fingerprint, "phone": me.id, "kind": "parked", "id": "4", "nonce": "bm9uY2U=", "until": 9_999_999_999, "tool": "shell", "tainted": false, "who": "Heron", "text": "command: rm old.txt", "warnings": ["This deletes or throws away: rm old.txt"]]
        return try ApprovalCard(JSONSerialization.data(withJSONObject: said), for: need, computer: me.fingerprint, phone: me.id)
    }
    func allow(_ card: ApprovalCard, signature: Data) throws {
        guard let key, try P256.Signing.PublicKey(x963Representation: key).isValidSignature(.init(derRepresentation: signature), for: Data("heron-approve-v1\0".utf8) + card.bytes) else { throw LinkError.refused("Not signed by this phone.") }
        waits = false
    }
}
