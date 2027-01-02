import HeronAvatar
import HeronPlaces
import XCTest
@testable import HeronPhone

@MainActor
final class InheritTests: XCTestCase {
    func testTheCoresAnswerDecodes() throws {
        let found = try Wire.decode(InheritedSessions.self, Data(#"{"enabled":true,"days":14,"on_limit":"ask","tools":[{"id":"codex","name":"Codex","present":true,"readable":true}],"sessions":[{"key":"claude:1","tool":"Claude Code","provider":"claude-cli","title":"Fix the login","folder":"/Users/sam/site","branch":"login","model":"opus","stop":{"why":"limited","resets_at":1795003200,"detail":"limit"},"last_activity":1795000000}]}"#.utf8))
        XCTAssertEqual(found.onLimit, .ask)
        XCTAssertEqual(found.tools.map(\.name), ["Codex"])
        XCTAssertEqual(found.sessions.map(\.stop.why), ["limited"])
        XCTAssertEqual(found.sessions[0].title, "Fix the login")
        XCTAssertTrue(found.sessions[0].canContinue)
        let begun = try Wire.decode(ContinuedSession.self, Data(#"{"session_id":"s9","run_id":null,"account":"ChatGPT"}"#.utf8))
        XCTAssertEqual(begun, ContinuedSession(sessionId: "s9", account: "ChatGPT"))
        let switched = try Wire.decode(InheritSwitch.self, Data(#"{"enabled":true,"on_limit":"auto"}"#.utf8))
        XCTAssertEqual(switched, InheritSwitch(enabled: true, onLimit: .auto))
    }

    func testAReviewedContinuationIncludesOnlyTheSelectedRevisionAndOptions() throws {
        let current = try ComputerLink.continueBody(key: "work:1", account: "other", copy: true, sessionRef: "picked")
        let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: current) as? NSDictionary)
        XCTAssertEqual(fields, ["key": "work:1", "session_ref": "picked", "account": "other", "copy": true] as NSDictionary)
        let legacy = try ComputerLink.continueBody(key: "work:1", account: nil, copy: false, sessionRef: nil)
        XCTAssertEqual(try JSONDecoder().decode([String: String].self, from: legacy), ["key": "work:1"])
    }

    func testAnOlderLinkCannotSilentlyDropAReviewedSessionReference() async throws {
        let old: any HeronLink = FailImportLink()
        do {
            _ = try await old.continueInherited(key: "work:1", account: nil, copy: false, sessionRef: "picked")
            XCTFail("A reviewed session cannot fall back to its key alone.")
        } catch let failure as LinkError {
            XCTAssertEqual(failure, .tooOld)
        }
    }

    func testDemoLinkDiscoversAndContinuesSessions() async throws {
        let demo = DemoLink()
        var found = try await demo.inheritedSessions(all: true)
        XCTAssertFalse(found.enabled)
        XCTAssertTrue(found.sessions.isEmpty)
        XCTAssertEqual(found.tools.filter(\.present).map(\.name), ["Claude Code", "Codex", "Cursor", "OpenCode", "Cline"])
        let switched = try await demo.setInherit(enabled: true, onLimit: .ask)
        XCTAssertTrue(switched.enabled)
        found = try await demo.inheritedSessions(all: true)
        XCTAssertEqual(found.sessions.count, 4)
        let unfinished = try await demo.inheritedSessions(all: false)
        XCTAssertEqual(unfinished.sessions.map(\.key), ["claude:1", "codex:2", "cline:4"])
        let begun = try await demo.continueInherited(key: "claude:1", account: nil, copy: false)
        XCTAssertEqual(begun.sessionId, "demo-inherit-claude-1")
        do {
            _ = try await demo.continueInherited(key: "cline:4", account: nil, copy: false)
            XCTFail("a running session is not continued")
        } catch {
            XCTAssertEqual(PhoneModel.describe(error), "That session can't be continued.")
        }
    }

    func testTheStoreDiscoversImportsAndSurfacesErrors() async throws {
        let model = PhoneModel(vault: MemoryVault())
        model.choose(PhoneModel.demoID)
        let store = PhoneInheritStore(model: model)
        await store.load()
        await store.discover()
        XCTAssertFalse(store.isOn)
        XCTAssertEqual(store.sources.map(\.name), ["Claude Code", "Codex", "Cursor", "OpenCode", "Cline"])
        await store.setOn(true)
        XCTAssertTrue(store.isAsking)
        await store.confirm()
        XCTAssertTrue(store.isOn)
        XCTAssertEqual(store.sources.first { $0.name == "Claude Code" }?.count, 1)
        XCTAssertEqual(store.sources.first { $0.name == "Claude Code" }?.preview?.title, "Fix the login")
        await store.importSessions(from: "Claude Code")
        XCTAssertEqual(store.summary, "Imported 1 from Claude Code. Skipped 0.")
        XCTAssertNil(store.error)
        await store.setShowsFinished(true)
        let finished = try XCTUnwrap(store.sessions.first { $0.key == "cursor:3" })
        let opened = await store.resume(finished)
        XCTAssertEqual(opened, "demo-inherit-cursor-3")
        let running = try XCTUnwrap(store.sessions.first { $0.key == "cline:4" })
        XCTAssertFalse(running.canContinue)
    }

    func testAnOlderComputerSaysWhyImportIsMissing() async {
        let one = Computer(id: "one", name: "one", hosts: ["one.local"], port: 7879, fingerprint: String(repeating: "AB", count: 32), key: "k")
        let model = PhoneModel(vault: MemoryVault([one]), connect: { _ in OldLink() })
        let store = PhoneInheritStore(model: model)
        await store.load()
        XCTAssertEqual(store.error, "Update Heron on your computer to do this from here.")
        XCTAssertNil(store.found)
        await store.discover()
        XCTAssertEqual(store.error, "Update Heron on your computer to do this from here.")
    }

    func testAFailedImportKeepsItsErrorAfterASuccessfulReload() async throws {
        let one = Computer(id: "one", name: "one", hosts: ["one.local"], port: 7879, fingerprint: String(repeating: "AB", count: 32), key: "k")
        let link = FailImportLink()
        let model = PhoneModel(vault: MemoryVault([one]), connect: { _ in link })
        let store = PhoneInheritStore(model: model)
        await store.load()
        await store.discover()
        XCTAssertTrue(store.isOn)
        await store.importSessions(from: "Claude Code")
        let kept = store.error
        XCTAssertEqual(kept, "No other model account can take over now.")
        XCTAssertEqual(store.summary, "Imported 0 from Claude Code. Skipped 1.")
        await store.load()
        let afterReload = store.error
        XCTAssertNil(afterReload, "an explicit reload may clear a stale error")
        await store.importSessions(from: "Claude Code")
        let preserved = store.error
        XCTAssertEqual(preserved, "No other model account can take over now.")
    }

    func testAFailedDiscoveryDoesNotLookLikeAnEmptyImport() async {
        let one = Computer(id: "one", name: "one", hosts: ["one.local"], port: 7879, fingerprint: String(repeating: "AB", count: 32), key: "k")
        let model = PhoneModel(vault: MemoryVault([one]), connect: { _ in FailDiscoverLink() })
        let store = PhoneInheritStore(model: model)
        await store.importSessions()
        let kept = store.error
        XCTAssertEqual(kept, "Your computer doesn't answer. Check that it is awake and online, and that Heron is open there.")
        XCTAssertNil(store.summary)
    }

    /// The page was closed while it was read: that is no trouble to show when it opens again.
    func testACalledOffReadingIsNoError() async {
        let one = Computer(id: "one", name: "one", hosts: ["one.local"], port: 7879, fingerprint: String(repeating: "AB", count: 32), key: "k")
        let model = PhoneModel(vault: MemoryVault([one]), connect: { _ in FailDiscoverLink(with: CancellationError()) })
        let store = PhoneInheritStore(model: model)
        await store.load()
        XCTAssertNil(store.error)
    }

    func testStartersSurfaceTheComputerError() async {
        let one = Computer(id: "one", name: "one", hosts: ["one.local"], port: 7879, fingerprint: String(repeating: "AB", count: 32), key: "k")
        let model = PhoneModel(vault: MemoryVault([one]), connect: { _ in OldLink() })
        let starters = await model.starters()
        XCTAssertTrue(starters.isEmpty)
        XCTAssertEqual(model.problem, "Your computer doesn't answer. Check that it is awake and online, and that Heron is open there.")
    }
}

/// A computer that answers nothing about sessions or starters.
private actor OldLink: HeronLink {
    func hello() -> Hello { Hello(computer: "Old", hosts: [], ready: true) }
    func today() -> Today { Today() }
    func workers() -> [Worker] { [] }
    func conversations() -> [Conversation] { [] }
    func transcript(_ id: String) throws -> Transcript { throw LinkError.unreachable }
    func needs() -> [Need] { [] }
    func answer(_ need: Need, allow: Bool) {}
    func looks() -> [String: AgentLook] { [:] }
    func wear(_ look: AgentLook, agent: String) {}
    func describe(_ words: String, agent: String, from look: AgentLook) throws -> Fitting { throw LinkError.unreachable }
    func place() -> HeronPlace { HeronPlace() }
    func settle(in place: HeronPlace) {}
    func imagine(_ words: String, from place: HeronPlace) throws -> ImaginedPlace { throw LinkError.unreachable }
    func starters() throws -> [Starter] { throw LinkError.unreachable }
    func drawUp(_ words: String, from draft: BotDraft?) throws -> DrawnBot { throw LinkError.unreachable }
    func add(_ bot: BotDraft) throws -> String { throw LinkError.unreachable }
    func teams() -> [TeamChat] { [] }
    func startTeam(_ job: String, bots: [String]) throws -> String { throw LinkError.unreachable }
    func models() throws -> ModelMenu { throw LinkError.unreachable }
    func models(of account: String) throws -> [String] { throw LinkError.unreachable }
    func switchModel(of bot: String, to pick: ModelPick) {}
    func speak(_ text: String, agent: String) -> Data? { nil }
    func voices() -> [Voice] { [] }
    func chosenVoices() -> [String: Voice] { [:] }
    func choose(_ voice: Voice, agent: String) throws -> Voice { throw LinkError.unreachable }
    func sample(_ voice: Voice) -> Data? { nil }
    func cloning() throws -> Cloning { throw LinkError.unreachable }
    func voicePacks() throws -> VoicePacks { throw LinkError.unreachable }
    func download(_ want: VoicePacks.Want) throws -> VoicePacks { throw LinkError.unreachable }
    func cancelDownload() {}
    func remove(_ want: VoicePacks.Want) throws -> VoicePacks { throw LinkError.unreachable }
    func startClone(_ name: String, mine: Bool) throws -> Reading { throw LinkError.unreachable }
    func read(_ reading: Reading, page: Int, sound: Data) throws -> Voice? { throw LinkError.unreachable }
    func stopClone() {}
    func deleteClone(_ id: String) {}
    func say(_ said: Said) throws -> AsyncThrowingStream<HeronEvent, Error> { throw LinkError.unreachable }
    func send(_ message: Outgoing) throws -> String { throw LinkError.unreachable }
    func start(_ job: PlaceJob) {}
    func stop(_ session: String) {}
    func pages() -> [LittlePage] { [] }
    func page(_ id: Int) throws -> PageReading { throw LinkError.unreachable }
    func change(page id: Int, base: Int, content: String) throws -> Int { throw LinkError.unreachable }
    func keep(page id: Int, _ kept: Bool) {}
    func notify(at address: PushAddress?) {}
    func rest() {}
    nonisolated func events(since: Int?) -> AsyncThrowingStream<HeronEvent, Error> { AsyncThrowingStream { $0.finish() } }
}

/// Lists sessions, then refuses to continue one. A later list still succeeds.
private actor FailImportLink: HeronLink {
    func hello() -> Hello { Hello(computer: "one", hosts: [], ready: true) }
    func today() -> Today { Today() }
    func workers() -> [Worker] { [] }
    func conversations() -> [Conversation] { [] }
    func transcript(_ id: String) throws -> Transcript { throw LinkError.unreachable }
    func needs() -> [Need] { [] }
    func answer(_ need: Need, allow: Bool) {}
    func looks() -> [String: AgentLook] { [:] }
    func wear(_ look: AgentLook, agent: String) {}
    func describe(_ words: String, agent: String, from look: AgentLook) throws -> Fitting { throw LinkError.unreachable }
    func place() -> HeronPlace { HeronPlace() }
    func settle(in place: HeronPlace) {}
    func imagine(_ words: String, from place: HeronPlace) throws -> ImaginedPlace { throw LinkError.unreachable }
    func starters() -> [Starter] { [] }
    func drawUp(_ words: String, from draft: BotDraft?) throws -> DrawnBot { throw LinkError.unreachable }
    func add(_ bot: BotDraft) throws -> String { throw LinkError.unreachable }
    func teams() -> [TeamChat] { [] }
    func startTeam(_ job: String, bots: [String]) throws -> String { throw LinkError.unreachable }
    func models() throws -> ModelMenu { throw LinkError.unreachable }
    func models(of account: String) throws -> [String] { throw LinkError.unreachable }
    func switchModel(of bot: String, to pick: ModelPick) {}
    func speak(_ text: String, agent: String) -> Data? { nil }
    func voices() -> [Voice] { [] }
    func chosenVoices() -> [String: Voice] { [:] }
    func choose(_ voice: Voice, agent: String) throws -> Voice { throw LinkError.unreachable }
    func sample(_ voice: Voice) -> Data? { nil }
    func cloning() throws -> Cloning { throw LinkError.unreachable }
    func voicePacks() throws -> VoicePacks { throw LinkError.unreachable }
    func download(_ want: VoicePacks.Want) throws -> VoicePacks { throw LinkError.unreachable }
    func cancelDownload() {}
    func remove(_ want: VoicePacks.Want) throws -> VoicePacks { throw LinkError.unreachable }
    func startClone(_ name: String, mine: Bool) throws -> Reading { throw LinkError.unreachable }
    func read(_ reading: Reading, page: Int, sound: Data) throws -> Voice? { throw LinkError.unreachable }
    func stopClone() {}
    func deleteClone(_ id: String) {}
    func say(_ said: Said) throws -> AsyncThrowingStream<HeronEvent, Error> { throw LinkError.unreachable }
    func send(_ message: Outgoing) throws -> String { throw LinkError.unreachable }
    func start(_ job: PlaceJob) {}
    func stop(_ session: String) {}
    func pages() -> [LittlePage] { [] }
    func page(_ id: Int) throws -> PageReading { throw LinkError.unreachable }
    func change(page id: Int, base: Int, content: String) throws -> Int { throw LinkError.unreachable }
    func keep(page id: Int, _ kept: Bool) {}
    func notify(at address: PushAddress?) {}
    func rest() {}
    nonisolated func events(since: Int?) -> AsyncThrowingStream<HeronEvent, Error> { AsyncThrowingStream { $0.finish() } }

    func inheritedSessions(all: Bool) async throws -> InheritedSessions {
        InheritedSessions(enabled: true, days: 14, onLimit: .auto, tools: [
            .init(id: "claude", name: "Claude Code", present: true, readable: true),
        ], sessions: [
            InheritedSession(key: "claude:1", tool: "Claude Code", title: "Fix the login", folder: "", branch: "", model: "", stop: .init(why: "interrupted", resetsAt: nil, detail: nil), lastActivity: 1),
        ])
    }

    func setInherit(enabled: Bool?, onLimit: InheritedSessions.OnLimit?) async throws -> InheritSwitch {
        InheritSwitch(enabled: enabled ?? true, onLimit: onLimit ?? .auto)
    }

    func continueInherited(key: String, account: String?, copy: Bool) async throws -> ContinuedSession {
        throw LinkError.refused("No other model account can take over now.")
    }
}

/// A computer that cannot list sessions.
private actor FailDiscoverLink: HeronLink {
    private let why: any Error
    init(with why: any Error = LinkError.unreachable) { self.why = why }
    func hello() -> Hello { Hello(computer: "one", hosts: [], ready: true) }
    func today() -> Today { Today() }
    func workers() -> [Worker] { [] }
    func conversations() -> [Conversation] { [] }
    func transcript(_ id: String) throws -> Transcript { throw LinkError.unreachable }
    func needs() -> [Need] { [] }
    func answer(_ need: Need, allow: Bool) {}
    func notify(at address: PushAddress?) {}
    func rest() {}
    nonisolated func events(since: Int?) -> AsyncThrowingStream<HeronEvent, Error> { AsyncThrowingStream { $0.finish() } }
    func inheritedSessions(all: Bool) async throws -> InheritedSessions { throw why }
    func send(_ message: Outgoing) throws -> String { throw LinkError.unreachable }
    func stop(_ session: String) {}
}
