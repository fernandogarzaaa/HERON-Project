import XCTest
import AppKit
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

    func test_talkShowsOutsideLineUntilTheCoreRulesTheWordsTheOwners() async throws {
        let preview = try await client()
        let chat = ChatStore(client: preview, now: { self.now })
        let voice = VoiceStore(capture: FakeTalkCapture())
        XCTAssertNil(voice.outsideLine, "Talk is closed")
        await voice.toggle()
        XCTAssertTrue(voice.microphoneIsOn)
        XCTAssertEqual(voice.outsideLine, "Heard as outside content: Heron will ask before changing anything",
                       "nothing is enrolled, so the line shows before the first ruling")
        await voice.apply("what's on my calendar", chat: chat)
        XCTAssertEqual(voice.lastVerdict?.isOwner, false)
        XCTAssertEqual(voice.outsideLine, LiveVoiceSession.outsideContentLine, "the core ruled it outside content")
        await voice.toggle()
        XCTAssertFalse(voice.microphoneIsOn)
        XCTAssertNil(voice.outsideLine)
        XCTAssertNil(voice.lastVerdict, "a ruling does not outlive the Talk session it was made in")
    }

    func test_talkSaysWhenEchoCancellingIsOff() async throws {
        let capture = FakeTalkCapture()
        capture.echoCancellationProblem = "no input device"
        let voice = VoiceStore(capture: capture)
        XCTAssertNil(voice.echoLine)
        await voice.toggle()
        XCTAssertEqual(voice.echoLine, "Echo cancelling is off (no input device), so Talk may hear Heron's own voice.")
        await voice.toggle()
        XCTAssertNil(voice.echoLine)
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
        XCTAssertEqual(try CoreWire.utteranceAnswer(Data(#"{"stop":true,"muted_until_ms":null}"#.utf8)), .stop(mutedUntilMs: nil))
        XCTAssertEqual(try CoreWire.utteranceAnswer(Data(#"{"stop":true,"muted_until_ms":1795006800000}"#.utf8)), .stop(mutedUntilMs: 1_795_006_800_000))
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

    // MARK: Speech out (U5)

    /// Polls until `condition` holds, for at most five seconds. The speech tasks need the main actor and the preview
    /// core's answers, so a bare `yield` is not a promise that they have run.
    private func waitUntil(_ what: String, file: StaticString = #filePath, line: UInt = #line, _ condition: () -> Bool) async {
        for _ in 0..<2_500 {
            if condition() { return }
            try? await Task.sleep(nanoseconds: 2_000_000)
        }
        XCTFail("Timed out waiting for \(what)", file: file, line: line)
    }

    /// Routes the core's events to the model until a run ends, for at most five seconds, so a run that never ends fails the
    /// test instead of hanging it.
    private func routeUntilRunEnds(_ stream: AsyncStream<CoreEvent>, to model: AppModel, file: StaticString = #filePath, line: UInt = #line) async {
        let reader = Task { @MainActor () -> Bool in
            for await event in stream {
                model.route(event)
                if case .runEnd = event.kind { return true }
            }
            return false
        }
        let timer = Task {
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            reader.cancel()
        }
        let ended = await reader.value
        timer.cancel()
        XCTAssertTrue(ended, "Timed out waiting for the run to end", file: file, line: line)
    }

    private func audio(_ preview: PreviewCoreClient, engine: FakePlaybackEngine = FakePlaybackEngine(),
                       system: FakeSystemVoice = FakeSystemVoice(), clock: TickingClock = TickingClock()) -> AudioOut {
        AudioOut(client: preview, engine: engine, system: system, clock: { clock.next() })
    }

    func test_audioPlaysPcmStream() async throws {
        let preview = try await client()
        // 0x4000 is half scale and 0xC000 minus half. The second read starts with the odd byte that finished a sample.
        preview.setSpeech(.pcm([Data([0x00, 0x40, 0x00]), Data([0x40, 0x00, 0xC0])]))
        let engine = FakePlaybackEngine()
        let out = audio(preview, engine: engine)
        await out.speak("Good morning.", agent: "mango")
        XCTAssertEqual(engine.scheduled, [[0.5, 0.5, -0.5]], "the PCM is decoded across the read boundary and played as one sentence")
        XCTAssertEqual(preview.speakRequests, [PreviewSpeakRequest(text: "Good morning.", agent: "mango")])
        XCTAssertNil(out.fallbackReason)
        XCTAssertFalse(out.isSpeaking)
        XCTAssertEqual(engine.idles, 1, "the speaker is let go once there is nothing more to say")
        // Each sentence is its own request, so each has its own span. The next sentence is rendered while the one
        // before it plays, so the two requests race each other to the client and may arrive in either order.
        await out.speak("One. Two.")
        let texts = preview.speakRequests.map(\.text)
        XCTAssertEqual(texts.first, "Good morning.")
        XCTAssertEqual(texts.dropFirst().sorted(), ["One.", "Two."])
        XCTAssertEqual(engine.scheduled.count, 3)
    }

    func test_audioFallsBackToSystemVoiceWithReason() async throws {
        let preview = try await client()
        preview.setSpeech(.unavailable("Kokoro isn't on this Mac"))
        let system = FakeSystemVoice(samples: [0.25, -0.25])
        let out = audio(preview, system: system)
        XCTAssertNil(out.voiceLine)
        await out.speak("Hello there.")
        XCTAssertEqual(system.rendered, ["Hello there."])
        XCTAssertEqual(out.fallbackReason, "Kokoro isn't on this Mac")
        XCTAssertEqual(out.voiceLine, "Using the Mac's voice: Kokoro isn't on this Mac")
        // A core that can speak again takes the voice back.
        preview.setSpeech(.pcm([Data(count: 4)]))
        await out.speak("Back again.")
        XCTAssertNil(out.fallbackReason)
        XCTAssertNil(out.voiceLine)
        XCTAssertEqual(system.rendered, ["Hello there."])
    }

    func test_audioReportsLastPlaybackEnd() async throws {
        let preview = try await client()
        let out = audio(preview)
        XCTAssertNil(out.lastPlaybackEndMs)
        await out.speak("Hello there.")
        // The clock reads 1000 when speech begins, 2000 when the sentence starts and 3000 when it ends.
        XCTAssertEqual(out.lastPlaybackEndMs, 3_000)
        XCTAssertEqual(out.spans, [PlaybackSpan(startMs: 2_000, endMs: 3_000)])
        XCTAssertTrue(out.heronSpeaking(from: 3_200, to: 4_000), "within 500 ms of its end, Heron can still be heard back")
        XCTAssertFalse(out.heronSpeaking(from: 3_600, to: 4_000))
        XCTAssertTrue(out.heronSpeaking(from: 1_000, to: 2_500), "overlapping it")
        XCTAssertFalse(out.heronSpeaking(from: 100, to: 1_900))

        // What a Talk turn reports to the core.
        let chat = ChatStore(client: preview, now: { self.now })
        let voice = VoiceStore(capture: FakeTalkCapture(), clock: { 5_000 })
        voice.playback = out
        await voice.apply("what's on my calendar", chat: chat)
        let turn = try XCTUnwrap(preview.sentUtterances.first).utterance
        XCTAssertEqual(turn.lastPlaybackEndMs, 3_000)
        XCTAssertFalse(turn.heronSpeaking)
    }

    func test_talkPhraseStartsWhenTheRecognizerHeardIt() async throws {
        let preview = try await client()
        let out = audio(preview)
        let chat = ChatStore(client: preview, now: { self.now })
        let clock = ManualClock(500)
        let voice = VoiceStore(capture: FakeTalkCapture(), clock: { clock.now })
        voice.playback = out
        // Talk opens at 500. Heron then reads a reply from 2000 to 3000, and the owner answers at 4500.
        await voice.toggle()
        await out.speak("Here is your day.")
        XCTAssertEqual(out.spans, [PlaybackSpan(startMs: 2_000, endMs: 3_000)])
        clock.now = 6_000
        await voice.apply("and tomorrow", chat: chat, startedAtMs: 4_500)
        let followUp = try XCTUnwrap(preview.sentUtterances.last).utterance
        XCTAssertEqual(followUp.startMs, 4_500, "the phrase starts where the recognizer heard it, not when Talk opened")
        XCTAssertEqual(followUp.endMs, 6_000)
        XCTAssertFalse(followUp.heronSpeaking, "a follow-up after the reply is not heard over Heron's voice")

        // With no timing from the recognizer, the phrase starts no earlier than the last phrase's end.
        clock.now = 8_000
        await voice.apply("and the day after", chat: chat)
        let next = try XCTUnwrap(preview.sentUtterances.last).utterance
        XCTAssertEqual(next.startMs, 6_000)
        XCTAssertFalse(next.heronSpeaking)

        // Nor earlier than Heron last went quiet. Within the echo margin of that, it still counts as heard over Heron.
        let fresh = VoiceStore(capture: FakeTalkCapture(), clock: { clock.now })
        fresh.playback = out
        clock.now = 500
        await fresh.toggle()
        clock.now = 9_000
        await fresh.apply("one more thing", chat: chat)
        let unknown = try XCTUnwrap(preview.sentUtterances.last).utterance
        XCTAssertEqual(unknown.startMs, 3_000, "Talk opened at 500, but nothing said before 3000 reached this phrase")
        XCTAssertTrue(unknown.heronSpeaking, "without timing, the phrase may have begun as Heron fell silent")
    }

    func test_theAppSendsWhenTheRecognizerHeardThePhraseBegin() async throws {
        let preview = try await client()
        let capture = FakeTalkCapture()
        let model = AppModel(client: preview, preferences: DisplayPreferences(defaults: TestDefaults.make()),
                             audio: audio(preview), capture: capture, now: { self.now })
        await model.voice.toggle()
        let heardAt = HostClock.nowMs() - 1_200
        capture.hear(HeardPhrase(words: "what's on my calendar", startMs: heardAt))
        await waitUntil("the phrase to reach the core") { !preview.sentUtterances.isEmpty }
        let turn = try XCTUnwrap(preview.sentUtterances.first).utterance
        XCTAssertEqual(turn.text, "what's on my calendar")
        XCTAssertEqual(turn.startMs, heardAt, "the recognizer's start goes to the core")
        XCTAssertGreaterThanOrEqual(turn.endMs, heardAt)
    }

    func test_talkTurnHeardWhileHeronSpeaksIsMarkedSo() async throws {
        let preview = try await client()
        let engine = FakePlaybackEngine()
        engine.holdPlayback()
        let out = audio(preview, engine: engine)
        let chat = ChatStore(client: preview, now: { self.now })
        let voice = VoiceStore(capture: FakeTalkCapture(), clock: { 5_000 })
        voice.playback = out
        let speaking = Task { await out.speak("A long answer.") }
        await waitUntil("the sentence to start playing") { engine.scheduled.count == 1 }
        await voice.apply("stay with me", chat: chat)
        XCTAssertEqual(preview.sentUtterances.first?.utterance.heronSpeaking, true)
        engine.releaseHeld()
        await speaking.value
    }

    func test_audioStopCommandAndTalkPressInterrupt() async throws {
        let preview = try await client()
        let engine = FakePlaybackEngine()
        engine.holdPlayback()
        let out = audio(preview, engine: engine)
        let chat = ChatStore(client: preview, now: { self.now })
        let voice = VoiceStore(capture: FakeTalkCapture(), clock: { 5_000 })
        // As the app wires them.
        voice.onTalkPress = { out.stop() }
        voice.onStop = { out.stop() }

        // A Talk press ends the first sentence and drops the second.
        let first = Task { await out.speak("A long answer. It has two sentences.") }
        await waitUntil("the first sentence to start playing") { engine.scheduled.count == 1 }
        XCTAssertTrue(out.isSpeaking)
        await voice.toggle()
        await first.value
        XCTAssertFalse(out.isSpeaking)
        XCTAssertEqual(engine.stops, 1)
        XCTAssertEqual(engine.idles, 1, "a stop lets go of the speaker too")
        XCTAssertEqual(engine.scheduled.count, 1, "the second sentence never plays")
        XCTAssertTrue(voice.microphoneIsOn, "the press still opens Talk")

        // A stop command, answered by the core as such, ends speech too and starts no run.
        let second = Task { await out.speak("Another answer.") }
        await waitUntil("the next answer to start playing") { engine.scheduled.count == 2 }
        await voice.apply("Not now.", chat: chat)
        await second.value
        XCTAssertFalse(out.isSpeaking)
        XCTAssertEqual(engine.stops, 2)
        XCTAssertEqual(engine.idles, 2)
        XCTAssertEqual(preview.sentUtterances.last?.utterance.text, "Not now.")
        XCTAssertNil(voice.lastVerdict, "a stop command starts no turn")
        XCTAssertTrue(preview.sentMessages.isEmpty)
    }

    func test_audioFallbackRoutedThroughEngine() async throws {
        let preview = try await client()
        preview.setSpeech(.unavailable("This Mac has no Apple silicon"))
        let engine = FakePlaybackEngine()
        let system = FakeSystemVoice(samples: [0.1, 0.2, 0.3])
        let out = audio(preview, engine: engine, system: system)
        await out.speak("Hello there.")
        // The Mac's voice is rendered to samples and played by the same engine as Kokoro's, so the echo canceller and the
        // playback spans cover it. Nothing here speaks on its own.
        XCTAssertEqual(engine.scheduled, [[0.1, 0.2, 0.3]])
        XCTAssertEqual(out.spans.count, 1)
        XCTAssertEqual(preview.playedReports.map(\.text), ["Hello there."], "the Mac's voice is reported like any other")
        XCTAssertGreaterThanOrEqual(engine.starts, 1)
    }

    func test_audioPostsPlayedSentences() async throws {
        let preview = try await client()
        let out = audio(preview)
        await out.speak("First sentence. Second sentence.")
        // The clock reads 1000 as speech begins, then a start and an end for each sentence.
        XCTAssertEqual(preview.playedReports, [
            PreviewPlayedReport(text: "First sentence.", startMs: 2_000, endMs: 3_000),
            PreviewPlayedReport(text: "Second sentence.", startMs: 4_000, endMs: 5_000),
        ])
        // A sentence the core spoke and one the Mac's voice spoke are reported the same way.
        preview.setSpeech(.unavailable("no model"))
        await out.speak("Third.")
        XCTAssertEqual(preview.playedReports.last?.text, "Third.")
    }

    func test_voicePreviewSpeaksSampleLine() async throws {
        let preview = try await client()
        let out = audio(preview)
        XCTAssertEqual(AudioOut.sampleLine(for: "Heron"), "Hi, I'm Heron.")
        await out.preview(agentName: "Mango", agent: "mango")
        await out.preview(agentName: "Heron")
        XCTAssertEqual(preview.speakRequests, [
            PreviewSpeakRequest(text: "Hi, I'm Mango.", agent: "mango"),
            PreviewSpeakRequest(text: "Hi, I'm Heron.", agent: nil),
        ])
        XCTAssertEqual(preview.playedReports.count, 2, "a preview is said through the same path, so it is reported too")
    }

    func test_voicePickerListsOnlyAvailableEngines() async throws {
        let preview = try await client()
        // The sample core has Kokoro, and Pocket is an optional download it has not got.
        let sample = VoiceOptions(listing: try await preview.voices())
        XCTAssertEqual(sample.engines, [.system, .kokoro])
        XCTAssertTrue(sample.voices(for: .pocket).isEmpty)
        XCTAssertFalse(sample.voices(for: .kokoro).isEmpty)
        XCTAssertTrue(sample.voices(for: .kokoro).allSatisfy { $0.engine == "kokoro" })
        XCTAssertTrue(sample.isUnavailable(AgentVoice(engine: "pocket", voiceID: "alba")))
        XCTAssertEqual(sample.reason(for: AgentVoice(engine: "pocket", voiceID: "alba")), "Pocket isn't downloaded.")

        // An Intel Mac: the core has no Kokoro, so only the Mac's voice is offered, with the reason Kokoro is out.
        let intel = VoiceListing(
            engines: [VoiceEngineStatus(id: "system", available: true),
                      VoiceEngineStatus(id: "kokoro", available: false, reason: "Kokoro needs a Mac with Apple silicon."),
                      VoiceEngineStatus(id: "pocket", available: false, reason: "Pocket isn't downloaded.")],
            voices: [VoiceChoice(engine: "system", id: "system", name: "The Mac's voice"),
                     VoiceChoice(engine: "kokoro", id: "af_heart", name: "Heart"),
                     VoiceChoice(engine: "pocket", id: "owner", name: "My own voice")])
        preview.setVoiceListing(intel)
        let options = VoiceOptions(listing: intel)
        XCTAssertEqual(options.engines, [.system])
        XCTAssertTrue(options.voices(for: .kokoro).isEmpty, "a voice of an engine that can't speak is not listed")
        XCTAssertEqual(options.voices(for: .system).map(\.id), ["system"])
        XCTAssertTrue(options.isUnavailable(.kokoroDefault))
        XCTAssertEqual(options.reason(for: .kokoroDefault), "Kokoro needs a Mac with Apple silicon.")
        // Until the core has answered, the built-in catalog stands in.
        XCTAssertEqual(VoiceOptions(listing: nil).engines, [.system, .kokoro, .pocket])
        XCTAssertEqual(VoiceOptions(listing: nil).voices(for: .kokoro).count, VoiceCatalog.kokoroVoices.count)
        // The settings store hands the picker what the core said.
        let store = SettingsStore(client: preview)
        XCTAssertNil(store.voiceListing)
        await store.loadVoice()
        XCTAssertEqual(store.voiceListing, intel)
    }

    // MARK: The rest of U5

    func test_catalogMatchesTheCoresVoiceLists() throws {
        // The Swift catalog is only the picker's fallback, but it must name the same voices as `src/voices.rs`.
        // This file is macos/HeronMac/Tests/HeronUITests/AgentLinkTests.swift: the repository root is five folders up.
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { root = root.deletingLastPathComponent() }
        guard let source = try? String(contentsOf: root.appendingPathComponent("src/voices.rs"), encoding: .utf8) else {
            throw XCTSkip("src/voices.rs is not beside this package")
        }
        func ids(_ name: String) -> [String] {
            guard let start = source.range(of: "const \(name): &[&str] = &["),
                  let end = source[start.upperBound...].range(of: "];") else { return [] }
            let quoted = source[start.upperBound..<end.lowerBound].split(separator: "\"", omittingEmptySubsequences: false)
            return quoted.enumerated().filter { $0.offset % 2 == 1 }.map { String($0.element) }
        }
        XCTAssertFalse(ids("KOKORO_VOICES").isEmpty)
        XCTAssertEqual(VoiceCatalog.kokoroVoices, ids("KOKORO_VOICES"))
        XCTAssertEqual(VoiceCatalog.pocketVoices, ids("POCKET_VOICES"))
    }

    func test_coreProcessPassesKokoroDirWhenTheAppBundlesIt() throws {
        let resources = FileManager.default.temporaryDirectory.appendingPathComponent("heron-resources-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: resources.appendingPathComponent("kokoro", isDirectory: true), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: resources) }
        let folder = resources.appendingPathComponent("kokoro", isDirectory: true).path
        XCTAssertEqual(CoreProcess.Launch.kokoroEnvironment(resources: resources, environment: [:]), ["HERON_KOKORO_DIR": folder])
        XCTAssertEqual(CoreProcess.Launch.kokoroEnvironment(resources: resources, environment: ["HERON_KOKORO_DIR": "/elsewhere"]), [:],
                       "a folder the environment already names is left alone")
        // A development build has no such folder: the core keeps using what Heron downloaded.
        let bare = FileManager.default.temporaryDirectory.appendingPathComponent("heron-bare-\(UUID().uuidString)", isDirectory: true)
        XCTAssertEqual(CoreProcess.Launch.kokoroEnvironment(resources: bare, environment: [:]), [:])
        XCTAssertEqual(CoreProcess.Launch.kokoroEnvironment(resources: nil, environment: [:]), [:])
        // `bundled` hands it to the process, with or without HERON_CLI_PATH.
        let launch = CoreProcess.Launch.bundled(environment: ["HERON_CLI_PATH": "/opt/heron/heron-cli", "HERON_KOKORO_DIR": "/set/by/hand"])
        XCTAssertEqual(launch.executable.path, "/opt/heron/heron-cli")
        XCTAssertEqual(launch.environment, [:], "the environment already carries HERON_KOKORO_DIR, so nothing is added")
    }

    func test_heronsVoiceMovesToTheCoreOnceAndTheDefaultsKeysGo() async throws {
        let preview = try await client()
        let defaults = TestDefaults.make()
        defaults.set("pocket", forKey: DisplayPreferences.LegacyKey.voiceEngine)
        defaults.set("bria", forKey: DisplayPreferences.LegacyKey.voiceID)
        let preferences = DisplayPreferences(defaults: defaults)
        let model = AppModel(client: preview, preferences: preferences, audio: audio(preview), capture: FakeTalkCapture())
        XCTAssertTrue(preferences.hasLegacyVoice)
        await model.carryVoiceToCore()
        let core = try await preview.settings()
        XCTAssertEqual(AgentVoice(engine: core.voiceEngine, voiceID: core.voiceID), AgentVoice(engine: "pocket", voiceID: "bria"))
        XCTAssertFalse(preferences.hasLegacyVoice, "the old keys are removed once the core has the voice")
        // A second launch has nothing to carry, and the core's voice is the one that counts.
        try await preview.setVoice(AgentVoice(engine: "kokoro", voiceID: "bm_george"))
        await model.carryVoiceToCore()
        let kept = try await preview.settings()
        XCTAssertEqual(kept.voiceID, "bm_george")
        // The Mac's own voice is a voice too: the settings store shows it as the core has it.
        try await preview.setVoice(.systemDefault)
        await model.settings.loadVoice()
        XCTAssertEqual(model.settings.voice, .systemDefault)
        await model.settings.setVoice(AgentVoice(engine: "kokoro", voiceID: "af_nova"))
        let chosen = try await preview.settings()
        XCTAssertEqual(chosen.voiceID, "af_nova")
        await model.settings.setVoice(AgentVoice(engine: "kokoro", voiceID: "not-a-voice"))
        XCTAssertEqual(model.settings.voice.voiceID, "af_nova", "a voice the core refuses is not kept")
        XCTAssertEqual(model.settings.voiceError, "Unknown voice.")
    }

    func test_spokenRepliesAreReadAloudAndTypedOnesOnlyWhenAsked() async throws {
        let preview = try await client()
        let engine = FakePlaybackEngine()
        let model = AppModel(client: preview, preferences: DisplayPreferences(defaults: TestDefaults.make()),
                             audio: audio(preview, engine: engine), capture: FakeTalkCapture(), now: { self.now })
        model.startEvents()
        defer { model.stopEvents() }
        // An answer to something said is always read. Wait for that text, not for the first buffer:
        // playback can schedule another sentence first, and `speakRequests.first` is then not the
        // calendar line even though the answer is on its way.
        await model.voice.apply("what's on my calendar", chat: model.chat)
        await waitUntil("the spoken calendar answer") {
            preview.speakRequests.contains { $0.text.contains("three events") }
        }
        await waitUntil("the spoken answer to finish") { !model.audio.isSpeaking }
        await waitUntil("the Talk run to end") { !model.chat.isRunning }

        // A typed reply is not read, until the owner turns on Read replies aloud.
        let heard = preview.speakRequests.count
        model.chat.startNewConversation()
        await model.chat.send("what's on my calendar")
        await waitUntil("the typed reply") { model.chat.messages.last?.text.contains("three events") ?? false }
        await waitUntil("the typed run to end") { !model.chat.isRunning }
        XCTAssertEqual(preview.speakRequests.count, heard, "typed replies are silent by default")
        await model.settings.setReadRepliesAloud(true)
        model.chat.startNewConversation()
        await model.chat.send("what's on my calendar")
        await waitUntil("the typed reply to be read") { preview.speakRequests.count > heard }
    }

    func test_spokenReplyIsReadInTheVoiceOfTheAgentThatAnswered() async throws {
        let preview = try await client()
        let mango = try await preview.addAgent(name: "Mango")
        let engine = FakePlaybackEngine()
        let model = AppModel(client: preview, preferences: DisplayPreferences(defaults: TestDefaults.make()),
                             audio: audio(preview, engine: engine), capture: FakeTalkCapture(), now: { self.now })
        let listed = try await preview.agents()
        let heron = try XCTUnwrap(listed.first { $0.isDefault })
        let stream = preview.events(since: nil)
        model.chat.select(mango)
        await model.voice.apply("what's on my calendar", chat: model.chat)
        XCTAssertEqual(preview.sentUtterances.last?.agent, "mango")
        // The owner moves the chip back to Heron before Mango's answer arrives.
        model.chat.select(heron)
        for await event in stream {
            model.route(event)
            if case .done = event.kind { break }
        }
        await waitUntil("the spoken answer to be read") { !preview.speakRequests.isEmpty }
        XCTAssertEqual(preview.speakRequests.first?.agent, "mango", "Mango answered, so Mango's voice reads it")
        await waitUntil("the answer to finish") { !model.audio.isSpeaking }
    }

    func test_espeakFindChecksKnownPathsAndTheOwnerConfirmsOne() async throws {
        let preview = try await client()
        let store = SettingsStore(client: preview)
        store.espeakLocations = ["/opt/homebrew/bin/espeak-ng", "/usr/local/bin/espeak-ng"]
        store.isExecutableFile = { $0 == "/usr/local/bin/espeak-ng" }
        store.findEspeak()
        XCTAssertEqual(store.espeakCandidate, "/usr/local/bin/espeak-ng")
        XCTAssertEqual(store.espeakPath, "", "Find only offers it: nothing is used until the owner confirms")
        let before = try await preview.settings()
        XCTAssertEqual(before.espeakPath, "")
        await store.useEspeak("/usr/local/bin/espeak-ng")
        XCTAssertEqual(store.espeakPath, "/usr/local/bin/espeak-ng")
        XCTAssertNil(store.espeakCandidate)
        let after = try await preview.settings()
        XCTAssertEqual(after.espeakPath, "/usr/local/bin/espeak-ng")
        // Not installed: it says so and offers nothing. It never goes looking along PATH.
        store.isExecutableFile = { _ in false }
        store.findEspeak()
        XCTAssertNil(store.espeakCandidate)
        XCTAssertTrue(store.espeakNote?.contains("never searches your PATH") ?? false)
        XCTAssertFalse(store.espeakLocations.contains { !$0.hasPrefix("/") })
        // Off again, and a relative path is refused by the core.
        await store.useEspeak("")
        XCTAssertEqual(store.espeakPath, "")
        await store.useEspeak("espeak-ng")
        XCTAssertEqual(store.espeakPath, "")
        XCTAssertNotNil(store.voiceError)
    }

    func test_voicesAndSpeechSettingsDecoded() throws {
        let voices = #"{"engines":[{"id":"system","available":true,"reason":null},{"id":"kokoro","available":false,"reason":"Kokoro needs a Mac with Apple silicon."}],"voices":[{"engine":"system","id":"system","name":"The Mac's voice"},{"engine":"kokoro","id":"af_heart","name":"Heart"}]}"#
        let listing = try CoreWire.voices(Data(voices.utf8))
        XCTAssertEqual(listing.availableEngines, ["system"])
        XCTAssertEqual(listing.reason(for: "kokoro"), "Kokoro needs a Mac with Apple silicon.")
        XCTAssertNil(listing.reason(for: "system"))
        XCTAssertEqual(listing.voices(for: "kokoro"), [VoiceChoice(engine: "kokoro", id: "af_heart", name: "Heart")])
        XCTAssertEqual(CoreWire.speechReason(Data(#"{"reason":"the Kokoro model is missing"}"#.utf8)), "the Kokoro model is missing")
        XCTAssertNil(CoreWire.speechReason(Data("not json".utf8)))

        let base = #""workspace":"/w","mode":"ask","rule_notices":[],"allow_unattended_subscription":false"#
        let core = try CoreWire.settings(Data(("{" + base + #","voice_engine":"system","voice_id":"system","espeak_path":"/opt/homebrew/bin/espeak-ng","read_replies_aloud":true}"#).utf8))
        XCTAssertEqual(core.voiceEngine, "system")
        XCTAssertEqual(core.voiceID, "system")
        XCTAssertEqual(core.espeakPath, "/opt/homebrew/bin/espeak-ng")
        XCTAssertTrue(core.readRepliesAloud)
        // An older core that doesn't send them: Kokoro's default, nothing to pronounce with, and silence for typed replies.
        let older = try CoreWire.settings(Data(("{" + base + "}").utf8))
        XCTAssertEqual(AgentVoice(engine: older.voiceEngine, voiceID: older.voiceID), .kokoroDefault)
        XCTAssertEqual(older.espeakPath, "")
        XCTAssertFalse(older.readRepliesAloud)
    }

    func test_sentencesAreCappedInScalarsAsTheCoreCountsThem() {
        // One family emoji is one character to Swift and seven scalars to the core. 400 of them, with no space to cut
        // at, are 400 characters but 2,800 scalars: over the 2,000 the core takes in one request.
        let family = "👩‍👩‍👧‍👦"
        let run = String(repeating: family, count: 400)
        XCTAssertEqual(family.unicodeScalars.count, 7)
        let pieces = SentenceSplitter.split(run)
        XCTAssertGreaterThan(pieces.count, 1, "it is split, not sent whole and refused")
        XCTAssertTrue(pieces.allSatisfy { $0.unicodeScalars.count <= SentenceSplitter.maxSentenceScalars })
        XCTAssertTrue(pieces.allSatisfy { $0.unicodeScalars.count == $0.count * 7 }, "no emoji is cut in half")
        XCTAssertEqual(pieces.joined(), run)
        // A word with an accent mark on every letter cuts between letters, and the marks stay on theirs.
        let marked = String(repeating: "e\u{301}", count: 1_000)
        let cut = SentenceSplitter.split("Before. " + marked)
        XCTAssertEqual(cut.first, "Before.")
        XCTAssertTrue(cut.allSatisfy { $0.unicodeScalars.count <= SentenceSplitter.maxSentenceScalars })
        XCTAssertEqual(cut.dropFirst().joined(), marked)
    }

    func test_spokenTextDropsMarkdownMarksAndSplitsIntoSentences() {
        XCTAssertEqual(SpokenText.plain("## Today\n- **Call** Maria at [Northwind](https://example.test)\n- `ls`"), "Today\nCall Maria at Northwind\nls")
        XCTAssertEqual(SentenceSplitter.split("One. Two! Three?"), ["One.", "Two!", "Three?"])
        XCTAssertEqual(SentenceSplitter.split("   "), [])
        let long = Array(repeating: "word", count: 600).joined(separator: " ")
        let words = SentenceSplitter.split(long)
        XCTAssertGreaterThan(words.count, 1)
        XCTAssertTrue(words.allSatisfy { $0.unicodeScalars.count <= SentenceSplitter.maxSentenceScalars }, "no piece is over what one request takes")
        XCTAssertEqual(words.joined(separator: " "), long, "it is cut between words, and nothing is lost")
        XCTAssertEqual(SentenceSplitter.split("Alpha one. Beta two. Gamma three. Delta four.", limit: 15), ["Alpha one.", "Beta two."],
                       "a long reply stops at the end of the sentence that reaches the cap")
        var decoder = PCMDecoder()
        XCTAssertEqual(decoder.decode(Data([0x00])), [])
        XCTAssertEqual(decoder.decode(Data([0x40])), [0.5], "an odd byte waits for the next read")
        XCTAssertEqual(decoder.decode(Data([0x00, 0x80])), [-1.0])
    }

    // MARK: Presence and hands-free (U8)

    /// A rig of fakes around one `AgentLinkStore`: no camera, no microphone, no macOS prompt, no timer.
    private func linkRig(_ preview: PreviewCoreClient) -> LinkRig { LinkRig(preview: preview, now: now) }

    func test_presenceStopsOnLock() async throws {
        let preview = try await client()
        let rig = linkRig(preview)
        rig.observer.start()
        XCTAssertTrue(rig.observer.isWatching)
        XCTAssertEqual(rig.source.startCount, 1)
        rig.observer.setLocked(true)
        XCTAssertFalse(rig.observer.isWatching)
        XCTAssertEqual(rig.source.stopCount, 1, "the camera is closed before the call returns")
        XCTAssertFalse(rig.source.isOpen)
        rig.observer.setLocked(false)
        XCTAssertTrue(rig.observer.isWatching, "it resumes on unlock")
        XCTAssertEqual(rig.source.startCount, 2)
        rig.observer.stop()

        // The whole store: a locked screen stops the camera, the microphone and the speaker, and tells the core.
        await rig.turnLinkOn()
        rig.source.see(1)
        await waitUntil("the microphone opens") { rig.capture.isRunning }
        rig.engine.holdPlayback()
        rig.audio.enqueue("A long sentence.")
        await waitUntil("Heron to speak") { rig.audio.isSpeaking }
        let stopsBefore = rig.source.stopCount
        rig.watcher.fire(locked: true)
        XCTAssertFalse(rig.observer.isWatching)
        XCTAssertEqual(rig.source.stopCount, stopsBefore + 1)
        XCTAssertFalse(rig.capture.isRunning)
        XCTAssertEqual(rig.listener.state, .paused)
        XCTAssertFalse(rig.audio.isSpeaking, "the speaker stops too")
        XCTAssertEqual(rig.store.status, .locked)
        await waitUntil("the core to be told") { preview.pauseRequests == [true] }
        rig.watcher.fire(locked: false)
        XCTAssertTrue(rig.observer.isWatching, "unlocking resumes the camera")
        XCTAssertEqual(rig.store.status, .watching)
        await waitUntil("the core to be told it is over") { preview.pauseRequests == [true, false] }
        // Locking and unlocking never switch Agent Link off.
        XCTAssertTrue(rig.store.isOn)
    }

    func test_presenceStopsOnPause() async throws {
        let preview = try await client()
        let rig = linkRig(preview)
        rig.observer.start()
        rig.observer.setPaused(true)
        XCTAssertFalse(rig.observer.isWatching)
        XCTAssertEqual(rig.source.stopCount, 1)
        rig.observer.setPaused(false)
        XCTAssertTrue(rig.observer.isWatching)
        rig.observer.stop()
        XCTAssertFalse(rig.source.isOpen, "switching off closes the camera")

        await rig.turnLinkOn()
        rig.source.see(1)
        await waitUntil("the microphone opens") { rig.capture.isRunning }
        await rig.store.setPaused(true)
        XCTAssertEqual(rig.store.status, .paused)
        XCTAssertFalse(rig.source.isOpen)
        XCTAssertFalse(rig.capture.isRunning)
        XCTAssertEqual(preview.pauseRequests, [true], "the core is told, so it speaks nothing first")
        await rig.store.setPaused(false)
        XCTAssertEqual(rig.store.status, .watching)
        XCTAssertTrue(rig.source.isOpen)
        XCTAssertEqual(preview.pauseRequests, [true, false])
        // A locked screen holds Pause's place: unlocking does not resume what the owner paused.
        await rig.store.setPaused(true)
        rig.watcher.fire(locked: true)
        rig.watcher.fire(locked: false)
        XCTAssertFalse(rig.source.isOpen)
        XCTAssertEqual(rig.store.status, .paused)
    }

    func test_presencePostsChangesAndHeartbeat() async throws {
        let preview = try await client()
        try await preview.setAgentLink(true)
        let rig = linkRig(preview)
        rig.observer.start()
        XCTAssertEqual(rig.source.rates, [1.0])
        rig.clock.now = 1_000
        rig.source.see(1)
        await waitUntil("the first count") { preview.presenceReports.count == 1 }
        XCTAssertEqual(rig.source.rates, [1.0, 2.0], "a change is watched closely for a while")
        // The same count a second later is not news, and the next change is.
        rig.clock.now = 2_000
        rig.source.see(1)
        rig.clock.now = 3_000
        rig.source.see(2)
        await waitUntil("the second face") { preview.presenceReports.count == 2 }
        // Five seconds on, an unchanged count is posted again: the heartbeat.
        rig.clock.now = 8_000
        rig.source.see(2)
        await waitUntil("the heartbeat") { preview.presenceReports.count == 3 }
        rig.clock.now = 9_000
        rig.source.see(0)
        await waitUntil("the empty desk") { preview.presenceReports.count == 4 }
        XCTAssertEqual(preview.presenceReports.map(\.faces), [1, 2, 2, 0], "the repeat at 2 s was not posted")
        XCTAssertTrue(preview.presenceReports.allSatisfy { $0.faceScore == nil && $0.enrollmentVersion == nil },
                      "nothing says whose face it is until the Mac can tell")
        rig.observer.stop()
    }

    func test_presenceHeartbeatNeverRepeatsACachedCount() async throws {
        let preview = try await client()
        try await preview.setAgentLink(true)
        let rig = linkRig(preview)
        rig.observer.start()
        rig.clock.now = 1_000
        rig.source.see(1)
        await waitUntil("the first count") { preview.presenceReports.count == 1 }
        // The camera hangs: no samples arrive, however much time passes, so nothing is posted and the core's 12-second rule
        // turns the desk absent.
        rig.clock.now = 60_000
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(preview.presenceReports.count, 1)
        // A sample from before the camera was closed is dropped when it finally arrives.
        let stale = rig.source.lastHandler
        rig.observer.setPaused(true)
        rig.observer.setPaused(false)
        stale?(7)
        rig.clock.now = 61_000
        rig.source.see(1)
        await waitUntil("a fresh count") { preview.presenceReports.count == 3 }
        XCTAssertEqual(preview.presenceReports.map(\.faces), [1, 0, 1], "closing the camera said nobody is there; the stale 7 was dropped")
        rig.observer.stop()
    }

    func test_closingCameraPostsNobodyPresent() async throws {
        let preview = try await client()
        try await preview.setAgentLink(true)
        let rig = linkRig(preview)
        rig.observer.start()
        rig.clock.now = 1_000
        rig.source.see(1)
        await waitUntil("the first count") { preview.presenceReports.count == 1 }
        // Pause, a locked screen and the switch all close the camera, and the core is told the desk is empty rather than
        // being left with the count from before.
        rig.observer.setPaused(true)
        await waitUntil("the empty desk after Pause") { preview.presenceReports.map(\.faces) == [1, 0] }
        rig.observer.setPaused(false)
        rig.clock.now = 2_000
        rig.source.see(2)
        await waitUntil("the second count") { preview.presenceReports.count == 3 }
        rig.observer.setLocked(true)
        await waitUntil("the empty desk after the lock") { preview.presenceReports.map(\.faces) == [1, 0, 2, 0] }
        rig.observer.stop()
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(preview.presenceReports.map(\.faces), [1, 0, 2, 0], "a camera that was already closed says nothing again")

        // A post still waiting its turn when the camera closes is dropped: only the empty desk goes out. The 1 is held in
        // flight so the 3 is certain to be queued behind it when the camera closes.
        let queued = try await client()
        try await queued.setAgentLink(true)
        queued.holdPresencePosts(true)
        let rig2 = linkRig(queued)
        rig2.observer.start()
        rig2.source.see(1)
        await waitUntil("the 1 counted") { rig2.observer.faces == 1 }
        rig2.source.see(3)
        await waitUntil("the 3 counted") { rig2.observer.faces == 3 }
        rig2.observer.setPaused(true)
        queued.holdPresencePosts(false)
        await waitUntil("the empty desk") { queued.presenceReports.count >= 2 }
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(queued.presenceReports.map(\.faces), [1, 0], "the 3 never left the Mac")
        // And the sample that was on its way when the camera closed counts for nothing.
        rig2.source.seeStale(5)
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(queued.presenceReports.map(\.faces), [1, 0])
    }

    func test_missingFramesCloseTheMic() async throws {
        let preview = try await client()
        let rig = linkRig(preview)
        await rig.turnLinkOn()
        rig.clock.now = 1_000
        rig.source.see(1)
        await waitUntil("the microphone opens") { rig.capture.isRunning }
        XCTAssertEqual(rig.store.status, .listening)
        // The frames stop coming and nothing says why. Less than three seconds on, nothing has changed.
        rig.clock.now = 3_999
        rig.store.tick()
        XCTAssertTrue(rig.capture.isRunning)
        XCTAssertTrue(rig.observer.isWatching)
        // Three seconds without a frame: nobody is seen, the camera is closed and the microphone with it.
        rig.clock.now = 4_000
        rig.store.tick()
        XCTAssertFalse(rig.observer.isWatching)
        XCTAssertFalse(rig.source.isOpen, "the camera that went quiet is closed")
        XCTAssertFalse(rig.capture.isRunning, "no frames, no microphone")
        XCTAssertEqual(rig.listener.state, .waiting)
        await waitUntil("the core to be told nobody is there") { preview.presenceReports.map(\.faces) == [1, 0] }

        // Five seconds later the camera is tried again, and a face brings the microphone back.
        rig.clock.now = 8_999
        rig.store.tick()
        XCTAssertEqual(rig.source.startCount, 1)
        rig.clock.now = 9_000
        rig.store.tick()
        XCTAssertEqual(rig.source.startCount, 2)
        XCTAssertTrue(rig.observer.isWatching)
        rig.source.see(1)
        await waitUntil("the microphone opens again") { rig.capture.isRunning }

        // Frames that keep coming are not silence: each one starts the three seconds again.
        rig.clock.now = 11_000
        rig.source.see(1)
        try await Task.sleep(nanoseconds: 50_000_000)
        rig.clock.now = 13_000
        rig.store.tick()
        XCTAssertTrue(rig.observer.isWatching, "the last frame was two seconds ago")
        // A camera that is paused is not tried again behind Pause's back.
        await rig.store.setPaused(true)
        rig.clock.now = 60_000
        rig.store.tick()
        XCTAssertFalse(rig.source.isOpen)
        XCTAssertEqual(rig.source.startCount, 2)
    }

    func test_cameraDisconnectStopsListening() async throws {
        let preview = try await client()
        let rig = linkRig(preview)
        await rig.turnLinkOn()
        rig.clock.now = 1_000
        rig.source.see(1)
        await waitUntil("the microphone opens") { rig.capture.isRunning }
        // The camera is unplugged, or another app takes it, or the session fails: the source says so.
        rig.source.lose()
        await waitUntil("the camera to be closed") { !rig.observer.isWatching }
        XCTAssertEqual(rig.source.stopCount, 1)
        XCTAssertFalse(rig.source.isOpen)
        XCTAssertFalse(rig.capture.isRunning, "nobody can be seen, so nothing is listened to")
        XCTAssertEqual(rig.listener.state, .waiting)
        XCTAssertNotNil(rig.observer.problem)
        await waitUntil("the core to be told nobody is there") { preview.presenceReports.map(\.faces) == [1, 0] }

        // While it is gone, trying again fails quietly and the microphone stays closed.
        rig.source.failure = PresenceSourceError("This Mac has no camera Heron can use.")
        rig.clock.now = 6_000
        rig.store.tick()
        XCTAssertFalse(rig.observer.isWatching)
        XCTAssertEqual(rig.observer.problem, "This Mac has no camera Heron can use.")
        XCTAssertFalse(rig.capture.isRunning)

        // Plugged back in: the next try opens it, and a face brings the microphone back.
        rig.source.failure = nil
        rig.clock.now = 10_999
        rig.store.tick()
        XCTAssertFalse(rig.observer.isWatching, "the next try is five seconds after the last one")
        rig.clock.now = 11_000
        rig.store.tick()
        XCTAssertTrue(rig.observer.isWatching)
        XCTAssertTrue(rig.source.isOpen)
        XCTAssertNil(rig.observer.problem)
        rig.source.see(1)
        await waitUntil("the microphone opens again") { rig.capture.isRunning }
    }

    func test_presenceSamplesSlowlyWhenTheKeyboardIsIdle() async throws {
        let preview = try await client()
        try await preview.setAgentLink(true)
        let rig = linkRig(preview)
        rig.idle.now = 601
        rig.observer.start()
        rig.clock.now = 1_000
        rig.source.see(1)
        await waitUntil("the count") { preview.presenceReports.count == 1 }
        XCTAssertEqual(rig.source.rates, [1.0], "ten minutes without input: the camera is closed, not slowed down")
        rig.idle.now = 0
        rig.clock.now = 6_000
        rig.observer.tick()
        rig.source.see(1)
        await waitUntil("the heartbeat") { preview.presenceReports.count == 2 }
        XCTAssertEqual(rig.source.rates, [1.0, 1.0, 2.0], "input brings the faster rate back, as the ten seconds after a change are not over")
        XCTAssertTrue(rig.source.isOpen, "and the camera stays open")
        rig.observer.stop()
    }

    func test_idleModeStopsContinuousCapture() async throws {
        let preview = try await client()
        try await preview.setAgentLink(true)
        let rig = linkRig(preview)
        rig.idle.now = 601
        rig.observer.start()
        XCTAssertEqual(rig.source.startCount, 1)
        rig.clock.now = 1_000
        rig.source.see(1)
        await waitUntil("the first frame") { preview.presenceReports.count == 1 }
        // Ten minutes without input: one frame was enough, and the session stops, so the camera light goes off.
        XCTAssertFalse(rig.source.isOpen)
        XCTAssertEqual(rig.source.stopCount, 1)
        XCTAssertTrue(rig.observer.isWatching, "the desk is still watched, a frame at a time")
        XCTAssertEqual(rig.observer.faces, 1)

        // It stays closed until five seconds are up.
        rig.clock.now = 5_999
        rig.observer.tick()
        XCTAssertEqual(rig.source.startCount, 1)
        XCTAssertFalse(rig.source.isOpen)
        rig.clock.now = 6_000
        rig.observer.tick()
        XCTAssertEqual(rig.source.startCount, 2, "start, grab one sample, stop")
        XCTAssertTrue(rig.source.isOpen)
        rig.source.see(1)
        await waitUntil("the second frame") { preview.presenceReports.count == 2 }
        XCTAssertFalse(rig.source.isOpen)
        XCTAssertEqual(rig.source.stopCount, 2)

        // A frame that never comes is a camera that went quiet, and the next try is later still.
        rig.clock.now = 11_000
        rig.observer.tick()
        XCTAssertEqual(rig.source.startCount, 3)
        rig.clock.now = 14_000
        rig.observer.tick()
        XCTAssertFalse(rig.observer.isWatching)
        XCTAssertEqual(rig.source.stopCount, 3)
        rig.clock.now = 19_000
        rig.observer.tick()
        XCTAssertEqual(rig.source.startCount, 4)
        rig.source.see(1)
        await waitUntil("the frame after the gap") { preview.presenceReports.map(\.faces) == [1, 1, 0, 1] }
        XCTAssertFalse(rig.source.isOpen)

        // Input: the next frame finds the owner back, and the camera goes on running.
        rig.idle.now = 0
        rig.clock.now = 24_000
        rig.observer.tick()
        rig.source.see(1)
        await waitUntil("the frame after input") { preview.presenceReports.count == 5 }
        XCTAssertTrue(rig.source.isOpen, "back to continuous capture")
        XCTAssertEqual(rig.source.startCount, 5)
        rig.observer.stop()
        XCTAssertFalse(rig.source.isOpen)
    }

    func test_presenceKeepsNoFrame() async throws {
        let preview = try await client()
        try await preview.setAgentLink(true)
        let rig = linkRig(preview)
        rig.observer.start()
        rig.source.see(1)
        await waitUntil("the count") { preview.presenceReports.count == 1 }
        // All the camera gives the observer is a count, and all the observer sends is that count.
        XCTAssertEqual(preview.presenceReports, [PreviewPresenceReport(faces: 1, faceScore: nil, enrollmentVersion: nil)])
        let body = CoreWire.presenceBody(faces: 1, faceScore: nil, enrollmentVersion: nil)
        XCTAssertEqual(Set(body.keys), ["faces", "face_score", "enrollment_version"])
        XCTAssertTrue(body["face_score"] is NSNull)
        XCTAssertTrue(body["enrollment_version"] is NSNull)
        XCTAssertEqual(CoreWire.presenceBody(faces: 1_000, faceScore: 0.5, enrollmentVersion: "v1")["faces"] as? Int, 255,
                       "the core takes at most 255 faces")
        // Nothing the observer holds can be a picture or audio.
        func holdsBytes(_ value: Any) -> Bool {
            value is Data || value is [UInt8] || value is [Float] || value is [Int16] || value is NSImage
        }
        for child in Mirror(reflecting: rig.observer).children {
            XCTAssertFalse(holdsBytes(child.value), "\(child.label ?? "?") holds bytes")
        }
        XCTAssertEqual(rig.observer.faces, 1)
        rig.observer.stop()
        XCTAssertNil(rig.observer.faces, "nothing is remembered once the camera is off")
    }

    func test_listenerIdleWhenNobodyPresent() async throws {
        let preview = try await client()
        let rig = linkRig(preview)
        rig.listener.start()
        XCTAssertEqual(rig.listener.state, .waiting)
        XCTAssertFalse(rig.capture.isRunning, "no face, no microphone")
        XCTAssertEqual(rig.capture.startCount, 0)
        rig.listener.tick()
        XCTAssertEqual(rig.capture.startCount, 0)

        rig.listener.setPresent(true)
        XCTAssertEqual(rig.listener.state, .listening)
        XCTAssertTrue(rig.capture.isRunning)
        XCTAssertTrue(rig.listener.isCapturing)

        // Someone who just left the frame is still heard for a few seconds; after that the microphone closes.
        rig.clock.now = 1_000
        rig.listener.setPresent(false)
        XCTAssertTrue(rig.capture.isRunning)
        rig.clock.now = 5_999
        rig.listener.tick()
        XCTAssertTrue(rig.capture.isRunning)
        rig.clock.now = 6_000
        rig.listener.tick()
        XCTAssertFalse(rig.capture.isRunning)
        XCTAssertEqual(rig.listener.state, .waiting)
        XCTAssertEqual(rig.capture.stopCount, 1)

        // Coming back opens it again at once.
        rig.listener.setPresent(true)
        XCTAssertTrue(rig.capture.isRunning)
        XCTAssertEqual(rig.capture.startCount, 2)
        rig.listener.stop()
        XCTAssertFalse(rig.capture.isRunning)
        XCTAssertEqual(rig.listener.state, .off)
    }

    func test_listenerPausesDuringCall() async throws {
        let preview = try await client()
        let rig = linkRig(preview)
        rig.listener.start()
        rig.listener.setPresent(true)
        XCTAssertTrue(rig.capture.isRunning)
        rig.calls.inCall = true
        rig.listener.tick()
        XCTAssertFalse(rig.capture.isRunning, "another app is capturing audio: a call is not transcribed")
        XCTAssertEqual(rig.listener.state, .pausedForCall)
        rig.calls.inCall = false
        rig.listener.tick()
        XCTAssertTrue(rig.capture.isRunning)
        XCTAssertEqual(rig.listener.state, .listening)
        XCTAssertEqual(rig.capture.startCount, 2)

        // Talk has the microphone while it is open, and gives it back.
        rig.listener.setTalkOpen(true)
        XCTAssertFalse(rig.capture.isRunning)
        XCTAssertEqual(rig.listener.state, .pausedForTalk)
        rig.listener.setTalkOpen(false)
        XCTAssertTrue(rig.capture.isRunning)

        // A Mac that can't say who is capturing audio can't rule out a call: it stays off, and says why.
        let blind = LinkRig(preview: preview, now: now)
        blind.calls.unavailable = "This version of macOS doesn't say which apps are using the microphone."
        blind.listener.start()
        blind.listener.setPresent(true)
        XCTAssertEqual(blind.listener.state, .unavailable("This version of macOS doesn't say which apps are using the microphone."))
        XCTAssertFalse(blind.capture.isRunning)
        XCTAssertEqual(blind.capture.startCount, 0)
    }

    func test_callStartedBetweenTicksBlocksPost() async throws {
        let preview = try await client()
        let rig = linkRig(preview)
        rig.listener.start()
        // A call starts after the last look and before the next tick: the microphone does not open for someone who walks up.
        rig.calls.inCall = true
        rig.listener.setPresent(true)
        XCTAssertEqual(rig.listener.state, .pausedForCall)
        XCTAssertFalse(rig.capture.isRunning)
        XCTAssertEqual(rig.capture.startCount, 0)

        // It ends, and listening starts. A second call starts while a phrase is being recognized: the phrase is not sent, and
        // the microphone closes without waiting for the tick.
        rig.calls.inCall = false
        rig.listener.tick()
        XCTAssertTrue(rig.capture.isRunning)
        rig.calls.inCall = true
        rig.capture.hear(HeardPhrase(words: "Heron, what's on today?"))
        await waitUntil("the microphone to close") { !rig.capture.isRunning }
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertTrue(preview.sentUtterances.isEmpty, "a call is not transcribed, not even one phrase of it")
        XCTAssertEqual(rig.listener.state, .pausedForCall)
        XCTAssertFalse(rig.listener.isCapturing)

        // With no call the same phrase goes through.
        rig.calls.inCall = false
        rig.listener.tick()
        rig.capture.hear(HeardPhrase(words: "Heron, what's on today?"))
        await waitUntil("the phrase to reach the core") { preview.sentUtterances.count == 1 }
    }

    func test_callDetectionIgnoresHeronsOwnInputAndOtherPlayback() {
        let heron = AudioProcess(pid: 10, bundleID: "app.heron.desktop", runningInput: true, runningOutput: true)
        XCTAssertFalse(CallDetection.inCall([heron], ownPID: 10), "Heron's own microphone is not a call")
        let other = AudioProcess(pid: 11, bundleID: "com.example.recorder", runningInput: true, runningOutput: false)
        XCTAssertTrue(CallDetection.inCall([heron, other], ownPID: 10), "anything else capturing audio is")
        let music = AudioProcess(pid: 12, bundleID: "com.apple.Music", runningInput: false, runningOutput: true)
        XCTAssertFalse(CallDetection.inCall([music], ownPID: 10), "music playing is not a call")
        let meter = AudioProcess(pid: 15, bundleID: "com.apple.MediaRemoteUIService", runningInput: true, runningOutput: false)
        XCTAssertFalse(CallDetection.inCall([music, meter], ownPID: 10), "macOS's moving bars beside a playing song are not a call")
        XCTAssertTrue(CallDetection.inCall([meter, other], ownPID: 10), "and they hide no other app that captures audio")
        let zoom = AudioProcess(pid: 13, bundleID: "us.zoom.xos", runningInput: false, runningOutput: true)
        XCTAssertTrue(CallDetection.inCall([zoom], ownPID: 10), "a call app playing audio with its microphone muted is")
        let helper = AudioProcess(pid: 14, bundleID: "com.microsoft.teams2.helper", runningInput: false, runningOutput: true)
        XCTAssertTrue(CallDetection.inCall([helper], ownPID: 10), "a helper process counts as its app")
        XCTAssertFalse(CallDetection.inCall([], ownPID: 10))
        for app in ["com.apple.FaceTime", "us.zoom.xos", "com.microsoft.teams", "Cisco-Systems.Spark", "com.tinyspeck.slackmacgap",
                    "com.hnc.Discord", "net.whatsapp.WhatsApp", "com.skype.skype"] {
            XCTAssertTrue(CallDetection.isCallApp(bundleID: app), app)
        }
        XCTAssertFalse(CallDetection.isCallApp(bundleID: "com.apple.Safari"), "a browser is not on the list")
        XCTAssertFalse(CallDetection.isCallApp(bundleID: nil))
    }

    // MARK: Google Meet (agent-link.md §6, step 3)

    func test_meetTabInBrowserPausesListener() async throws {
        let preview = try await client()
        let bench = MeetBench(preview: preview, now: now)
        let rig = bench.rig
        rig.listener.start()
        rig.listener.setPresent(true)
        XCTAssertTrue(rig.capture.isRunning)

        // Chrome plays audio (through a helper process), and one of its windows is a Meet call.
        bench.processes.all = [MeetBench.chrome()]
        bench.titles.byBundle = ["com.google.Chrome": ["Weekly sync - Google Meet"]]
        rig.listener.tick()
        XCTAssertFalse(rig.capture.isRunning, "a Meet call is not transcribed")
        XCTAssertEqual(rig.listener.state, .pausedForCall)
        XCTAssertEqual(bench.titles.reads, ["com.google.Chrome"], "the helper's windows are the browser's")

        // The tab moves on: listening comes back.
        bench.titles.byBundle = ["com.google.Chrome": ["Inbox - Mail"]]
        rig.listener.tick()
        XCTAssertTrue(rig.capture.isRunning)
        XCTAssertEqual(rig.listener.state, .listening)

        // Every browser on the list, and the address in any case.
        let address = FakeWindowTitles()
        address.fallback = ["MEET.GOOGLE.COM/abc-defg-hij"]
        for id in ["com.apple.Safari", "com.google.Chrome", "company.thebrowser.Browser", "com.microsoft.edgemac",
                   "com.brave.Browser", "org.mozilla.firefox", "com.google.Chrome.helper.Renderer"] {
            let process = AudioProcess(pid: 900_002, bundleID: id, runningInput: false, runningOutput: true)
            XCTAssertTrue(CallDetection.inCall([process], ownPID: 1, windowTitles: address), id)
        }
        XCTAssertTrue(CallDetection.namesGoogleMeet("GOOGLE MEET"))
        XCTAssertTrue(CallDetection.namesGoogleMeet("meet.google.com/xyz"))
    }

    func test_browserAudioWithoutMeetDoesNotPause() async throws {
        let preview = try await client()
        let bench = MeetBench(preview: preview, now: now)
        let rig = bench.rig
        rig.listener.start()
        rig.listener.setPresent(true)

        // A browser playing a video: no window names Google Meet.
        bench.processes.all = [MeetBench.chrome()]
        bench.titles.fallback = ["Lo-fi beats - YouTube", "Meeting notes", "Meet the team - Acme", "Google Docs"]
        rig.listener.tick()
        XCTAssertEqual(rig.listener.state, .listening)
        XCTAssertTrue(rig.capture.isRunning)
        XCTAssertEqual(rig.capture.startCount, 1, "the microphone never closed")
        XCTAssertFalse(CallDetection.namesGoogleMeet("Meet the team - Acme"), "'Meet' alone is not Google Meet")
        XCTAssertFalse(CallDetection.namesGoogleMeet("Google Calendar"), "'Google' alone is not Google Meet")

        // A Meet window in another browser is not this browser's call.
        bench.titles.byBundle = ["com.apple.Safari": ["Weekly sync - Google Meet"]]
        bench.titles.fallback = []
        rig.listener.tick()
        XCTAssertEqual(rig.listener.state, .listening)

        // A Meet tab with nothing playing from the browser: not a call that is heard, and no title is read for it.
        bench.titles.fallback = ["Weekly sync - Google Meet"]
        bench.processes.all = [MeetBench.chrome(playing: false)]
        let reads = bench.titles.reads.count
        rig.listener.tick()
        XCTAssertEqual(rig.listener.state, .listening)
        XCTAssertEqual(bench.titles.reads.count, reads)
    }

    func test_meetTitleInNonBrowserDoesNotCount() async throws {
        let preview = try await client()
        let bench = MeetBench(preview: preview, now: now)
        let rig = bench.rig
        rig.listener.start()
        rig.listener.setPresent(true)

        // Whatever app plays audio, its windows are only asked about when it is a browser.
        bench.titles.fallback = ["Google Meet - notes"]
        bench.processes.all = [
            AudioProcess(pid: 900_003, bundleID: "com.apple.Notes", runningInput: false, runningOutput: true),
            AudioProcess(pid: 900_004, bundleID: "com.google.ChromeRemoteDesktop", runningInput: false, runningOutput: true),
            AudioProcess(pid: 900_005, bundleID: nil, runningInput: false, runningOutput: true),
        ]
        rig.listener.tick()
        XCTAssertEqual(rig.listener.state, .listening)
        XCTAssertTrue(rig.capture.isRunning)
        XCTAssertTrue(bench.titles.reads.isEmpty, "no title of a non-browser is read")
        XCTAssertNil(CallDetection.browser(bundleID: "com.apple.Notes"))
        XCTAssertNil(CallDetection.browser(bundleID: "com.google.ChromeRemoteDesktop"))
        XCTAssertNil(CallDetection.browser(bundleID: nil))
        XCTAssertEqual(CallDetection.browser(bundleID: "com.google.chrome.helper"), "com.google.Chrome")
    }

    func test_safariWebKitAudioWithMeetPausesListener() async throws {
        let preview = try await client()
        let bench = MeetBench(preview: preview, now: now)
        let rig = bench.rig
        rig.listener.start()
        rig.listener.setPresent(true)
        XCTAssertTrue(rig.capture.isRunning)

        // Safari's sound comes from WebKit's GPU process, not from a process named Safari; its windows are Safari's.
        bench.processes.all = [AudioProcess(pid: 900_010, bundleID: "com.apple.WebKit.GPU", runningInput: false, runningOutput: true)]
        bench.titles.byBundle = ["com.apple.Safari": ["Weekly sync - Google Meet"]]
        rig.listener.tick()
        XCTAssertFalse(rig.capture.isRunning, "a Meet call in Safari is not transcribed")
        XCTAssertEqual(rig.listener.state, .pausedForCall)
        XCTAssertEqual(bench.titles.reads, ["com.apple.Safari"], "only Safari's windows are asked about")

        // The same sound with no Meet window is a video, and WebKit processes that are quiet are not asked about at all.
        bench.titles.byBundle = ["com.apple.Safari": ["Lo-fi beats - YouTube"]]
        rig.listener.tick()
        XCTAssertEqual(rig.listener.state, .listening)
        let reads = bench.titles.reads.count
        bench.processes.all = [AudioProcess(pid: 900_011, bundleID: "com.apple.WebKit.WebContent", runningInput: false, runningOutput: false)]
        bench.titles.byBundle = ["com.apple.Safari": ["Weekly sync - Google Meet"]]
        rig.listener.tick()
        XCTAssertEqual(rig.listener.state, .listening)
        XCTAssertEqual(bench.titles.reads.count, reads)

        // Firefox plays through its plugin container, and Meet in Chrome is not Firefox's call.
        bench.processes.all = [AudioProcess(pid: 900_012, bundleID: "org.mozilla.plugincontainer", runningInput: false, runningOutput: true)]
        bench.titles.byBundle = ["com.google.Chrome": ["Weekly sync - Google Meet"], "org.mozilla.firefox": ["Mozilla Firefox"]]
        rig.listener.tick()
        XCTAssertEqual(rig.listener.state, .listening)
        bench.titles.byBundle = ["org.mozilla.firefox": ["Weekly sync - Google Meet"]]
        rig.listener.tick()
        XCTAssertEqual(rig.listener.state, .pausedForCall)
        XCTAssertEqual(bench.titles.reads.last, "org.mozilla.firefox")

        XCTAssertEqual(CallDetection.browser(bundleID: "com.apple.WebKit.GPU"), "com.apple.Safari")
        XCTAssertEqual(CallDetection.browser(bundleID: "com.apple.WebKit.WebContent.Safari"), "com.apple.Safari")
        XCTAssertEqual(CallDetection.browser(bundleID: "org.mozilla.plugincontainer"), "org.mozilla.firefox")
        XCTAssertNil(CallDetection.browser(bundleID: "com.apple.webinspector"), "only WebKit's own processes stand for Safari")
    }

    func test_faceTimeConferenceDaemonIsACall() async throws {
        let preview = try await client()
        let bench = MeetBench(preview: preview, now: now)
        let rig = bench.rig
        rig.listener.start()
        rig.listener.setPresent(true)
        XCTAssertTrue(rig.capture.isRunning)

        // A FaceTime call plays from the conference daemon while the microphone is muted.
        bench.processes.all = [AudioProcess(pid: 900_020, bundleID: "com.apple.avconferenced", runningInput: false, runningOutput: true)]
        rig.listener.tick()
        XCTAssertFalse(rig.capture.isRunning)
        XCTAssertEqual(rig.listener.state, .pausedForCall)
        XCTAssertTrue(bench.titles.reads.isEmpty, "no window title is needed to know it is a call")

        // Idle, the daemon is not a call.
        bench.processes.all = [AudioProcess(pid: 900_020, bundleID: "com.apple.avconferenced", runningInput: false, runningOutput: false)]
        rig.listener.tick()
        XCTAssertEqual(rig.listener.state, .listening)
        XCTAssertTrue(CallDetection.isCallApp(bundleID: "com.apple.avconferenced"))
    }

    func test_meetCodeTitlePausesListener() async throws {
        let preview = try await client()
        let bench = MeetBench(preview: preview, now: now)
        let rig = bench.rig
        rig.listener.start()
        rig.listener.setPresent(true)

        // Once you are in a call, Meet names the tab "Meet - abc-defg-hij".
        bench.processes.all = [MeetBench.chrome()]
        bench.titles.byBundle = ["com.google.Chrome": ["Inbox - Mail", "Meet - abc-defg-hij"]]
        rig.listener.tick()
        XCTAssertFalse(rig.capture.isRunning, "a Meet call is not transcribed")
        XCTAssertEqual(rig.listener.state, .pausedForCall)
        bench.titles.byBundle = ["com.google.Chrome": ["Meet – abc-defg-hij"]]
        rig.listener.tick()
        XCTAssertEqual(rig.listener.state, .pausedForCall, "with an en dash too")
        bench.titles.byBundle = ["com.google.Chrome": ["Meet - Acme roadmap"]]
        rig.listener.tick()
        XCTAssertEqual(rig.listener.state, .listening, "'Meet - ' with no meeting code is not a call")

        for title in ["Meet - abc-defg-hij", "meet – ABC-DEFG-HIJ", "  Meet - abc-defg-hij - Google Chrome", "Meet - abc-defg-hij (1)"] {
            XCTAssertTrue(CallDetection.namesGoogleMeet(title), title)
        }
        for title in ["Meet - ", "Meet - abc-defg", "Meet - abcd-efgh-ijk", "Meet - abc-defg-hijk", "Meet - abc-defg-hi1",
                      "Meet abc-defg-hij", "Meeting - abc-defg-hij", "Meet the team - abc-defg-hij", "Notes: Meet - abc-defg-hij"] {
            XCTAssertFalse(CallDetection.namesGoogleMeet(title), title)
        }
    }

    func test_meetRuleOffWithoutScreenRecording() async throws {
        let preview = try await client()
        let bench = MeetBench(preview: preview, now: now)
        let rig = bench.rig
        // The owner says no to Screen Recording and yes to the rest: Agent Link runs.
        bench.permissions.refused = [.screenRecording]
        await rig.turnLinkOn()
        XCTAssertTrue(rig.store.isOn)
        XCTAssertTrue(rig.store.missingPermissions.isEmpty, "Screen Recording is not one of the permissions Agent Link needs")
        XCTAssertTrue(rig.store.screenRecordingOff)
        XCTAssertTrue(rig.source.isOpen)
        rig.source.see(1)
        await waitUntil("the microphone opens") { rig.capture.isRunning }

        // A Meet call in Chrome goes unnoticed, and no title is read.
        bench.processes.all = [MeetBench.chrome()]
        bench.titles.fallback = ["Weekly sync - Google Meet"]
        rig.store.tick()
        XCTAssertEqual(rig.listener.state, .listening)
        XCTAssertTrue(rig.capture.isRunning)
        XCTAssertTrue(bench.titles.reads.isEmpty)
        XCTAssertTrue(AgentLinkStore.meetRuleOffLine.contains("Screen Recording"))
        XCTAssertFalse(AgentLinkStore.meetRuleOffLine.contains("\n"), "Settings says it in one line")
        // Other call rules still hold without it.
        bench.processes.all = [AudioProcess(pid: 900_006, bundleID: "us.zoom.xos", runningInput: false, runningOutput: true)]
        rig.store.tick()
        XCTAssertEqual(rig.listener.state, .pausedForCall)

        // Allowing it in System Settings turns the rule on at the next look, without switching Agent Link again.
        bench.permissions.refused = []
        bench.processes.all = []
        rig.store.tick()
        XCTAssertTrue(rig.source.isOpen, "the camera comes back after the call")
        rig.source.see(1)
        await waitUntil("listening again: the Zoom call is over") { rig.listener.state == .listening }
        bench.processes.all = [MeetBench.chrome()]
        rig.store.tick()
        XCTAssertFalse(rig.store.screenRecordingOff)
        XCTAssertEqual(rig.listener.state, .pausedForCall)
        XCTAssertEqual(bench.titles.reads, ["com.google.Chrome"])

        // Off: no title is read any more.
        await rig.store.setSwitch(false)
        let reads = bench.titles.reads.count
        rig.store.tick()
        rig.listener.tick()
        XCTAssertEqual(bench.titles.reads.count, reads)
        XCTAssertFalse(rig.store.screenRecordingOff)
        XCTAssertEqual(rig.listener.state, .off)

        // At launch, with consent on record and Screen Recording refused: Agent Link starts again, with no prompt.
        try await preview.setAgentLink(true)
        let relaunch = MeetBench(preview: preview, now: now)
        relaunch.permissions.refused = [.screenRecording]
        relaunch.rig.defaults.set(true, forKey: AgentLinkStore.consentKey)
        await relaunch.rig.store.load()
        XCTAssertTrue(relaunch.rig.store.isOn)
        XCTAssertTrue(relaunch.rig.store.screenRecordingOff)
        XCTAssertTrue(relaunch.rig.store.missingPermissions.isEmpty)
        XCTAssertEqual(relaunch.permissions.requestCount, 0, "launch never asks")
    }

    func test_consentSheetListsScreenRecording() async throws {
        let lines = AgentLinkConsentView.lines(name: "Mango").joined(separator: " ")
        XCTAssertTrue(lines.contains("Screen Recording"))
        XCTAssertTrue(lines.contains("browser window titles"))
        XCTAssertTrue(lines.contains("Google Meet"))
        XCTAssertTrue(lines.contains("never captures the screen"))
        XCTAssertTrue(lines.contains("optional"))
        XCTAssertTrue(AgentLinkConsentView.promptLine.contains("Screen Recording"), "macOS's prompt is announced next to camera and microphone")
        XCTAssertEqual(LinkPermission.screenRecording.title, "Screen Recording")
        XCTAssertEqual(LinkPermission.screenRecording.settingsURL?.absoluteString.hasSuffix("Privacy_ScreenCapture"), true)
        XCTAssertFalse(LinkPermission.screenRecording.isRequired)
        for required in [LinkPermission.camera, .microphone, .speechRecognition] { XCTAssertTrue(required.isRequired) }

        // The sheet comes first, and the prompt only after Continue. Refusing the others still keeps Agent Link off.
        let preview = try await client()
        let bench = MeetBench(preview: preview, now: now)
        let rig = bench.rig
        bench.permissions.refused = [.camera, .screenRecording]
        await rig.store.setSwitch(true)
        XCTAssertTrue(rig.store.showsConsent)
        XCTAssertEqual(bench.permissions.requestCount, 0)
        await rig.store.confirmConsent()
        XCTAssertEqual(bench.permissions.requestCount, 1)
        XCTAssertFalse(rig.store.isOn)
        XCTAssertEqual(rig.store.missingPermissions, [.camera], "Screen Recording is not listed as missing")
    }

    func test_windowTitlesNeverLeaveTheMac() async throws {
        let preview = try await client()
        let bench = MeetBench(preview: preview, now: now)
        let rig = bench.rig
        await rig.turnLinkOn()
        rig.source.see(1)
        await waitUntil("the microphone opens") { rig.capture.isRunning }
        let marker = "Q3-layoff-plan-4711"
        bench.processes.all = [MeetBench.chrome()]
        bench.titles.fallback = ["\(marker) - Google Meet"]
        rig.store.tick()
        XCTAssertEqual(rig.listener.state, .pausedForCall, "the title was read, and compared")
        XCTAssertEqual(bench.titles.reads, ["com.google.Chrome"])

        // Nothing sent to the core, saved, or shown carries it.
        let core = try await preview.settings()
        let everything: [String] = [
            String(describing: preview.presenceReports), String(describing: preview.sentUtterances),
            String(describing: preview.speakRequests), String(describing: preview.playedReports),
            String(describing: preview.pauseRequests), String(describing: preview.muteRequests),
            String(describing: preview.sentMessages), String(describing: core),
            String(describing: rig.listener.state), rig.listener.sendError ?? "", rig.store.error ?? "",
            rig.store.statusText, rig.store.handsFreeNote ?? "", rig.store.screenRecordingOff.description,
            String(describing: rig.defaults.dictionaryRepresentation()),
        ]
        for text in everything { XCTAssertFalse(text.contains(marker), text) }

        // The code that reads titles has no way to write one down: no logging and no network in the files it lives in.
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<3 { root = root.deletingLastPathComponent() }
        for file in ["Sources/HeronUI/Voice/DeskListener.swift", "Sources/HeronUI/Stores/AgentLinkStore.swift"] {
            let source = try String(contentsOf: root.appendingPathComponent(file), encoding: .utf8)
            for banned in ["print(", "NSLog(", "Logger(", "os_log(", "URLSession", "UserDefaults.standard"] {
                XCTAssertFalse(source.contains(banned), "\(file) uses \(banned)")
            }
        }
    }

    func test_soundGateOpensAtSixtyPercentAndClosesAfterAPause() {
        var gate = SoundGate()
        XCTAssertNil(gate.feed(speechConfidence: 0.59, atMs: 0))
        XCTAssertFalse(gate.isOpen)
        XCTAssertEqual(gate.feed(speechConfidence: 0.6, atMs: 500), true)
        XCTAssertNil(gate.feed(speechConfidence: 0.9, atMs: 1_000), "already open")
        XCTAssertNil(gate.feed(speechConfidence: 0.1, atMs: 1_500), "a short pause does not close it")
        XCTAssertNil(gate.feed(speechConfidence: 0.7, atMs: 2_000))
        XCTAssertNil(gate.feed(speechConfidence: 0.1, atMs: 2_500))
        XCTAssertNil(gate.feed(speechConfidence: 0.1, atMs: 3_999))
        XCTAssertEqual(gate.feed(speechConfidence: 0.1, atMs: 4_000), false, "1.5 s of quiet closes it")
        XCTAssertFalse(gate.isOpen)
    }

    func test_listenerPostsFinalTranscripts() async throws {
        let preview = try await client()
        let rig = linkRig(preview)
        rig.listener.start()
        rig.listener.setPresent(true)
        rig.clock.now = 10_000
        rig.capture.hear(HeardPhrase(words: "  Heron, what's next?  ", startMs: 8_000))
        await waitUntil("the phrase to reach the core") { preview.sentUtterances.count == 1 }
        let turn = try XCTUnwrap(preview.sentUtterances.first)
        XCTAssertEqual(turn.utterance.text, "Heron, what's next?")
        XCTAssertEqual(turn.utterance.source, .desk)
        XCTAssertEqual(turn.utterance.startMs, 8_000)
        XCTAssertEqual(turn.utterance.endMs, 10_000)
        XCTAssertFalse(turn.utterance.heronSpeaking)
        XCTAssertNil(turn.utterance.lastPlaybackEndMs)
        XCTAssertNil(turn.sessionID, "a desk phrase never names the owner's conversation")
        XCTAssertTrue(preview.sentMessages.isEmpty, "hands-free speech never goes through chat.send")
        // No evidence goes with it yet, so the core takes it as outside content, in a session of its own.
        XCTAssertNil(CoreWire.utteranceBody(turn.utterance, sessionID: nil, agent: nil)["evidence"])
        // Words that come to nothing are not sent.
        rig.capture.hear(HeardPhrase(words: "   "))
        // A phrase heard while Heron is speaking says so.
        rig.engine.holdPlayback()
        rig.audio.enqueue("Something long to say.")
        await waitUntil("Heron to speak") { rig.audio.isSpeaking }
        rig.clock.now = 12_000
        rig.capture.hear(HeardPhrase(words: "heron wait", startMs: 11_500))
        await waitUntil("the second phrase") { preview.sentUtterances.count == 2 }
        XCTAssertTrue(try XCTUnwrap(preview.sentUtterances.last).utterance.heronSpeaking)
        rig.engine.releaseHeld()
        await waitUntil("Heron to finish") { !rig.audio.isSpeaking }
        // A phrase that finishes after the listener stepped aside is dropped, never sent. Heron's own voice has been quiet for
        // more than the echo margin by then, so the listener opens the microphone again.
        rig.listener.setPaused(true)
        rig.capture.hearStale(HeardPhrase(words: "too late"))
        rig.clock.now = 13_000
        rig.listener.setPaused(false)
        rig.capture.hear(HeardPhrase(words: "heron again", startMs: 12_500))
        await waitUntil("the phrase after Pause") { preview.sentUtterances.count == 3 }
        XCTAssertEqual(preview.sentUtterances.map(\.utterance.text), ["Heron, what's next?", "heron wait", "heron again"])
        XCTAssertNotNil(try XCTUnwrap(preview.sentUtterances.last).utterance.lastPlaybackEndMs, "it says when Heron last went quiet")
    }

    func test_spokenReplyToADeskPhraseIsRead() async throws {
        let preview = try await client()
        let rig = linkRig(preview)
        let model = AppModel(client: preview, audio: rig.audio, capture: FakeTalkCapture(), link: rig.store, now: { self.now })
        await rig.turnLinkOn()
        rig.source.see(1)
        await waitUntil("the microphone opens") { rig.capture.isRunning }
        let stream = preview.events(since: nil)
        rig.capture.hear(HeardPhrase(words: "Heron, what's on today?"))
        await waitUntil("a run to start") { preview.sentUtterances.count == 1 }
        for await event in stream {
            model.route(event)
            if case .runEnd = event.kind { break }
        }
        await waitUntil("the reply to be read") { !preview.speakRequests.isEmpty }
        await waitUntil("the desk session to be listed") { model.chat.heardAtDesk.first?.origin == "desk" }
    }

    func test_replyAfterLockIsNotReadAloud() async throws {
        let preview = try await client()
        let rig = linkRig(preview)
        let model = AppModel(client: preview, audio: rig.audio, capture: FakeTalkCapture(), link: rig.store, now: { self.now })
        await rig.turnLinkOn()
        rig.source.see(1)
        await waitUntil("the microphone opens") { rig.capture.isRunning }
        let stream = preview.events(since: nil)
        rig.capture.hear(HeardPhrase(words: "Heron, what's on today?"))
        await waitUntil("a run to start") { preview.sentUtterances.count == 1 }
        // The screen locks before the answer is in: it is shown, and not said.
        rig.watcher.fire(locked: true)
        await routeUntilRunEnds(stream, to: model)
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertTrue(preview.speakRequests.isEmpty, "a locked screen answers nothing")
        XCTAssertTrue(rig.engine.scheduled.isEmpty)

        // Nothing is wrong with the speaker: once the screen is unlocked, a spoken turn is read.
        rig.watcher.fire(locked: false)
        let next = preview.events(since: nil)
        await model.voice.apply("what's on my calendar", chat: model.chat)
        await routeUntilRunEnds(next, to: model)
        await waitUntil("the reply to be read") { !preview.speakRequests.isEmpty }
    }

    func test_replyAfterPauseIsNotReadAloud() async throws {
        let preview = try await client()
        let rig = linkRig(preview)
        let model = AppModel(client: preview, audio: rig.audio, capture: FakeTalkCapture(), link: rig.store, now: { self.now })
        await rig.turnLinkOn()
        rig.source.see(1)
        await waitUntil("the microphone opens") { rig.capture.isRunning }
        let stream = preview.events(since: nil)
        rig.capture.hear(HeardPhrase(words: "Heron, what's on today?"))
        await waitUntil("a run to start") { preview.sentUtterances.count == 1 }
        // The owner pauses Agent Link before the answer is in: the phrase heard at the desk is not answered aloud.
        await rig.store.setPaused(true)
        await routeUntilRunEnds(stream, to: model)
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertTrue(preview.speakRequests.isEmpty, "a desk phrase is not answered while Agent Link is paused")

        // Paused, Talk still answers (agent-link.md §5: "Talk only").
        let next = preview.events(since: nil)
        await model.voice.apply("what's on my calendar", chat: model.chat)
        await routeUntilRunEnds(next, to: model)
        await waitUntil("the Talk reply to be read") { !preview.speakRequests.isEmpty }
        await waitUntil("the Talk reply to finish") { !rig.audio.isSpeaking }

        // Switched off, it is the same: what was heard at the desk is not answered, and Talk is.
        await rig.store.setPaused(false)
        // The camera is new after Pause and Heron's own voice has been quiet for longer than the echo margin: the clock is
        // manual, so it moves on by hand, or the listener would still wait out the end of the Talk reply.
        rig.clock.now += 2_000
        rig.source.see(1)
        await waitUntil("the microphone opens again") { rig.capture.isRunning }
        let spoken = preview.speakRequests.count
        let desk = preview.sentUtterances.count
        let third = preview.events(since: nil)
        rig.capture.hear(HeardPhrase(words: "Heron, what's on today?"))
        await waitUntil("a second desk run to start") { preview.sentUtterances.count == desk + 1 }
        await rig.store.setSwitch(false)
        await routeUntilRunEnds(third, to: model)
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(preview.speakRequests.count, spoken, "Agent Link is off: a desk phrase is not answered aloud")
    }

    func test_menuShowsWatchingListeningSpeaking() async throws {
        let preview = try await client()
        let rig = linkRig(preview)
        XCTAssertEqual(rig.store.status, .off)
        XCTAssertEqual(rig.store.statusText, "Agent Link is off")
        await rig.turnLinkOn()
        XCTAssertEqual(rig.store.status, .watching, "the camera is on and nobody is there yet")
        XCTAssertEqual(rig.store.statusText, "Watching")
        rig.source.see(1)
        await waitUntil("the microphone opens") { rig.capture.isRunning }
        XCTAssertEqual(rig.store.status, .listening)
        XCTAssertEqual(rig.store.statusText, "Listening")
        rig.engine.holdPlayback()
        rig.audio.enqueue("Good morning.")
        await waitUntil("Heron to speak") { rig.audio.isSpeaking }
        XCTAssertEqual(rig.store.status, .speaking)
        XCTAssertEqual(rig.store.statusText, "Speaking")
        rig.engine.releaseHeld()
        await waitUntil("Heron to finish") { !rig.audio.isSpeaking }
        XCTAssertEqual(rig.store.status, .listening)
        // The menu bar icon says the same in words.
        XCTAssertEqual(MenuBarIcon.image(waiting: false, link: .watching).accessibilityDescription, "Heron, Agent Link watching")
        XCTAssertEqual(MenuBarIcon.image(waiting: false, link: .listening).accessibilityDescription, "Heron, Agent Link listening")
        XCTAssertEqual(MenuBarIcon.image(waiting: true, link: .speaking).accessibilityDescription, "Heron, waiting for you, Agent Link speaking")
        XCTAssertEqual(MenuBarIcon.image(waiting: false, link: .paused).accessibilityDescription, "Heron")
        XCTAssertEqual(MenuBarIcon.image(waiting: false).accessibilityDescription, "Heron")
        await rig.store.setPaused(true)
        XCTAssertEqual(rig.store.status, .paused)
        XCTAssertEqual(rig.store.statusText, "Paused")
    }

    func testFailedUnmuteKeepsTheMutedLineAndOffersRetry() async throws {
        let preview = try await client()
        let rig = linkRig(preview)
        await rig.turnLinkOn()
        await rig.store.notNow()
        let previous = try XCTUnwrap(rig.store.mutedUntil)
        preview.failWrites(with: .failed("offline"))
        await rig.store.clearNotNow()
        XCTAssertEqual(rig.store.mutedUntil, previous)
        XCTAssertNotNil(rig.store.mutedLine)
        XCTAssertNotNil(rig.store.muteError)
        XCTAssertFalse(rig.store.isUpdatingMute)
        preview.failWrites(with: nil)
        await rig.store.clearNotNow()
        XCTAssertNil(rig.store.mutedLine)
        XCTAssertNil(rig.store.muteError)
        XCTAssertNil(preview.mutedUntilMs)
    }

    func testFailedPauseSyncKeepsLocalPauseAndRetries() async throws {
        let preview = try await client()
        let rig = linkRig(preview)
        await rig.turnLinkOn()
        preview.failWrites(with: .failed("offline"))
        await rig.store.setPaused(true)
        XCTAssertTrue(rig.store.isPaused)
        XCTAssertNotNil(rig.store.pauseError)
        preview.failWrites(with: nil)
        await rig.store.tellCoreAboutPause()
        XCTAssertEqual(preview.pauseRequests, [true])
        XCTAssertNil(rig.store.pauseError)
    }

    func test_menuNotNowMutesOneHour() async throws {
        let preview = try await client()
        let rig = linkRig(preview)
        await rig.turnLinkOn()
        XCTAssertNil(rig.store.mutedLine)
        await rig.store.notNow()
        XCTAssertEqual(preview.muteRequests, [60])
        XCTAssertEqual(rig.store.mutedUntil, now.addingTimeInterval(3_600))
        XCTAssertEqual(preview.mutedUntilMs, 1_795_003_200_000 + 3_600_000)
        XCTAssertTrue(try XCTUnwrap(rig.store.mutedLine).hasPrefix("Muted until "))
        // An alert during the mute is not said; one after it is.
        rig.store.speak("Your meeting starts in 5 minutes.", seq: 1)
        await rig.store.clearNotNow()
        XCTAssertEqual(preview.muteRequests, [60, 0])
        XCTAssertNil(rig.store.mutedUntil)
        XCTAssertNil(rig.store.mutedLine)
        rig.store.speak("You have an urgent email.", seq: 2)
        await waitUntil("the second alert") { !preview.speakRequests.isEmpty }
        XCTAssertEqual(preview.speakRequests.map(\.text), ["You have an urgent email."])
    }

    func test_spokenNotNowMutesAndStopsPlayback() async throws {
        let preview = try await client()
        let rig = linkRig(preview)
        await rig.turnLinkOn()
        rig.source.see(1)
        await waitUntil("the microphone opens") { rig.capture.isRunning }
        rig.engine.holdPlayback()
        rig.audio.enqueue("Your meeting starts in 5 minutes.")
        await waitUntil("Heron to speak") { rig.audio.isSpeaking }
        rig.capture.hear(HeardPhrase(words: "Not now."))
        await waitUntil("the mute") { rig.store.mutedUntil != nil }
        XCTAssertEqual(rig.store.mutedUntil, now.addingTimeInterval(3_600), "the core's answer says when the mute ends")
        XCTAssertFalse(rig.audio.isSpeaking, "playback stopped")
    }

    func test_switchOffStopsCameraAndMic() async throws {
        let preview = try await client()
        let rig = linkRig(preview)
        // The consent sheet comes first, and macOS's prompts only after Continue.
        await rig.store.setSwitch(true)
        XCTAssertTrue(rig.store.showsConsent)
        XCTAssertEqual(rig.permissions.requestCount, 0)
        XCTAssertFalse(rig.store.isOn)
        XCTAssertEqual(rig.source.startCount, 0)
        rig.store.cancelConsent()
        XCTAssertFalse(rig.store.showsConsent)
        XCTAssertEqual(rig.permissions.requestCount, 0)
        await rig.store.setSwitch(true)
        await rig.store.confirmConsent()
        XCTAssertEqual(rig.permissions.requestCount, 1)
        XCTAssertTrue(rig.store.isOn)
        XCTAssertTrue(rig.defaults.bool(forKey: AgentLinkStore.consentKey))
        XCTAssertEqual(AgentLinkStore.consentKey, "observe_consent:agent_link:1")
        XCTAssertTrue(rig.defaults.bool(forKey: AgentLinkStore.headsUpsKey), "what the sheet says Heron tells is turned on, once")
        let core = try await preview.settings()
        XCTAssertTrue(core.agentLink)
        XCTAssertTrue(rig.source.isOpen)
        rig.source.see(1)
        await waitUntil("the microphone opens") { rig.capture.isRunning }

        await rig.store.setSwitch(false)
        XCTAssertFalse(rig.source.isOpen, "the camera is off")
        XCTAssertFalse(rig.capture.isRunning, "the microphone is off")
        XCTAssertFalse(rig.observer.isWatching)
        XCTAssertEqual(rig.listener.state, .off)
        XCTAssertFalse(rig.watcher.isWatching)
        XCTAssertFalse(rig.store.isOn)
        XCTAssertEqual(rig.store.status, .off)
        XCTAssertFalse(rig.defaults.bool(forKey: AgentLinkStore.consentKey), "turning it on again asks again")
        let off = try await preview.settings()
        XCTAssertFalse(off.agentLink)
        // Nothing the camera sees after that is posted.
        let posted = preview.presenceReports.count
        rig.source.seeStale(2)
        try await Task.sleep(nanoseconds: 30_000_000)
        XCTAssertEqual(preview.presenceReports.count, posted)
    }

    func test_switchStaysOffWhenMacOSRefusesAPermission() async throws {
        let preview = try await client()
        let rig = linkRig(preview)
        rig.permissions.refused = [.camera, .speechRecognition]
        await rig.store.setSwitch(true)
        await rig.store.confirmConsent()
        XCTAssertFalse(rig.store.isOn)
        XCTAssertEqual(rig.store.missingPermissions, [.camera, .speechRecognition])
        XCTAssertEqual(rig.store.missingPermissions.map(\.title), ["Camera", "Speech Recognition"])
        XCTAssertNotNil(LinkPermission.camera.settingsURL)
        let core = try await preview.settings()
        XCTAssertFalse(core.agentLink)
        XCTAssertEqual(rig.source.startCount, 0, "nothing was switched on")
        XCTAssertFalse(rig.defaults.bool(forKey: AgentLinkStore.consentKey))
        XCTAssertEqual(rig.watcher.startCount, 0)
        // Granting it in System Settings and trying again works.
        rig.permissions.refused = []
        await rig.store.setSwitch(true)
        await rig.store.confirmConsent()
        XCTAssertTrue(rig.store.isOn)
        XCTAssertTrue(rig.store.missingPermissions.isEmpty)
    }

    func test_launchRestartsAgentLinkOnlyWhenConsentAndPermissionsAreStillThere() async throws {
        let preview = try await client()
        try await preview.setAgentLink(true)
        let rig = linkRig(preview)
        // The core says it is on, but nothing was ever consented to on this Mac: it is switched off, and nothing opens.
        await rig.store.load()
        XCTAssertFalse(rig.store.isOn)
        XCTAssertEqual(rig.source.startCount, 0)
        let off = try await preview.settings()
        XCTAssertFalse(off.agentLink)
        // Consent is on record and macOS still allows everything: it starts again with no prompt.
        try await preview.setAgentLink(true)
        rig.defaults.set(true, forKey: AgentLinkStore.consentKey)
        await rig.store.load()
        XCTAssertTrue(rig.store.isOn)
        XCTAssertTrue(rig.source.isOpen)
        XCTAssertEqual(rig.permissions.requestCount, 0, "launch never asks")
        // Camera access was taken away in System Settings since: it is off, and Settings names what is missing.
        let revoked = linkRig(preview)
        try await preview.setAgentLink(true)
        revoked.defaults.set(true, forKey: AgentLinkStore.consentKey)
        revoked.permissions.refused = [.camera]
        await revoked.store.load()
        XCTAssertFalse(revoked.store.isOn)
        XCTAssertEqual(revoked.store.missingPermissions, [.camera])
        XCTAssertEqual(revoked.source.startCount, 0)
    }

    func test_urgentSendersAreSavedAndShown() async throws {
        let preview = try await client()
        let rig = linkRig(preview)
        let added = await rig.store.addUrgentSender("  Dana@Example.com ")
        XCTAssertTrue(added)
        XCTAssertEqual(rig.store.urgentSenders, ["dana@example.com"], "the core keeps them lowercase")
        let dup = await rig.store.addUrgentSender("dana@example.com")
        XCTAssertFalse(dup)
        XCTAssertEqual(rig.store.urgentError, "dana@example.com is already on the list.")
        let bad = await rig.store.addUrgentSender("not an address")
        XCTAssertFalse(bad)
        XCTAssertEqual(rig.store.urgentSenders, ["dana@example.com"])
        XCTAssertNotNil(rig.store.urgentError, "the core's sentence shows")
        await rig.store.removeUrgentSender("dana@example.com")
        XCTAssertTrue(rig.store.urgentSenders.isEmpty)
        XCTAssertNil(rig.store.urgentError)
        let core = try await preview.settings()
        XCTAssertEqual(core.urgentSenders, [])
    }

    func test_consentSheetSaysWhatIsUsedAndWhatIsKept() {
        let lines = AgentLinkConsentView.lines(name: "Mango").joined(separator: " ")
        XCTAssertTrue(lines.contains("camera"))
        XCTAssertTrue(lines.contains("microphone"))
        XCTAssertTrue(lines.contains("No audio is recorded"))
        XCTAssertTrue(lines.contains("No picture is kept"))
        XCTAssertTrue(lines.contains("Mango"))
        XCTAssertTrue(lines.contains("nothing you say can approve"))
        XCTAssertEqual(SettingsTab.agentLink.title, "Agent Link")
        XCTAssertTrue(SettingsTab.allCases.contains(.agentLink))
        XCTAssertEqual(AgentLinkStore.notEnrolledLine, "Not enrolled: Heron will ask before changing anything you say.")
    }

    func test_speakEventIsSpoken() async throws {
        let preview = try await client()
        let rig = linkRig(preview)
        let model = AppModel(client: preview, audio: rig.audio, capture: FakeTalkCapture(), link: rig.store, now: { self.now })
        await rig.turnLinkOn()
        let line = "Your meeting starts in 5 minutes."
        model.route(CoreEvent(seq: 5, kind: .speak(kind: "meeting", key: "meeting:a", text: line)))
        await waitUntil("the alert to be said") { preview.speakRequests.map(\.text) == [line] }
        XCTAssertNil(preview.speakRequests.first?.agent, "in Heron's own voice")
        // The same event again (a replay) is not said twice.
        model.route(CoreEvent(seq: 5, kind: .speak(kind: "meeting", key: "meeting:a", text: line)))
        model.route(CoreEvent(seq: 6, kind: .speak(kind: "urgent", key: "mail:1", text: "You have an urgent email.")))
        await waitUntil("the next alert") { preview.speakRequests.count == 2 }
        XCTAssertEqual(preview.speakRequests.map(\.text), [line, "You have an urgent email."])
        // While the screen is locked nothing is said.
        rig.watcher.fire(locked: true)
        model.route(CoreEvent(seq: 7, kind: .speak(kind: "brief", key: "brief:today", text: "Good morning.")))
        rig.watcher.fire(locked: false)
        model.route(CoreEvent(seq: 8, kind: .speak(kind: "brief", key: "brief:today", text: "Good morning, your brief is on screen.")))
        await waitUntil("the alert after unlock") { preview.speakRequests.count == 3 }
        XCTAssertEqual(preview.speakRequests.last?.text, "Good morning, your brief is on screen.")
        // A core that restarted numbers events from 1 again, and its alerts are said.
        model.route(CoreEvent(kind: .resync(oldest: 1)))
        model.route(CoreEvent(seq: 1, kind: .speak(kind: "meeting", key: "meeting:b", text: "Another one.")))
        await waitUntil("the alert after a restart") { preview.speakRequests.count == 4 }
        // Presence and speak events belong to no conversation: the avatar and the chat did not move.
        XCTAssertEqual(model.avatar.state, .idle)
        model.route(CoreEvent(seq: 9, kind: .presence(faces: 1, owner: false)))
        XCTAssertEqual(rig.store.deskPresence, AgentLinkStore.DeskPresence(faces: 1, owner: false))
        XCTAssertEqual(model.avatar.state, .idle)
    }

    func test_presenceEventDecoded() throws {
        let json = #"{"seq":9,"session_id":"","run_id":"","type":"presence","faces":2,"owner":false}"#
        let event = try XCTUnwrap(CoreWire.envelope(Data(json.utf8)).event)
        XCTAssertEqual(event.kind, .presence(faces: 2, owner: false))
        XCTAssertEqual(event.seq, 9)
        let owner = try XCTUnwrap(CoreWire.envelope(Data(#"{"seq":10,"type":"presence","faces":1,"owner":true}"#.utf8)).event)
        XCTAssertEqual(owner.kind, .presence(faces: 1, owner: true))
        let bare = try XCTUnwrap(CoreWire.envelope(Data(#"{"seq":11,"type":"presence","faces":0}"#.utf8)).event)
        XCTAssertEqual(bare.kind, .presence(faces: 0, owner: false), "a core that doesn't say is not claiming the owner")
        XCTAssertThrowsError(try CoreWire.envelope(Data(#"{"seq":12,"type":"presence"}"#.utf8)), "a presence event counts faces")
    }

    func test_speakEventDecoded() throws {
        let json = #"{"seq":3,"session_id":"","run_id":"","type":"speak","kind":"meeting","key":"meeting:a:1","text":"Your meeting starts in 5 minutes."}"#
        let event = try XCTUnwrap(CoreWire.envelope(Data(json.utf8)).event)
        XCTAssertEqual(event.kind, .speak(kind: "meeting", key: "meeting:a:1", text: "Your meeting starts in 5 minutes."))
        XCTAssertThrowsError(try CoreWire.envelope(Data(#"{"seq":4,"type":"speak","kind":"brief","key":"brief:today"}"#.utf8)), "an alert has words")
        // The notification a core sends with its kind and priority; one that doesn't is `other` and `normal`.
        let note = try XCTUnwrap(CoreWire.envelope(Data(#"{"seq":5,"type":"notification","title":"Mail","body":"Dana","kind":"urgent","priority":"high"}"#.utf8)).event)
        XCTAssertEqual(note.kind, .notification(title: "Mail", body: "Dana", kind: "urgent", priority: "high"))
        let plain = try XCTUnwrap(CoreWire.envelope(Data(#"{"seq":6,"type":"notification","title":"Done"}"#.utf8)).event)
        XCTAssertEqual(plain.kind, .notification(title: "Done", body: ""))
        // The settings the switch and the senders live in.
        let base = #""workspace":"/w","mode":"ask","rule_notices":[],"allow_unattended_subscription":false"#
        let on = try CoreWire.settings(Data(("{" + base + #","agent_link":true,"urgent_senders":["dana@example.com"]}"#).utf8))
        XCTAssertTrue(on.agentLink)
        XCTAssertEqual(on.urgentSenders, ["dana@example.com"])
        let older = try CoreWire.settings(Data(("{" + base + "}").utf8))
        XCTAssertFalse(older.agentLink)
        XCTAssertEqual(older.urgentSenders, [])
    }
}

/// Everything around one `AgentLinkStore`, faked: no camera, no microphone, no macOS prompt, no screen-lock observer and no
/// timer. `ManualClock` is the host clock all of it shares.
@MainActor
final class LinkRig {
    let preview: PreviewCoreClient
    let source: FakePresenceSource
    let capture: FakeDeskCapture
    let calls: FakeCallDetector
    let permissions: FakePermissions
    let watcher: FakeSessionWatcher
    let mac: FakeMacInUse
    let engine: FakePlaybackEngine
    let clock: ManualClock
    /// Seconds without keyboard or mouse input.
    let idle: ManualClock
    let defaults: UserDefaults
    let audio: AudioOut
    let observer: PresenceObserver
    let listener: DeskListener
    let store: AgentLinkStore

    /// - Parameters:
    ///   - detector: stands in for `calls` when a test wants the real call rules over fake processes and window titles.
    ///   - permissions: the fake macOS prompts, when the detector needs the same one for its Screen Recording check.
    init(preview: PreviewCoreClient, now: Date, detector: (any CallDetecting)? = nil, permissions: FakePermissions = FakePermissions(),
         clock: ManualClock = ManualClock(1_000), identity: IdentityStore? = nil) {
        let engine = FakePlaybackEngine()
        let idle = ManualClock(0)
        let source = FakePresenceSource()
        let capture = FakeDeskCapture()
        let calls = FakeCallDetector()
        let watcher = FakeSessionWatcher()
        let mac = FakeMacInUse()
        let audio = AudioOut(client: preview, engine: engine, system: FakeSystemVoice(), clock: { clock.now })
        let observer = PresenceObserver(source: source, client: preview, clock: { clock.now }, idleSeconds: { Double(idle.now) })
        let listener = DeskListener(capture: capture, calls: detector ?? calls, client: preview, clock: { clock.now })
        let defaults = TestDefaults.make()
        self.preview = preview
        self.engine = engine
        self.clock = clock
        self.idle = idle
        self.source = source
        self.capture = capture
        self.calls = calls
        self.permissions = permissions
        self.watcher = watcher
        self.mac = mac
        self.audio = audio
        self.observer = observer
        self.listener = listener
        self.defaults = defaults
        store = AgentLinkStore(client: preview, observer: observer, listener: listener, audio: audio, permissions: permissions,
                               watcher: watcher, mac: mac, identity: identity, defaults: defaults, now: { now }, tickEvery: nil)
    }

    /// The switch on, through the consent sheet and macOS's (fake) prompts, as the owner does it.
    func turnLinkOn(file: StaticString = #filePath, line: UInt = #line) async {
        await store.setSwitch(true)
        XCTAssertTrue(store.showsConsent, "the consent sheet comes first", file: file, line: line)
        await store.confirmConsent()
        XCTAssertTrue(store.isOn, "Agent Link is on", file: file, line: line)
    }
}

/// The real call rules over fake Core Audio processes and fake window titles, with the fake macOS prompts answering the
/// Screen Recording check: no process list, window or permission of this Mac is read.
@MainActor
final class MeetBench {
    let processes: FakeAudioProcessList
    let titles: FakeWindowTitles
    let permissions: FakePermissions
    let rig: LinkRig

    init(preview: PreviewCoreClient, now: Date) {
        let processes = FakeAudioProcessList()
        let titles = FakeWindowTitles()
        let permissions = FakePermissions()
        self.processes = processes
        self.titles = titles
        self.permissions = permissions
        rig = LinkRig(preview: preview, now: now,
                      detector: CoreAudioCallDetector(list: processes, titles: titles, screenRecording: permissions),
                      permissions: permissions)
    }

    /// A helper process of Chrome, as Core Audio lists the one that plays a tab's sound.
    static func chrome(playing: Bool = true) -> AudioProcess {
        AudioProcess(pid: 900_001, bundleID: "com.google.Chrome.helper", runningInput: false, runningOutput: playing)
    }
}

/// The camera, counting faces: `see` is a frame with that many in it. It keeps no frame because it has none.
final class FakePresenceSource: PresenceSource, @unchecked Sendable {
    private let lock = NSLock()
    private var handler: (@Sendable (Int?) -> Void)?
    private var everHandler: (@Sendable (Int?) -> Void)?
    private var starts = 0
    private var stops = 0
    private var rateLog: [Double] = []
    var failure: PresenceSourceError?

    var startCount: Int { lock.withLock { starts } }
    var stopCount: Int { lock.withLock { stops } }
    /// The rate asked for at each start and each change.
    var rates: [Double] { lock.withLock { rateLog } }
    var isOpen: Bool { lock.withLock { handler != nil } }
    /// The newest callback the observer gave, still held after the camera closed.
    var lastHandler: (@Sendable (Int?) -> Void)? { lock.withLock { everHandler } }

    func start(framesPerSecond: Double, onFaces: @escaping @Sendable (Int?) -> Void) throws {
        if let failure { throw failure }
        lock.withLock {
            starts += 1
            handler = onFaces
            everHandler = onFaces
            rateLog.append(framesPerSecond)
        }
    }

    func setRate(framesPerSecond: Double) { lock.withLock { rateLog.append(framesPerSecond) } }

    func stop() {
        lock.withLock {
            stops += 1
            handler = nil
        }
    }

    /// A frame with `faces` in it, while the camera is open.
    func see(_ faces: Int) { lock.withLock { handler }?(faces) }

    /// The camera stopped by itself (an error, an interruption, the device unplugged): the source says so. It stays open until
    /// the observer closes it, as a real session does.
    func lose() { lock.withLock { handler }?(nil) }

    /// A frame that was already on its way when the camera closed.
    func seeStale(_ faces: Int) { lock.withLock { everHandler }?(faces) }
}

/// The microphone and the recognizer: `hear` is a final phrase while it is open.
final class FakeDeskCapture: DeskCapture, @unchecked Sendable {
    private let lock = NSLock()
    private var handler: (@Sendable (HeardPhrase) -> Void)?
    private var everHandler: (@Sendable (HeardPhrase) -> Void)?
    private var starts = 0
    private var stops = 0
    private var stale = false

    /// The microphones changed. Opening it again settles that.
    var needsReopening: Bool {
        get { lock.withLock { stale } }
        set { lock.withLock { stale = newValue } }
    }

    var isRunning: Bool { lock.withLock { handler != nil } }
    var startCount: Int { lock.withLock { starts } }
    var stopCount: Int { lock.withLock { stops } }

    private var problem: (@Sendable (String) -> Void)?
    /// The classifier or the recognizer failed for good.
    func fail(_ why: String) { lock.withLock { problem }?(why) }

    func start(onPhrase: @escaping @Sendable (HeardPhrase) -> Void, onProblem: @escaping @Sendable (String) -> Void) throws {
        try start(onPhrase: onPhrase)
        lock.withLock { problem = onProblem }
    }

    func start(onPhrase: @escaping @Sendable (HeardPhrase) -> Void) throws {
        lock.withLock {
            starts += 1
            stale = false
            handler = onPhrase
            everHandler = onPhrase
        }
    }

    func stop() {
        lock.withLock {
            stops += 1
            handler = nil
        }
    }

    private var names: [String] = []
    var expected: [String] { lock.withLock { names } }
    func expect(names: [String]) { lock.withLock { self.names = names } }

    func hear(_ phrase: HeardPhrase) { lock.withLock { handler }?(phrase) }

    /// A phrase the recognizer finished after the microphone had closed.
    func hearStale(_ phrase: HeardPhrase) { lock.withLock { everHandler }?(phrase) }
}

/// What other apps do with the speakers and the camera, as the test says it is.
final class FakeMacInUse: MacInUse, @unchecked Sendable {
    private let lock = NSLock()
    private var sound: Bool? = false
    private var camera = false

    var playing: Bool? {
        get { lock.withLock { sound } }
        set { lock.withLock { sound = newValue } }
    }

    var cameraTaken: Bool {
        get { lock.withLock { camera } }
        set { lock.withLock { camera = newValue } }
    }

    func soundIsPlaying() -> Bool? { playing }
    func cameraIsTaken(heronHasIt: Bool) -> Bool { cameraTaken }
}

final class FakeCallDetector: CallDetecting, @unchecked Sendable {
    private let lock = NSLock()
    private var call = false
    private var reason: String?

    var inCall: Bool {
        get { lock.withLock { call } }
        set { lock.withLock { call = newValue } }
    }

    var unavailable: String? {
        get { lock.withLock { reason } }
        set { lock.withLock { reason = newValue } }
    }

    var unavailableReason: String? { unavailable }
    func callInProgress() -> Bool { inCall }
}

/// Core Audio's process list, as the test says it is.
final class FakeAudioProcessList: AudioProcessListing, @unchecked Sendable {
    private let lock = NSLock()
    private var list: [AudioProcess]? = []

    var all: [AudioProcess]? {
        get { lock.withLock { list } }
        set { lock.withLock { list = newValue } }
    }

    func processes() -> [AudioProcess]? { all }
}

/// Window titles, as the test says they are: `byBundle` for one browser, `fallback` for any other. It remembers who asked,
/// so a test can see that nothing was read when it should not have been. It reads no real window.
final class FakeWindowTitles: WindowTitleSource, @unchecked Sendable {
    private let lock = NSLock()
    private var byBundleID: [String: [String]] = [:]
    private var anyTitles: [String] = []
    private var asked: [String] = []

    var byBundle: [String: [String]] {
        get { lock.withLock { byBundleID } }
        set { lock.withLock { byBundleID = newValue } }
    }

    var fallback: [String] {
        get { lock.withLock { anyTitles } }
        set { lock.withLock { anyTitles = newValue } }
    }

    /// The browser id of every read, in order.
    var reads: [String] { lock.withLock { asked } }

    func onScreenTitles(ownerPID: Int32, bundleID: String) -> [String] {
        lock.withLock {
            asked.append(bundleID)
            return byBundleID[bundleID] ?? anyTitles
        }
    }
}

/// macOS's prompts, answered without asking: `refused` is what the owner says no to.
final class FakePermissions: AgentLinkPermissions, @unchecked Sendable {
    private let lock = NSLock()
    private var denied: [LinkPermission] = []
    private var asked = 0

    var refused: [LinkPermission] {
        get { lock.withLock { denied } }
        set { lock.withLock { denied = newValue } }
    }

    /// How many times macOS's prompts were shown.
    var requestCount: Int { lock.withLock { asked } }

    func missing() -> [LinkPermission] { refused }

    var screenRecordingGranted: Bool { !refused.contains(.screenRecording) }

    func request() async -> [LinkPermission] {
        lock.withLock { asked += 1 }
        return refused
    }
}

/// The screen lock: `fire` is the Mac locking or unlocking.
@MainActor
final class FakeSessionWatcher: SessionWatching {
    private var handler: (@MainActor (Bool) -> Void)?
    private(set) var startCount = 0
    var isWatching: Bool { handler != nil }

    func start(onLockChange: @escaping @MainActor (Bool) -> Void) {
        startCount += 1
        handler = onLockChange
    }

    func stop() { handler = nil }

    func fire(locked: Bool) { handler?(locked) }
}

/// A speaker that plays nothing. It records what it was asked to play, and finishes each buffer at once, unless
/// `holdPlayback` says to keep them until `releaseHeld()` or `stop()`.
final class FakePlaybackEngine: PlaybackEngine, @unchecked Sendable {
    private let lock = NSLock()
    private var buffers: [[Float]] = []
    private var held: [@Sendable (Bool) -> Void] = []
    private var holding = false
    private var startCount = 0
    private var stopCount = 0
    private var idleCount = 0

    var scheduled: [[Float]] { lock.withLock { buffers } }
    var starts: Int { lock.withLock { startCount } }
    var stops: Int { lock.withLock { stopCount } }
    var idles: Int { lock.withLock { idleCount } }

    func holdPlayback() { lock.withLock { holding = true } }

    /// Plays out what is held, as if it had finished.
    func releaseHeld() {
        let callbacks = lock.withLock { () -> [@Sendable (Bool) -> Void] in
            holding = false
            defer { held.removeAll() }
            return held
        }
        callbacks.forEach { $0(true) }
    }

    func start() throws { lock.withLock { startCount += 1 } }

    func schedule(_ samples: [Float], finished: @escaping @Sendable (Bool) -> Void) {
        let hold = lock.withLock { () -> Bool in
            buffers.append(samples)
            if holding { held.append(finished) }
            return holding
        }
        if !hold { finished(true) }
    }

    func stop() {
        let callbacks = lock.withLock { () -> [@Sendable (Bool) -> Void] in
            stopCount += 1
            defer { held.removeAll() }
            return held
        }
        callbacks.forEach { $0(false) }
    }

    func idle() { lock.withLock { idleCount += 1 } }
}

/// The Mac's voice, as samples: it records what it was asked to say and plays nothing.
final class FakeSystemVoice: SystemVoiceRendering, @unchecked Sendable {
    private let lock = NSLock()
    private var texts: [String] = []
    private let samples: [Float]

    init(samples: [Float] = [0.5, -0.5]) { self.samples = samples }

    var rendered: [String] { lock.withLock { texts } }

    func render(_ text: String) async throws -> [Float] {
        lock.withLock { texts.append(text) }
        return samples
    }
}

/// A clock that reads 1000, 2000, 3000 … each time it is read.
final class ManualClock: @unchecked Sendable {
    private let lock = NSLock()
    private var ms: Int64

    init(_ ms: Int64) { self.ms = ms }

    var now: Int64 {
        get { lock.withLock { ms } }
        set { lock.withLock { ms = newValue } }
    }
}

final class TickingClock: @unchecked Sendable {
    private let lock = NSLock()
    private var ticks: Int64 = 0

    func next() -> Int64 {
        lock.withLock {
            ticks += 1_000
            return ticks
        }
    }
}
