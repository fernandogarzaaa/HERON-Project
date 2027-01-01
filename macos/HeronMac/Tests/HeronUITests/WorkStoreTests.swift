import XCTest
import HeronCore
@testable import HeronUI

/// A stand-in for the core: what was asked about who leads the work, and what it answers.
private final class Desk: @unchecked Sendable {
    private let lock = NSLock()
    private var asked: [WorkRequest] = []
    private var refuses = false

    var requests: [WorkRequest] { lock.withLock { asked } }
    func refuse() { lock.withLock { refuses = true } }

    func answer(_ request: WorkRequest) throws -> Data {
        lock.lock(); defer { lock.unlock() }
        asked.append(request)
        let all = #"[{"id":"heron","name":"Heron","blocked":null},{"id":"claude-code","name":"Claude Code","blocked":null},{"id":"codex","name":"Codex","blocked":"Codex works only with a ChatGPT sign-in."}]"#
        switch request {
        case .agent: return Data(#"{"harness":"claude-code","session_auto":{"id":"auto","name":"Auto"},"harnesses":\#(all),"check":{"command":"npm test","tries":2}}"#.utf8)
        case .session: return Data(#"{"harness":null,"agent_harness":"claude-code","harnesses":\#(all),"check":null,"agent_check":{"command":"npm test","tries":2},"last_check":{"outcome":"not_run","command":"npm test","tries":1,"at":1795003200}}"#.utf8)
        case .setAgent, .setSession:
            if refuses { throw CoreError.failed("Claude Code works only with a Claude sign-in.") }
            return Data(#"{"harness":"heron","harnesses":\#(all),"check":null}"#.utf8)
        }
    }
}

@MainActor
final class WorkStoreTests: XCTestCase {
    private func make() -> (PreviewCoreClient, Desk) {
        let client = PreviewCoreClient(endpoint: CoreEndpoint(port: 1, token: "t", backgroundOwner: true, version: "test"), now: Date(timeIntervalSince1970: 1_795_003_200))
        let desk = Desk()
        client.interceptWork { try desk.answer($0) }
        return (client, desk)
    }

    override func tearDown() {
        TestDefaults.removeAll()
        super.tearDown()
    }

    func test_aBotsHarnessAndCheckAreReadAndOnlyAChangeIsSaved() async {
        let (client, desk) = make()
        let store = WorkStore(client: client)
        await store.load(.agent("ada"))
        XCTAssertEqual(store.choice, WorkChoice(harness: "claude-code", check: WorkCheck(command: "npm test", tries: 2)))
        XCTAssertEqual(store.harnesses.map(\.id), ["heron", "claude-code"], "one that does not fit the account is not offered")
        XCTAssertEqual(store.blocked, ["Codex works only with a ChatGPT sign-in."])
        await store.save()
        XCTAssertEqual(desk.requests, [.agent("ada")])
        store.harness = "heron"
        store.command = "  "
        await store.save()
        XCTAssertEqual(desk.requests.last, .setAgent("ada", WorkChoice(harness: "heron", check: nil)))
    }

    func testAutoIsAvailableForOneConversationEvenWhenTheBotUsesAFixedHarness() async {
        let (client, _) = make()
        let store = WorkStore(client: client)
        await store.load(.agent("ada"))
        XCTAssertFalse(store.harnesses.contains { $0.id == "auto" })
        await store.load(.new(agent: "ada"), chosen: WorkChoice(harness: "auto", check: nil))
        XCTAssertEqual(store.choice.harness, "auto")
        XCTAssertEqual(store.harnesses.filter { $0.id == "auto" }.map(\.name), ["Auto"])
        XCTAssertEqual(store.botsHarness, "Claude Code")
    }

    func test_aConversationSaysWhatItsBotDoes() async {
        let (client, _) = make()
        let store = WorkStore(client: client)
        await store.load(.session("s"))
        XCTAssertEqual(store.choice, WorkChoice(harness: nil, check: nil))
        XCTAssertEqual(store.botsHarness, "Claude Code")
        XCTAssertEqual(store.settings?.lastCheck?.text, "Not checked: npm test was not run.")
    }

    func test_aRefusalIsShownAndTheChoiceStays() async {
        let (client, desk) = make()
        let store = WorkStore(client: client)
        await store.load(.session("s"))
        desk.refuse()
        store.harness = "claude-code"
        let saved = await store.save()
        XCTAssertFalse(saved)
        XCTAssertEqual(store.error, "Claude Code works only with a Claude sign-in.")
        XCTAssertEqual(store.harness, "claude-code")
    }

    /// Save on one agent is slow, and the owner opens another meanwhile.
    func test_savingOneAgentNeverSavesAnothersWork() async throws {
        let (client, desk) = make()
        let first = try await client.addAgent(name: "Ada"), second = try await client.addAgent(name: "Bo")
        let store = AgentsStore(client: client)
        await store.load()
        store.beginEdit(first, desktop: .ask)
        await store.work.load(.agent(first.id))
        store.work.command = "make a"
        let gate = Gate()
        client.runBeforeAgentReturns { await gate.wait() }
        let save = Task { await store.saveEdit(desktop: .ask) }
        await gate.reached()
        XCTAssertTrue(store.isSaving)
        store.cancelEdit()
        store.beginEdit(second, desktop: .ask)
        // What the editor does when it opens.
        if store.editingID == second.id {
            await store.work.load(.agent(second.id))
            store.work.command = "make b"
        }
        await gate.open()
        await save.value
        let sent = desk.requests.filter { if case .setAgent = $0 { true } else { false } }
        XCTAssertEqual(sent, [.setAgent(first.id, WorkChoice(harness: "claude-code", check: WorkCheck(command: "make a", tries: 2)))])
        XCTAssertFalse(store.isSaving)
    }

    func test_aChoiceMadeBeforeTheFirstMessageIsSavedBeforeItIsSent() async throws {
        let (client, desk) = make()
        try await client.acceptRiskNotice(version: 3)
        let model = AppModel(client: client, preferences: DisplayPreferences(defaults: TestDefaults.make()), userFirstName: "Sam")
        let choice = WorkChoice(harness: "claude-code", check: WorkCheck(command: "npm test", tries: 3))
        model.chat.chosenWork = choice
        model.chat.composer = "Add a dark mode"
        await model.chat.send()
        let id = try XCTUnwrap(model.chat.currentSessionID)
        XCTAssertEqual(desk.requests, [.setSession(id, choice, agent: NamedAgent.defaultID)])
        XCTAssertNil(model.chat.chosenWork, "the next conversation is an ordinary one again")
    }

    func test_aChoiceThatCannotBeSavedKeepsTheMessage() async {
        let (client, desk) = make()
        desk.refuse()
        let model = AppModel(client: client, preferences: DisplayPreferences(defaults: TestDefaults.make()), userFirstName: "Sam")
        model.chat.chosenWork = WorkChoice(harness: "claude-code", check: nil)
        model.chat.composer = "Add a dark mode"
        await model.chat.send()
        XCTAssertEqual(model.chat.composerError?.title, "Claude Code works only with a Claude sign-in.")
        XCTAssertEqual(model.chat.composer, "Add a dark mode")
        XCTAssertNil(model.chat.currentSessionID, "it did not start without the choice")
        XCTAssertNotNil(model.chat.chosenWork)
    }
}
