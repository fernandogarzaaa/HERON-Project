import XCTest
import HeronCore
@testable import HeronUI

@MainActor final class IntelligenceStoreTests: XCTestCase {
    private func client() -> PreviewCoreClient {
        PreviewCoreClient(endpoint: CoreEndpoint(port: 1, token: "t", backgroundOwner: true, version: "test"))
    }
    func testProjectContextAndNewConversationAreBoundBeforeUse() async throws {
        let client = client()
        let store = IntelligenceStore(client: client)
        let saved = await store.saveProject(name: "Launch", summary: "Friday")
        let id = try XCTUnwrap(saved)
        await store.addContext(project: id, kind: .constraint, content: "Use approved sources", source: nil)
        XCTAssertEqual(store.context.first?.content, "Use approved sources")
        let session = try await store.newConversation(project: id)
        let bound = try await store.conversationProject(session: session)
        XCTAssertEqual(bound, id)
        await store.saveProject(id: id, name: "Launch", summary: "Friday", archived: true)
        do { _ = try await store.newConversation(project: id); XCTFail("Archived project cannot admit a conversation") }
        catch { }
    }
    func testANewConversationJoinsItsProjectInOneRequest() async throws {
        actor Seen { var requests: [IntelligenceRequest] = []; func add(_ r: IntelligenceRequest) { requests.append(r) } }
        let client = client(), seen = Seen()
        client.interceptIntelligence { await seen.add($0); return Data(#"{"id":"made"}"#.utf8) }
        let id = try await IntelligenceStore(client: client).newConversation(project: 7)
        XCTAssertEqual(id, "made")
        let requests = await seen.requests
        XCTAssertEqual(requests.count, 1)
        guard case .newSession(7) = requests.first else { return XCTFail("\(requests)") }
    }
    func testFailedRequestIsVisibleAndDoesNotPretendWorkStarted() async {
        let store = IntelligenceStore(client: client())
        await store.executionAction(.start("missing"))
        XCTAssertNotNil(store.error)
        XCTAssertNil(store.detail)
        XCTAssertFalse(store.busy)
    }
    func testChatBindsBeforeFirstSendAndRestoresProjectOnReopen() async throws {
        let client = client()
        try await client.acceptRiskNotice(version: 3)
        let store = IntelligenceStore(client: client)
        let saved = await store.saveProject(name: "Launch", summary: "Friday")
        let id = try XCTUnwrap(saved)
        let chat = ChatStore(client: client)
        await chat.selectProject(id)
        await chat.send("Hello")
        XCTAssertEqual(client.sentMessages, ["Hello"])
        XCTAssertNil(chat.composerError)
        let session = try XCTUnwrap(chat.currentSessionID)
        let binding = try await store.conversationProject(session: session)
        XCTAssertEqual(binding, id)
        await chat.selectProject(nil)
        XCTAssertEqual(chat.projectID, id)
        XCTAssertNotNil(chat.projectError)
        let reopened = ChatStore(client: client)
        await reopened.open(id: session)
        XCTAssertEqual(reopened.projectID, id)
        reopened.startNewConversation()
        XCTAssertNil(reopened.projectID)
    }

    // B5: CoreError reached the sheets as "HeronCore.CoreError error N".
    func testCoreErrorsReadAsTheirMessage() {
        XCTAssertEqual(CoreError.failed("Write a name.").localizedDescription, "Write a name.")
        XCTAssertEqual(CoreError.notFound.localizedDescription, "That item no longer exists.")
        XCTAssertEqual(CoreError.sessionBusy.localizedDescription, "Heron is still working on this conversation.")
        XCTAssertEqual(CoreError.coreStopped(details: "log").localizedDescription, "Heron's core isn't running.")
    }
    func testStoreShowsTheCoreMessage() async {
        let store = IntelligenceStore(client: client())
        await store.saveProject(name: "", summary: "")
        XCTAssertEqual(store.error, "Write a project name of at most 120 characters.")
    }
    // B4: the 2 s poll must not clear or replace the error the owner is reading, or take the busy flag.
    func testPollFailureKeepsTheVisibleError() async {
        let store = IntelligenceStore(client: client())
        await store.saveProject(name: "", summary: "")
        let shown = store.error
        XCTAssertNotNil(shown)
        await store.refreshExecution(id: "missing")
        XCTAssertEqual(store.error, shown)
        XCTAssertFalse(store.busy)
    }
    func testOnlyLivePhasesArePolled() {
        for phase in [ExecutionPhase.running, .verifying, .waiting_approval] { XCTAssertTrue(phase.isLive, "\(phase)") }
        for phase in [ExecutionPhase.draft, .ready, .interrupted, .verified, .completed, .needs_attention, .failed, .cancelled] { XCTAssertFalse(phase.isLive, "\(phase)") }
    }
    // C18: saving a project in one sheet must not pick that project in the plan sheet.
    func testSavingAProjectLeavesTheSelectionAlone() async throws {
        let store = IntelligenceStore(client: client())
        let saved = await store.saveProject(name: "Launch", summary: "Friday")
        let id = try XCTUnwrap(saved)
        XCTAssertNil(store.selectedProject)
        XCTAssertEqual(store.projects.map(\.id), [id])
    }
    // B9: the core sends history as plain strings.
    func testMemoryHistoryShowsPlainText() {
        XCTAssertEqual(MemoryExplanationView.historyText(.string("Old wording")), "Old wording")
        XCTAssertEqual(MemoryExplanationView.historyText(.object(["content": .string("Older")])), "Older")
    }
    // C21: an empty pattern is valid; the core accepts it.
    func testTriggerNeedsNoPattern() {
        XCTAssertTrue(IntelligenceTriggerView.canCreate(name: "Mail", prompt: "Summarise", busy: false, created: false))
        XCTAssertFalse(IntelligenceTriggerView.canCreate(name: "", prompt: "Summarise", busy: false, created: false))
        XCTAssertFalse(IntelligenceTriggerView.canCreate(name: "Mail", prompt: "", busy: false, created: false))
        XCTAssertFalse(IntelligenceTriggerView.canCreate(name: "Mail", prompt: "Summarise", busy: true, created: false))
    }
    // C20: a project lookup that failed on open is retried on send instead of blocking until reload.
    func testSendRetriesAFailedProjectLookup() async throws {
        let client = client()
        try await client.acceptRiskNotice(version: 3)
        let session = try await IntelligenceStore(client: client).newConversation(project: nil)
        let chat = ChatStore(client: client)
        client.failNextProjectLookup(with: .failed("The core is busy."))
        await chat.open(id: session)
        XCTAssertNotNil(chat.projectError)
        await chat.send("Hello")
        XCTAssertNil(chat.composerError)
        XCTAssertNil(chat.projectError)
        XCTAssertEqual(client.sentMessages, ["Hello"])
    }

    private actor Gate {
        private var waiter: CheckedContinuation<Void, Never>?
        private var opened = false
        func wait() async { if opened { return }; await withCheckedContinuation { waiter = $0 } }
        func open() { opened = true; waiter?.resume(); waiter = nil }
    }
    private func detailJSON(phase: ExecutionPhase) throws -> Data {
        Data("""
        {"execution":{"id":"e1","task_id":1,"project_id":null,"schedule_id":null,"session_id":"s","phase":"\(phase.rawValue)",
        "workflow":null,"inputs":null,"criteria":[],"definition_hash":"h","created_at":1,"updated_at":1},"steps":[],"checks":[]}
        """.utf8)
    }
    // Race: a poll read before an action must not put its old data back after the action's result landed.
    func testPollStartedBeforeAnActionCannotOverwriteItsResult() async throws {
        let client = client()
        let running = try detailJSON(phase: .running), cancelled = try detailJSON(phase: .cancelled)
        let gate = Gate()
        let polls = Counter()
        client.interceptIntelligence { request in
            switch request {
            case .execution:
                if await polls.next() == 1 { return running }
                await gate.wait()
                return running
            case .cancel: return cancelled
            default: return nil
            }
        }
        let store = IntelligenceStore(client: client)
        await store.openExecution(id: "e1")
        XCTAssertEqual(store.detail?.execution.phase, .running)
        let poll = Task { await store.refreshExecution(id: "e1") }
        try await Task.sleep(for: .milliseconds(100))
        await store.executionAction(.cancel("e1"))
        XCTAssertEqual(store.detail?.execution.phase, .cancelled)
        await gate.open()
        await poll.value
        XCTAssertEqual(store.detail?.execution.phase, .cancelled)
    }
    private actor Counter { var n = 0; func next() -> Int { n += 1; return n } }
    // A poll that keeps failing says so, instead of leaving stale data looking current.
    func testRepeatedPollFailuresShowAMessageAndOneSuccessClearsIt() async throws {
        let client = client()
        let running = try detailJSON(phase: .running)
        let failing = Flag()
        client.interceptIntelligence { request in
            guard case .execution = request else { return nil }
            if await failing.on { throw CoreError.failed("down") }
            return running
        }
        let store = IntelligenceStore(client: client)
        await store.openExecution(id: "e1")
        await failing.set(true)
        for _ in 1..<IntelligenceStore.pollFailureLimit {
            await store.refreshExecution(id: "e1")
            XCTAssertNil(store.pollWarning)
        }
        await store.refreshExecution(id: "e1")
        XCTAssertNotNil(store.pollWarning)
        XCTAssertEqual(store.detail?.execution.phase, .running)
        await failing.set(false)
        await store.refreshExecution(id: "e1")
        XCTAssertNil(store.pollWarning)
    }
    private actor Flag { var on = false; func set(_ v: Bool) { on = v } }
    // C18: each sheet gets its own store, so an error in one never shows in another.
    func testSheetsDoNotShareErrors() async {
        let model = AppModel(client: client(), preferences: DisplayPreferences(defaults: TestDefaults.make()), userFirstName: "Sam")
        let projects = model.makeIntelligenceStore(), plans = model.makeIntelligenceStore()
        await projects.saveProject(name: "", summary: "")
        XCTAssertNotNil(projects.error)
        XCTAssertNil(plans.error)
        XCTAssertNil(model.intelligence.error)
        XCTAssertFalse(projects === plans)
    }

    func test_slowProposalShowsTheDraftingStateInsteadOfADecodeError() async {
        let client = client()
        client.setSlowProposal(true)
        let store = IntelligenceStore(client: client)
        await store.propose(task: 4, instruction: "Tidy the inbox")
        XCTAssertNil(store.error)
        XCTAssertEqual(store.drafting?.task, 4)
        XCTAssertEqual(store.drafting?.message, "Still drafting the plan…")
        XCTAssertNil(store.detail)
    }
    func test_draftAppearsAfterPollingAndTheDraftingStateClears() async throws {
        let client = client()
        client.setSlowProposal(true)
        let store = IntelligenceStore(client: client)
        await store.propose(task: 4, instruction: "Tidy the inbox")
        let polling = Task { await store.pollDrafting(every: .milliseconds(5), attempts: 400) }
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertNotNil(store.drafting)
        client.finishSlowProposal()
        await polling.value
        XCTAssertNil(store.drafting)
        XCTAssertNil(store.error)
        XCTAssertEqual(store.detail?.execution.task_id, 4)
        XCTAssertEqual(store.detail?.execution.phase, .draft)
    }
    func test_pollingStopsWhenTheSheetClosesAndALatePollCannotRevive() async throws {
        let client = client()
        client.setSlowProposal(true)
        let store = IntelligenceStore(client: client)
        await store.propose(task: 4, instruction: "Tidy the inbox")
        let polling = Task { await store.pollDrafting(every: .milliseconds(5), attempts: 400) }
        try await Task.sleep(for: .milliseconds(30))
        store.stopDrafting()
        await polling.value
        client.finishSlowProposal()
        await store.pollDrafting(every: .milliseconds(5), attempts: 3)
        XCTAssertNil(store.drafting)
        XCTAssertNil(store.detail)
    }
    func test_pollingGivesUpAfterTheBoundWithAMessage() async {
        let client = client()
        client.setSlowProposal(true)
        let store = IntelligenceStore(client: client)
        await store.propose(task: 4, instruction: "Tidy the inbox")
        await store.pollDrafting(every: .milliseconds(1), attempts: 3)
        XCTAssertNil(store.drafting)
        XCTAssertNotNil(store.error)
        XCTAssertNil(store.detail)
    }

    func testContextIsNotAddedWhileSomethingElseIsReadAndSaysSo() async throws {
        let client = client()
        let store = IntelligenceStore(client: client)
        let saved = await store.saveProject(name: "Launch", summary: "")
        let id = try XCTUnwrap(saved)
        let gate = HeronUITests.Gate()
        client.interceptIntelligence { request in
            if case .context = request { await gate.wait() }
            return nil
        }
        let slow = Task { await store.loadContext(project: id) }
        await gate.reached()
        let added = await store.addContext(project: id, kind: .decision, content: "Ship on Friday", source: nil)
        XCTAssertFalse(added, "nothing was sent, so the words must stay in the box")
        await gate.open()
        await slow.value
        client.interceptIntelligence(nil)
        let again = await store.addContext(project: id, kind: .decision, content: "Ship on Friday", source: nil)
        XCTAssertTrue(again)
        XCTAssertEqual(store.context.map(\.content), ["Ship on Friday"])
    }

    func testAManualPlanNamesWhatTheOwnerWillConfirm() {
        var plan = ManualPlan(output: "Done", ownerCheck: true, criterion: "  ")
        XCTAssertNotNil(plan.problem)
        plan.criterion = "The invoice is right"
        XCTAssertNil(plan.problem)
        let criteria = plan.body(project: nil)["criteria"].values
        XCTAssertEqual(criteria.count, 1)
        XCTAssertEqual(criteria.first?["check"]["kind"].text, "owner_confirmation")
        plan.ownerCheck = false
        plan.criterion = " "
        XCTAssertNil(plan.problem, "the check on the output is optional")
        XCTAssertTrue(plan.body(project: nil)["criteria"].values.isEmpty)
    }
}
