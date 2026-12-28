import CryptoKit
import HeronAvatar
import HeronPlaces
import HeronPush
import XCTest
@testable import HeronPhone

final class MemoryVault: ComputerVault, @unchecked Sendable {
    private let lock = NSLock()
    private var kept: [Computer]
    /// As right after the phone starts, before its first unlock.
    private var locked: Bool
    init(_ kept: [Computer] = [], locked: Bool = false) { (self.kept, self.locked) = (kept, locked) }
    func unlock() { lock.withLock { locked = false } }
    func load() throws -> [Computer] { try lock.withLock { if locked { throw KeychainVault.Failed(status: errSecInteractionNotAllowed) } else { kept } } }
    func save(_ computers: [Computer]) { lock.withLock { kept = computers } }
}

/// Signs without asking anyone, and counts.
final class OpenSigner: Signer, @unchecked Sendable {
    private let lock = NSLock()
    private var keys: [String: P256.Signing.PrivateKey] = [:]
    private var new: [String: P256.Signing.PrivateKey] = [:]
    let isAvailable = true
    var stops = false
    func inUse(_ computer: String) -> Data? { lock.withLock { keys[computer]?.publicKey.x963Representation } }
    func has(_ key: Data, for computer: String) -> Bool { lock.withLock { [keys, new].contains { $0[computer]?.publicKey.x963Representation == key } } }
    func make(for computer: Computer) throws -> SigningKey? {
        let key = P256.Signing.PrivateKey(), open = key.publicKey.x963Representation
        lock.withLock { new[computer.id] = key }
        return SigningKey(publicKey: open, proof: try key.signature(for: SigningKey.message(publicKey: open, computer: computer)).derRepresentation)
    }
    func use(_ key: Data, for computer: String) -> Bool {
        lock.withLock {
            if new[computer]?.publicKey.x963Representation == key { keys[computer] = new.removeValue(forKey: computer) }
            return keys[computer]?.publicKey.x963Representation == key
        }
    }
    func sign(_ message: Data, for computer: String, why: String) throws -> Data? { stops ? nil : try lock.withLock { keys[computer] }?.signature(for: message).derRepresentation }
    func forget(_ computer: String) { lock.withLock { (keys[computer], new[computer]) = (nil, nil) } }
}

/// What a test's computer doesn't say, nobody answers.
extension HeronLink {
    func offer(_ key: SigningKey) async throws -> Data { throw LinkError.unreachable }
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
    func pages() async throws -> [LittlePage] { throw LinkError.unreachable }
    func page(_ id: Int) async throws -> PageReading { throw LinkError.unreachable }
    func change(page id: Int, base: Int, content: String) async throws -> Int { throw LinkError.unreachable }
    func keep(page id: Int, _ kept: Bool) async throws { throw LinkError.unreachable }
}

@MainActor
final class PhoneModelTests: XCTestCase {
    #if os(iOS)
    func testWorkCardRegistrationRechecksTheDestinationAfterLeaving() async {
        typealias Registration = CardKeeper.Registration
        let request = Registration(activity: "a", token: "first", computer: "one")
        let replacements: [Registration] = [
            .init(activity: "b", token: "first", computer: "one"),
            .init(activity: "a", token: "second", computer: "one"),
            .init(activity: "a", token: "first", computer: "two"),
            .init(activity: nil, token: nil, computer: nil),
            request,
        ]
        for next in replacements {
            var active = request
            var sent = 0
            let link = await CardKeeper.register(request, after: {
                await Task.yield()
                active = next
            }, current: { active }, send: {
                sent += 1
                return DemoLink()
            })
            XCTAssertEqual(sent, next == request ? 1 : 0, "\(next)")
            XCTAssertEqual(link != nil, next == request, "\(next)")
        }
    }

    func testEndingWorkKeepsAReplacementActivity() async {
        for next in ["a", "b"] {
            var active: String? = "a"
            await CardKeeper.endWork("a", current: { active }, end: {
                await Task.yield()
                active = next
            }, forget: { active = nil })
            XCTAssertEqual(active, next == "a" ? nil : "b")
        }
    }
    #endif

    private func computer(_ id: String, _ sha: String = "A") -> Computer {
        Computer(id: id, name: id, hosts: ["\(id).local"], port: 7879, fingerprint: sha, key: "k")
    }

    /// Waits for something the model does by itself, up to five seconds.
    private func until(_ what: String, _ done: () -> Bool) async {
        for _ in 0..<500 where !done() { try? await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(done(), what)
    }

    private struct PairingKeys: PushKeys {
        func key(for computer: String) throws -> Data { throw LinkError.unreachable }
        func forget(_ computer: String) {}
    }

    private func offlinePhone(_ vault: MemoryVault, connect: @escaping @Sendable (Computer) -> any HeronLink = { _ in DemoLink() }) -> PhoneModel {
        let id = "pairing-\(UUID().uuidString)"
        let settings = UserDefaults(suiteName: id)!
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(id)
        addTeardownBlock {
            UserDefaults(suiteName: id)?.removePersistentDomain(forName: id)
            try? FileManager.default.removeItem(at: folder)
        }
        let reach = PhoneReach(data: NoPhoneData(), places: PlaceJobs(), settings: settings)
        return PhoneModel(vault: vault, pushKeys: PairingKeys(), signer: OpenSigner(), settings: settings,
                          outbox: Outbox(folder: folder), reach: reach, connect: connect)
    }

    private func demo() async -> PhoneModel {
        let model = PhoneModel(vault: MemoryVault())
        model.choose(PhoneModel.demoID)
        model.resume()
        await until("connected") { model.status == .awake }
        return model
    }

    @MainActor private final class ReadingLink: HeronLink {
        var starting: (() -> Void)?
        var reading: (() -> Void)?
        var pages: [Data] = []
        var stops = 0
        var onStop: (() throws -> Void)?
        var deleted: [String] = []

        func deleteClone(_ id: String) async throws { deleted.append(id) }

        func startClone(_ name: String, mine: Bool) async throws -> Reading {
            starting?()
            return Reading(id: "same", pages: ["first", "second"])
        }

        func read(_ reading: Reading, page: Int, sound: Data) async throws -> Voice? {
            pages.append(sound)
            self.reading?()
            return page == 0 ? nil : Voice(engine: "pocket", id: reading.id, name: "Fixture", cloned: true)
        }

        func stopClone() async throws {
            stops += 1
            try onStop?()
        }
        func hello() async throws -> Hello { throw LinkError.unreachable }
        func today() async throws -> Today { throw LinkError.unreachable }
        func workers() async throws -> [Worker] { throw LinkError.unreachable }
        func conversations() async throws -> [Conversation] { throw LinkError.unreachable }
        func transcript(_ id: String) async throws -> Transcript { throw LinkError.unreachable }
        func needs() async throws -> [Need] { throw LinkError.unreachable }
        func answer(_ need: Need, allow: Bool) async throws { throw LinkError.unreachable }
        func send(_ message: Outgoing) async throws -> String { throw LinkError.unreachable }
        func stop(_ session: String) async throws { throw LinkError.unreachable }
        func notify(at address: PushAddress?) async throws { throw LinkError.unreachable }
        nonisolated func events(since: Int?) -> AsyncThrowingStream<HeronEvent, Error> { AsyncThrowingStream { $0.finish() } }
    }

    private func clonePhone() -> (PhoneModel, ReadingLink, ReadingLink) {
        let first = ReadingLink(), second = ReadingLink()
        let model = offlinePhone(MemoryVault([computer("one"), computer("two", "B")])) {
            $0.id == "one" ? first : second
        }
        return (model, first, second)
    }

    func testDelayedVoiceActionsCannotMoveToAnotherComputerOrAReusedLink() async {
        let (model, first, second) = clonePhone()
        let original = model.linkSelection
        let delayed = model.voiceAction(for: original) { await model.deleteClone("stale") }
        model.choose("two")
        await delayed.value
        XCTAssertTrue(first.deleted.isEmpty)
        XCTAssertTrue(second.deleted.isEmpty)
        model.choose("one")
        await model.voiceAction(for: original) { await model.deleteClone("stale") }.value
        XCTAssertTrue(first.deleted.isEmpty)
        await model.voiceAction(for: model.linkSelection) { await model.deleteClone("current") }.value
        XCTAssertEqual(first.deleted, ["current"])
    }

    func testAnInterruptedVoiceCleanupWarnsOnlyTheOriginalSelection() async throws {
        let (model, first, _) = clonePhone()
        first.onStop = { throw LinkError.unreachable }
        let initial = await model.startClone("Fixture", mine: true)
        XCTAssertNotNil(initial)
        model.stopClone()
        await until("Stop attempted") { first.stops == 1 }
        XCTAssertNotNil(model.problem)
        model.problem = nil

        let next = await model.startClone("Fixture", mine: true)
        XCTAssertNotNil(next)
        first.onStop = { [weak model] in
            model?.choose("two")
            model?.choose("one")
            throw LinkError.unreachable
        }
        model.stopClone()
        await until("Second stop attempted") { first.stops == 2 }
        XCTAssertNil(model.problem)
    }

    func testCloneNeverSendsARecordingOrCancellationToTheNextComputer() async throws {
        let (model, first, second) = clonePhone()
        let result = await model.startClone("Fixture", mine: true)
        let reading = try XCTUnwrap(result)
        model.choose("two")
        do {
            _ = try await model.read(reading, page: 0, sound: Data([1]))
            XCTFail("The old page should be rejected")
        } catch is CancellationError {}
        model.stopClone()
        await until("Only the initiating computer receives a stop") { first.stops + second.stops > 0 }
        XCTAssertEqual(first.stops, 1)
        XCTAssertEqual(second.stops, 0)
        XCTAssertTrue(first.pages.isEmpty && second.pages.isEmpty)
    }

    func testCloneCanReuseTheSameRemoteIDWithoutAcceptingTheOldRecording() async throws {
        let (model, first, second) = clonePhone()
        let start = await model.startClone("Fixture", mine: true)
        let old = try XCTUnwrap(start)
        model.choose("two")
        let restart = await model.startClone("Another", mine: false)
        let current = try XCTUnwrap(restart)
        XCTAssertEqual(current.id, old.id)
        do {
            _ = try await model.read(old, page: 0, sound: Data([1]))
            XCTFail("Matching remote IDs must not join two readings")
        } catch is CancellationError {}
        let waiting = try await model.read(current, page: 0, sound: Data([2]))
        let made = try await model.read(current, page: 1, sound: Data([3]))
        XCTAssertNil(waiting)
        XCTAssertEqual(made?.name, "Fixture")
        XCTAssertTrue(first.pages.isEmpty)
        XCTAssertEqual(second.pages, [Data([2]), Data([3])])
        do {
            _ = try await model.read(current, page: 1, sound: Data([4]))
            XCTFail("A finished reading must reject further recordings")
        } catch is CancellationError {}
        XCTAssertEqual(second.pages.count, 2)
    }

    func testCloneDiscardsAnAnswerAfterSwitchingAwayAndBack() async throws {
        let (model, first, second) = clonePhone()
        let start = await model.startClone("Fixture", mine: true)
        let reading = try XCTUnwrap(start)
        first.reading = { [weak model] in
            model?.choose("two")
            model?.choose("one")
        }
        do {
            _ = try await model.read(reading, page: 1, sound: Data([5]))
            XCTFail("The previous selection must not publish its voice")
        } catch is CancellationError {}
        XCTAssertEqual(first.pages, [Data([5])])
        XCTAssertTrue(second.pages.isEmpty)
        XCTAssertNil(model.problem)
    }

    func testCloneDiscardsALateStartWhenTheSameLinkIsReused() async {
        let (model, first, second) = clonePhone()
        first.starting = { [weak model] in
            model?.choose("two")
            model?.choose("one")
        }
        let result = await model.startClone("Fixture", mine: true)
        XCTAssertNil(result)
        await until("The late reading is released") { first.stops == 1 }
        XCTAssertEqual(second.stops, 0)
        XCTAssertNil(model.problem)
    }

    #if os(iOS)
    func testClosingTheRecorderInvalidatesDelayedPermission() async throws {
        let recorder = VoiceRecorder()
        var decisions = [Bool]()
        var permission: CheckedContinuation<Void, Never>?
        recorder.requestAccess(using: {
            await withCheckedContinuation { permission = $0 }
        }) { result in
            decisions.append((try? result.get()) != nil)
        }
        let pending = try XCTUnwrap(recorder.access)
        await until("Waiting for microphone permission") { permission != nil }
        recorder.stop()
        permission?.resume()
        await pending.value
        XCTAssertTrue(decisions.isEmpty)
        XCTAssertNil(recorder.access)

        recorder.requestAccess(using: {}) { result in decisions.append((try? result.get()) != nil) }
        let next = try XCTUnwrap(recorder.access)
        await next.value
        XCTAssertEqual(decisions, [true])
        recorder.requestAccess(using: { throw LinkError.unreachable }) { result in
            decisions.append((try? result.get()) != nil)
        }
        let denied = try XCTUnwrap(recorder.access)
        await denied.value
        XCTAssertEqual(decisions, [true, false])
        XCTAssertNil(recorder.access)
    }

    func testPreviewNeverTakesOverAMinimizedCall() {
        let (model, _, _) = clonePhone()
        model.callBusy = { true }
        for engine in [Voice.personal, "pocket"] {
            let sample = VoiceSample()
            let voice = Voice(engine: engine, id: "test", name: "Test")
            sample.toggle(voice, model)
            XCTAssertNil(sample.now)
            XCTAssertFalse(sample.isLoading)
            XCTAssertNotNil(model.problem)
            sample.stop()
            model.problem = nil
        }
    }

    func testPersonalPreviewRequiresAudioBeforeSpeaking() async throws {
        var spoken = 0
        do {
            try await VoiceSample.playPersonal(open: { throw LinkError.unreachable }, say: { spoken += 1 })
            XCTFail("Opening the sound failed")
        } catch LinkError.unreachable {}
        XCTAssertEqual(spoken, 0)
        try await VoiceSample.playPersonal(open: {}, say: { spoken += 1 })
        XCTAssertEqual(spoken, 1)
    }
    #endif

    func testAComputerPairedAgainReplacesItselfAndAnotherIsAdded() throws {
        let vault = MemoryVault()
        let model = offlinePhone(vault)
        XCTAssertNil(model.chosen)
        try model.keep(computer("one"))
        try model.keep(computer("two", "B"))
        try model.keep(computer("one-again"))
        XCTAssertEqual(try vault.load().map(\.id), ["one-again", "two"])
        XCTAssertEqual(model.chosen, "one-again")
        model.forget("one-again")
        XCTAssertEqual(model.chosen, "two")
        model.forget("two")
        XCTAssertNil(model.chosen)
        XCTAssertTrue(try vault.load().isEmpty)
    }

    func testTheAppOpensTheComputerChosenLast() throws {
        let vault = MemoryVault([computer("one"), computer("two", "B"), computer("three", "C")])
        let model = offlinePhone(vault)
        XCTAssertEqual(model.chosen, "one")
        model.choose("three")
        XCTAssertEqual(offlinePhone(vault).chosen, "three")
        model.choose(PhoneModel.demoID)
        XCTAssertEqual(try vault.load().map(\.id), ["three", "one", "two"], "looking at the demo changes nothing")
    }

    func testComputersThatCantBeReadYetAreNotLost() async throws {
        let vault = MemoryVault([computer("one"), computer("two", "B")], locked: true)
        let model = offlinePhone(vault)
        XCTAssertNil(model.chosen)
        XCTAssertNotNil(model.unread, "this is not a phone without a computer")
        XCTAssertThrowsError(try model.keep(computer("three", "C")))
        model.forget("one")
        model.resume()
        XCTAssertNotNil(model.unread)
        vault.unlock()
        XCTAssertEqual(try vault.load().map(\.id), ["one", "two"], "nothing was written over them")
        model.resume()
        XCTAssertNil(model.unread)
        XCTAssertEqual(model.chosen, "one")
        try model.keep(computer("three", "C"))
        XCTAssertEqual(try vault.load().map(\.id), ["three", "one", "two"])
    }

    func testOneUnreadableComputerDoesNotHideTheOthers() throws {
        let good = try JSONEncoder().encode(computer("one"))
        XCTAssertEqual(KeychainVault.computers(in: Data("[{\"id\":4},".utf8) + good + Data("]".utf8)), [computer("one")])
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

    func testANewKeyReplacesTheOldOneOnlyWhenTheComputerTurnsItOn() async throws {
        let link = SigningLink(), signer = OpenSigner()
        let model = await signing(link, signer)
        await model.startApproving()
        await link.type()
        await again(model)
        await until("on") { model.approving == .on }
        let old = try XCTUnwrap(signer.inUse("one"))

        await link.lose()
        await model.startApproving()
        XCTAssertNil(model.digits)
        XCTAssertNotNil(model.problem)
        await again(model)
        XCTAssertEqual(model.approving, .on)
        XCTAssertEqual(signer.inUse("one"), old, "the computer never got the new one")

        await link.find()
        await model.startApproving()
        XCTAssertNotNil(model.digits)
        XCTAssertEqual(signer.inUse("one"), old, "its numbers were not typed yet")
        await link.type()
        await again(model)
        await until("the new key") { signer.inUse("one") != old }
        XCTAssertEqual(model.approving, .on)

        signer.forget("one")
        await again(model)
        await until("off") { model.approving == .off }
    }

    /// Asks the computer anew, as when the app comes back.
    private func again(_ model: PhoneModel) async {
        let heard = model.heardAt
        model.pause()
        model.resume()
        await until("connected") { model.heardAt != heard }
    }

    private func signing(_ link: SigningLink, _ signer: OpenSigner) async -> PhoneModel {
        let settings = UserDefaults(suiteName: "heron-tests-\(UUID().uuidString)")!
        let model = PhoneModel(vault: MemoryVault([computer("one", String(repeating: "AB", count: 32))]), signer: signer, settings: settings, connect: { _ in link })
        model.resume()
        await until("connected") { model.status == .awake }
        return model
    }

    func testTheNumbersComeBackWhenTheAnswerGotLost() async {
        let link = SigningLink()
        await link.loseTheAnswer()
        let model = await signing(link, OpenSigner())
        await model.startApproving()
        XCTAssertNil(model.digits)
        model.pause()
        model.resume()
        await until("the numbers") { model.digits != nil }
        let digits = await link.digits
        XCTAssertEqual(model.digits, digits)
    }

    func testAYesIsSignedForExactlyWhatTheCardSays() async throws {
        let link = SigningLink(), signer = OpenSigner()
        let model = await signing(link, signer)
        await model.startApproving()
        XCTAssertEqual(model.approving, .waiting)
        let digits = await link.digits
        XCTAssertEqual(model.digits, digits, "both sides show the same six numbers")
        await link.type()
        await again(model)
        await until("on") { model.approving == .on }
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

    func testACardFromACallStaysInTheConversation() throws {
        let read = try Wire.decode(Transcript.self, Data(#"""
        {"id":"s","title":"Trip","busy":false,"team":false,"messages":[
         {"role":"user","content":"Find a hotel"},
         {"role":"assistant","content":"There is one by the park.","tool_calls":[{"id":"1","type":"function","function":{"name":"web_search","arguments":"{}"}},{"id":"2","type":"function","function":{"name":"show_card","arguments":"{}"}}]},
         {"role":"tool","tool_call_id":"1","content":"{\"card\":{\"title\":\"Allow this now\"}}"},
         {"role":"tool","tool_call_id":"2","content":"{\"card\":{\"title\":\"Hotel Avenida\",\"facts\":[\"€140 a night\"],\"url\":\"https://www.avenida.example/rooms\",\"site\":\"bank.example\"}}"},
         {"role":"assistant","content":"Shall I look for others?"}]}
        """#.utf8))
        XCTAssertEqual(read.lines.map(\.text), ["Find a hotel", "There is one by the park.", "Hotel Avenida", "Shall I look for others?"], "what a search found is no card")
        XCTAssertEqual(read.lines.map(\.steps), [0, 1, 0, 0])
        XCTAssertEqual(read.lines[2].card?.facts, ["€140 a night"])
        XCTAssertEqual(read.lines[2].card?.site, "avenida.example", "the site is read from the address")
    }

    func testACardOpensWebPagesOnly() {
        for bad in ["javascript:alert(1)", "heron://pair?code=1", "file:///etc/hosts", "https://", "https://bank.example@evil.example/", "not a page"] {
            XCTAssertNil(CallCard(title: "A page", url: bad).link, bad)
        }
        XCTAssertNotNil(CallCard(title: "A page", url: "https://avenida.example/rooms").link)
    }

    func testACallInTheDemoShowsACardAndKeepsIt() async throws {
        let demo: any HeronLink = DemoLink()
        var card: CallCard?
        for try await event in try await demo.say(Said(text: "Hello", agent: "heron", session: nil, start: 0, end: 1, interrupted: false)) { card = event.card ?? card }
        let kept = try await demo.transcript("demo-call").lines.compactMap(\.card)
        XCTAssertNotNil(card)
        XCTAssertEqual(kept, [card])
    }

    func testTheNamesToCallAreKnownBeforeTheComputerAnswers() async {
        let settings = UserDefaults(suiteName: "heron-tests-\(UUID().uuidString)")!
        let model = PhoneModel(vault: MemoryVault(), settings: settings)
        XCTAssertEqual(model.callable.map(\.id), ["heron"])
        model.choose(PhoneModel.demoID)
        model.resume()
        let isAwake = await model.wakes(within: 5)
        XCTAssertTrue(isAwake)
        XCTAssertEqual(model.callable.map(\.name), ["Heron", "Willow", "Mango", "Reed"])
        let later = PhoneModel(vault: MemoryVault(), settings: settings)
        later.choose(PhoneModel.demoID)
        XCTAssertEqual(later.callable, model.callable)
        XCTAssertEqual(later.name(of: "willow"), "Willow")
    }

    #if os(iOS)
    func testTheCarStartsNoCallThatIsNotSetUp() {
        func refusal(paired: Bool = true, locked: Bool = false, may: Bool = false, listens: Bool = true) -> String? {
            CarRules.State(isPaired: paired, isLocked: locked, mayWhileLocked: may, mayListen: listens).refusal
        }
        XCTAssertNil(refusal())
        XCTAssertNil(refusal(locked: true, may: true))
        XCTAssertNotNil(refusal(locked: true))
        XCTAssertNotNil(refusal(paired: false, may: true))
        XCTAssertNotNil(refusal(locked: true, may: true, listens: false))
    }

    func testTheAppStaysAwakeWhileAnyScreenShowsIt() {
        let stage = Stage(model: PhoneModel(vault: MemoryVault()))
        stage.show(.phone)
        stage.show(.car)
        XCTAssertTrue(stage.call.isInCar)
        stage.hide(.phone)
        XCTAssertEqual(stage.screens, [.car])
        stage.hide(.car)
        XCTAssertFalse(stage.call.isInCar)
        XCTAssertTrue(stage.screens.isEmpty)
    }
    #endif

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
    func send(_ message: Outgoing) async throws -> String { throw no }
    func stop(_ session: String) async throws { throw no }
    func notify(at address: PushAddress?) async throws { throw no }
    func events(since: Int?) -> AsyncThrowingStream<HeronEvent, Error> { AsyncThrowingStream { $0.finish(throwing: no) } }
}

/// A computer with one question that needs a signed yes. It checks the signature as the real one does.
private actor SigningLink: HeronLink {
    private var key: Data?
    private var waits = true
    private(set) var digits: String?
    private var isLost = false
    func lose() { isLost = true }
    func find() { isLost = false }
    /// The key that is on, once the owner typed the digits of the one that waits.
    private var on: Data?
    func type() { (on, salt) = (key, nil) }
    private let me = Computer(id: "one", name: "one", hosts: ["one.local"], port: 7879, fingerprint: String(repeating: "AB", count: 32), key: "k")

    func hello() -> Hello {
        var hello = Hello(computer: "one", hosts: [], ready: true, ai: ["Anthropic"])
        if let salt { (hello.approving, hello.approveSalt, hello.approveKey) = (.waiting, salt, key) } else if let key = on { (hello.approving, hello.approveKey) = (.on, key) }
        return hello
    }
    func today() -> Today { Today() }
    func workers() -> [Worker] { [] }
    func conversations() -> [Conversation] { [] }
    func transcript(_ id: String) -> Transcript { Transcript(id: id, title: "", messages: [], busy: false, team: false) }
    func needs() -> [Need] { waits ? [Need(kind: .parked(4), tool: "shell", summary: "rm old.txt", phoneMayAllow: false, phoneMaySign: true)] : [] }
    func answer(_ need: Need, allow: Bool) throws { throw LinkError.refused("Only with a signature.") }
    func send(_ message: Outgoing) -> String { "s" }
    func stop(_ session: String) {}
    func notify(at address: PushAddress?) {}
    nonisolated func events(since: Int?) -> AsyncThrowingStream<HeronEvent, Error> { AsyncThrowingStream { _ in } }

    private var salt: Data?
    private var isOff = false

    func offer(_ key: SigningKey) throws -> Data {
        if isLost { throw LinkError.unreachable }
        let salt = Data((0..<32).map { _ in UInt8.random(in: 0...255) })
        (self.key, self.salt, digits) = (key.publicKey, salt, SigningKey.digits(publicKey: key.publicKey, computer: me, salt: salt))
        if isOff { throw LinkError.unreachable }
        return salt
    }
    /// The computer takes the next key, and its answer gets lost.
    func loseTheAnswer() { isOff = true }
    func card(for need: Need) throws -> ApprovalCard {
        let said: [String: Any] = ["v": 2, "computer": me.fingerprint, "phone": me.id, "kind": "parked", "id": "4", "nonce": "bm9uY2U=", "until": 9_999_999_999, "tool": "shell", "tainted": false, "who": "Heron", "text": "command: rm old.txt", "warnings": ["This deletes or throws away: rm old.txt"]]
        return try ApprovalCard(JSONSerialization.data(withJSONObject: said), for: need, computer: me.fingerprint, phone: me.id)
    }
    func allow(_ card: ApprovalCard, signature: Data) throws {
        guard let key, try P256.Signing.PublicKey(x963Representation: key).isValidSignature(.init(derRepresentation: signature), for: Data("heron-approve-v1\0".utf8) + card.bytes) else { throw LinkError.refused("Not signed by this phone.") }
        waits = false
    }
}
