import XCTest
import HeronCore
@testable import HeronUI

/// Select mode in the sidebar and the bulk delete behind its Delete N button.
@MainActor
final class ConversationBulkDeleteTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_795_003_200)

    private func makeChat(_ ids: [String]) async throws -> (PreviewCoreClient, ChatStore) {
        let client = PreviewCoreClient(endpoint: CoreEndpoint(port: 1, token: "t", backgroundOwner: true, version: "test"), now: now)
        try await client.acceptRiskNotice(version: 3)
        for id in ids { client.seedSession(id: id, title: "Chat \(id)", origin: "user") }
        let chat = ChatStore(client: client, now: { self.now })
        await chat.loadSessions()
        return (client, chat)
    }

    func test_bulkDeleteDeletesEach() async throws {
        let (client, chat) = try await makeChat(["a", "b", "c"])
        let result = await chat.bulkDelete(ids: ["a", "c"])
        XCTAssertEqual(Set(result.deleted), ["a", "c"])
        XCTAssertTrue(result.keptRunning.isEmpty)
        XCTAssertEqual(chat.sessions.filter { ["a", "b", "c"].contains($0.id) }.map(\.id), ["b"])
        let remaining = try await client.sessions().map(\.id)
        XCTAssertFalse(remaining.contains("a") || remaining.contains("c"))
        XCTAssertEqual(chat.bulkDeleteSummary, "Deleted 2 conversations.")
    }

    func test_bulkDeleteKeepsRunning() async throws {
        let (client, chat) = try await makeChat(["a", "b"])
        chat.startNewConversation()
        let stream = client.events(since: nil)
        await chat.send("Draft a reply to Maria")
        for await event in stream { chat.handle(event); if case .approval = event.kind { break } }
        let running = try XCTUnwrap(chat.currentSessionID)
        await chat.loadSessions()
        for id in ["a", running, "b"] { chat.select(id, extend: .toggle) }
        let result = await chat.bulkDelete(ids: ["a", running, "b"])
        XCTAssertEqual(result.keptRunning, [running], "a 409 is reported, not retried")
        XCTAssertEqual(Set(result.deleted), ["a", "b"], "the others still go")
        XCTAssertTrue(chat.sessions.contains { $0.id == running })
        XCTAssertEqual(chat.bulkDeleteSummary, "Deleted 2 conversations. 1 is still replying and was kept: stop it first.")
        XCTAssertEqual(chat.selectedIDs, [running], "what was kept stays selected")
        await chat.stop()
    }

    func test_bulkDeleteConfirmsCount() async throws {
        let (_, chat) = try await makeChat(["a", "b", "c"])
        XCTAssertNil(chat.bulkDeletePlan, "nothing selected, nothing to confirm")
        chat.select("a", extend: .toggle)
        XCTAssertEqual(chat.bulkDeletePlan?.title, "Delete 1 conversation?")
        chat.select("b", extend: .toggle)
        chat.select("c", extend: .toggle)
        let plan = try XCTUnwrap(chat.bulkDeletePlan)
        XCTAssertEqual(plan.title, "Delete 3 conversations?")
        XCTAssertEqual(plan.buttonTitle, "Delete 3 conversations")
        XCTAssertEqual(plan.pinnedCount, 0)
    }

    func test_bulkDeleteSkipsPinnedUnlessConfirmedExplicitly() async throws {
        let (_, chat) = try await makeChat(["a", "b"])
        await chat.setPinned("a", true)
        chat.select("a", extend: .toggle)
        chat.select("b", extend: .toggle)
        let plan = try XCTUnwrap(chat.bulkDeletePlan)
        XCTAssertEqual(plan.pinnedCount, 1)
        XCTAssertEqual(plan.title, "Delete 1 conversation?", "the safe default leaves the pinned one out of the count")
        XCTAssertEqual(plan.includingPinnedTitle, "Delete 2 conversations, including 1 pinned")
        let safe = await chat.bulkDelete(ids: ["a", "b"])
        XCTAssertEqual(safe.deleted, ["b"])
        XCTAssertEqual(safe.skippedPinned, ["a"])
        XCTAssertTrue(chat.sessions.contains { $0.id == "a" })
        XCTAssertEqual(chat.bulkDeleteSummary, "Deleted 1 conversation. 1 pinned was kept.")
        let all = await chat.bulkDelete(ids: ["a"], includingPinned: true)
        XCTAssertEqual(all.deleted, ["a"])
    }

    func test_selectionToggleAndShiftRange() async throws {
        let (_, chat) = try await makeChat(["a", "b", "c", "d"])
        let order = chat.selectableIDs
        XCTAssertGreaterThanOrEqual(order.count, 4)
        chat.select(order[0], extend: .toggle)
        XCTAssertTrue(chat.isSelecting, "a ⌘-click starts Select mode")
        chat.select(order[2], extend: .range)
        XCTAssertEqual(chat.selectedIDs, Set(order[0...2]))
        chat.select(order[1], extend: .toggle)
        XCTAssertEqual(chat.selectedIDs, [order[0], order[2]])
        chat.endSelecting()
        XCTAssertTrue(chat.selectedIDs.isEmpty)
        XCTAssertFalse(chat.isSelecting)
    }

    func test_deletingTheOpenConversationStartsANewOne() async throws {
        let (_, chat) = try await makeChat(["a", "b"])
        await chat.open(id: "a")
        XCTAssertEqual(chat.currentSessionID, "a")
        _ = await chat.bulkDelete(ids: ["a"])
        XCTAssertNotEqual(chat.currentSessionID, "a")
    }

    func test_conversationsHeardAtTheDeskCanBeSelectedAndTheSectionStays() async throws {
        let (client, chat) = try await makeChat([])
        for s in chat.conversations { await chat.delete(s.id) }
        client.seedSession(id: "desk-1", title: "Weather", origin: "desk")
        await chat.loadSessions()
        XCTAssertTrue(chat.conversations.isEmpty)
        chat.select("desk-1", extend: .toggle)
        XCTAssertEqual(chat.bulkDeletePlan?.ids, ["desk-1"])
        XCTAssertTrue(chat.showsConversations, "its header holds Done")
        chat.endSelecting()
        XCTAssertFalse(chat.showsConversations)
    }
}
