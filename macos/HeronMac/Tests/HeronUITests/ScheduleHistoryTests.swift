import XCTest
import HeronCore
@testable import HeronUI

/// Schedules › History, Heron's own runs in Activity and the expiry setting.
@MainActor
final class ScheduleHistoryTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_795_003_200)

    private func makeClient() -> PreviewCoreClient {
        PreviewCoreClient(endpoint: CoreEndpoint(port: 1, token: "t", backgroundOwner: true, version: "test"), now: now)
    }

    func test_historyOpensTranscript() async throws {
        let client = makeClient()
        client.seedSession(id: "s-run", title: "Morning briefing", origin: "schedule")
        client.seedScheduleRuns(scheduleID: 1, [
            ScheduleRun(source: .job, startedAt: now, finishedAt: now, status: "ok", note: "", tokens: 0, sessionID: "s-run"),
        ])
        let model = AppModel(client: client, preferences: DisplayPreferences(defaults: TestDefaults.make()), userFirstName: "Sam")
        await model.schedules.loadHistory(scheduleID: 1)
        let run = try XCTUnwrap(model.schedules.history(for: 1).first)
        XCTAssertEqual(run.transcriptLabel, "Open transcript")
        await model.openTranscript(of: run)
        XCTAssertEqual(model.selection, .chat)
        XCTAssertEqual(model.chat.currentSessionID, "s-run")
        XCTAssertFalse(model.chat.messages.isEmpty)
        XCTAssertTrue(model.chat.readOnlyTranscript)
        XCTAssertTrue(ChatStore.scheduledTranscriptNote.contains("read-only"))
        model.chat.composer = "add a note to the job"
        await model.chat.send()
        XCTAssertTrue(client.sentMessages.isEmpty, "a scheduled transcript does not take a message")
        model.chat.continueInNewChat()
        XCTAssertFalse(model.chat.readOnlyTranscript)
        XCTAssertNil(model.chat.currentSessionID)
        XCTAssertTrue(model.chat.messages.isEmpty)
        client.seedSession(id: "s-mine", title: "Mine", origin: "user")
        await model.openConversation("s-mine")
        XCTAssertFalse(model.chat.readOnlyTranscript, "an ordinary chat stays writable")
    }

    func test_historyShowsDeletedTranscript() async throws {
        let client = makeClient()
        client.seedScheduleRuns(scheduleID: 1, [
            ScheduleRun(source: .automation, startedAt: now, finishedAt: now, status: "ok", note: "", tokens: 9, sessionID: nil),
        ])
        let model = AppModel(client: client, preferences: DisplayPreferences(defaults: TestDefaults.make()), userFirstName: "Sam")
        await model.schedules.loadHistory(scheduleID: 1)
        let run = try XCTUnwrap(model.schedules.history(for: 1).first)
        XCTAssertNil(run.sessionID)
        XCTAssertEqual(run.transcriptLabel, "Transcript deleted")
        XCTAssertFalse(run.canOpenTranscript)
        await model.openTranscript(of: run)
        XCTAssertNotEqual(model.selection, .chat, "there is nothing to open")
    }

    func test_aRunThatNeedsAnApprovalSaysSo() {
        let label = { ScheduleRun(source: .automation, startedAt: self.now, finishedAt: self.now, status: $0, note: "", tokens: 0, sessionID: nil).statusLabel }
        XCTAssertEqual(label("waiting"), "Waiting for you")
        XCTAssertEqual(label("ok"), "Ok")
    }

    func test_historyReportsAFailedLoad() async throws {
        let model = AppModel(client: makeClient(), preferences: DisplayPreferences(defaults: TestDefaults.make()), userFirstName: "Sam")
        await model.schedules.loadHistory(scheduleID: 999)
        XCTAssertNotNil(model.schedules.historyError(for: 999))
        XCTAssertTrue(model.schedules.history(for: 999).isEmpty)
    }

    func test_heronsOwnRunsAreInActivityNotTheChatHistory() async throws {
        let client = makeClient()
        client.seedSession(id: "s-mine", title: "Mine", origin: "user")
        client.seedSession(id: "s-sched", title: "⏰ Morning briefing", origin: "schedule")
        client.seedSession(id: "s-auto", title: "⚙ Invoices", origin: "automation")
        client.seedSession(id: "s-self", title: "✦ Draft the invoice", origin: "proactive")
        let model = AppModel(client: client, preferences: DisplayPreferences(defaults: TestDefaults.make()), userFirstName: "Sam")
        let own: Set<String> = ["s-sched", "s-auto", "s-self"]
        await model.chat.loadSessions()
        XCTAssertTrue(model.chat.conversations.contains { $0.id == "s-mine" })
        XCTAssertFalse(model.chat.conversations.contains { own.contains($0.id) }, "chat history is only the owner's chats")

        await model.activity.load()
        XCTAssertTrue(own.isSubset(of: Set(model.activity.runs.map(\.id))))
        XCTAssertFalse(model.activity.runs.contains { $0.id == "s-mine" })
        model.activity.filter = .runs
        XCTAssertTrue(model.activity.entries.isEmpty, "this filter shows runs, not actions")
        XCTAssertFalse(model.activity.isEmpty)
        let sched = try XCTUnwrap(model.activity.visibleRuns.first { $0.id == "s-sched" })
        XCTAssertEqual(ActivityStore.runTitle(sched), "Morning briefing")
        XCTAssertEqual(ActivityStore.runKind(sched, agentName: "Pip"), "Scheduled")
        let started = try XCTUnwrap(model.activity.visibleRuns.first { $0.id == "s-self" })
        XCTAssertEqual(ActivityStore.runKind(started, agentName: "Pip"), "Started by Pip")

        await model.openConversation("s-sched")
        XCTAssertEqual(model.selection, .chat)
        XCTAssertEqual(model.chat.title, "⏰ Morning briefing", "a run outside the list still shows its name")
        XCTAssertTrue(model.chat.readOnlyTranscript)
    }

    func test_expirySettingPostsDays() async throws {
        let client = makeClient()
        let store = SettingsStore(client: client)
        await store.load()
        XCTAssertEqual(store.conversationExpiryDays, 0)
        await store.setConversationExpiry(days: 30)
        XCTAssertEqual(client.conversationsExpireAfterDays, 30, "the core got 30")
        XCTAssertEqual(store.conversationExpiryDays, 30)
        XCTAssertNil(store.expiryError)
        XCTAssertEqual(SettingsStore.expiryChoices.map(\.days), [0, 7, 30, 90])
        XCTAssertEqual(SettingsStore.expiryChoices.map(\.label), ["Never", "After 7 days", "After 30 days", "After 90 days"])
    }

    func test_deletingMoreConversationsWaitsForTheOwnersYes() async {
        let client = makeClient()
        let store = SettingsStore(client: client)
        await store.load()
        await store.chooseConversationExpiry(days: 30)
        XCTAssertEqual(store.expiryAsk, 30)
        XCTAssertEqual(store.conversationExpiryDays, 0)
        await store.setConversationExpiry(days: 30)
        store.expiryAsk = nil
        await store.chooseConversationExpiry(days: 7)
        XCTAssertEqual(store.expiryAsk, 7)
        XCTAssertEqual(store.conversationExpiryDays, 30)
        store.expiryAsk = nil
        await store.chooseConversationExpiry(days: 90)
        XCTAssertNil(store.expiryAsk)
        XCTAssertEqual(store.conversationExpiryDays, 90)
        await store.chooseConversationExpiry(days: 0)
        XCTAssertNil(store.expiryAsk)
        XCTAssertEqual(store.conversationExpiryDays, 0)
    }

    func test_expirySettingRefusesAnOddValueAndKeepsTheOldOne() async throws {
        let client = makeClient()
        let store = SettingsStore(client: client)
        await store.load()
        await store.setConversationExpiry(days: 7)
        await store.setConversationExpiry(days: 12)
        XCTAssertEqual(store.conversationExpiryDays, 7)
        XCTAssertNotNil(store.expiryError)
    }

    func test_oneSchedulesFailureIsNotShownUnderAnother() async throws {
        let client = makeClient()
        let gate = Gate()
        client.beforeCalls { if $0 == "scheduleRuns 1" { await gate.wait(); throw CoreError.failed("offline") } }
        let store = SchedulesStore(client: client)
        let slow = Task { await store.loadHistory(scheduleID: 1) }
        await gate.reached()
        await store.loadHistory(scheduleID: 2)
        XCTAssertTrue(store.isLoadingHistory(1), "the first one is still being read")
        XCTAssertFalse(store.isLoadingHistory(2))
        await gate.open()
        await slow.value
        XCTAssertNil(store.historyError(for: 2))
        XCTAssertEqual(store.historyError(for: 1), "offline")
        XCTAssertFalse(store.isLoadingHistory(1))
    }
}
