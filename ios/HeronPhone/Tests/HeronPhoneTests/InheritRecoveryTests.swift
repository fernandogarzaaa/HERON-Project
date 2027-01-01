import XCTest
@testable import HeronPhone

@MainActor
final class InheritRecoveryTests: XCTestCase {
    private lazy var link = SessionComputer()

    private func paired() -> PhoneModel {
        let one = Computer(id: "one", name: "One", hosts: [], port: 7879, fingerprint: String(repeating: "AB", count: 32), key: "k")
        let settings = UserDefaults(suiteName: "heron-tests-\(UUID())")!
        let outbox = Outbox(folder: URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: UUID().uuidString))
        return PhoneModel(vault: MemoryVault([one]), signer: OpenSigner(), settings: settings, outbox: outbox, connect: { [link] _ in link })
    }

    func testThePhoneKeepsAnIncompleteSourceVisibleUntilTheNextScan() async throws {
        let store = PhoneInheritStore(model: paired())
        link.list = try Wire.decode(InheritedSessions.self, Data(#"""
        {"enabled":true,"days":14,"on_limit":"ask","tools":[
          {"id":"editor","name":"Orbit","present":false,"readable":true,"partial":true},
          {"id":"absent","name":"Paper","present":false,"readable":true}
        ],"sessions":[]}
        """#.utf8))
        await store.discover()
        XCTAssertEqual(store.sources.map(\.id), ["editor"])
        XCTAssertTrue(store.importable(from: "editor").isEmpty)
        link.list.tools = []
        await store.discover()
        XCTAssertTrue(store.sources.isEmpty)
        XCTAssertTrue(link.started.isEmpty)
    }

    func testSeveralSessionsAreImportedOnlyAfterTheOwnerSaidYes() async throws {
        let store = PhoneInheritStore(model: paired())
        await store.load()
        await store.setShowsFinished(true)
        await store.startImport()
        XCTAssertEqual(store.importAsk, .init(source: nil, count: 2))
        XCTAssertTrue(link.started.isEmpty)
        store.importAsk = nil
        await store.startImport(from: "home")
        XCTAssertNil(store.importAsk, "one session needs no second question")
        XCTAssertEqual(link.started, ["home:1"])
    }

    func testAskFirstDoesNotEnableDiscoveryBeforeConsent() async {
        link.list.enabled = false
        let store = PhoneInheritStore(model: paired())
        await store.load()
        await store.setAsksFirst(true)
        XCTAssertEqual(store.found?.onLimit, .ask)
        XCTAssertTrue(store.sessions.isEmpty)
        await store.setOn(true)
        XCTAssertTrue(store.isAsking)
        XCTAssertFalse(link.list.enabled)
        await store.confirm()
        XCTAssertTrue(store.isOn)
        XCTAssertEqual(store.found?.onLimit, .ask)
        XCTAssertEqual(store.sessions.map(\.key), ["work:1"])
        XCTAssertEqual(store.sources.map(\.count), [1, 1])
        XCTAssertTrue(store.importable(from: "Codex").isEmpty)
        await store.importSessions(from: "home")
        XCTAssertEqual(link.started, ["home:1"])
    }

    func testATurnedOnSwitchDoesNotReportAnEmptyListWhenLoadingFailed() async {
        link.list.enabled = false
        let store = PhoneInheritStore(model: paired())
        await store.load()
        await store.setOn(true)
        link.readError = .refused("Try again later.")
        await store.confirm()
        XCTAssertTrue(store.isOn)
        XCTAssertNil(store.discovered)
        XCTAssertEqual(store.error, "Try again later.")
        link.readError = nil
        await store.discover()
        XCTAssertEqual(store.sessions.map(\.key), ["work:1"])
        XCTAssertNil(store.error)
    }

    func testContinueAndBatchImportUseTheReviewedSessionReferences() async throws {
        func session(_ key: String, _ revision: String) throws -> InheritedSession {
            try Wire.decode(InheritedSession.self, Data(#"""
            {"key":"\#(key)","session_ref":"\#(revision)","tool":"Codex","title":"Plan","folder":"","branch":"",
             "model":"","stop":{"why":"interrupted"},"last_activity":5}
            """#.utf8))
        }
        let store = PhoneInheritStore(model: paired())
        link.list.sessions = [try session("work:1", "earlier"), try session("home:1", "home")]
        await store.discover()
        let earlier = try XCTUnwrap(store.sessions.first)
        link.list.sessions[0] = try session("work:1", "current")
        await store.discover()
        let stale = await store.resume(earlier)
        XCTAssertNil(stale)
        XCTAssertTrue(link.started.isEmpty)
        let current = try XCTUnwrap(store.sessions.first)
        let opened = await store.resume(current)
        XCTAssertEqual(opened, "new")
        await store.importSessions()
        XCTAssertEqual(link.started, ["work:1", "work:1", "home:1"])
        XCTAssertEqual(link.reviewed, ["current", "current", "home"])
    }

    func testFailedRefreshRetiresImportAndContinueWithoutBlockingTurnOff() async throws {
        let store = PhoneInheritStore(model: paired())
        await store.discover()
        let prior = try XCTUnwrap(store.sessions.first)
        link.readError = .refused("Try again later.")
        await store.discover()
        XCTAssertNil(store.discovered)
        XCTAssertTrue(store.sessions.isEmpty)
        XCTAssertTrue(store.importable(from: "work").isEmpty)
        XCTAssertTrue(store.importable(from: nil).isEmpty)
        XCTAssertTrue(store.isOn)
        let stale = await store.resume(prior)
        XCTAssertNil(stale)
        XCTAssertTrue(link.started.isEmpty)
        XCTAssertEqual(store.error, "Try again later.")
        await store.setOn(false)
        XCTAssertFalse(link.list.enabled)
        XCTAssertFalse(store.isOn)
    }

    func testRecoveryRequiresReviewBeforeImportingNewlyDiscoveredSessions() async {
        let store = PhoneInheritStore(model: paired())
        await store.discover()
        link.readError = .unreachable
        await store.discover()
        link.readError = nil
        link.list.sessions[0].key = "work:2"
        await store.importSessions(from: "work")
        XCTAssertTrue(link.started.isEmpty)
        XCTAssertNil(store.summary)
        XCTAssertEqual(store.importable(from: "work").map(\.key), ["work:2"])
        await store.importSessions(from: "work")
        XCTAssertEqual(link.started, ["work:2"])
    }

    func testChangingComputersStopsTheBatchAndDropsTheOldSelection() async throws {
        let model = paired()
        let store = PhoneInheritStore(model: model)
        await store.discover()
        let old = try XCTUnwrap(store.sessions.first)
        link.onStart = { [weak model] in model?.choose(PhoneModel.demoID) }
        await store.importSessions()
        XCTAssertEqual(link.started, ["work:1"])
        XCTAssertNil(store.summary)
        XCTAssertTrue(store.sources.isEmpty)
        XCTAssertTrue(store.sessions.isEmpty)
        let result = await store.resume(old)
        XCTAssertNil(result)
        XCTAssertNil(store.error)
    }

    func testChangingComputersDoesNotOpenTheOldConversation() async throws {
        let model = paired()
        let store = PhoneInheritStore(model: model)
        await store.load()
        let old = try XCTUnwrap(store.sessions.first)
        link.onStart = { [weak model] in model?.choose(PhoneModel.demoID) }
        let result = await store.resume(old)
        XCTAssertEqual(link.started, ["work:1"])
        XCTAssertNil(result)
        XCTAssertNil(store.continuing)
    }

    func testALateReadCannotReplaceTheNewerSwitchOrCounts() async {
        let store = PhoneInheritStore(model: paired())
        link.duringRead = { [weak link, weak store] in
            link?.list.enabled = false
            await store?.discover()
        }
        await store.load()
        XCTAssertFalse(store.isOn)
        XCTAssertTrue(store.sessions.isEmpty)
        XCTAssertTrue(store.importable(from: nil).isEmpty)
        XCTAssertFalse(store.loading)
    }

    func testAProviderThatWasDeclinedMustBeAskedAboutAgainBeforeContinuing() async throws {
        let model = paired()
        model.resume()
        defer { model.pause() }
        let awake = await model.wakes(within: 3)
        XCTAssertTrue(awake)
        let store = PhoneInheritStore(model: model)
        await store.discover()
        model.asksAI = false
        let result = await store.resume(try XCTUnwrap(store.sessions.first))
        XCTAssertNil(result)
        XCTAssertTrue(model.asksAI)
        model.asksAI = false
        await store.importSessions()
        XCTAssertTrue(model.asksAI)
        XCTAssertTrue(link.started.isEmpty)
        model.allowAI()
        await store.importSessions()
        XCTAssertEqual(link.started, ["work:1", "home:1"])
    }
}

@MainActor
private final class SessionComputer: HeronLink {
    var list = InheritedSessions(enabled: true, days: 14, onLimit: .auto, tools: [
        .init(id: "work", name: "Codex", present: true, readable: true),
        .init(id: "home", name: "Codex", present: true, readable: true),
    ], sessions: [
        .init(key: "work:1", tool: "Codex", title: "Work", folder: "", branch: "", model: "", stop: .init(why: "limited"), lastActivity: 2),
        .init(key: "home:1", tool: "Codex", title: "Home", folder: "", branch: "", model: "", stop: .init(why: "finished"), lastActivity: 1),
    ])
    var started: [String] = []
    var reviewed: [String?] = []
    var onStart: (() -> Void)?
    var duringRead: (() async -> Void)?
    var readError: LinkError?

    func inheritedSessions(all: Bool) async throws -> InheritedSessions {
        if let readError { throw readError }
        let result = list
        let pause = duringRead
        duringRead = nil
        await pause?()
        return result
    }
    func setInherit(enabled: Bool?, onLimit: InheritedSessions.OnLimit?) async throws -> InheritSwitch {
        if let enabled { list.enabled = enabled }
        if let onLimit { list.onLimit = onLimit }
        return InheritSwitch(enabled: list.enabled, onLimit: list.onLimit)
    }
    func continueInherited(key: String, account: String?, copy: Bool, sessionRef: String?) async throws -> ContinuedSession {
        reviewed.append(sessionRef)
        return try await continueInherited(key: key, account: account, copy: copy)
    }
    func continueInherited(key: String, account: String?, copy: Bool) async throws -> ContinuedSession {
        started.append(key)
        onStart?()
        return ContinuedSession(sessionId: "new", account: "Example")
    }
    func hello() -> Hello { Hello(computer: "One", hosts: [], ready: true, ai: ["Example"]) }
    func today() -> Today { Today() }
    func workers() -> [Worker] { [] }
    func conversations() -> [Conversation] { [] }
    func transcript(_ id: String) throws -> Transcript { throw LinkError.unreachable }
    func needs() -> [Need] { [] }
    func answer(_ need: Need, allow: Bool) {}
    func send(_ message: Outgoing) throws -> String { throw LinkError.unreachable }
    func stop(_ session: String) {}
    func notify(at address: PushAddress?) {}
    nonisolated func events(since: Int?) -> AsyncThrowingStream<HeronEvent, Error> { AsyncThrowingStream { _ in } }
}
