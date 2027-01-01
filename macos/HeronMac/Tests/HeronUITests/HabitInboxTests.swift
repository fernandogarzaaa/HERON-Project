import XCTest
import os
import HeronCore
@testable import HeronUI

private final class HabitInboxFixture: URLProtocol, @unchecked Sendable {
    static let proposed = #"{"id":"h7-2","title":"You asked this 3 times","prompt":"Plan my week","count":3,"status":"proposed","schedule_id":null}"#
    static let saved = #"{"id":"h7-2","title":"You asked this 3 times","prompt":"Plan my week","count":3,"status":"confirmed","schedule_id":42}"#
    static let dismissed = #"{"id":"h7-2","title":"You asked this 3 times","prompt":"Plan my week","count":3,"status":"dismissed","schedule_id":null}"#

    struct Replies {
        var open = HabitInboxFixture.proposed
        var listStatus = 200
        var suggestions = "[]"
        var answerStatus = 200
        var answer: String?
        var writes = [String]()
        var started: XCTestExpectation?
        var held: HabitInboxFixture?
    }

    static let replies = OSAllocatedUnfairLock(initialState: Replies())

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let reply: (Int, String)? = Self.replies.withLock { state in
            let path = request.url?.path ?? ""
            if request.httpMethod != "GET" { state.writes.append("\(request.httpMethod ?? "") \(path)") }
            switch (request.httpMethod, path) {
            case ("GET", "/api/approvals"), ("GET", "/api/inbox"): return (200, "[]")
            case ("GET", "/api/suggestions"): return (200, state.suggestions)
            case ("GET", "/api/habits"):
                let history = Self.dismissed.replacingOccurrences(of: "h7-2", with: "h9")
                let all = state.open.isEmpty ? history : "\(history),\(state.open)"
                return (state.listStatus, #"{"open":[\#(state.open)],"all":[\#(all)]}"#)
            case ("GET", "/api/schedules"):
                return (200, #"[{"id":42,"name":"Plan my week","cron":"0 9 * * *","prompt":"Plan my week","enabled":false,"allow":"","last_tokens":0}]"#)
            case ("POST", "/api/habits/h7-2/confirm"), ("POST", "/api/habits/h7-2/dismiss"):
                if let started = state.started {
                    state.started = nil
                    state.held = self
                    started.fulfill()
                    return nil
                }
                if state.answerStatus == 200 { state.open = "" }
                return (state.answerStatus, state.answer ?? (path.hasSuffix("/confirm") ? Self.saved : Self.dismissed))
            default: return (404, "{}")
            }
        }
        if let reply { finish(reply.0, reply.1) }
    }

    func finish(_ status: Int, _ text: String) {
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(text.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

@MainActor
final class HabitInboxTests: XCTestCase {
    private func inbox(_ replies: HabitInboxFixture.Replies = .init()) -> InboxStore {
        HabitInboxFixture.replies.withLock { $0 = replies }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [HabitInboxFixture.self]
        let session = URLSession(configuration: configuration)
        addTeardownBlock { session.invalidateAndCancel() }
        let endpoint = CoreEndpoint(port: 9, token: "fixture", backgroundOwner: true, version: "test")
        let client = CoreClient(endpoint: endpoint, session: session)
        return InboxStore(client: client, approvals: ApprovalsStore(client: client))
    }

    private var writes: [String] { HabitInboxFixture.replies.withLock { $0.writes } }

    private func app(_ replies: HabitInboxFixture.Replies) -> AppModel {
        let model = AppModel(client: inbox(replies).client, preferences: DisplayPreferences(defaults: TestDefaults.make()), userFirstName: "Sam")
        model.selection = .inbox
        return model
    }

    private func finishRun(in model: AppModel) async throws {
        model.route(try XCTUnwrap(CoreWire.events(jsonLines: #"{"type":"run_end","seq":9,"session_id":"other","run_id":"r9"}"#).first))
        for _ in 0..<100 {
            if !model.inbox.habits.isEmpty && !model.inbox.habitBusy { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
    }

    func testRunEndDeliversTheFirstSuggestionToAnOpenEmptyInbox() async throws {
        let model = app(.init(open: ""))
        await model.inbox.load()
        XCTAssertTrue(model.inbox.isEmpty)
        HabitInboxFixture.replies.withLock { $0.open = HabitInboxFixture.proposed }
        try await finishRun(in: model)
        XCTAssertEqual(model.inbox.habits.map(\.prompt), ["Plan my week"])
        XCTAssertNil(model.inbox.habitError)
        XCTAssertTrue(writes.isEmpty)
    }

    func testRunEndKeepsTheReceiptWhenAnotherSuggestionArrives() async throws {
        let model = app(.init())
        let store = model.inbox
        await store.load()
        let proposal = try XCTUnwrap(store.habits.first)
        store.selection = .habit(proposal.id)
        await store.answerHabit(proposal, .confirm)
        XCTAssertEqual(store.savedHabitScheduleID, 42)
        HabitInboxFixture.replies.withLock {
            $0.open = HabitInboxFixture.proposed.replacingOccurrences(of: "h7-2", with: "h8-2")
        }
        try await finishRun(in: model)
        XCTAssertEqual(store.habits.map(\.id), ["h8-2"])
        XCTAssertEqual(store.savedHabitScheduleID, 42)
        XCTAssertEqual(writes, ["POST /api/habits/h7-2/confirm"])
    }

    func testRunEndClearsARecoveredReadErrorWithoutHidingAnUncertainDecision() async throws {
        let model = app(.init(listStatus: 503, answerStatus: 503))
        let store = model.inbox
        await store.load()
        XCTAssertNotNil(store.habitError)
        HabitInboxFixture.replies.withLock { $0.listStatus = 200 }
        try await finishRun(in: model)
        XCTAssertNil(store.habitError)
        let proposal = try XCTUnwrap(store.habits.first)
        store.selection = .habit(proposal.id)
        HabitInboxFixture.replies.withLock { $0.open = "" }
        await store.answerHabit(proposal, .confirm)
        let message = try XCTUnwrap(store.habitError)
        HabitInboxFixture.replies.withLock { $0.open = HabitInboxFixture.proposed }
        try await finishRun(in: model)
        XCTAssertEqual(store.habits.map(\.id), [proposal.id])
        XCTAssertEqual(store.habitError, message)
        XCTAssertNil(store.savedHabitScheduleID)
        XCTAssertEqual(writes, ["POST /api/habits/h7-2/confirm"])
    }

    func testOpenProposalIsADecisionEvenWithoutItsDeliveredNote() async {
        let store = inbox()
        await store.load()
        XCTAssertFalse(store.isEmpty)
        XCTAssertEqual(store.unreadCount, 0)
        XCTAssertEqual(store.approvals.waitingCount, 0)
        XCTAssertEqual(store.habits.map(\.prompt), ["Plan my week"])
        store.byDecision = true
        XCTAssertEqual(store.decisionSections(followUps: []).map(\.decision), [.decide])
        store.filter = .waiting
        XCTAssertTrue(store.decisionSections(followUps: []).isEmpty)
        store.filter = .delivered
        XCTAssertEqual(store.decisionSections(followUps: []).first?.entries.count, 1)
        XCTAssertTrue(writes.isEmpty)
    }

    func testConfirmOnceKeepsTheSavedScheduleIDWithoutRunningOrEnablingIt() async throws {
        let started = XCTestExpectation(description: "Confirm received")
        let store = inbox(.init(started: started))
        await store.load()
        let proposal = try XCTUnwrap(store.habits.first)
        store.selection = try XCTUnwrap(store.decisionSections(followUps: []).first?.entries.first?.id)
        let confirm = Task { await store.answerHabit(proposal, .confirm) }
        let result = await XCTWaiter.fulfillment(of: [started], timeout: 3)
        XCTAssertEqual(result, .completed)
        XCTAssertTrue(store.habitBusy)
        await store.answerHabit(proposal, .dismiss)
        let held = HabitInboxFixture.replies.withLock { state in
            state.open = ""
            defer { state.held = nil }
            return state.held
        }
        held?.finish(200, HabitInboxFixture.saved)
        await confirm.value
        XCTAssertFalse(store.habitBusy)
        XCTAssertNil(store.habitError)
        XCTAssertEqual(store.savedHabitScheduleID, 42)
        XCTAssertTrue(store.habits.isEmpty)
        XCTAssertNil(store.selection)
        await store.answerHabit(proposal, .confirm)
        XCTAssertEqual(writes, ["POST /api/habits/h7-2/confirm"])
    }

    func testOnlyTheMatchingHeldJobCanBeShownAsTheSavedHabit() async throws {
        let store = inbox()
        await store.load()
        let proposal = try XCTUnwrap(store.habits.first)
        store.selection = try XCTUnwrap(store.decisionSections(followUps: []).first?.entries.first?.id)
        await store.answerHabit(proposal, .confirm)
        let schedules = SchedulesStore(client: store.client)
        await schedules.load()
        let saved = try XCTUnwrap(schedules.held.first)
        XCTAssertTrue(store.isSavedHabit(saved))
        var reusedID = saved
        reusedID.prompt = "Send the report"
        XCTAssertFalse(store.isSavedHabit(reusedID))
        var other = saved
        other.id = 41
        XCTAssertFalse(store.isSavedHabit(other))
        var running = saved
        running.enabled = true
        XCTAssertFalse(store.isSavedHabit(running))
        XCTAssertEqual(writes, ["POST /api/habits/h7-2/confirm"])
    }

    func testDismissCreatesNoJobAndDoesNotClearAnotherSelection() async throws {
        let store = inbox()
        await store.load()
        let proposal = try XCTUnwrap(store.habits.first)
        let id = try XCTUnwrap(store.decisionSections(followUps: []).first?.entries.first?.id)
        store.selection = .delivered(3)
        await store.answerHabit(proposal, .confirm)
        XCTAssertTrue(writes.isEmpty)
        XCTAssertEqual(store.selection, .delivered(3))
        store.selection = id
        store.filter = .waiting
        await store.answerHabit(proposal, .confirm)
        XCTAssertTrue(writes.isEmpty)
        store.filter = .all
        await store.answerHabit(proposal, .dismiss)
        XCTAssertEqual(writes, ["POST /api/habits/h7-2/dismiss"])
        XCTAssertNil(store.savedHabitScheduleID)
        XCTAssertTrue(store.habitDismissed)
        XCTAssertNil(store.habitError)
        XCTAssertTrue(store.isEmpty)
        XCTAssertNil(store.selection)
    }

    func testRefreshFailureDisablesOldActionsAndLeavesOtherSuggestionsAvailable() async throws {
        let offers = #"[{"id":5,"ts":0,"title":"Mail","why":"A reminder","status":"new"}]"#
        let store = inbox(.init(suggestions: offers))
        await store.load()
        let proposal = try XCTUnwrap(store.habits.first)
        store.selection = try XCTUnwrap(store.decisionSections(followUps: []).first?.entries.first?.id)
        HabitInboxFixture.replies.withLock { $0.listStatus = 500 }
        await store.load()
        XCTAssertNotNil(store.habitError)
        XCTAssertTrue(store.habits.isEmpty)
        XCTAssertNil(store.selection)
        await store.answerHabit(proposal, .confirm)
        XCTAssertTrue(writes.isEmpty)
        XCTAssertEqual(store.suggestions.map(\.id), [5])
        HabitInboxFixture.replies.withLock { $0.listStatus = 200 }
        await store.loadHabits()
        XCTAssertNil(store.habitError)
        XCTAssertEqual(store.habits.map(\.id), ["h7-2"])
        HabitInboxFixture.replies.withLock { $0.listStatus = 404 }
        await store.load()
        XCTAssertEqual(store.loadState, .loaded)
        XCTAssertEqual(store.suggestions.map(\.id), [5])
        XCTAssertTrue(store.habits.isEmpty)
    }

    func testInvalidOpenRowsCannotBecomeActionableDecisions() async {
        let row = HabitInboxFixture.proposed
        for invalid in [HabitInboxFixture.saved, HabitInboxFixture.dismissed, "\(row),\(row)"] {
            let store = inbox(.init(open: invalid))
            await store.load()
            XCTAssertNotNil(store.habitError)
            XCTAssertTrue(store.habits.isEmpty)
            XCTAssertTrue(store.decisionSections(followUps: []).isEmpty)
            XCTAssertTrue(writes.isEmpty)
        }
    }

    func testAnUncertainDecisionRefreshesWithoutClaimingSuccessOrRepeatingIt() async throws {
        let saved = HabitInboxFixture.saved
        let replies = [
            (400, "{}"), (200, HabitInboxFixture.dismissed),
            (200, saved.replacingOccurrences(of: "h7-2", with: "h8")),
            (200, saved.replacingOccurrences(of: "Plan my week", with: "Other")),
            (200, saved.replacingOccurrences(of: "42", with: "null"))
        ]
        for (status, reply) in replies {
            let store = inbox(.init(answerStatus: status, answer: reply))
            await store.load()
            let proposal = try XCTUnwrap(store.habits.first)
            store.selection = try XCTUnwrap(store.decisionSections(followUps: []).first?.entries.first?.id)
            HabitInboxFixture.replies.withLock { $0.open = "" }
            await store.answerHabit(proposal, .confirm)
            XCTAssertNotNil(store.habitError)
            XCTAssertNil(store.savedHabitScheduleID)
            XCTAssertFalse(store.habitDismissed)
            XCTAssertTrue(store.habits.isEmpty)
            XCTAssertNil(store.selection)
            XCTAssertEqual(writes, ["POST /api/habits/h7-2/confirm"])
        }
    }
}
