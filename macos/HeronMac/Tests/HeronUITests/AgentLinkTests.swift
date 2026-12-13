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
        // Each sentence is its own request, so each has its own span.
        await out.speak("One. Two.")
        XCTAssertEqual(preview.speakRequests.map(\.text), ["Good morning.", "One.", "Two."])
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
        // An answer to something said is always read.
        await model.voice.apply("what's on my calendar", chat: model.chat)
        await waitUntil("the spoken answer to be read") { engine.scheduled.count >= 1 }
        XCTAssertTrue(preview.speakRequests.first?.text.contains("three events") ?? false)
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
