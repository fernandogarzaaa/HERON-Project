import XCTest
import HeronCore
@testable import HeronUI

/// Each store against the `PreviewCoreClient` stub.
@MainActor
final class ScreenStoreTests: XCTestCase {
    /// 2026-11-18 12:00 UTC (a Wednesday); the stub's relative dates and the stores' due tags use the same value.
    private let now = Date(timeIntervalSince1970: 1_795_003_200)

    override func tearDown() {
        TestDefaults.removeAll()
        super.tearDown()
    }

    func makeClient(accepted: Bool = true, backgroundOwner: Bool = true) async throws -> PreviewCoreClient {
        let endpoint = CoreEndpoint(port: 1, token: "t", backgroundOwner: backgroundOwner, version: "test")
        let client = PreviewCoreClient(endpoint: endpoint, now: now)
        if accepted { try await client.acceptRiskNotice(version: 3) }
        return client
    }

    /// Feeds events to `handle` until the run ends, calling `onApproval` when an approval arrives.
    private func pump(_ stream: AsyncStream<CoreEvent>, handle: (CoreEvent) -> Void, onApproval: (() async -> Void)? = nil) async {
        for await event in stream {
            handle(event)
            if case .approval = event.kind { await onApproval?() }
            if case .runEnd = event.kind { return }
        }
    }

    // MARK: Chat

    func testChatSendsAMessageAndBuildsTheReplyWithItsSteps() async throws {
        let client = try await makeClient()
        let chat = ChatStore(client: client, now: { self.now })
        let stream = client.events(since: nil)
        chat.composer = "What is on today?"
        await chat.send()
        XCTAssertEqual(chat.composer, "", "the composer clears once the run starts")
        XCTAssertTrue(chat.isRunning)
        XCTAssertEqual(chat.messages.map(\.role), [.user, .assistant])
        await pump(stream, handle: chat.handle)
        XCTAssertFalse(chat.isRunning)
        let reply = try XCTUnwrap(chat.messages.last)
        XCTAssertTrue(reply.text.contains("three events"))
        XCTAssertTrue(reply.finished)
        XCTAssertEqual(reply.steps.map(\.name), ["upcoming_events"])
        XCTAssertEqual(reply.steps.first?.status, .done)
        XCTAssertEqual(chat.sessions.first?.title, "What is on today?")
    }

    /// Feeds `stream` to `chat` from inside `sendMessage`, before it returns, until the run ends.
    private func deliverBeforeSendReturns(_ client: PreviewCoreClient, _ stream: AsyncStream<CoreEvent>, to chat: ChatStore) {
        client.runBeforeSendReturns { _ in
            for await event in stream {
                await MainActor.run { chat.handle(event) }
                if case .runEnd = event.kind { return }
            }
        }
    }

    func testReturnWhileSendingPostsOnceAndKeepsTheNewDraft() async throws {
        let client = try await makeClient()
        let chat = ChatStore(client: client)
        let before = try await client.sessions(includeScheduled: false)
        chat.composer = "Original question"
        client.runBeforeSendReturns { [weak client] _ in
            client?.runBeforeSendReturns(nil)
            await MainActor.run { XCTAssertFalse(chat.canSend) }
            await chat.send()
            await MainActor.run { chat.composer = "Next question" }
        }
        await chat.send()
        let after = try await client.sessions(includeScheduled: false)
        XCTAssertEqual(after.count, before.count + 1)
        XCTAssertEqual(chat.composer, "Next question")
        XCTAssertFalse(chat.isHoldingEvents)
    }

    func testLateSendDoesNotReopenAnEarlierConversation() async throws {
        let client = try await makeClient()
        let chat = ChatStore(client: client)
        chat.composer = "First conversation"
        client.runBeforeSendReturns { [weak client] _ in
            client?.runBeforeSendReturns(nil)
            await MainActor.run {
                chat.startNewConversation()
                chat.composer = "Second conversation"
            }
        }
        await chat.send()
        XCTAssertNil(chat.currentSessionID)
        XCTAssertNil(chat.currentRunID)
        XCTAssertTrue(chat.messages.isEmpty)
        XCTAssertEqual(chat.composer, "Second conversation")
        XCTAssertTrue(chat.canSend)
        XCTAssertFalse(chat.isHoldingEvents)
    }

    func testEventsThatArriveBeforeSendReturnsBuildTheNewReply() async throws {
        let client = try await makeClient()
        let chat = ChatStore(client: client, now: { self.now })
        deliverBeforeSendReturns(client, client.events(since: nil), to: chat)
        await chat.send("What is on today?")
        XCTAssertEqual(chat.messages.map(\.role), [.user, .assistant])
        let reply = try XCTUnwrap(chat.messages.last)
        XCTAssertTrue(reply.text.contains("three events"), "the early text reached the new reply: \(reply.text)")
        XCTAssertTrue(reply.finished)
        XCTAssertEqual(reply.steps.map(\.name), ["upcoming_events"])
        XCTAssertFalse(chat.isRunning, "a run_end that came early still ends the run, so the composer is free")
        XCTAssertTrue(chat.canSend || chat.composer.isEmpty)
    }

    func testEarlyEventsOfASecondTurnNeverReachThePreviousReply() async throws {
        let client = try await makeClient()
        let chat = ChatStore(client: client, now: { self.now })
        let first = client.events(since: nil)
        await chat.send("What is on today?")
        await pump(first, handle: chat.handle)
        let previous = try XCTUnwrap(chat.messages.last)
        deliverBeforeSendReturns(client, client.events(since: nil), to: chat)
        await chat.send("What is on today?")
        XCTAssertEqual(chat.messages.count, 4)
        XCTAssertEqual(chat.messages[1], previous, "the earlier reply is unchanged")
        XCTAssertTrue(chat.messages[3].text.contains("three events"))
        XCTAssertTrue(chat.messages[3].finished)
        XCTAssertFalse(chat.isRunning)
    }

    func testResyncRestoresTheLiveApprovalOfTheOpenConversation() async throws {
        let client = try await makeClient()
        let model = AppModel(client: client, preferences: DisplayPreferences(defaults: TestDefaults.make()),
                             userFirstName: "Sam", now: { self.now })
        model.selection = .chat
        let stream = client.events(since: nil)
        await model.chat.send("Draft a reply to Maria")
        // The app falls behind the bus: the approval event is never routed.
        var missed: ApprovalRequest?
        for await event in stream { if case .approval(let r) = event.kind { missed = r; break } }
        let request = try XCTUnwrap(missed)
        XCTAssertNil(model.chat.liveApproval)
        let stale = ApprovalRequest(id: "gone", tool: "write_file", summary: "s", risk: "write", detail: "", alwaysRule: nil,
                                    canAlways: false, canSession: false, tainted: false, outsideSource: nil, reason: nil, sessionID: "other")
        model.approvals.add(stale)
        await model.resynchronize()
        XCTAssertEqual(model.chat.liveApproval?.id, request.id, "the sheet comes back, so the user can answer it")
        XCTAssertTrue(model.chat.isRunning)
        XCTAssertTrue(model.approvals.live.isEmpty, "the feed holds only what the core waits on now")
        await model.chat.answer(.once)
        XCTAssertNil(model.chat.liveApproval)
        let live = try await client.liveApprovals()
        XCTAssertTrue(live.isEmpty)
    }

    func testARequestThatCameOnAnotherPageWaitsInChatOnReturn() async throws {
        let client = try await makeClient()
        try await client.setOnboarded()
        let model = AppModel(client: client, preferences: DisplayPreferences(defaults: TestDefaults.make()),
                             userFirstName: "Sam", now: { self.now })
        await model.bootstrap()
        model.stopEvents()
        let stream = client.events(since: nil)
        model.selection = .chat
        await model.chat.send("Draft a reply to Maria")
        model.selection = .inbox
        var asked: ApprovalRequest?
        for await event in stream {
            model.route(event)
            if case .approval(let request) = event.kind { asked = request; break }
        }
        let request = try XCTUnwrap(asked)
        XCTAssertEqual(model.approvals.live.map(\.id), [request.id])
        model.selection = .chat
        await model.load(.chat)
        XCTAssertEqual(model.chat.liveApproval?.id, request.id)
        XCTAssertTrue(model.approvals.live.isEmpty)
        try await client.approve(id: request.id, decision: .deny)
    }

    func testResyncPutsAnotherConversationsLiveApprovalInTheFeed() async throws {
        let client = try await makeClient()
        let model = AppModel(client: client, preferences: DisplayPreferences(defaults: TestDefaults.make()),
                             userFirstName: "Sam", now: { self.now })
        let stream = client.events(since: nil)
        model.selection = .chat
        await model.chat.send("Draft a reply to Maria")
        for await event in stream { if case .approval = event.kind { break } }
        model.newConversation()
        await model.resynchronize()
        XCTAssertNil(model.chat.liveApproval)
        XCTAssertEqual(model.approvals.live.count, 1)
        let waiting = try XCTUnwrap(model.approvals.live.first)
        try await client.approve(id: waiting.id, decision: .deny)
    }

    func testChatLiveApprovalShowsThenContinuesAfterAnswer() async throws {
        let client = try await makeClient()
        let chat = ChatStore(client: client, now: { self.now })
        let stream = client.events(since: nil)
        await chat.send("Draft a reply to Maria")
        var sawSheet = false
        await pump(stream, handle: chat.handle) {
            sawSheet = chat.liveApproval != nil
            XCTAssertEqual(chat.messages.last?.steps.last?.status, .waiting)
            XCTAssertTrue(chat.messages.last?.steps.last?.sentence.hasPrefix("Waiting for you: ") ?? false)
            XCTAssertEqual(chat.composerPlaceholder, "Heron is waiting for your answer above.")
            XCTAssertFalse(chat.canSend)
            await chat.answer(.once)
        }
        XCTAssertTrue(sawSheet)
        XCTAssertNil(chat.liveApproval)
        XCTAssertFalse(chat.answeredElsewhere, "answered here, so no 'Answered from your phone' note")
        XCTAssertTrue(chat.messages.last?.text.contains("saved the draft") ?? false)
    }

    func testChatDenyEndsWithoutRunningTheTool() async throws {
        let client = try await makeClient()
        let chat = ChatStore(client: client)
        let stream = client.events(since: nil)
        await chat.send("Draft a reply")
        await pump(stream, handle: chat.handle) { await chat.answer(.deny) }
        XCTAssertTrue(chat.messages.last?.text.contains("didn't save") ?? false)
        XCTAssertFalse(chat.messages.last?.steps.contains { $0.name == "write_file" } ?? true)
    }

    func testApprovalAnsweredElsewhereClosesTheSheetAndNotes() async throws {
        let client = try await makeClient()
        let chat = ChatStore(client: client)
        let stream = client.events(since: nil)
        await chat.send("Draft a reply")
        var elsewhereID: String?
        await pump(stream, handle: chat.handle) {
            // Another window answers: the client resolves it, and this store never answered.
            elsewhereID = chat.liveApproval?.id
            try? await client.approve(id: elsewhereID!, decision: .once)
        }
        XCTAssertNotNil(elsewhereID)
        XCTAssertNil(chat.liveApproval)
        XCTAssertTrue(chat.answeredElsewhere)
        chat.clearAnsweredElsewhere()
        XCTAssertFalse(chat.answeredElsewhere)
    }

    func testARequestTheCoreTookBackIsNotCalledAnswered() async throws {
        let client = try await makeClient()
        let chat = ChatStore(client: client)
        let stream = client.events(since: nil)
        await chat.send("Draft a reply")
        await pump(stream, handle: chat.handle) {
            guard let request = chat.liveApproval, let session = chat.currentSessionID else { return XCTFail("nothing waits") }
            chat.handle(CoreEvent(sessionID: session, runID: chat.currentRunID, kind: .approvalResolved(id: request.id, decision: "cancelled")))
            XCTAssertNil(chat.liveApproval)
            XCTAssertFalse(chat.answeredElsewhere)
            try? await client.approve(id: request.id, decision: .deny)
        }
        XCTAssertFalse(chat.answeredElsewhere)
    }

    func testParkedApprovalMovesStepToInbox() async throws {
        let client = try await makeClient()
        let chat = ChatStore(client: client)
        await chat.send("hello")
        let sid = try XCTUnwrap(chat.currentSessionID)
        chat.handle(CoreEvent(seq: 2, sessionID: sid, runID: "r", kind: .toolStart(id: "t", name: "send_email", summary: "Sending", risk: "external")))
        let request = ApprovalRequest(id: "a1", tool: "send_email", summary: "Send", risk: "external", detail: "", alwaysRule: nil,
                                      canAlways: false, canSession: false, tainted: false, outsideSource: nil, reason: nil, sessionID: sid)
        chat.handle(CoreEvent(seq: 3, sessionID: sid, runID: "r", kind: .approval(request)))
        XCTAssertNotNil(chat.liveApproval)
        chat.handle(CoreEvent(seq: 4, sessionID: sid, runID: "r", kind: .approvalParked(id: "a1", parkedID: 9)))
        XCTAssertNil(chat.liveApproval)
        XCTAssertEqual(chat.messages.last?.steps.last?.status, .movedToInbox)
        XCTAssertEqual(chat.messages.last?.steps.last?.sentence, "Moved to your Inbox")
    }

    func testTaintedApprovalMarksTheConversationAsOutsideContent() async throws {
        let client = try await makeClient()
        let chat = ChatStore(client: client)
        await chat.send("hello")
        let sid = try XCTUnwrap(chat.currentSessionID)
        var request = ApprovalRequest(id: "a2", tool: "write_file", summary: "Create a file", risk: "write", detail: "x", alwaysRule: nil,
                                      canAlways: false, canSession: false, tainted: true, outsideSource: "an email from billing@northwind.example",
                                      reason: nil, sessionID: sid)
        request.tainted = true
        chat.handle(CoreEvent(sessionID: sid, runID: "r", kind: .approval(request)))
        XCTAssertTrue(chat.isOutsideContent)
        XCTAssertEqual(chat.outsideSource, "an email from billing@northwind.example")
    }

    func testBusyConversationKeepsTheMessageAndShowsTheBusyCard() async throws {
        let client = try await makeClient()
        let chat = ChatStore(client: client)
        client.seedSession(id: "s", title: "Drafts", origin: SessionSummary.typedOrigin)
        await chat.open(id: "s")
        // Sent from the phone: it parks at its approval, so the session stays busy without this app knowing.
        _ = try await client.sendMessage(sessionID: "s", message: "Draft something", title: nil, agent: nil, attachments: [])
        chat.composer = "second message"
        await chat.send()
        XCTAssertEqual(chat.composer, "second message", "a busy conversation keeps the message in the box")
        XCTAssertEqual(chat.composerError?.title, "Heron is still working on this conversation")
        XCTAssertEqual(chat.composerError?.actions, [.stopReply])
        client.failCancels(with: .failed("Offline"))
        await chat.stop()
        XCTAssertEqual(chat.composerError?.text, "Offline")
        XCTAssertEqual(chat.composerError?.actions, [.stopReply])
        XCTAssertFalse(chat.isStopping)
        XCTAssertEqual(chat.composer, "second message")
        client.failCancels(with: nil)
        await chat.stop()
        let session = try await client.session(id: "s")
        XCTAssertFalse(session.busy)
        XCTAssertNil(chat.composerError)
        XCTAssertEqual(chat.composer, "second message")
        XCTAssertTrue(chat.canSend)
    }

    func testRiskNoticeNotAcceptedAsksForTheNotice() async throws {
        let client = try await makeClient(accepted: false)
        let chat = ChatStore(client: client)
        await chat.send("hello")
        XCTAssertTrue(chat.needsRiskNotice)
        XCTAssertTrue(chat.messages.isEmpty, "nothing was sent")
        chat.clearRiskNoticeRequest()
        XCTAssertFalse(chat.needsRiskNotice)
    }

    func testErrorEventsBecomeCardsFromTheirCode() async throws {
        let untested = ChatErrorCard.from(message: "x", code: "cli_version_untested", provider: "Claude Code", version: "3.0.1")
        XCTAssertEqual(untested.title, "Untested version 3.0.1 of Claude Code")
        XCTAssertEqual(untested.actions, [.continueUntested(provider: "Claude Code", version: "3.0.1"), .modelSettings])
        let folder = ChatErrorCard.from(message: "x", code: "workspace_refused", provider: nil, version: nil)
        XCTAssertEqual(folder.actions, [.chooseFolder])
        XCTAssertTrue(folder.text.contains("holds secrets"))
        let loggedOut = ChatErrorCard.from(message: "x", code: "cli_logged_out", provider: "Claude Code", version: nil, login: "claude auth login")
        XCTAssertEqual(loggedOut.actions, [.modelSettings, .tryAgain], "Settings has the Sign in button")
        XCTAssertFalse(loggedOut.text.contains("Terminal"))
        let other = ChatErrorCard.from(message: "The model timed out", code: nil, provider: nil, version: nil)
        XCTAssertEqual(other.title, "The model timed out", "never a generic 'Something went wrong'")
    }

    /// The owner picked OpenCode, its credit ran out, and the card told them to run `claude auth login`.
    func testASignedOutCardUsesTheProviderInUse() {
        let card = ChatErrorCard.from(message: "x", code: "cli_logged_out", provider: "OpenCode (router)", version: nil, login: "opencode auth login")
        XCTAssertEqual(card.title, "OpenCode (router) is logged out")
        XCTAssertEqual(card.text, "Run `opencode auth login` in Terminal, then send your message again.")
        XCTAssertEqual(card.actions, [.copyCommand("opencode auth login"), .tryAgain])
        // Without a login command, no command is made up: the card sends the owner to Settings › Model.
        let bare = ChatErrorCard.from(message: "x", code: "cli_logged_out", provider: "OpenCode (router)", version: nil)
        XCTAssertEqual(bare.actions, [.modelSettings, .tryAgain])
        XCTAssertFalse(bare.text.contains("claude"))
        // The hint is shown as words, never offered as a command.
        let cline = ChatErrorCard.from(message: "x", code: "cli_logged_out", provider: "Cline", version: nil, hint: "cline auth <provider>")
        XCTAssertEqual(cline.actions, [.modelSettings, .tryAgain])
        XCTAssertEqual(cline.text, "To sign in: cline auth <provider>. Then send your message again, or pick another model in Settings.")
    }

    /// The core's recorded signed-out events, decoded and handled as the app does: `login:` survives into the
    /// card as the command to copy, and a CLI with only a hint gets the Model settings button instead.
    func testChatKeepsTheLoginOfASignedOutEvent() async throws {
        var url = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { url.deleteLastPathComponent() }
        let text = try String(contentsOf: url.appendingPathComponent("tests/fixtures/api/events-logged-out.jsonl"), encoding: .utf8)
        let errors = try CoreWire.events(jsonLines: text).filter { if case .error = $0.kind { true } else { false } }
        XCTAssertEqual(errors.count, 2)
        var cards: [ChatErrorCard] = []
        for recorded in errors {
            let chat = ChatStore(client: try await makeClient())
            await chat.send("hi")
            let sid = try XCTUnwrap(chat.currentSessionID)
            chat.handle(CoreEvent(sessionID: sid, runID: nil, kind: recorded.kind))
            cards.append(try XCTUnwrap(chat.messages.last?.error))
            XCTAssertFalse(chat.isRunning)
        }
        XCTAssertEqual(cards[0].title, "OpenCode (router) is logged out")
        XCTAssertEqual(cards[0].actions, [.copyCommand("opencode auth login"), .tryAgain])
        XCTAssertEqual(cards[1].actions, [.modelSettings, .tryAgain])
        XCTAssertTrue(cards[1].text.contains("cline auth <provider>"))
    }

    /// A failure whose text only mentions signing out, as OpenCode's hint does, is shown as it is.
    func testAMessageThatMentionsLoggedOutIsNotASignInCard() {
        let message = "OpenCode (router) failed (exit 1): provider.quota: Insufficient balance. If OpenCode (router) is logged out: run `opencode auth login`."
        let card = ChatErrorCard.from(message: message, code: nil, provider: nil, version: nil)
        XCTAssertEqual(card.title, message)
        XCTAssertEqual(card.actions, [.tryAgain])
    }

    func testFailingRunShowsTheErrorUnderTheReply() async throws {
        let client = try await makeClient()
        let chat = ChatStore(client: client)
        let stream = client.events(since: nil)
        await chat.send("this will fail")
        await pump(stream, handle: chat.handle)
        let card = try XCTUnwrap(chat.messages.last?.error)
        XCTAssertTrue(card.title.hasPrefix("Untested version 3.0.1"))
        XCTAssertFalse(chat.isRunning)
    }

    func testOpeningASessionLoadsItsMessages() async throws {
        let client = try await makeClient()
        let chat = ChatStore(client: client)
        await chat.loadSessions()
        let id = try XCTUnwrap(chat.sessions.first?.id)
        await chat.open(id: id)
        XCTAssertEqual(chat.messages.count, 2)
        XCTAssertEqual(chat.messages.first?.role, .user)
        XCTAssertEqual(chat.loadState, .loaded)
        chat.startNewConversation()
        XCTAssertTrue(chat.messages.isEmpty)
        XCTAssertNil(chat.currentSessionID)
    }

    func testRunStatusLineBeforeTheFirstText() async throws {
        let client = try await makeClient()
        let chat = ChatStore(client: client)
        await chat.send("hi")
        XCTAssertEqual(chat.runStatusLine, "Thinking. Esc stops Heron.")
        let sid = try XCTUnwrap(chat.currentSessionID)
        chat.handle(CoreEvent(sessionID: sid, runID: "r", kind: .toolStart(id: "t9", name: "upcoming_events", summary: "Reading your calendar…", risk: "safe")))
        XCTAssertEqual(chat.runStatusLine, "Reading your calendar…")
        chat.handle(CoreEvent(sessionID: sid, runID: "r", kind: .text("Here")))
        XCTAssertNil(chat.runStatusLine)
    }

    // MARK: Approvals

    func testApprovalsStoreLoadsParkedAndAnswersThem() async throws {
        let client = try await makeClient()
        let store = ApprovalsStore(client: client)
        await store.load()
        XCTAssertEqual(store.parked.count, 1)
        XCTAssertEqual(store.waitingCount, 1)
        let live = ApprovalRequest(id: "live-1", tool: "write_file", summary: "Create a file", risk: "write", detail: "d", alwaysRule: nil,
                                   canAlways: false, canSession: false, tainted: false, outsideSource: nil, reason: nil, sessionID: "other")
        store.add(live)
        store.add(live)
        XCTAssertEqual(store.live.count, 1, "an approval is never listed twice")
        XCTAssertEqual(store.waitingCount, 2)
        store.handle(CoreEvent(kind: .approvalResolved(id: "live-1", decision: "once")))
        XCTAssertTrue(store.live.isEmpty)
        await store.answerParked(store.parked[0], .dismiss)
        XCTAssertTrue(store.parked.isEmpty)
        XCTAssertEqual(store.waitingCount, 0)
    }

    func testAnAlwaysAnswerThatWasNotKeptIsShownUntilTheNextAnswer() async throws {
        let client = try await makeClient()
        let store = ApprovalsStore(client: client)
        await store.load()
        client.alwaysNotKept = "Heron couldn't save it."
        await store.answerParked(store.parked[0], .always)
        XCTAssertTrue(store.parked.isEmpty, "it was done all the same")
        XCTAssertEqual(store.notice, "Heron couldn't save it.")
        XCTAssertNil(store.error)
        store.clearError()
        XCTAssertNil(store.notice)
        store.handle(CoreEvent(kind: .allowed(text: "Heron paid.", kept: true)))
        XCTAssertNil(store.notice, "the conversation and the Inbox tell that")
        store.handle(CoreEvent(kind: .allowed(text: "Not kept.", kept: false)))
        XCTAssertEqual(store.notice, "Not kept.")
    }

    // MARK: Inbox

    func testInboxCombinesThreeSourcesAndFilters() async throws {
        let client = try await makeClient()
        let inbox = InboxStore(client: client, approvals: ApprovalsStore(client: client))
        await inbox.load()
        XCTAssertEqual(inbox.approvals.parked.count, 1)
        XCTAssertEqual(inbox.suggestions.count, 1)
        XCTAssertEqual(inbox.items.count, 2)
        XCTAssertEqual(inbox.unreadCount, 2, "one unread item and one new suggestion")
        XCTAssertFalse(inbox.isEmpty)
        inbox.filter = .waiting
        XCTAssertTrue(inbox.showsWaiting)
        XCTAssertFalse(inbox.showsDelivered)
        inbox.filter = .delivered
        XCTAssertFalse(inbox.showsWaiting)
        XCTAssertTrue(inbox.showsDelivered)
        await inbox.markAllRead()
        XCTAssertEqual(inbox.items.filter { !$0.read }.count, 0)
        await inbox.answer(inbox.suggestions[0], .dismiss)
        XCTAssertTrue(inbox.suggestions.isEmpty)
    }

    func testWorkThatWaitsForAnApprovalStaysInTheInboxAndIsNotOfferedAgain() async throws {
        let rows = try CoreWire.suggestions(Data(#"[{"id":7,"ts":5,"title":"Tidy","why":"w","prompt":"p","status":"waiting","result":"r","session_id":"s-tidy"},{"id":8,"ts":4,"title":"Sort","why":"w","prompt":"p","status":"new","session_id":null},{"id":9,"ts":3,"title":"Old","why":"w","prompt":"p","status":"done","session_id":"s-old"}]"#.utf8))
        let client = try await makeClient()
        client.seedOffers(rows, settings: ProactivitySettings())
        let model = AppModel(client: client, now: { self.now })
        await model.inbox.load()
        XCTAssertEqual(model.inbox.suggestions.map(\.id), [7, 8])
        XCTAssertEqual(model.inbox.offers.map(\.id), [8])
        XCTAssertEqual(model.inbox.waitingWork.map(\.sessionID), ["s-tidy"])
        model.inbox.filter = .waiting
        let sections = model.inbox.decisionSections(followUps: [])
        XCTAssertEqual(sections.map(\.decision), [.decide])
        XCTAssertEqual(sections[0].entries.last?.id, .suggestion(7))
        model.inbox.filter = .all
        await model.answerNotification(suggestion: 7, .approve)
        XCTAssertEqual(model.selection, .inbox)
        XCTAssertEqual(model.inbox.selection, .suggestion(7))
        XCTAssertEqual(model.inbox.waitingWork.count, 1, "it was not started a second time")
    }

    // MARK: Today

    func testTodaySentencesComeFromCounts() async throws {
        XCTAssertEqual(TodayStore.summarySentence(events: 3, dueTasks: 2, waiting: 1), "Three events, two tasks due, and one thing waiting for you.")
        XCTAssertEqual(TodayStore.summarySentence(events: 1, dueTasks: 0, waiting: 0), "One event.")
        XCTAssertEqual(TodayStore.summarySentence(events: 0, dueTasks: 2, waiting: 3), "Two tasks due and three things waiting for you.")
        XCTAssertEqual(TodayStore.summarySentence(events: 12, dueTasks: 0, waiting: 0), "12 events.")
        XCTAssertEqual(TodayStore.summarySentence(events: 0, dueTasks: 0, waiting: 0), "Nothing on the calendar, nothing due, and nothing waiting for you.")
        var utc = Calendar(identifier: .gregorian); utc.timeZone = TimeZone(identifier: "UTC")!
        let store = TodayStore(client: try await makeClient(), userFirstName: "Sam")
        XCTAssertEqual(store.greeting(now: now.addingTimeInterval(-4 * 3600), calendar: utc), "Good morning, Sam.")
        XCTAssertEqual(store.greeting(now: now.addingTimeInterval(-1), calendar: utc), "Good morning, Sam.", "11:59 is still morning")
        XCTAssertEqual(store.greeting(now: now, calendar: utc), "Good afternoon, Sam.")
        XCTAssertEqual(store.greeting(now: now.addingTimeInterval(6 * 3600 - 1), calendar: utc), "Good afternoon, Sam.", "17:59 is still afternoon")
        XCTAssertEqual(store.greeting(now: now.addingTimeInterval(6 * 3600), calendar: utc), "Good evening, Sam.")
        store.userFirstName = ""
        XCTAssertEqual(store.greeting(now: now.addingTimeInterval(-4 * 3600), calendar: utc), "Good morning.")
    }

    func testTodayLoadsSummaryAndPrepPromptIsTheApprovedText() async throws {
        let client = try await makeClient()
        let store = TodayStore(client: client, userFirstName: "Sam")
        await store.load()
        XCTAssertEqual(store.summary?.events.count, 3)
        XCTAssertEqual(store.summary?.dueTasks.count, 2, "one overdue and one due today")
        XCTAssertEqual(store.summary?.dueTasks.filter(\.overdue).count, 1)
        XCTAssertEqual(store.summary?.waiting, 1)
        XCTAssertTrue(store.subtitle(now: now).hasSuffix("Three events, two tasks due, and one thing waiting for you."))
        // The list under it is newer than the summary: the two never disagree.
        XCTAssertTrue(store.subtitle(now: now, waiting: 2).hasSuffix("Three events, two tasks due, and two things waiting for you."))
        XCTAssertTrue(TodayStore.prepPrompt.hasPrefix("Prep my day."))
        XCTAssertTrue(TodayStore.prepPrompt.hasSuffix("Never send, delete or schedule anything."))
        XCTAssertEqual(TodayStore.prepTitle(now: now), "Prep · Wed 18 Nov")
    }

    // MARK: Memory

    func testMemoryFiltersConfirmsForgetsAndUndoes() async throws {
        let client = try await makeClient()
        let store = MemoryStore(client: client)
        await store.load()
        XCTAssertEqual(store.memories.count, 4)
        XCTAssertEqual(store.toCheck.count, 1)
        XCTAssertEqual(store.confirmed.count, 3)
        store.filter = .people
        XCTAssertEqual(store.visible.map(\.kind), ["person"])
        store.filter = .toCheck
        XCTAssertEqual(store.visible.count, 1)
        store.filter = .all
        await store.confirm(try XCTUnwrap(store.toCheck.first))
        XCTAssertEqual(store.toCheck.count, 0)
        let victim = try XCTUnwrap(store.confirmed.first { $0.kind == "preference" })
        await store.forget(victim)
        XCTAssertEqual(store.lastForgotten?.id, victim.id)
        XCTAssertFalse(store.memories.contains { $0.id == victim.id })
        await store.undoForget()
        XCTAssertNil(store.lastForgotten)
        XCTAssertTrue(store.memories.contains { $0.content == victim.content })
    }

    func testUndoAndEditKeepAnOutsideMemoryUnconfirmed() async throws {
        let client = try await makeClient()
        let store = MemoryStore(client: client)
        await store.load()
        let outside = try XCTUnwrap(store.toCheck.first)
        await store.forget(outside)
        await store.undoForget()
        let back = try XCTUnwrap(store.memories.first { $0.content == outside.content })
        XCTAssertEqual(back.source, outside.source)
        XCTAssertFalse(back.confirmed, "undo restores the row as it was, not as the user's own fact")
        await store.edit(back, content: back.content + " (edited)")
        let edited = try XCTUnwrap(store.memories.first { $0.content == back.content + " (edited)" })
        XCTAssertEqual(edited.source, outside.source)
        XCTAssertFalse(edited.confirmed, "editing an outside fact does not confirm it")
    }

    func testMemorySearchAndEmptyStates() async throws {
        let client = try await makeClient()
        let store = MemoryStore(client: client)
        store.query = "dentist"
        await store.load()
        XCTAssertTrue(store.noResults)
        XCTAssertFalse(store.isFirstUse)
        await store.clearSearch()
        XCTAssertEqual(store.query, "")
        XCTAssertFalse(store.noResults)
        store.query = "northwind"
        await store.load()
        XCTAssertEqual(store.memories.count, 2)
    }

    func testMemoryEditReplacesTheText() async throws {
        let client = try await makeClient()
        let store = MemoryStore(client: client)
        await store.load()
        let m = try XCTUnwrap(store.memories.first { $0.kind == "person" })
        await store.edit(m, content: "  Maria Alvarez leads Northwind procurement.  ")
        XCTAssertTrue(store.memories.contains { $0.content == "Maria Alvarez leads Northwind procurement." })
        XCTAssertFalse(store.memories.contains { $0.id == m.id })
        let count = store.memories.count
        await store.edit(try XCTUnwrap(store.memories.first), content: "x")
        XCTAssertEqual(store.memories.count, count, "text under three characters is ignored")
    }

    // MARK: Tasks

    func testTasksSectionsAddAndToggle() async throws {
        let client = try await makeClient()
        let store = TasksStore(client: client, now: { self.now })
        await store.load()
        XCTAssertEqual(store.yours.count, 3)
        XCTAssertEqual(store.heronDoing.map(\.progress), ["14 of 22 receipts"])
        XCTAssertEqual(store.doneThisWeek.count, 1)
        store.newTitle = "   "
        await store.add()
        XCTAssertEqual(store.yours.count, 3, "an empty title adds nothing")
        store.newTitle = "Call the dentist"
        await store.add()
        XCTAssertEqual(store.yours.count, 4)
        XCTAssertEqual(store.newTitle, "")
        await store.toggle(try XCTUnwrap(store.yours.first))
        XCTAssertEqual(store.yours.count, 3)
        XCTAssertEqual(store.doneThisWeek.count, 2)
        // Eight days later neither completed task is "this week" any more.
        let later = TasksStore(client: client, now: { self.now.addingTimeInterval(8 * 86_400) })
        await later.load()
        XCTAssertEqual(later.doneThisWeek.count, 0)
        XCTAssertEqual(later.tasks.filter { $0.status == "done" }.count, 2)
    }

    func testDueTags() {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "UTC")!
        XCTAssertEqual(DueTag.make(due: "2026-11-17", now: now, calendar: cal), .overdue)
        XCTAssertEqual(DueTag.make(due: "2026-11-18", now: now, calendar: cal), .today)
        XCTAssertEqual(DueTag.make(due: "2026-11-20", now: now, calendar: cal), .weekday("Fri"))
        XCTAssertEqual(DueTag.make(due: nil, now: now, calendar: cal), .none)
        XCTAssertEqual(DueTag.make(due: "soon", now: now, calendar: cal), .none)
        XCTAssertEqual(DueTag.overdue.title, "Overdue")
        XCTAssertEqual(DueTag.none.title, "No date")
    }

    // MARK: Schedules

    func testADryRunOpensUnderItsScheduleAndRunsNothing() async throws {
        let client = try await makeClient()
        let check = try await client.dryRunRecipe(.bundled("ticket-watch"), values: ["url": "https://example.com", "phrase": "sold out"]).check
        let id = try await client.importRecipe(.bundled("ticket-watch"), values: ["url": "https://example.com", "phrase": "sold out"], check: check)
        let store = SchedulesStore(client: client)
        await store.load()
        let automation = try XCTUnwrap(store.schedules.first { $0.id == id })
        XCTAssertTrue(automation.hasSteps)
        await store.toggleDryRun(automation)
        XCTAssertEqual(store.dryRunOpenID, id)
        let report = try XCTUnwrap(store.dryRun)
        XCTAssertTrue(SchedulesStore.dryRunSummary(report).hasPrefix("Goes no further than \u{201C}save\u{201D}."))
        XCTAssertTrue(SchedulesStore.dryRunSummary(report).contains("1 step waits for your approval."))
        XCTAssertNil(store.schedules.first { $0.id == id }?.lastRun)
        await store.toggleDryRun(automation)
        XCTAssertNil(store.dryRunOpenID)
        XCTAssertNil(store.dryRun)

        let plain = try XCTUnwrap(store.schedules.first { !$0.hasSteps })
        await store.toggleDryRun(plain)
        XCTAssertNotNil(store.dryRunError, "a plain request has no steps to list")
        XCTAssertEqual(SchedulesStore.dryRunSummary(ScheduleDryRun(steps: [], usesModel: true)),
                       "Every step could go ahead without asking you. A real run also calls the AI model.")
    }

    func testSchedulesSplitActiveAndHeldAndRun() async throws {
        let client = try await makeClient()
        let store = SchedulesStore(client: client)
        await store.load()
        XCTAssertEqual(store.active.count, 2)
        XCTAssertEqual(store.held.count, 1)
        XCTAssertTrue(store.held[0].heldReason?.hasPrefix("Held: Claude Code is a subscription login") ?? false)
        await store.runNow(store.active[0])
        XCTAssertEqual(store.schedules.first { $0.id == 1 }?.lastResult, "Ran just now.")
        await store.setEnabled(store.held[0], true)
        XCTAssertEqual(store.held.count, 0)
        XCTAssertEqual(store.active.count, 3)
    }

    // MARK: Runs

    func testRunsLoadTheSelectedRunsFileDiff() async throws {
        let client = try await makeClient()
        let store = RunsStore(client: client)
        await store.load()
        store.selectedID = store.runs.first?.id
        await store.loadDiff()
        XCTAssertEqual(store.diffRunID, "turn:preview")
        XCTAssertNil(store.diffFailure)
        let diff = try XCTUnwrap(store.diffs.first)
        XCTAssertEqual(diff.path, "notes.md")
        XCTAssertTrue(diff.lines.contains("+Ferry at 9"))
        XCTAssertEqual(RunsStore.diffStat(diff), "+1 −1")
        XCTAssertEqual(RunsStore.diffStat(RunFileDiff(path: "a.png", status: "created", lines: [], added: 0, removed: 0, truncated: false, note: "Not text")), "Created")
    }

    // MARK: Activity

    func testActivityFiltersAndSentences() async throws {
        let client = try await makeClient()
        let store = ActivityStore(client: client)
        await store.load()
        XCTAssertEqual(store.entries.count, 3)
        store.filter = .refused
        XCTAssertEqual(store.entries.map(\.tool), ["shell"])
        store.filter = .changes
        XCTAssertEqual(store.entries.map(\.tool), ["write_file"], "refused actions changed nothing, reads aren't changes")
        XCTAssertEqual(ActivityStore.sentence(store.log.entries[0]), "Wrote ~/Work/drafts/northwind-reply.md")
        XCTAssertEqual(ActivityStore.decisionLabel(store.log.entries[0]), "Approved")
        XCTAssertEqual(ActivityStore.decisionLabel(store.log.entries[1]), "Allowed by mode")
        XCTAssertEqual(ActivityStore.decisionLabel(store.log.entries[2]), "Refused")
        XCTAssertEqual(store.log.entries.map(\.agentName), ["Heron", "Heron", "Mango"])
        XCTAssertTrue(store.log.intact)
    }

    func testActivityNetworkFilterListsConnections() async throws {
        let store = ActivityStore(client: try await makeClient())
        await store.load()
        store.filter = .network
        XCTAssertTrue(store.entries.isEmpty, "the network filter shows connections, not actions")
        XCTAssertFalse(store.isEmpty)
        XCTAssertEqual(store.egress.map(\.host), ["api.github.com", "paste.example.net"])
        XCTAssertEqual(ActivityStore.egressDetail(store.egress[1]), "paste.example.net · blocked")
        XCTAssertEqual(ActivityStore.egressSource(store.egress[0]), "From the app")
        XCTAssertEqual(ActivityStore.egressSource(store.egress[1]), "From a schedule or automation")
        XCTAssertTrue(ActivityStore.egressDetail(store.egress[0]).hasPrefix("api.github.com · "))
    }

    func testTheTimelineAdvancesWhenAToolOrApprovalIsRecorded() async throws {
        let model = AppModel(client: try await makeClient(), now: { self.now })
        XCTAssertEqual(model.activity.generation, 0)
        model.route(CoreEvent(kind: .text("hello")))
        model.route(CoreEvent(kind: .toolStart(id: "t", name: "write_file", summary: "Writing", risk: "write")))
        XCTAssertEqual(model.activity.generation, 0, "a start and streamed text are not a finished action")
        model.route(CoreEvent(kind: .toolEnd(id: "t", name: "write_file", ok: true, preview: "wrote plan.md")))
        model.route(CoreEvent(kind: .approvalResolved(id: "a", decision: "once")))
        model.route(CoreEvent(kind: .runEnd))
        XCTAssertEqual(model.activity.generation, 3)
        await model.activity.load()
        let row = model.activity.entries[2]
        XCTAssertEqual(row.agentName, "Mango")
        XCTAssertEqual(ActivityStore.decisionLabel(row), "Refused")
        XCTAssertEqual(row.result, "Refused")
    }

    // MARK: Agents

    func testAgentsListAddAndArchiveAndHeronStays() async throws {
        let client = try await makeClient()
        let store = AgentsStore(client: client)
        await store.load()
        XCTAssertEqual(store.agents.map(\.id), ["heron"])
        XCTAssertTrue(store.agents[0].isDefault)
        store.newName = "Mango"
        await store.add()
        XCTAssertEqual(store.agents.map(\.id), ["heron", "mango"])
        XCTAssertEqual(store.newName, "")
        XCTAssertNil(store.saveError)
        await store.archive(store.agents[0])
        XCTAssertEqual(store.saveError, "Heron is the default agent and stays.")
        XCTAssertEqual(store.agents.map(\.id), ["heron", "mango"])
        do { try await client.archiveAgent(id: "heron"); XCTFail("the core refuses to remove Heron") } catch {
            XCTAssertEqual(error as? CoreError, .failed("Heron is the default agent and stays."))
        }
        await store.archive(store.agents[1])
        XCTAssertEqual(store.agents.map(\.id), ["heron"])
        XCTAssertNil(store.saveError)
    }

    func testADuplicateOrReservedNameIsRefused() async throws {
        let client = try await makeClient()
        let store = AgentsStore(client: client)
        store.newName = "Heron"
        await store.add()
        XCTAssertEqual(store.saveError, "Give the agent a name that is not reserved.")
        store.newName = "Mango"
        await store.add()
        store.newName = "mango"
        await store.add()
        XCTAssertEqual(store.saveError, "An agent already uses that name.")
        XCTAssertEqual(store.agents.map(\.id), ["heron", "mango"])
    }

    func testTheCeilingCannotRiseAboveTheDesktopMode() async throws {
        let client = try await makeClient()
        try await client.setMode(.ask)
        let store = AgentsStore(client: client)
        store.newName = "Mango"
        await store.add()
        let mango = try XCTUnwrap(store.agents.first { $0.id == "mango" })
        store.beginEdit(mango, desktop: .ask)
        XCTAssertEqual(store.draftCeiling, .ask)
        store.draftInstructions = "Keep the garden notes."
        store.draftCeiling = .yolo
        await store.saveEdit(desktop: .ask)
        XCTAssertEqual(store.draftCeiling, .ask, "the editor clamps before it sends")
        let saved = try XCTUnwrap(store.agents.first { $0.id == "mango" })
        XCTAssertEqual(saved.instructions, "Keep the garden notes.")
        XCTAssertEqual(saved.modeCeiling, .ask, "yolo is above Ask first, so the save keeps Ask first")
        XCTAssertNil(store.editingID)
        store.beginEdit(store.agents[0], desktop: .ask)
        XCTAssertNil(store.editingID, "Heron is edited in Settings")
        try await client.setMode(.readonly)
        store.beginEdit(saved, desktop: .readonly)
        XCTAssertEqual(store.draftCeiling, .readonly)
        store.draftCeiling = .auto
        await store.saveEdit(desktop: .readonly)
        XCTAssertEqual(store.agents.first { $0.id == "mango" }?.modeCeiling, .readonly)
    }

    func test_anAgentsModelIsEditedSavedAndClearedFromTheForm() async throws {
        let client = try await makeClient()
        _ = try await client.addAgent(name: "Mango")
        let store = AgentsStore(client: client)
        await store.load()
        let mango = try XCTUnwrap(store.agents.first { $0.id == "mango" })
        XCTAssertNil(mango.model)
        store.beginEdit(mango, desktop: .ask)
        XCTAssertFalse(store.draftOwnModel, "a new agent runs on Heron's model")
        store.draftOwnModel = true
        store.draftModel = " claude-haiku "
        await store.saveEdit(desktop: .ask)
        XCTAssertNil(store.saveError)
        let saved = try XCTUnwrap(store.agents.first { $0.id == "mango" })
        XCTAssertEqual(saved.model, "claude-haiku")
        store.beginEdit(saved, desktop: .ask)
        XCTAssertTrue(store.draftOwnModel)
        XCTAssertEqual(store.draftModel, "claude-haiku")
        store.draftOwnModel = false
        await store.saveEdit(desktop: .ask)
        XCTAssertNil(store.agents.first { $0.id == "mango" }?.model, "Same as Heron clears the pin")
    }

    func test_aModelNameTheCoreRefusesKeepsTheEditorOpenAndSavesNothing() async throws {
        let client = try await makeClient()
        _ = try await client.addAgent(name: "Mango")
        let store = AgentsStore(client: client)
        await store.load()
        store.beginEdit(try XCTUnwrap(store.agents.first { $0.id == "mango" }), desktop: .ask)
        store.draftOwnModel = true
        store.draftModel = "has space"
        await store.saveEdit(desktop: .ask)
        XCTAssertNotNil(store.saveError)
        XCTAssertEqual(store.editingID, "mango")
        XCTAssertNil(store.agents.first { $0.id == "mango" }?.model)
    }

    func test_theAgentListNamesEachAgentsModel() {
        XCTAssertEqual(AgentsStore.modelLine(for: NamedAgent(id: "mango", name: "Mango", callNames: [], instructions: "", modeCeiling: .ask, model: "claude-haiku")), "Model: claude-haiku")
        XCTAssertEqual(AgentsStore.modelLine(for: NamedAgent(id: "lux", name: "Lux", callNames: [], instructions: "", modeCeiling: .ask)), "Model: same as Heron")
    }

    func testTheComposerChipSendsTheSelectedAgentAndDropsAnArchivedOne() async throws {
        let client = try await makeClient()
        _ = try await client.addAgent(name: "Mango")
        let chat = ChatStore(client: client)
        let agents = try await client.agents()
        let mango = try XCTUnwrap(agents.first { $0.id == "mango" })
        chat.select(mango)
        chat.composer = "Water the beds"
        await chat.send()
        XCTAssertEqual(client.lastSentAgent(), "mango")
        chat.keepSelection(among: agents.filter { !$0.id.isEmpty && $0.id != "mango" })
        XCTAssertEqual(chat.selectedAgentID, "heron")
        XCTAssertEqual(chat.selectedAgentName, "Heron")
    }

    // MARK: Settings

    // MARK: Settings: connecting sources

    private func connectionsStore() async throws -> (SettingsStore, PreviewCoreClient) {
        let client = try await makeClient()
        let store = SettingsStore(client: client)
        await store.load()
        return (store, client)
    }

    func testConnectingASourceReloadsTheRows() async throws {
        let (store, client) = try await connectionsStore()
        XCTAssertEqual(store.settings?.connections.first { $0.id == "documents" }?.connected, false)
        let ok = await store.connect(.documents(path: "/Users/sam/Notes"))
        XCTAssertTrue(ok)
        XCTAssertEqual(store.settings?.connections.first { $0.id == "documents" }?.connected, true)
        XCTAssertNil(store.sourceErrors["documents"])
        XCTAssertFalse(store.isBusy(source: "documents"), "the spinner is gone")
        XCTAssertEqual(client.sourceRequests, [.documents(path: "/Users/sam/Notes")])
    }

    func testConnectingICloudMailKeepsASignedInGoogleAccountAndSendsOnlyTheEmailRequest() async throws {
        let (store, client) = try await connectionsStore()
        let ok = await store.connect(.iCloudMail(address: "sam@icloud.com", password: "abcd-efgh-ijkl-mnop"))
        XCTAssertTrue(ok)
        XCTAssertEqual(client.sourceRequests, [.iCloudMail(address: "sam@icloud.com", password: "abcd-efgh-ijkl-mnop")])
        XCTAssertEqual(store.settings?.connections.first { $0.id == "email" }?.connected, true)
        XCTAssertTrue(client.oauthStartRequests.isEmpty && client.oauthDisconnects.isEmpty, "no account was touched")
    }

    func testICloudCopyNamesWhereToMakeTheAppPassword() {
        XCTAssertEqual(SourceCopy.iCloudURL, "https://account.apple.com")
        XCTAssertTrue(SourceCopy.iCloudWhy.contains("App-Specific Passwords"))
    }

    func testAFailedConnectShowsTheCoresSentenceOnThatRowAndChangesNothing() async throws {
        let (store, client) = try await connectionsStore()
        client.failNextSourceChange(with: .failed("Couldn't sign in to imap.gmail.com. Check the app password."))
        let ok = await store.connect(.email(host: "imap.gmail.com", username: "sam@example.com", password: "wrong", port: nil, tls: nil))
        XCTAssertFalse(ok)
        XCTAssertEqual(store.sourceErrors["email"], "Couldn't sign in to imap.gmail.com. Check the app password.")
        XCTAssertNil(store.sourceErrors["calendar"], "other rows are untouched")
        XCTAssertFalse(store.isBusy(source: "email"))
        store.clearSourceError("email")
        XCTAssertNil(store.sourceErrors["email"])
    }

    func testTheNextConnectClearsTheLastError() async throws {
        let (store, client) = try await connectionsStore()
        client.failNextSourceChange(with: .failed("Paste your calendar's private ICS link."))
        _ = await store.connect(.calendar(url: "x"))
        XCTAssertNotNil(store.sourceErrors["calendar"])
        let ok = await store.connect(.calendar(url: "https://example.com/p.ics"))
        XCTAssertTrue(ok)
        XCTAssertNil(store.sourceErrors["calendar"])
    }

    func testThisMacScanConnectsItsRow() async throws {
        let (store, _) = try await connectionsStore()
        let ok = await store.connect(.computer)
        XCTAssertTrue(ok)
        XCTAssertEqual(store.settings?.connections.first { $0.id == "computer" }?.connected, true)
    }

    func testDisconnectAsksFirstAndChangesNothingUntilConfirmed() async throws {
        let (store, client) = try await connectionsStore()
        store.askToDisconnect("email")
        XCTAssertEqual(store.pendingDisconnect?.id, "email")
        var rows = try await client.settings().connections
        XCTAssertEqual(rows.first { $0.id == "email" }?.connected, true, "asking disconnects nothing")
        store.cancelDisconnect()
        XCTAssertNil(store.pendingDisconnect)
        store.askToDisconnect("email")
        await store.confirmDisconnect()
        XCTAssertNil(store.pendingDisconnect)
        rows = try await client.settings().connections
        XCTAssertEqual(rows.first { $0.id == "email" }?.connected, false)
        XCTAssertEqual(store.settings?.connections.first { $0.id == "email" }?.connected, false, "the page reloaded")
    }

    func testAFailedDisconnectKeepsTheRowConnectedAndSaysWhy() async throws {
        let (store, client) = try await connectionsStore()
        client.failNextSourceChange(with: .failed("An OAuth account is still connected."))
        store.askToDisconnect("calendar")
        await store.confirmDisconnect()
        XCTAssertEqual(store.sourceErrors["calendar"], "An OAuth account is still connected.")
        XCTAssertEqual(store.settings?.connections.first { $0.id == "calendar" }?.connected, true)
    }

    func testMailScopeDistinguishesInboxSyncAndReviewedSearch() {
        XCTAssertTrue(SourceCopy.accountsIntro.contains("Google or Microsoft"))
        XCTAssertTrue(SourceCopy.accountsIntro.contains("read-only"))
        XCTAssertTrue(SourceCopy.localMailSentence.contains("300"))
        XCTAssertTrue(SourceCopy.localMailSentence.contains("14 days"))
        XCTAssertTrue(SourceCopy.localMailSentence.contains("sender or subject"))
        XCTAssertTrue(SourceCopy.localMailSentence.contains("each search"))
    }

    func testDisconnectCopySaysWhatHeronForgets() {
        let row = ConnectionInfo(id: "email", name: "Email", connected: true, detail: "sam@example.com")
        XCTAssertTrue(SourceCopy.forgetSentence(row).contains("app password"))
        XCTAssertTrue(SourceCopy.forgetSentence(row).contains("forget"))
        XCTAssertTrue(SourceCopy.forgetSentence(ConnectionInfo(id: "documents", name: "Documents", connected: true, detail: "")).contains("forget"))
        XCTAssertTrue(SourceCopy.scanSentence.contains("Git name and email"))
        XCTAssertTrue(SourceCopy.scanSentence.contains("doesn’t index file contents"))
        XCTAssertEqual(SourceCopy.connectTitle("computer"), "Save profile")
        XCTAssertEqual(SourceCopy.connectTitle("email"), "Connect…")
    }

    // MARK: Sign in with Google or Microsoft
    //
    // The several-accounts tests are in ScreenStoreOAuthTests.swift, as an extension of this class.

    /// Opened URLs, captured on the main actor.
    @MainActor final class Opened { var urls: [URL] = []; var canOpen = true }

    func signInStore(_ client: PreviewCoreClient, calendar: FakeCalendar = FakeCalendar()) async -> SettingsStore {
        let store = SettingsStore(client: client, localCalendar: calendar, sleep: { _ in await Task.yield() })
        await store.load()
        return store
    }

    // MARK: The Mac's Calendar (EventKit)

    func testMacCalendarAsksMacOSThenSendsTheEventsToTheCore() async throws {
        let client = try await makeClient()
        let calendar = FakeCalendar(status: .notDetermined, afterPrompt: .granted,
                                    events: [LocalCalendarEvent(uid: "e1", title: "Dentist", start: 1_795_100_000), LocalCalendarEvent(uid: "e2", title: "Standup", start: 1_795_200_000)])
        let store = await signInStore(client, calendar: calendar)
        let ok = await store.connectLocalCalendar()
        XCTAssertTrue(ok)
        XCTAssertEqual(calendar.prompts, 1, "the macOS prompt was shown once")
        XCTAssertEqual(client.sourceRequests.last, .localCalendar(events: calendar.eventList))
        XCTAssertEqual(store.settings?.connections.first { $0.id == "calendar_local" }?.connected, true)
        XCTAssertFalse(store.localCalendarDenied)
    }

    func testMacCalendarDeniedExplainsHowToTurnItOnInSystemSettings() async throws {
        let client = try await makeClient()
        let calendar = FakeCalendar(status: .denied, afterPrompt: .denied)
        let store = await signInStore(client, calendar: calendar)
        let ok = await store.connectLocalCalendar()
        XCTAssertFalse(ok)
        XCTAssertEqual(calendar.prompts, 0, "macOS won't ask twice, so Heron doesn't try")
        XCTAssertTrue(store.localCalendarDenied)
        let message = try XCTUnwrap(store.sourceErrors["calendar_local"])
        XCTAssertTrue(message.contains("System Settings"))
        XCTAssertTrue(message.contains("Calendars"))
        XCTAssertTrue(client.sourceRequests.isEmpty, "nothing was sent")
        XCTAssertTrue(SourceCopy.privacyCalendarsURL.hasSuffix("Privacy_Calendars"))
        XCTAssertFalse(store.isBusy(source: "calendar_local"))
    }

    func testRefusingTheMacOSPromptIsTheSameAsDenied() async throws {
        let client = try await makeClient()
        let calendar = FakeCalendar(status: .notDetermined, afterPrompt: .denied)
        let store = await signInStore(client, calendar: calendar)
        let ok = await store.connectLocalCalendar()
        XCTAssertFalse(ok)
        XCTAssertEqual(calendar.prompts, 1)
        XCTAssertTrue(store.localCalendarDenied)
    }

    func testAConnectedMacCalendarIsReadAgainQuietlyAndNeverPromptsOnItsOwn() async throws {
        let client = try await makeClient()
        let calendar = FakeCalendar(status: .granted, afterPrompt: .granted, events: [LocalCalendarEvent(uid: "e1", title: "Dentist", start: 1_795_100_000)])
        let store = await signInStore(client, calendar: calendar)
        await store.refreshLocalCalendarIfConnected()
        XCTAssertTrue(client.sourceRequests.isEmpty, "not connected, so nothing is read")
        _ = await store.connectLocalCalendar()
        calendar.eventList.append(LocalCalendarEvent(uid: "e2", title: "Standup", start: 1_795_200_000))
        await store.refreshLocalCalendarIfConnected()
        XCTAssertEqual(client.sourceRequests.last, .localCalendar(events: calendar.eventList), "the new event went along")
        // Access was taken away in System Settings: the refresh does nothing and doesn't prompt.
        calendar.status = .denied
        let sent = client.sourceRequests.count
        await store.refreshLocalCalendarIfConnected()
        XCTAssertEqual(client.sourceRequests.count, sent)
        XCTAssertEqual(calendar.prompts, 0)
    }

    // MARK: The Mac's Mail (Apple Events)

    private func mailStore(_ client: PreviewCoreClient, mail: FakeMail) async -> SettingsStore {
        let store = SettingsStore(client: client, localCalendar: FakeCalendar(), localMail: mail, sleep: { _ in await Task.yield() })
        await store.load()
        return store
    }

    private func sampleMail(_ id: String, account: String = "iCloud", date: Int = Int(Date().timeIntervalSince1970)) -> LocalMailMessage {
        LocalMailMessage(id: id, from: "Dana <dana@example.com>", subject: "Invoice", date: date, account: account, body: "Please pay.")
    }

    func testMacMailSendsTheMessagesToTheCoreAndMarksTheRowConnected() async throws {
        let client = try await makeClient()
        let mail = FakeMail(result: .success([sampleMail("<a@x>"), sampleMail("<b@x>", account: "Outlook")]))
        let store = await mailStore(client, mail: mail)
        let ok = await store.connectLocalMail()
        XCTAssertTrue(ok)
        XCTAssertEqual(client.sourceRequests.last, .localMail(messages: try mail.result.get()))
        let row = try XCTUnwrap(store.settings?.connections.first { $0.id == "mail_local" })
        XCTAssertEqual([row.connected, row.detail == "2 messages indexed"], [true, true])
        XCTAssertNil(store.localMailProblem)
        XCTAssertFalse(store.isBusy(source: "mail_local"))
    }

    func testMacMailPermissionDeniedShowsHowToTurnItOnAndOffersTheAutomationPane() async throws {
        let client = try await makeClient()
        let store = await mailStore(client, mail: FakeMail(result: .failure(.notAuthorized)))
        let ok = await store.connectLocalMail()
        XCTAssertFalse(ok)
        XCTAssertEqual(store.localMailProblem, .automationDenied)
        let message = try XCTUnwrap(store.sourceErrors["mail_local"])
        XCTAssertTrue(message.contains("System Settings") && message.contains("Automation") && message.contains("Mail"), message)
        XCTAssertTrue(client.sourceRequests.isEmpty, "nothing was sent")
        XCTAssertTrue(SourceCopy.privacyAutomationURL.hasSuffix("Privacy_Automation"))
        XCTAssertFalse(store.isBusy(source: "mail_local"))
        // Asking again after turning it on works, and clears the problem.
        let fixed = FakeMail(result: .success([sampleMail("<a@x>")]))
        let again = await mailStore(client, mail: fixed)
        let retried = await again.connectLocalMail()
        XCTAssertTrue(retried)
        XCTAssertNil(again.localMailProblem)
    }

    func testMacMailWithNoAccountsSaysHowToAddOneAndOffersInternetAccounts() async throws {
        let client = try await makeClient()
        let store = await mailStore(client, mail: FakeMail(result: .failure(.noAccounts)))
        let ok = await store.connectLocalMail()
        XCTAssertFalse(ok)
        XCTAssertEqual(store.localMailProblem, .noAccounts)
        XCTAssertTrue(try XCTUnwrap(store.sourceErrors["mail_local"]).contains("Internet Accounts"))
        XCTAssertTrue(client.sourceRequests.isEmpty)
        XCTAssertTrue(SourceCopy.internetAccountsURL.contains("Internet-Accounts"))
    }

    // The silent-failure paths: every one ends with the row connected or a visible sentence.

    func testAnEmptyMailIsConnectedWithAVisibleNoteNotASilentZero() async throws {
        let client = try await makeClient()
        let store = await mailStore(client, mail: FakeMail(result: .success([])))
        let ok = await store.connectLocalMail()
        XCTAssertTrue(ok, "it did connect")
        XCTAssertEqual(store.settings?.connections.first { $0.id == "mail_local" }?.connected, true)
        XCTAssertEqual(store.sourceErrors["mail_local"], SourceCopy.mailWasEmpty)
        await store.reloadConnections()
        XCTAssertEqual(store.sourceErrors["mail_local"], SourceCopy.mailWasEmpty)
        XCTAssertTrue(SourceCopy.mailWasEmpty.contains("no inbox messages from the last 14 days") && SourceCopy.mailWasEmpty.contains("finished downloading"))
    }

    func testAConnectThatWorkedButCouldNotRefreshTheRowsSaysSo() async throws {
        let client = try await makeClient()
        let store = await mailStore(client, mail: FakeMail(result: .success([sampleMail("<a@x>")])))
        client.failNextSettingsRead(with: .failed("offline"))
        let ok = await store.connectLocalMail()
        XCTAssertTrue(ok)
        XCTAssertEqual(store.sourceErrors["mail_local"], SourceCopy.connectedButCouldNotRefresh, "the list still says Not connected, so the row explains")
        XCTAssertEqual(client.sourceRequests.count, 1)
        await store.reloadConnections()
        XCTAssertEqual(store.settings?.connections.first { $0.id == "mail_local" }?.connected, true)
        XCTAssertNil(store.sourceErrors["mail_local"])
        XCTAssertEqual(client.sourceRequests.count, 1)
    }

    func testACancelledMailReadSaysSoAndIsNotBusyAfterwards() async throws {
        let client = try await makeClient()
        let mail = FakeMail(result: .success([]))
        mail.cancelled = true
        let store = await mailStore(client, mail: mail)
        let ok = await store.connectLocalMail()
        XCTAssertFalse(ok)
        XCTAssertEqual(store.sourceErrors["mail_local"], SourceCopy.cancelledBeforeFinishing)
        XCTAssertFalse(store.isBusy(source: "mail_local"))
        XCTAssertTrue(client.sourceRequests.isEmpty)
    }

    func testAnyMailFailureTextOnTheRowIsCapped() async throws {
        let client = try await makeClient()
        let store = await mailStore(client, mail: FakeMail(result: .failure(.failed(String(repeating: "x", count: 10_000)))))
        _ = await store.connectLocalMail()
        XCTAssertEqual(store.sourceErrors["mail_local"]?.count, SourceCopy.maxErrorCharacters)
    }

    func testMacMailThatCannotBeOpenedOrFailsIsExplainedWithoutASettingsButton() async throws {
        let client = try await makeClient()
        let notRunning = await mailStore(client, mail: FakeMail(result: .failure(.notRunning)))
        _ = await notRunning.connectLocalMail()
        XCTAssertEqual(notRunning.sourceErrors["mail_local"], SourceCopy.mailWouldNotOpen)
        XCTAssertNil(notRunning.localMailProblem)
        let broken = await mailStore(client, mail: FakeMail(result: .failure(.failed("Mail answered with error 7."))))
        _ = await broken.connectLocalMail()
        XCTAssertEqual(broken.sourceErrors["mail_local"], "Mail answered with error 7.", "a short message passes through unchanged")
    }

    func testMacMailTakesItsTimeOffTheMainThreadAndShowsBusyUntilMailAnswers() async throws {
        let client = try await makeClient()
        // Apple Events opens Mail first, so the answer can be slow: the store stays responsive and busy meanwhile.
        let mail = FakeMail(result: .success([sampleMail("<a@x>")]), delay: .milliseconds(150))
        let store = await mailStore(client, mail: mail)
        let reading = Task { await store.connectLocalMail() }
        for _ in 0..<500 where !store.isBusy(source: "mail_local") { await Task.yield() }
        XCTAssertTrue(store.isBusy(source: "mail_local"), "the row shows the wait")
        let second = await store.connectLocalMail()
        XCTAssertFalse(second, "a second click while Mail is answering does nothing")
        let ok = await reading.value
        XCTAssertTrue(ok)
        XCTAssertEqual(mail.calls, 1)
        XCTAssertFalse(store.isBusy(source: "mail_local"))
    }

    func testAConnectedMacMailIsReadAgainQuietlyOnlyWhileMailIsOpen() async throws {
        let client = try await makeClient()
        let mail = FakeMail(result: .success([sampleMail("<a@x>")]))
        let store = await mailStore(client, mail: mail)
        await store.refreshLocalMailIfConnected()
        XCTAssertTrue(client.sourceRequests.isEmpty, "not connected, so nothing is read")
        _ = await store.connectLocalMail()
        mail.result = .success([sampleMail("<a@x>"), sampleMail("<c@x>")])
        mail.running = false
        let reads = mail.calls
        await store.refreshLocalMailIfConnected()
        XCTAssertEqual(mail.calls, reads, "a closed Mail is left closed: Apple Events would open it")
        mail.running = true
        await store.refreshLocalMailIfConnected()
        XCTAssertEqual(client.sourceRequests.last, .localMail(messages: try mail.result.get()), "the new message went along")
        // Permission taken away: the refresh does nothing visible.
        mail.result = .failure(.notAuthorized)
        let sent = client.sourceRequests.count
        await store.refreshLocalMailIfConnected()
        XCTAssertEqual(client.sourceRequests.count, sent)
        XCTAssertNil(store.sourceErrors["mail_local"])
    }

    func testDisconnectingMacMailAsksFirstThenForgetsItsMessages() async throws {
        let client = try await makeClient()
        let store = await mailStore(client, mail: FakeMail(result: .success([sampleMail("<a@x>")])))
        _ = await store.connectLocalMail()
        store.askToDisconnect("mail_local")
        XCTAssertEqual(store.pendingDisconnect?.id, "mail_local")
        XCTAssertTrue(SourceCopy.forgetSentence(try XCTUnwrap(store.pendingDisconnect)).contains("forget the messages"))
        XCTAssertEqual(store.settings?.connections.first { $0.id == "mail_local" }?.connected, true, "nothing changes before the confirm")
        await store.confirmDisconnect()
        XCTAssertEqual(store.settings?.connections.first { $0.id == "mail_local" }?.connected, false)
    }

    // MARK: Run setup again

    func testRunSetupAgainShowsSetupWithoutUnsettingOnboardedAndKeepsAcceptedRisks() async throws {
        let client = try await makeClient()   // risk notice already accepted, onboarded by the preview sample
        try await client.setOnboarded()
        let model = AppModel(client: client, preferences: DisplayPreferences(defaults: TestDefaults.make()),
                             userFirstName: "Sam", now: { self.now })
        await model.bootstrap()
        model.stopEvents()
        XCTAssertFalse(model.needsFirstRun)
        XCTAssertFalse(model.showsSetup)
        await model.runSetupAgain()
        XCTAssertTrue(model.showsSetup)
        XCTAssertEqual(model.firstRun.step, .hello)
        model.firstRun.continueFromHello()
        XCTAssertEqual(model.firstRun.step, .risks)
        XCTAssertTrue(model.firstRun.accepted, "the risks show as already accepted")
        XCTAssertTrue(model.firstRun.canAccept)
        let stillOnboarded = try await client.state().onboarded
        XCTAssertTrue(stillOnboarded, "the core's onboarded flag is left alone")
        await model.firstRun.accept()
        XCTAssertEqual(model.firstRun.step, .model)
        await model.firstRun.continueFromModel()
        XCTAssertEqual(model.firstRun.step, .job)
        await model.firstRun.continueToNext()
        await model.finishFirstRun()
        XCTAssertFalse(model.showsSetup)
        XCTAssertFalse(model.isRerunningSetup)
        XCTAssertEqual(model.selection, .today)
    }

    func testSetupStartsWhenTheCoreAnswersLate() async throws {
        let client = PreviewCoreClient()
        client.failStateReads(with: .coreStopped(details: "stopped while starting"))
        let model = AppModel(client: client, preferences: DisplayPreferences(defaults: TestDefaults.make()),
                             userFirstName: "Sam", now: { self.now })
        await model.bootstrap()
        model.stopEvents()
        XCTAssertFalse(model.showsSetup, "nobody knows yet")
        client.failStateReads(with: nil)
        await model.coreAnswers()
        XCTAssertTrue(model.showsSetup)
        XCTAssertNotNil(model.state)
    }

    func testClosingSetupAgainLeavesEverythingAsItWas() async throws {
        let client = try await makeClient()
        try await client.setOnboarded()
        let model = AppModel(client: client, preferences: DisplayPreferences(defaults: TestDefaults.make()),
                             userFirstName: "Sam", now: { self.now })
        await model.bootstrap()
        model.stopEvents()
        await model.runSetupAgain()
        model.firstRun.step = .job
        model.cancelSetupAgain()
        XCTAssertFalse(model.showsSetup)
        XCTAssertEqual(model.firstRun.step, .hello)
        XCTAssertFalse(model.needsFirstRun)
    }

    // MARK: Sidebar footer model name

    func testSidebarFooterNamesTheProviderNotTheConfiguredModel() async throws {
        let client = try await makeClient()
        client.setModel("anthropic/claude-sonnet-5.5", label: "Claude Code")   // [llm] provider = "claude-cli", llm.model still set
        let model = AppModel(client: client, preferences: DisplayPreferences(defaults: TestDefaults.make()),
                             userFirstName: "Sam", now: { self.now })
        await model.refreshState()
        XCTAssertEqual(model.state?.model, "anthropic/claude-sonnet-5.5")
        XCTAssertEqual(model.footerModelName, "Claude Code", "llm.model is not what a CLI provider runs")
        client.setModel("gpt-4o", label: nil, servesLabel: false)   // a core from before model_label
        await model.refreshState()
        XCTAssertEqual(model.footerModelName, "gpt-4o")
        let bare = AppModel(client: client, preferences: DisplayPreferences(defaults: TestDefaults.make()), now: { self.now })
        XCTAssertEqual(bare.footerModelName, "Starting…", "before the first state")
        XCTAssertEqual(bare.footerLine, "", "no safety setting is stated before it is read")
        XCTAssertFalse(bare.isModelConnected)
        client.setModel("", label: nil, servesLabel: false)
        await model.refreshState()
        XCTAssertEqual(model.footerModelName, "No model connected")
        XCTAssertFalse(model.isModelConnected)
        XCTAssertEqual(model.footerLine, "Sandbox on · Ask first", "what was read is still said")
    }

    // MARK: Settings: the Never list (heron-v1.md item 35h)

    func testNeverListLoadsWithSettings() async throws {
        let store = SettingsStore(client: try await makeClient())
        await store.load()
        XCTAssertEqual(store.nevers.map(\.rule), ["web_fetch:*", "shell:*sudo*", "send_email:*@competitor.example"])
        XCTAssertNil(store.neverError)
    }

    func testRemoveAsksFirstAndChangesNothingUntilConfirmed() async throws {
        let client = try await makeClient()
        let store = SettingsStore(client: client)
        await store.load()
        store.askToRemoveNever(store.nevers[1])
        XCTAssertEqual(store.pendingNeverRemoval?.rule, "shell:*sudo*")
        let held = try await client.nevers()
        XCTAssertEqual(held.count, 3, "asking removes nothing")
        store.cancelNeverRemoval()
        XCTAssertNil(store.pendingNeverRemoval)
        await store.confirmNeverRemoval()
        let stillHeld = try await client.nevers()
        XCTAssertEqual(stillHeld.count, 3, "confirming with nothing pending removes nothing")
    }

    func testConfirmedRemovalDeletesThenRefreshesFromTheCore() async throws {
        let client = try await makeClient()
        let store = SettingsStore(client: client)
        await store.load()
        // Another core process already removed a rule; the refresh must show that too, not only this removal.
        try await client.removeNever(rule: "web_fetch:*")
        store.askToRemoveNever(store.nevers[1])
        await store.confirmNeverRemoval()
        XCTAssertEqual(store.nevers.map(\.rule), ["send_email:*@competitor.example"])
        XCTAssertNil(store.pendingNeverRemoval)
        XCTAssertNil(store.neverError)
        XCTAssertFalse(store.isRemovingNever)
    }

    func testFailedRemovalShowsTheErrorInlineAndKeepsTheRule() async throws {
        let client = try await makeClient()
        let store = SettingsStore(client: client)
        await store.load()
        client.failNextNeverRemoval(with: .failed("Heron couldn't update config.toml, so the rule is still in force."))
        store.askToRemoveNever(store.nevers[0])
        await store.confirmNeverRemoval()
        XCTAssertEqual(store.neverError, "Heron couldn't update config.toml, so the rule is still in force.")
        XCTAssertEqual(store.nevers.count, 3)
        XCTAssertFalse(store.isRemovingNever)
        // The next removal clears the error.
        store.askToRemoveNever(store.nevers[0])
        await store.confirmNeverRemoval()
        XCTAssertNil(store.neverError)
        XCTAssertEqual(store.nevers.count, 2)
    }

    func testRemovingARuleAlreadyGoneSaysSoAndRefreshes() async throws {
        let client = try await makeClient()
        let store = SettingsStore(client: client)
        await store.load()
        let stale = store.nevers[0]
        try await client.removeNever(rule: stale.rule)
        store.askToRemoveNever(stale)
        await store.confirmNeverRemoval()
        XCTAssertEqual(store.neverError, "That item no longer exists.")
        XCTAssertFalse(store.nevers.contains(stale), "the list was refreshed")
    }

    func testNeverCopyNamesWhatHeronWillBeAllowedToDo() {
        func sentence(_ rule: String, _ tool: String) -> String { NeverCopy.allowedSentence(NeverRule(rule: rule, tool: tool, inFile: true)) }
        XCTAssertEqual(sentence("web_fetch:*", "web_fetch"), "Heron will be allowed to fetch web pages again.")
        XCTAssertEqual(sentence("shell:*sudo*", "shell"), "Heron will be allowed to run commands where it matches “*sudo*”.")
        XCTAssertEqual(sentence("*", "*"), "Heron will be allowed to use any tool again.")
        XCTAssertEqual(sentence("*sudo*", "*"), "Heron will be allowed to do what the rule “*sudo*” refused.")
        XCTAssertEqual(sentence("frobnicate:*", "frobnicate"), "Heron will be allowed to use frobnicate again.")
    }

    func testARuleOutsideConfigTomlSaysItIsKeptByHeronOnly() {
        XCTAssertEqual(NeverCopy.whereItLives(NeverRule(rule: "a:*", tool: "a", inFile: true)), "In config.toml")
        XCTAssertTrue(NeverCopy.whereItLives(NeverRule(rule: "a:*", tool: "a", inFile: false)).hasPrefix("Kept by Heron only"))
    }

    func testSettingsShowsSandboxGrantsProvidersAndNotices() async throws {
        let client = try await makeClient()
        let store = SettingsStore(client: client)
        await store.load()
        XCTAssertTrue(store.sandboxOn)
        XCTAssertEqual(store.grants.count, 2)
        XCTAssertEqual(store.ruleNotices.first?.rule, "read_file:*")
        XCTAssertEqual(store.providers.map(\.rowState), [.signedIn, .signedOut, .untested, .notInstalled])
        XCTAssertEqual(store.usage?.monthTokens, 412_000)
        await store.revoke(store.grants[0])
        XCTAssertEqual(store.grants.map(\.rule), ["shell:git *"])
        await store.setMode(.auto)
        XCTAssertEqual(store.mode, .auto)
        await store.setUnattended(true)
        XCTAssertEqual(store.settings?.allowSubscriptionUnattended, true)
        let untested = try XCTUnwrap(store.providers.first { $0.rowState == .untested })
        await store.acceptVersion(untested)
        XCTAssertEqual(store.providers.first { $0.id == untested.id }?.rowState, .signedIn)
        client.setSandbox("none")
        await store.load()
        XCTAssertFalse(store.sandboxOn)
    }

    func testTheCLIModelIsSavedTrimmedAndKeptAfterReload() async throws {
        let client = try await makeClient()
        let store = SettingsStore(client: client)
        await store.load()
        XCTAssertEqual(store.activeCLIProvider?.id, "claude-cli", "the field belongs to the provider in use")
        XCTAssertEqual(store.settings?.cliModel, "")
        await store.setCLIModel("  opencode/deepseek-v4.1-flash-free \n")
        XCTAssertEqual(store.settings?.cliModel, "opencode/deepseek-v4.1-flash-free")
        await store.load()
        XCTAssertEqual(store.settings?.cliModel, "opencode/deepseek-v4.1-flash-free", "saved in the core, not only on screen")
        await store.setCLIModel("")
        await store.load()
        XCTAssertEqual(store.settings?.cliModel, "", "blank hands the choice back to the CLI")
    }

    func testProviderRowTextFollowsTheVisualDoc() async throws {
        let client = try await makeClient()
        let list = try await client.providers()
        XCTAssertEqual(list[0].detailText, "Version 2.1.4 · tested")
        XCTAssertEqual(list[1].detailText, "Codex is signed out. You sign in on ChatGPT's own page. Heron never sees your password.")
        XCTAssertEqual(list[2].detailText, "Version 0.9.2 hasn't been tested with Heron (tested: 0.6 to 0.8).")
        XCTAssertEqual(list[3].detailText, "Not installed on this Mac.")
        XCTAssertEqual(list.map(\.isSelectable), [true, false, true, false])
    }

    // MARK: Persona

    func testPersonaValidatesAndSaves() async throws {
        let client = try await makeClient()
        let store = PersonaStore(client: client)
        await store.load()
        XCTAssertEqual(store.name, "Heron")
        XCTAssertFalse(store.isDirty)
        XCTAssertFalse(store.canSave)
        store.draftName = "Wren"
        XCTAssertTrue(store.canSave)
        store.draftName = "   "
        XCTAssertFalse(store.canSave, "a blank name can't be saved")
        store.draftName = String(repeating: "x", count: 41)
        XCTAssertFalse(store.canSave, "names are at most 40 characters")
        store.draftName = "Wren"
        store.draftText = String(repeating: "a", count: store.maxCharacters + 1)
        XCTAssertFalse(store.canSave)
        XCTAssertEqual(store.charactersLeft, -1)
        store.draftText = "Dry and quick."
        let saved = await store.save()
        XCTAssertTrue(saved)
        XCTAssertEqual(store.persona?.name, "Wren")
        XCTAssertFalse(store.isDirty)
    }

    // MARK: First run

    func testFirstRunShowsSandboxStatusAndAcceptsTheNotice() async throws {
        let client = try await makeClient(accepted: false)
        let store = FirstRunStore(client: client)
        await store.load()
        XCTAssertEqual(store.notice?.version, 3)
        XCTAssertTrue(store.notice?.text.contains("C35-8") ?? false)
        XCTAssertTrue(store.notice?.text.contains("R-1") ?? false)
        XCTAssertTrue(store.sandboxOn)
        XCTAssertFalse(store.canAccept, "the box is off by default")
        await store.accept()
        XCTAssertEqual(store.step, .hello, "nothing happens until the box is ticked")
        store.accepted = true
        XCTAssertTrue(store.canAccept)
        await store.accept()
        XCTAssertEqual(store.step, .model)
        XCTAssertEqual(store.providers.count, 4)
        XCTAssertEqual(store.recommendedID, "claude-cli")
        XCTAssertEqual(store.selectedProviderID, "claude-cli")
        let state = try await client.state()
        XCTAssertTrue(state.riskNoticeAccepted)
    }

    func test_experimentalProviderIsNeverRecommendedOrCalledTested() {
        func p(_ id: String, experimental: Bool, active: Bool = false) -> ProviderStatus {
            ProviderStatus(id: id, displayName: id, installed: true, version: "2.1.4", testedRange: ">=2.1.4 <3.0.0",
                           inRange: true, loggedIn: true, experimental: experimental, versionAccepted: false,
                           loginCommand: "\(id) login", authKind: "cli", isActive: active)
        }
        let opencode = p("opencode-cli", experimental: true, active: true)
        let claude = p("claude-cli", experimental: false)
        XCTAssertEqual(FirstRunStore.recommendedID(in: [opencode, claude]), "claude-cli")
        XCTAssertNil(FirstRunStore.recommendedID(in: [opencode]), "an experimental provider alone gets no tag")
        XCTAssertEqual(opencode.detailText, "Version 2.1.4 · experimental, not tested yet")
        XCTAssertFalse(opencode.detailText.contains("tested range"))
        XCTAssertEqual(claude.detailText, "Version 2.1.4 · tested")
    }

    func testFirstRunSandboxOffShowsTheOffCard() async throws {
        let client = try await makeClient(accepted: false)
        client.setSandbox("none")
        let store = FirstRunStore(client: client)
        await store.load()
        XCTAssertFalse(store.sandboxOn, "the notice can still be accepted")
        store.accepted = true
        await store.accept()
        XCTAssertEqual(store.step, .model)
    }

    func testARiskNoticeThatDidNotLoadSaysSoAndLoadsOnTheNextTry() async throws {
        let client = try await makeClient(accepted: false)
        let store = FirstRunStore(client: client)
        XCTAssertEqual(store.noticeState, .loading)
        client.failStateReads(with: .failed("The connection was lost."))
        await store.load()
        XCTAssertEqual(store.noticeState, .failed("The connection was lost."))
        client.failStateReads(with: nil)
        await store.load()
        XCTAssertEqual(store.noticeState, .ready(try XCTUnwrap(store.notice)))
    }

    func testFirstRunHandlesAChangedRiskRegister() async throws {
        let client = try await makeClient(accepted: false)
        let store = FirstRunStore(client: client)
        await store.load()
        store.accepted = true
        store.continueFromHello()
        client.simulateRiskNoticeChange()   // the register changed while the screen was open
        await store.accept()
        XCTAssertEqual(store.step, .risks)
        XCTAssertFalse(store.accepted, "the box is unticked")
        XCTAssertTrue(store.noticeUpdated)
        XCTAssertEqual(store.notice?.version, 4, "the new text is loaded")
        store.accepted = true
        await store.accept()
        XCTAssertEqual(store.step, .model)
        XCTAssertFalse(store.noticeUpdated)
    }

    func testAnUpdatedNoticeIsAcceptedOnlyAfterItWasShown() async throws {
        let client = try await makeClient(accepted: false)
        let model = AppModel(client: client, now: { self.now })
        await model.firstRun.load()
        model.firstRun.accepted = true
        client.simulateRiskNoticeChange()
        await model.acceptUpdatedRiskNotice()
        let refused = try await client.state().riskNoticeAccepted
        XCTAssertFalse(refused, "version 4 was not on screen")
        XCTAssertFalse(model.firstRun.accepted)
        XCTAssertTrue(model.firstRun.noticeUpdated)
        XCTAssertEqual(model.firstRun.notice?.version, 4)

        model.firstRun.accepted = true
        client.simulateRiskNoticeChange()
        await model.firstRun.load()
        XCTAssertFalse(model.firstRun.accepted, "the tick was for version 4")
        XCTAssertEqual(model.firstRun.notice?.version, 5)
        model.firstRun.accepted = true
        await model.acceptUpdatedRiskNotice()
        let accepted = try await client.state().riskNoticeAccepted
        XCTAssertTrue(accepted)
    }

    func testFirstRunModelStepAndFinish() async throws {
        let client = try await makeClient(accepted: false)
        let store = FirstRunStore(client: client)
        await store.load()
        store.accepted = true
        await store.accept()
        store.selectedProviderID = "claude-cli"
        await store.continueFromModel()
        XCTAssertEqual(store.step, .job, "a job comes right after the AI")
        await store.continueToNext()
        XCTAssertEqual(store.step, .next)
        await store.finish()
        XCTAssertTrue(store.isFinished)
        let state = try await client.state()
        XCTAssertTrue(state.onboarded)
    }

    func testAnAPIKeyIsEnteredInTheGuideInPlaceOfTheList() async throws {
        let store = FirstRunStore(client: try await makeClient())
        store.step = .model
        store.useAPIKeyInstead()
        XCTAssertEqual(store.step, .model)
        XCTAssertTrue(store.wantsAPIKey)
        store.useAnAppInstead()
        XCTAssertFalse(store.wantsAPIKey)
        store.useAPIKeyInstead()
        store.continueWithKey()
        XCTAssertEqual(store.step, .job)
    }

    func testAnAIThatCannotBeChosenKeepsTheStepAndSaysWhy() async throws {
        let store = FirstRunStore(client: try await makeClient())
        store.step = .model
        store.selectedProviderID = "gone"
        await store.continueFromModel()
        XCTAssertEqual(store.step, .model)
        XCTAssertNotNil(store.error)
    }

    func testFirstRunCanFinishWithoutConnectingAnySource() async throws {
        let client = try await makeClient(accepted: false)
        let model = AppModel(client: client, preferences: DisplayPreferences(defaults: TestDefaults.make()),
                             userFirstName: "Sam", now: { self.now })
        await model.bootstrap()
        model.stopEvents()
        model.firstRun.accepted = true
        await model.firstRun.accept()
        await model.firstRun.continueFromModel()
        await model.firstRun.continueToNext()   // "Skip for now"
        await model.finishFirstRun()
        XCTAssertFalse(model.needsFirstRun)
        XCTAssertTrue(client.sourceRequests.isEmpty, "skipping connects nothing")
    }

    // MARK: App model

    func testAppModelRoutesFirstRunThenMainAndEvents() async throws {
        let client = try await makeClient(accepted: false)
        let defaults = TestDefaults.make()
        let model = AppModel(client: client, preferences: DisplayPreferences(defaults: defaults), userFirstName: "Sam", now: { self.now })
        await model.bootstrap()
        XCTAssertTrue(model.needsFirstRun)
        model.stopEvents()
        model.firstRun.accepted = true
        await model.firstRun.accept()
        await model.firstRun.continueFromModel()
        await model.finishFirstRun()
        XCTAssertFalse(model.needsFirstRun)
        XCTAssertEqual(model.selection, .today)
        XCTAssertEqual(model.footerLine, "Sandbox on · Ask first")
        XCTAssertEqual(model.today.summary?.events.count, 3)

        // An approval for another conversation goes to the Inbox feed, not to a sheet.
        let request = ApprovalRequest(id: "z1", tool: "write_file", summary: "Create a file", risk: "write", detail: "d", alwaysRule: nil,
                                      canAlways: true, canSession: true, tainted: false, outsideSource: nil, reason: nil, sessionID: "other")
        model.route(CoreEvent(sessionID: "other", runID: "r", kind: .approval(request)))
        XCTAssertNil(model.chat.liveApproval)
        XCTAssertEqual(model.approvals.live.map(\.id), ["z1"])
        XCTAssertEqual(model.waitingCount, 2, "the live item and the parked one")
        XCTAssertEqual(model.avatar.state, .awaitingApproval)
        model.route(CoreEvent(sessionID: "other", runID: "r", kind: .approvalResolved(id: "z1", decision: "once")))
        XCTAssertTrue(model.approvals.live.isEmpty)
    }

    func testTheStatusLineNamesTheOpenConversationOnlyWhenItWorks() async throws {
        let client = try await makeClient()
        let model = AppModel(client: client, preferences: DisplayPreferences(defaults: TestDefaults.make()),
                             userFirstName: "Sam", now: { self.now })
        let sessions = try await client.sessions()
        let open = try XCTUnwrap(sessions.first)
        await model.chat.open(id: open.id)
        model.route(CoreEvent(sessionID: "a-job", runID: "j", kind: .session(id: "a-job", runID: "j")))
        XCTAssertEqual(model.statusLine, "Working…")
        model.route(CoreEvent(sessionID: open.id, runID: "r", kind: .session(id: open.id, runID: "r")))
        XCTAssertEqual(model.statusLine, "Working on “\(model.chat.title)”")
    }

    func testPrepMyDayStartsAConversationWithTheApprovedPrompt() async throws {
        let client = try await makeClient()
        let model = AppModel(client: client, preferences: DisplayPreferences(defaults: TestDefaults.make()),
                             userFirstName: "Sam", now: { self.now })
        await model.prepMyDay()
        XCTAssertEqual(model.selection, .chat)
        XCTAssertEqual(model.chat.messages.first?.text, TodayStore.prepPrompt)
        XCTAssertEqual(model.chat.sessions.first?.title, "Prep · Wed 18 Nov")
        await model.chat.stop()
    }

    func testAnotherHeronBannerFollowsTheEndpointLine() async throws {
        let owner = AppModel(client: try await makeClient(backgroundOwner: true))
        let other = AppModel(client: try await makeClient(backgroundOwner: false))
        // No banner until the endpoint is known: before bootstrap neither model shows it.
        XCTAssertFalse(owner.showsAnotherHeronBanner)
        XCTAssertFalse(other.showsAnotherHeronBanner, "the endpoint line isn't known before bootstrap")
        await owner.bootstrap()
        await other.bootstrap()
        owner.stopEvents()
        other.stopEvents()
        XCTAssertFalse(owner.showsAnotherHeronBanner, "this app owns the background core")
        XCTAssertTrue(other.showsAnotherHeronBanner)
        other.dismissedAnotherHeronBanner = true
        XCTAssertFalse(other.showsAnotherHeronBanner)
    }

    func testPauseAndModeGoThroughTheClient() async throws {
        let client = try await makeClient()
        let model = AppModel(client: client)
        await model.setPaused(true)
        XCTAssertTrue(model.paused)
        await model.setPaused(false)
        XCTAssertFalse(model.paused)
        await model.setMode(.readonly)
        XCTAssertEqual(model.state?.mode, .readonly)
        XCTAssertEqual(model.footerLine, "Sandbox on · Read only")
    }

    func testReviewingAParkedItemOpensTheInboxOnIt() async throws {
        let model = AppModel(client: try await makeClient())
        model.review(parked: 1)
        XCTAssertEqual(model.selection, .inbox)
        XCTAssertEqual(model.inbox.selection, .parked(1))
        XCTAssertEqual(Destination.allCases.compactMap(\.shortcutDigit), [1, 2, 3, 4, 5, 6, 7, 8, 9])
        XCTAssertNil(Destination.calls.shortcutDigit)
        XCTAssertEqual(Destination.everyday + Destination.behindTheScenes, Destination.allCases, "the sidebar shows every page once, in shortcut order")
        XCTAssertEqual(Destination.Group.allCases.flatMap(\.pages), Destination.allCases, "the sidebar's headings hold every page once, in shortcut order")
        XCTAssertEqual(Destination.Group.foldedAtFirst, "automation,tools")
        XCTAssertEqual(Destination.Group.automation.rows(folded: "automation,tools", selection: .today), [])
        XCTAssertEqual(Destination.Group.automation.rows(folded: "automation,tools", selection: .runs), [.runs], "a folded heading still shows the open page")
        XCTAssertEqual(Destination.Group.automation.rows(folded: "tools", selection: .today), [.jobs, .runs, .evolution, .debugger])
        XCTAssertEqual(Destination.Group.main.rows(folded: "main", selection: .bills).count, 5, "the first group never folds")
        XCTAssertEqual(Destination.Group.toggled(.team, in: "automation,tools"), "automation,tools,team")
        XCTAssertEqual(Destination.Group.toggled(.automation, in: "automation,tools"), "tools")
        XCTAssertEqual(Destination.runs.title, "Runs")
        XCTAssertEqual(Destination.runs.symbol, "list.bullet.indent")
        XCTAssertEqual(Destination.agents.symbol, "person.2")
        XCTAssertEqual(Destination.agents.title, "Agents")
        XCTAssertEqual(Destination.inbox.symbol, "tray")
    }

    // MARK: Display preferences

    func testTemporaryDefaultsDoNotLeaveAPlist() {
        let made = TestDefaults.makeNamed()
        made.defaults.set("dusk", forKey: "theme")
        XCTAssertEqual(made.defaults.string(forKey: "theme"), "dusk")
        TestDefaults.removeAll()
        let again = UserDefaults(suiteName: made.name)!
        XCTAssertNil(again.string(forKey: "theme"), "the suite plist does not survive the test")
        again.removePersistentDomain(forName: made.name)
    }

    func testTheAvatarPictureIsReadAgainOnlyWhenItsFileChanges() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: file) }
        XCTAssertNil(DisplayPreferences.avatarImage(at: file))
        func draw(_ side: Int, _ changed: Date) throws {
            let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8, samplesPerPixel: 4,
                                                        hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
            try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: file)
            try FileManager.default.setAttributes([.modificationDate: changed], ofItemAtPath: file.path)
        }
        try draw(4, now)
        let first = try XCTUnwrap(DisplayPreferences.avatarImage(at: file))
        XCTAssertTrue(first === DisplayPreferences.avatarImage(at: file))
        try draw(8, now.addingTimeInterval(1))
        XCTAssertEqual(DisplayPreferences.avatarImage(at: file)?.representations.first?.pixelsWide, 8)
    }

    func testDisplayPreferencesPersistUnderTheDocumentedKeys() {
        let defaults = TestDefaults.make()
        let p = DisplayPreferences(defaults: defaults)
        XCTAssertEqual(p.avatarStyle, .figure)
        XCTAssertEqual(AvatarStyle.allCases.first, .figure)
        XCTAssertEqual(AvatarStyle.figure.title, "3D")
        XCTAssertEqual(p.theme, .dusk)
        XCTAssertEqual(p.accentColor, .system)
        XCTAssertEqual(p.appearance, .system)
        XCTAssertEqual(p.textSize, .m)
        p.avatarStyle = .monogram
        p.theme = .graphite
        p.accentColor = .rose
        XCTAssertEqual(defaults.string(forKey: "avatarStyle"), "monogram")
        XCTAssertEqual(defaults.string(forKey: "theme"), "graphite")
        XCTAssertEqual(defaults.string(forKey: "accentColor"), "rose")
        let again = DisplayPreferences(defaults: defaults)
        XCTAssertEqual(again.avatarStyle, .monogram)
        XCTAssertEqual(again.theme, .graphite)
        XCTAssertEqual(again.accentColor, .rose)
        defaults.set("nonsense", forKey: "theme")
        XCTAssertEqual(DisplayPreferences(defaults: defaults).theme, .dusk, "an unknown stored value falls back to the default")
        XCTAssertTrue(DisplayPreferences.avatarImageURL.path.hasSuffix("Application Support/Heron/avatar.png"))
    }

    func testTextSizeSteps() {
        XCTAssertEqual(TextSizeChoice.m.larger(), .l)
        XCTAssertEqual(TextSizeChoice.xl.larger(), .xl)
        XCTAssertEqual(TextSizeChoice.s.smaller(), .s)
        XCTAssertEqual(TextSizeChoice.l.smaller(), .m)
        XCTAssertEqual(TextSizeChoice.allCases.map(\.scale), TextSizeChoice.allCases.map(\.scale).sorted())
        XCTAssertEqual(TextSizeChoice.m.scale, 1)
    }

    func testReturnPressedTwiceAddsATaskOnce() async throws {
        let client = try await makeClient()
        let store = TasksStore(client: client, now: { self.now })
        await store.load()
        let gate = Gate()
        client.beforeCalls { if $0 == "addTask Call Sam" { await gate.wait() } }
        store.newTitle = "Call Sam"
        let first = Task { await store.add() }
        await gate.reached()
        let second = Task { await store.add() }
        for _ in 0..<20 { await Task.yield() }
        await gate.open()
        await first.value
        await second.value
        XCTAssertEqual(store.tasks.filter { $0.title == "Call Sam" }.count, 1)
        store.newTitle = "Call Sam"
        await store.add()
        XCTAssertEqual(store.tasks.filter { $0.title == "Call Sam" }.count, 2, "asked for again later, it is a second task")
    }

    func testAnInboxThatWasNotReadIsNotEmpty() async throws {
        let client = PreviewCoreClient()
        let approvals = ApprovalsStore(client: client)
        await approvals.load()
        for item in approvals.parked { await approvals.answerParked(item, .dismiss) }
        let store = InboxStore(client: client, approvals: approvals)
        client.beforeCalls { if $0 == "inbox" { throw CoreError.failed("offline") } }
        await store.load()
        XCTAssertEqual(store.loadState.failureText, "offline")
        XCTAssertTrue(store.isEmpty)
        XCTAssertFalse(store.hasNothing)
    }

    func testTheLogIsOnlyIntactOnceItWasRead() async throws {
        let client = PreviewCoreClient()
        let store = ActivityStore(client: client)
        XCTAssertNil(store.logIntact)
        client.beforeCalls { if $0 == "audit" { throw CoreError.failed("offline") } }
        await store.load()
        XCTAssertNil(store.logIntact)
        client.beforeCalls(nil)
        await store.load()
        XCTAssertEqual(store.logIntact, true)
        client.beforeCalls { if $0 == "audit" { throw CoreError.failed("offline") } }
        await store.load()
        XCTAssertNil(store.logIntact, "the last answer says nothing about the log now")
    }

    func testAnUndoConflictBelongsToItsRun() async throws {
        let client = try await makeClient()
        client.addRun(RunSummary(id: "turn:other", sessionID: "s2", title: "Receipts", origin: "user", status: "done", started: now, ended: now,
                                 files: [RunChange(tool: "write_file", summary: "receipts.md")], memories: [], schedules: [], shell: []))
        let store = RunsStore(client: client)
        await store.load()
        let ids = store.runs.map(\.id)
        let (a, b) = (try XCTUnwrap(ids.first), try XCTUnwrap(ids.dropFirst().first))
        client.setUndoResult(RunUndoResult(undone: [], conflict: "notes.md changed since", confirm: "yes-a"), for: a)
        store.selectedID = a
        await store.undo(restoreAnyway: false)
        XCTAssertEqual(store.undoConfirm, "yes-a")
        store.selectedID = b
        XCTAssertNil(store.undoConfirm)
        XCTAssertNil(store.undoMessage)
        // An answer that comes after the owner chose another run stays with its own run.
        store.selectedID = a
        let gate = Gate()
        client.beforeCalls { if $0.hasPrefix("undoRunFiles \(a)") { await gate.wait() } }
        let slow = Task { await store.undo(restoreAnyway: false) }
        await gate.reached()
        store.selectedID = b
        await gate.open()
        await slow.value
        XCTAssertNil(store.undoConfirm)
        XCTAssertNil(store.undoMessage)
        store.selectedID = a
        XCTAssertEqual(store.undoMessage, "notes.md changed since")
    }

    func testUsageShowsWhenAnotherPartOfSettingsFails() async throws {
        let client = PreviewCoreClient()
        client.beforeCalls { if $0 == "providers" { throw CoreError.failed("no providers") } }
        let store = SettingsStore(client: client)
        await store.load()
        XCTAssertNotNil(store.usage)
        XCTAssertNotNil(store.settings)
        XCTAssertEqual(store.loadState.failureText, "no providers")
        client.beforeCalls(nil)
        await store.load()
        XCTAssertEqual(store.loadState, .loaded)
        XCTAssertFalse(store.providers.isEmpty)
    }

    func testALongStartSaysSoAndOffersARestart() {
        let usual = StartingView(avatarStyle: .monogram)
        XCTAssertFalse(usual.offersRestart)
        let long = StartingView(avatarStyle: .monogram, status: .upgrading, restart: {})
        XCTAssertTrue(long.offersRestart)
        XCTAssertNotEqual(long.line, usual.line)
    }

    func testAMailboxThatWasNotReadKeepsItsMail() async throws {
        let client = try await makeClient()
        let mail = FakeMail(result: .success([sampleMail("<a@x>"), sampleMail("<b@x>")]))
        let store = await mailStore(client, mail: mail)
        _ = await store.connectLocalMail()
        XCTAssertEqual(store.localMailSkipped, 0)
        let sent = client.sourceRequests.count
        // The second mailbox can't be read, so its message is missing from the answer.
        mail.result = .success([sampleMail("<a@x>")])
        mail.skipped = 1
        await store.refreshLocalMailIfConnected()
        XCTAssertEqual(client.sourceRequests.count, sent, "sending it would drop the other mailbox")
        XCTAssertEqual(store.localMailSkipped, 1)
        let refreshed = await store.connectLocalMail()
        XCTAssertFalse(refreshed)
        XCTAssertEqual(client.sourceRequests.count, sent)
        XCTAssertNotNil(store.sourceErrors["mail_local"])
        let accepted = await store.connectLocalMail(evenIfPartial: true)
        XCTAssertTrue(accepted, "the owner may go on without that mailbox")
        XCTAssertEqual(client.sourceRequests.last, .localMail(messages: [sampleMail("<a@x>")]))
        mail.skipped = 0
        await store.refreshLocalMailIfConnected()
        XCTAssertEqual(store.localMailSkipped, 0)
    }

    func testContinueWithAnUntestedVersionReadsTheProvidersFirst() async throws {
        let client = try await makeClient()
        let model = AppModel(client: client, preferences: DisplayPreferences(defaults: TestDefaults.make()), userFirstName: "Sam")
        XCTAssertTrue(model.settings.providers.isEmpty, "Settings was never opened")
        let listed = try await client.providers()
        let untested = try XCTUnwrap(listed.first { $0.rowState == .untested })
        await model.continueUntested(provider: untested.displayName, version: "0.0.1")
        var now = try await client.providers()
        XCTAssertEqual(now.first { $0.id == untested.id }?.versionAccepted, false, "only the version on the card is accepted")
        XCTAssertNotNil(model.actionError)
        await model.continueUntested(provider: "Nobody", version: "1")
        XCTAssertNotNil(model.actionError)
        await model.continueUntested(provider: untested.displayName, version: try XCTUnwrap(untested.version))
        now = try await client.providers()
        XCTAssertEqual(now.first { $0.id == untested.id }?.versionAccepted, true)
        XCTAssertNil(model.actionError)
    }

    func testTheMenuPanelSaysTheMicrophoneIsOn() async throws {
        let client = try await makeClient()
        let model = AppModel(client: client, preferences: DisplayPreferences(defaults: TestDefaults.make()), userFirstName: "Sam", capture: FakeTalkCapture())
        XCTAssertFalse(MenuBarWords.header(model).contains("Microphone on"))
        await model.voice.toggle()
        XCTAssertTrue(model.voice.microphoneIsOn)
        XCTAssertTrue(MenuBarWords.header(model).contains("Microphone on"))
        await model.voice.toggle()
    }
}


/// A stand-in for the Mac's Mail app, so no test reaches Apple Events or the Automation prompt.
final class FakeMail: LocalMailAccess, @unchecked Sendable {
    var result: Result<[LocalMailMessage], MailAccessError>
    var running = true
    var cancelled = false
    var skipped = 0
    let delay: Duration?
    private let lock = NSLock()
    private var count = 0
    var calls: Int { lock.withLock { count } }

    init(result: Result<[LocalMailMessage], MailAccessError>, delay: Duration? = nil) { self.result = result; self.delay = delay }

    func isMailRunning() -> Bool { running }
    func recent() async throws -> LocalMailRead { LocalMailRead(messages: try await messages(), skipped: skipped) }
    func messages() async throws -> [LocalMailMessage] {
        lock.withLock { count += 1 }
        if let delay { try await Task.sleep(for: delay) }
        if cancelled { throw CancellationError() }
        return try result.get()
    }
}

/// A stand-in for the Mac's Calendar app, so no test reaches EventKit or the permission prompt.
final class FakeCalendar: LocalCalendarAccess, @unchecked Sendable {
    var status: CalendarAuthorization
    let afterPrompt: CalendarAuthorization
    var eventList: [LocalCalendarEvent]
    private(set) var prompts = 0

    init(status: CalendarAuthorization = .granted, afterPrompt: CalendarAuthorization = .granted, events: [LocalCalendarEvent] = []) {
        self.status = status; self.afterPrompt = afterPrompt; self.eventList = events
    }

    func authorization() -> CalendarAuthorization { status }
    func requestAccess() async -> CalendarAuthorization { prompts += 1; status = afterPrompt; return status }
    func events() async throws -> [LocalCalendarEvent] { eventList }
}
