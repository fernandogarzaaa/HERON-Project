import XCTest
import HeronCore
@testable import HeronUI

/// Agent Link, Talk's half: spoken turns go to the utterance route as outside content, apart from the owner's
/// conversations. Each test uses the preview client as the fake core.
@MainActor
final class AgentLinkTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_795_003_200)

    override func tearDown() {
        TestDefaults.removeAll()
        super.tearDown()
    }

    private func client() async throws -> PreviewCoreClient {
        let preview = PreviewCoreClient(endpoint: CoreEndpoint(port: 1, token: "t", backgroundOwner: true, version: "test"), now: now)
        try await preview.acceptRiskNotice(version: 3)
        return preview
    }

    func test_talkPostsUtteranceNotChat() async throws {
        let preview = try await client()
        let chat = ChatStore(client: preview, now: { self.now })
        let voice = VoiceStore(capture: FakeTalkCapture(), clock: { 5_000 })
        // The owner has a conversation open: a verified turn would join it, so its id goes along.
        await chat.send("Plan my week")
        let open = try XCTUnwrap(chat.currentSessionID)
        let typed = preview.sentMessages

        await voice.apply("what's on my calendar", chat: chat)

        XCTAssertEqual(preview.sentMessages, typed, "Talk never goes through chat.send")
        let turn = try XCTUnwrap(preview.sentUtterances.first)
        XCTAssertEqual(preview.sentUtterances.count, 1)
        XCTAssertEqual(turn.utterance.text, "what's on my calendar")
        XCTAssertEqual(turn.utterance.source, .talk)
        XCTAssertEqual(turn.sessionID, open)
        XCTAssertEqual(turn.agent, NamedAgent.defaultID)
        XCTAssertLessThanOrEqual(turn.utterance.startMs, turn.utterance.endMs)
        XCTAssertEqual(turn.utterance.endMs, 5_000)
        // No enrollment, so the core rules it outside content and answers in a session that is not the owner's.
        let verdict = try XCTUnwrap(voice.lastVerdict)
        XCTAssertFalse(verdict.isOwner)
        XCTAssertEqual(verdict.reason, "no_evidence")
        XCTAssertNotEqual(verdict.sessionID, open)
        XCTAssertEqual(chat.currentSessionID, open, "the open conversation does not move")
        XCTAssertEqual(chat.sessions.first { $0.id == verdict.sessionID }?.origin, "talk")
        XCTAssertNil(voice.sendError)
    }

    func test_talkBodyHasNoEvidenceAndNoChatFields() throws {
        let u = SpokenUtterance(text: "hello", source: .talk, startMs: 10, endMs: 20)
        let body = CoreWire.utteranceBody(u, sessionID: nil, agent: nil)
        XCTAssertEqual(body["source"] as? String, "talk")
        XCTAssertEqual(body["text"] as? String, "hello")
        XCTAssertEqual(body["heron_speaking"] as? Bool, false)
        XCTAssertEqual((body["utterance"] as? [String: Int64])?["start_ms"], 10)
        XCTAssertEqual((body["utterance"] as? [String: Int64])?["end_ms"], 20)
        XCTAssertNil(body["evidence"], "nothing is enrolled, so there is nothing to attest")
        XCTAssertNil(body["message"])
        XCTAssertNil(body["session_id"])
        XCTAssertNil(body["agent_id"])
        let named = CoreWire.utteranceBody(u, sessionID: "s1", agent: " mango ")
        XCTAssertEqual(named["session_id"] as? String, "s1")
        XCTAssertEqual(named["agent_id"] as? String, "mango")
    }

    func test_talkApprovalWordsAreDroppedWhileAnotherCardIsUp() async throws {
        let preview = try await client()
        let chat = ChatStore(client: preview, now: { self.now })
        let voice = VoiceStore(capture: FakeTalkCapture())
        // A card for another conversation is on screen (the Inbox's), which the open chat cannot see.
        await voice.apply("approve", chat: chat, approvalWaiting: true)
        XCTAssertTrue(preview.sentUtterances.isEmpty)
        XCTAssertEqual(voice.ignoredUtterance, "approve")
    }

    func test_talkShowsOutsideLineWithoutEnrollment() async throws {
        let capture = FakeTalkCapture()
        let voice = VoiceStore(capture: capture)
        XCTAssertNil(voice.outsideLine, "Talk is closed")
        await voice.toggle()
        XCTAssertTrue(voice.microphoneIsOn)
        XCTAssertEqual(voice.outsideLine, "Heard as outside content: Heron will ask before changing anything")
        voice.enrollmentExists = true
        XCTAssertNil(voice.outsideLine, "an enrolled owner is not told their words are outside content")
        voice.enrollmentExists = false
        await voice.toggle()
        XCTAssertFalse(voice.microphoneIsOn)
        XCTAssertNil(voice.outsideLine)
    }

    func test_deskSessionsListedUnderHeardAtTheDesk() async throws {
        let preview = try await client()
        preview.seedSession(id: "s-mine", title: "Plan my week", origin: "user")
        preview.seedSession(id: "s-talk-1", title: "What's next", origin: "talk")
        preview.seedSession(id: "s-desk-1", title: "Heron, the weather", origin: "desk")
        let chat = ChatStore(client: preview, now: { self.now })
        await chat.loadSessions()
        XCTAssertEqual(Set(chat.heardAtDesk.map(\.id)), ["s-talk-1", "s-desk-1"])
        XCTAssertTrue(chat.conversations.allSatisfy { $0.origin == "user" })
        XCTAssertTrue(chat.conversations.contains { $0.id == "s-mine" }, "the owner's own conversations stay where they were")
        XCTAssertTrue(chat.conversations.allSatisfy { !chat.heardAtDesk.map(\.id).contains($0.id) })
        XCTAssertEqual(SidebarView.heardAtDeskTitle, "Heard at the desk")
        // A core that does not say who started a conversation is an older one: it was typed.
        let old = try CoreWire.sessions(Data(#"[{"id":"a","title":"t","updatedAt":1795003200,"messages":2}]"#.utf8))
        XCTAssertEqual(old.first?.origin, "user")
        XCTAssertFalse(try XCTUnwrap(old.first).isHeardAtTheDesk)
    }

    func test_verdictEventDecoded() throws {
        let outside = #"{"seq":3,"session_id":"s-talk","run_id":"r1","type":"verdict","verdict":"outside","reason":"no_evidence"}"#
        let event = try XCTUnwrap(CoreWire.envelope(Data(outside.utf8)).event)
        XCTAssertEqual(event.kind, .verdict(isOwner: false, reason: "no_evidence"))
        XCTAssertEqual(event.sessionID, "s-talk")
        XCTAssertEqual(event.runID, "r1")
        let owner = #"{"seq":4,"session_id":"s","run_id":"r","type":"verdict","verdict":"owner","reason":""}"#
        XCTAssertEqual(try XCTUnwrap(CoreWire.envelope(Data(owner.utf8)).event).kind, .verdict(isOwner: true, reason: ""))
        XCTAssertThrowsError(try CoreWire.envelope(Data(#"{"seq":5,"type":"verdict"}"#.utf8)), "a verdict names which ruling it is")
    }

    func test_utteranceAnswerWithoutARunIsDroppedOrStop() throws {
        XCTAssertEqual(try CoreWire.utteranceAnswer(Data(#"{"dropped":true}"#.utf8)), .dropped)
        XCTAssertEqual(try CoreWire.utteranceAnswer(Data(#"{"stop":true,"muted_until_ms":null}"#.utf8)), .stop)
        XCTAssertThrowsError(try CoreWire.utteranceAnswer(Data("{}".utf8)))
    }

    func test_talkTurnRunsInATaintedTalkSessionThatLeavesTheOwnersConversationAlone() async throws {
        let preview = try await client()
        let chat = ChatStore(client: preview, now: { self.now })
        let voice = VoiceStore(capture: FakeTalkCapture())
        await chat.loadSessions()
        let before = Set(chat.conversations.map(\.id))
        let stream = preview.events(since: nil)
        await voice.apply("what's on my calendar", chat: chat)
        let heard = try XCTUnwrap(chat.heardAtDesk.first)
        XCTAssertEqual(heard.origin, "talk")
        XCTAssertEqual(Set(chat.conversations.map(\.id)), before, "the owner's list does not change")
        for await event in stream where event.sessionID == heard.id {
            chat.handle(event)
            if case .runEnd = event.kind { break }
        }
        let detail = try await preview.session(id: heard.id)
        XCTAssertTrue(detail.tainted, "a Talk session is outside content from its first message")
        XCTAssertNil(chat.currentSessionID)
    }

    func test_talkHeardAgainInAnOpenTalkSessionShowsTheTurnThere() async throws {
        let preview = try await client()
        let chat = ChatStore(client: preview, now: { self.now })
        let voice = VoiceStore(capture: FakeTalkCapture())
        let first = preview.events(since: nil)
        await voice.apply("first words", chat: chat)
        let talk = try XCTUnwrap(chat.heardAtDesk.first).id
        for await event in first where event.sessionID == talk { if case .runEnd = event.kind { break } }

        await chat.open(id: talk)
        let second = preview.events(since: nil)
        await voice.apply("second words", chat: chat)

        XCTAssertEqual(preview.sentUtterances.last?.sessionID, nil, "a Talk session is never named as the owner's conversation")
        XCTAssertEqual(chat.currentSessionID, talk)
        let turn = Array(chat.messages.suffix(2))
        XCTAssertEqual(turn.map(\.role), [.user, .assistant], "the turn shows as a sent message does, not inside the last reply")
        XCTAssertEqual(turn.first?.text, "second words")
        for await event in second where event.sessionID == talk {
            chat.handle(event)
            if case .runEnd = event.kind { break }
        }
        XCTAssertFalse(chat.messages.last?.text.isEmpty ?? true, "the reply lands in the new bubble")
        XCTAssertFalse(chat.isRunning)
    }
}
