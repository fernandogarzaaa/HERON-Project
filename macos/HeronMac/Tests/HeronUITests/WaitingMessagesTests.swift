import XCTest
import HeronCore
@testable import HeronUI

/// Messages the owner sends while Heron is still replying.
@MainActor
final class WaitingMessagesTests: XCTestCase {
    /// A conversation with a reply under way.
    private func replying() async throws -> (PreviewCoreClient, ChatStore) {
        let client = PreviewCoreClient(endpoint: CoreEndpoint(port: 1, token: "t", backgroundOwner: true, version: "test"), now: Date(timeIntervalSince1970: 1_795_003_200))
        try await client.acceptRiskNotice(version: 3)
        client.seedBusySession(id: "s")
        let chat = ChatStore(client: client)
        await chat.open(id: "s")
        chat.handle(event(.session(id: "s", runID: "r1"), run: "r1"))
        chat.handle(event(.text("Working on it."), run: "r1"))
        return (client, chat)
    }

    private func event(_ kind: CoreEvent.Kind, run: String? = nil) -> CoreEvent { CoreEvent(sessionID: "s", runID: run, kind: kind) }

    func test_aMessageTypedDuringAReplyWaitsInsteadOfBeingRefused() async throws {
        let (_, chat) = try await replying()
        chat.composer = "In French, please"
        XCTAssertTrue(chat.canSend)
        await chat.send()
        XCTAssertNil(chat.composerError)
        XCTAssertEqual(chat.composer, "")
        chat.composer = "Then tidy up"
        await chat.send(when: .next)
        XCTAssertEqual(chat.waiting.map(\.when), [.now, .next])
        XCTAssertFalse(chat.messages.contains { $0.text == "In French, please" }, "it is not in the transcript before it is read")
    }

    func test_aMessageShowsWhereHeronReadIt() async throws {
        let (_, chat) = try await replying()
        chat.composer = "In French, please"
        await chat.send()
        let kept = try XCTUnwrap(chat.waiting.first)
        chat.handle(event(.messageTaken(id: kept.id, text: kept.text), run: "r1"))
        chat.handle(event(.text("Voilà."), run: "r1"))
        XCTAssertTrue(chat.waiting.isEmpty)
        XCTAssertEqual(chat.messages.suffix(3).map(\.text), ["Working on it.", "In French, please", "Voilà."])
        XCTAssertTrue(chat.isRunning)
        chat.handle(event(.done(text: "Voilà.", title: nil), run: "r1"))
        XCTAssertFalse(chat.isRunning)
    }

    func test_theNextMessageStartsAReplyOfItsOwn() async throws {
        let (_, chat) = try await replying()
        chat.composer = "Then tidy up"
        await chat.send(when: .next)
        let kept = try XCTUnwrap(chat.waiting.first)
        chat.handle(event(.done(text: "", title: nil), run: "r1"))
        chat.handle(event(.runEnd, run: "r1"))
        XCTAssertFalse(chat.isRunning)
        chat.handle(event(.messageTaken(id: kept.id, text: kept.text), run: "r2"))
        chat.handle(event(.session(id: "s", runID: "r2"), run: "r2"))
        chat.handle(event(.text("Tidied."), run: "r2"))
        XCTAssertTrue(chat.isRunning)
        XCTAssertEqual(chat.messages.suffix(2).map(\.text), ["Then tidy up", "Tidied."])
        chat.handle(event(.done(text: "Tidied.", title: nil), run: "r2"))
        XCTAssertFalse(chat.isRunning, "it is this reply's end, not the one before it")
    }

    func test_aWaitingMessageCanBeChangedTakenBackAndRemoved() async throws {
        let (client, chat) = try await replying()
        for words in ["one", "two"] { chat.composer = words; await chat.send() }
        // The app hands the core's events to the chat. Here the test does.
        func sync() async throws { chat.handle(event(.waiting(try await client.session(id: "s").waiting))) }
        await chat.release(chat.waiting[0], when: .next)
        try await sync()
        XCTAssertEqual(chat.waiting.map(\.when), [.next, .now])
        chat.composer = "and"
        await chat.editWaiting(chat.waiting[0])
        try await sync()
        XCTAssertEqual(chat.composer, "and\none")
        await chat.removeWaiting(chat.waiting[0])
        try await sync()
        XCTAssertTrue(chat.waiting.isEmpty)
    }

    func test_whatWaitedIsHeldWhenTheCoreGoesAwayAndIsThereAfterReopening() async throws {
        let (client, chat) = try await replying()
        chat.composer = "later"
        await chat.send(when: .next)
        chat.coreWentAway()
        XCTAssertEqual(chat.waiting.map(\.held), [true])
        XCTAssertEqual(ChatStore.note(on: chat.waiting[0]), "Not sent: the reply it waited for ended early")
        client.changeWaiting("s") { $0[0].held = true }
        await chat.open(id: "s")
        XCTAssertEqual(chat.waiting.map(\.text), ["later"])
        chat.startNewConversation()
        XCTAssertTrue(chat.waiting.isEmpty)
    }

    func test_filesDoNotWait() async throws {
        let (_, chat) = try await replying()
        chat.readAttachment = { SharedItem(kind: .document, name: $0.lastPathComponent, text: "words") }
        await chat.attach([URL(fileURLWithPath: "/tmp/a.txt")])
        chat.composer = "Read this"
        XCTAssertFalse(chat.canSend, "the core would keep only the words")
        XCTAssertTrue(chat.filesWaitForTheReply, "and the screen says why")
    }

    func test_theCoresEventsAreRead() throws {
        let events = try CoreWire.events(jsonLines: """
        {"seq":1,"session_id":"s","run_id":"r","type":"waiting","waiting":[{"id":"w1","text":"later","when":"next","held":false,"created_at":1795003200}]}
        {"seq":2,"session_id":"s","run_id":"r","type":"message_taken","id":"w1","text":"later"}
        """)
        XCTAssertEqual(events.map(\.kind), [.waiting([WaitingMessage(id: "w1", text: "later", when: .next)]), .messageTaken(id: "w1", text: "later")])
    }
}
