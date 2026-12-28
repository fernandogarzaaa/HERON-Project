import XCTest
@testable import HeronCore
@testable import HeronUI

/// What a screen does when the owner moves away from a reply, or when the core does not take what they pressed.
@MainActor
final class LeftBehindTests: XCTestCase {
    override func tearDown() {
        TestDefaults.removeAll()
        super.tearDown()
    }
    private let now = Date(timeIntervalSince1970: 1_795_003_200)
    private let refused = CoreError.failed("The disk is full.")

    private func makeClient() async throws -> PreviewCoreClient {
        let client = PreviewCoreClient(endpoint: CoreEndpoint(port: 1, token: "t", backgroundOwner: true, version: "test"), now: now)
        try await client.acceptRiskNotice(version: 3)
        return client
    }

    private func makeModel(_ client: PreviewCoreClient) -> AppModel {
        let model = AppModel(client: client, preferences: DisplayPreferences(defaults: TestDefaults.make()), userFirstName: "Sam", now: { self.now })
        model.selection = .chat
        return model
    }

    /// Sends a message whose reply asks for an approval, and hands over events until it does.
    private func askForApproval(_ client: PreviewCoreClient, _ chat: ChatStore, handle: (CoreEvent) -> Void) async throws -> ApprovalRequest {
        let stream = client.events(since: nil)
        await chat.send("Draft a reply to Maria")
        for await event in stream {
            handle(event)
            if case .approval = event.kind { break }
        }
        return try XCTUnwrap(chat.liveApproval)
    }

    private func event(_ kind: CoreEvent.Kind, in session: String = "s", seq: Int = 0) -> CoreEvent {
        CoreEvent(seq: seq, sessionID: session, runID: "r", kind: kind)
    }

    // MARK: Approvals

    func testLeavingAConversationMovesItsApprovalToTheInboxAndComingBackShowsItAgain() async throws {
        let client = try await makeClient()
        let model = makeModel(client)
        let request = try await askForApproval(client, model.chat, handle: model.chat.handle)
        let session = try XCTUnwrap(model.chat.currentSessionID)

        model.newConversation()
        XCTAssertNil(model.chat.liveApproval)
        XCTAssertEqual(model.approvals.live.map(\.id), [request.id])
        XCTAssertEqual(model.approvals.live.first?.sessionID, session)
        XCTAssertEqual(model.waitingCount, model.approvals.parked.count + 1)

        await model.openConversation(session)
        XCTAssertEqual(model.chat.liveApproval?.id, request.id)
        XCTAssertTrue(model.approvals.live.isEmpty, "it is asked in one place at a time")
        await model.chat.answer(.deny)
    }

    func testAnAnswerThatDoesNotArriveKeepsTheQuestionAndSendsNoMessage() async throws {
        let client = try await makeClient()
        let chat = ChatStore(client: client, now: { self.now })
        let request = try await askForApproval(client, chat, handle: chat.handle)
        client.failWrites(with: refused)
        await chat.answer(.once)
        XCTAssertEqual(chat.liveApproval?.id, request.id)
        XCTAssertEqual(chat.answerProblem, "Heron didn't get your answer. The disk is full.")
        XCTAssertNil(chat.composerError)

        client.failWrites(with: nil)
        await chat.answer(.deny)
        XCTAssertNil(chat.liveApproval)
        XCTAssertNil(chat.answerProblem)
        XCTAssertEqual(client.sentMessages, ["Draft a reply to Maria"])
    }

    func testAnApprovalTheCoreNoLongerHasLeavesTheChatAndTheInbox() async throws {
        let client = try await makeClient()
        let chat = ChatStore(client: client, now: { self.now })
        let request = try await askForApproval(client, chat, handle: chat.handle)
        client.failWrites(with: .notFound)
        await chat.answer(.once)
        XCTAssertNil(chat.liveApproval)
        XCTAssertEqual(chat.composerError?.actions, [])

        let approvals = ApprovalsStore(client: client)
        approvals.add(request)
        client.failWrites(with: refused)
        await approvals.answer(request, .once)
        XCTAssertEqual(approvals.live.count, 1)
        XCTAssertNotNil(approvals.error)
        client.failWrites(with: .notFound)
        await approvals.answer(request, .once)
        XCTAssertTrue(approvals.live.isEmpty)
        XCTAssertNotNil(approvals.error)
        client.failWrites(with: nil)
        await chat.stop()
    }

    // MARK: A reply under way

    func testAReplyJoinedMidwayIsWholeOnceItIsDone() async throws {
        let client = try await makeClient()
        client.seedBusySession(id: "s")
        let chat = ChatStore(client: client, now: { self.now })
        await chat.open(id: "s")
        chat.handle(event(.text(" world, how are you?")))
        chat.handle(event(.done(text: "Hello world, how are you?", title: "Busy")))
        XCTAssertEqual(chat.messages.last?.text, "Hello world, how are you?")
        XCTAssertFalse(chat.isRunning)
    }

    func testWhatIsSaidWhileAConversationIsReadIsNotLost() async throws {
        let client = try await makeClient()
        client.seedBusySession(id: "s")
        let chat = ChatStore(client: client, now: { self.now })
        let said = event(.text("Hello"))
        client.runBeforeSessionReturns { _ in await MainActor.run { chat.handle(said) } }
        await chat.open(id: "s")
        chat.handle(event(.text(" world")))
        XCTAssertEqual(chat.messages.last?.text, "Hello world")
        XCTAssertFalse(chat.isHoldingEvents)
    }

    /// The run ended just before the conversation was read, so the transcript has its words already.
    func testWordsOfARunThatIsAlreadyInTheTranscriptAreNotSaidTwice() async throws {
        let client = try await makeClient()
        client.seedSession(id: "s", title: "Done", origin: "user")
        let chat = ChatStore(client: client, now: { self.now })
        let said = event(.text("…"))
        client.runBeforeSessionReturns { _ in await MainActor.run { chat.handle(said) } }
        await chat.open(id: "s")
        XCTAssertEqual(chat.messages.last?.text, "…")
    }

    func testAnApprovalAskedWhileTheConversationIsReadIsShown() async throws {
        let client = try await makeClient()
        client.seedBusySession(id: "s")
        let chat = ChatStore(client: client, now: { self.now })
        let request = ApprovalRequest(id: "z1", tool: "write_file", summary: "Create a file", risk: "write", detail: "d", alwaysRule: nil,
                                      canAlways: false, canSession: false, tainted: false, outsideSource: nil, reason: nil, sessionID: "s")
        let asked = event(.approval(request))
        client.runBeforeSessionReturns { _ in await MainActor.run { chat.handle(asked) } }
        await chat.open(id: "s")
        XCTAssertEqual(chat.liveApproval?.id, "z1")
    }

    func testASlowConversationDoesNotReplaceTheOneChosenAfterIt() async throws {
        let client = try await makeClient()
        client.seedSession(id: "slow", title: "Slow", origin: "user")
        client.seedSession(id: "fast", title: "Fast", origin: "user")
        let chat = ChatStore(client: client, now: { self.now })
        client.runBeforeSessionReturns { id in if id == "slow" { await chat.open(id: "fast") } }
        await chat.open(id: "slow")
        XCTAssertEqual(chat.currentSessionID, "fast")
        XCTAssertEqual(chat.openOrOpeningID, "fast")
        XCTAssertFalse(chat.isHoldingEvents)
    }

    func testAConversationThatDoesNotOpenSaysSo() async throws {
        let chat = ChatStore(client: try await makeClient(), now: { self.now })
        await chat.open(id: "gone")
        XCTAssertNotNil(chat.openError)
        XCTAssertNil(chat.currentSessionID)
        chat.startNewConversation()
        XCTAssertNil(chat.openError)
    }

    // MARK: Changes the core did not take

    func testRetryMemoryEditAfterAWriteFailure() async throws {
        let client = try await makeClient()
        let memory = MemoryStore(client: client)
        await memory.load()
        let waiting = try XCTUnwrap(memory.toCheck.first)
        let draft = "The clinic closes at noon on Fridays."

        let short = await memory.edit(waiting, content: " x ")
        XCTAssertFalse(short)
        XCTAssertNotNil(memory.actionError)
        client.failWrites(with: refused)
        let failed = await memory.edit(waiting, content: draft)
        XCTAssertFalse(failed)
        XCTAssertTrue(memory.actionError?.contains("disk is full") == true)
        XCTAssertEqual(memory.toCheck.first, waiting)
        client.failWrites(with: nil)
        let saved = await memory.edit(waiting, content: draft)
        XCTAssertTrue(saved)
        XCTAssertNil(memory.actionError)
        let edited = try XCTUnwrap(memory.toCheck.first { $0.content == draft })
        XCTAssertEqual(edited.source, waiting.source)
        XCTAssertFalse(edited.confirmed)
        let history = try await client.memoryHistory(id: edited.id)
        XCTAssertEqual(history.first, waiting.content)
    }

    func testAMemoryStaysAsItIsUntilTheCoreChangesIt() async throws {
        let client = try await makeClient()
        let store = MemoryStore(client: client)
        await store.load()
        let waiting = try XCTUnwrap(store.toCheck.first)
        client.failWrites(with: refused)
        await store.confirm(waiting)
        XCTAssertEqual(store.toCheck.map(\.id), [waiting.id])
        XCTAssertNotNil(store.actionError)
        await store.forget(waiting)
        XCTAssertTrue(store.memories.contains { $0.id == waiting.id })
        XCTAssertNil(store.lastForgotten)

        client.failWrites(with: nil)
        await store.forget(waiting)
        XCTAssertNil(store.actionError)
        client.failWrites(with: refused)
        await store.undoForget()
        XCTAssertEqual(store.lastForgotten?.id, waiting.id, "Undo can be pressed again")
        XCTAssertNotNil(store.actionError)
        XCTAssertEqual(store.failedUndos, 1)
        client.failWrites(with: nil)
        await store.undoForget()
        XCTAssertEqual(store.memories.first { $0.id == waiting.id }, waiting, "the same memory comes back, not a copy")
        XCTAssertNil(store.actionError)
    }

    func testATaskKeepsItsWordsUntilItIsSaved() async throws {
        let client = try await makeClient()
        let store = TasksStore(client: client, now: { self.now })
        await store.load()
        store.newTitle = "Call Ana"
        client.failWrites(with: refused)
        await store.add()
        XCTAssertEqual(store.newTitle, "Call Ana")
        XCTAssertEqual(store.actionError, "That task wasn't added. The disk is full.")
        client.failWrites(with: nil)
        await store.add()
        XCTAssertEqual(store.newTitle, "")
        XCTAssertNil(store.actionError)
        XCTAssertTrue(store.tasks.contains { $0.title == "Call Ana" })
    }

    func testSchedulesTheInboxAndPauseSayWhatDidNotHappen() async throws {
        let client = try await makeClient()
        let model = makeModel(client)
        await model.schedules.load()
        await model.inbox.load()
        let unread = model.inbox.items.filter { !$0.read }.count
        XCTAssertGreaterThan(unread, 0)
        client.failWrites(with: refused)
        await model.schedules.setEnabled(try XCTUnwrap(model.schedules.active.first), false)
        XCTAssertNotNil(model.schedules.actionError)
        await model.inbox.markAllRead()
        XCTAssertEqual(model.inbox.items.filter { !$0.read }.count, unread)
        XCTAssertNotNil(model.inbox.readError)
        await model.setPaused(true)
        XCTAssertFalse(model.paused)
        XCTAssertEqual(model.actionError, "Heron couldn't be paused. The disk is full.")
        client.failWrites(with: nil)
        await model.setPaused(true)
        XCTAssertTrue(model.paused)
        XCTAssertNil(model.actionError)
    }

    func testSetupStaysOpenUntilTheCoreNotesItIsDone() async throws {
        let client = try await makeClient()
        let store = FirstRunStore(client: client)
        store.step = .next
        client.failWrites(with: refused)
        let first = await store.finish()
        XCTAssertFalse(first)
        XCTAssertFalse(store.isFinished)
        XCTAssertNotNil(store.error)
        client.failWrites(with: nil)
        let second = await store.finish()
        XCTAssertTrue(second)
        XCTAssertTrue(store.isFinished)
        XCTAssertNil(store.error)
    }

    // MARK: The microphone

    func testAMacWithoutAMicrophoneSaysSo() async throws {
        XCTAssertFalse(MicrophoneFormat.isUsable(sampleRate: 0, channels: 0))
        XCTAssertFalse(MicrophoneFormat.isUsable(sampleRate: 48_000, channels: 0))
        XCTAssertTrue(MicrophoneFormat.isUsable(sampleRate: 48_000, channels: 1))
        let capture = FakeTalkCapture()
        capture.startFailure = .noMicrophone
        let voice = VoiceStore(capture: capture)
        await voice.toggle()
        XCTAssertFalse(voice.microphoneIsOn)
        XCTAssertEqual(voice.block, .noMicrophone)
        XCTAssertNil(voice.block?.settingsURL)
    }
}
