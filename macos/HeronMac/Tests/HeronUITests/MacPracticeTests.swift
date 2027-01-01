import AppKit
import HeronAvatar
import HeronPractice
import SwiftUI
import XCTest
@testable import HeronCore
@testable import HeronUI

@MainActor
final class MacPracticeTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_798_100_000)

    override func tearDown() {
        TestDefaults.removeAll()
        super.tearDown()
    }

    nonisolated private static let room = #"{"kinds":[{"id":"interview","title":"Interview","ask":"What is the job?","example":"Designer."},{"id":"pitch","title":"Pitch","ask":"What are you pitching, and to whom?","example":"An app."},{"id":"hard_talk","title":"Hard talk","ask":"What do you need to say, and to whom?","example":"A raise."}],"people":[{"id":"maple","name":"Maple","manner":"Kind and patient. Good for a first try.","voice":{"engine":"kokoro","voice_id":"bf_emma"},"look":{"body":"bear","color":"clay","outfit":"cream","wear":"scarf"}},{"id":"quill","name":"Quill","manner":"Precise. Wants numbers and examples.","voice":{"engine":"kokoro","voice_id":"bm_george"},"look":{"body":"owl","outfit":"reed","glasses":"round","wear":"bowtie"}}],"practices":[{"id":"p0","kind":"pitch","person":"maple","about":"An app","minutes":5,"started_at":1798000000,"ended_at":1798000300,"has_feedback":true,"headline":"You got to the point quickly."}]}"#

    nonisolated private static func practice(_ lines: [(Bool, String)], startedAt: Int = 1_798_100_000, feedback: String = "null") -> Data {
        let said = lines.map { #"{"you":\#($0.0),"text":"\#($0.1)"}"# }.joined(separator: ",")
        return Data(#"{"id":"p1","kind":"interview","person":"quill","about":"A design job","minutes":10,"started_at":\#(startedAt),"ended_at":null,"lines":[\#(said)],"feedback":\#(feedback),"rubric":{"earned":0,"possible":1,"criteria":[{"id":"answer","title":"Explain how","met":false,"tip":"What did you do?","evidence":null}]},"numbers":{"your_words":11,"your_share":68,"longest_answer":10,"questions":1,"hedges":3,"cut_in":1}}"#.utf8)
    }

    nonisolated private static let feedback = #"{"summary":"You were clear about what you did, and vague about the result.","good":[{"quote":"I led a team of nine.","note":"A plain fact with a number.","instead":""}],"better":[{"quote":"It went pretty well, I think.","note":"The result is missing.","instead":"We shipped in June, and [your result]."}],"next":"End each answer with what changed because of you."}"#

    private final class Log: @unchecked Sendable {
        private let lock = NSLock()
        private var requests: [PracticeRequest] = []
        func add(_ request: PracticeRequest) { lock.withLock { requests.append(request) } }
        var all: [PracticeRequest] { lock.withLock { requests } }
        var said: [PracticeRequest] { all.filter { if case .say = $0 { true } else { false } } }
    }

    @MainActor private struct Room {
        var model: AppModel
        var preview: PreviewCoreClient
        var capture: FakeTalkCapture
        var speaker: FakePlaybackEngine
        var log: Log
        var store: PracticeStore { model.practice }
    }

    private func open(startedAt: Int = 1_798_100_000, watcher: FakeSessionWatcher? = nil, answer: (@Sendable (PracticeRequest) async throws -> Data?)? = nil) async -> Room {
        let preview = PreviewCoreClient(endpoint: CoreEndpoint(port: 1, token: "t", backgroundOwner: true, version: "test"), now: now)
        let log = Log()
        preview.interceptPractice { request in
            log.add(request)
            if let data = try await answer?(request) { return data }
            switch request {
            case .room: return Data(Self.room.utf8)
            case .start: return Self.practice([(false, "Hi, I'm Quill.")], startedAt: startedAt)
            case let .say(_, text, _, _, _, _): return Self.practice([(false, "Hi, I'm Quill."), (true, text), (false, "How many people?")], startedAt: startedAt)
            case .one, .finish: return Self.practice([(false, "Hi, I'm Quill."), (true, "I led a team of nine. It went pretty well, I think.")], feedback: Self.feedback)
            case .prep, .compare, .cardReply: throw URLError(.unsupportedURL)
            case .delete, .discardEmpty: return Data()
            }
        }
        let capture = FakeTalkCapture(), speaker = FakePlaybackEngine()
        let audio = AudioOut(client: preview, engine: speaker, system: FakeSystemVoice())
        let model = AppModel(client: preview, preferences: DisplayPreferences(defaults: TestDefaults.make()), audio: audio, capture: capture, voiceWatcher: watcher, now: { self.now })
        await model.practice.load()
        model.practice.personID = "quill"
        model.practice.about = "A design job"
        return Room(model: model, preview: preview, capture: capture, speaker: speaker, log: log)
    }

    private func waitUntil(_ what: String, file: StaticString = #filePath, line: UInt = #line, _ condition: () -> Bool) async {
        for _ in 0..<5_000 {
            if condition() { return }
            try? await Task.sleep(nanoseconds: 2_000_000)
        }
        XCTFail("Timed out waiting for \(what)", file: file, line: line)
    }

    func testPracticeShortcutNavigatesWithoutStartingAModelOrVoiceSession() async {
        let room = await open()
        let activity = room.log.all
        room.model.showsRiskNoticeSheet = true
        XCTAssertFalse(room.model.requestPracticeShortcut())
        room.model.showsRiskNoticeSheet = false
        XCTAssertTrue(room.model.requestPracticeShortcut())
        XCTAssertEqual(room.model.selection, .practice)
        XCTAssertEqual(room.log.all, activity)
        XCTAssertFalse(room.store.isActive)
        XCTAssertFalse(room.model.voice.microphoneIsOn)
        XCTAssertTrue(room.preview.speakRequests.isEmpty)
    }

    func test_theCharacterSpeaksInItsOwnVoiceAndHearsWholeAnswers() async {
        let room = await open()
        await room.store.start(.voice)
        XCTAssertTrue(room.store.isOn)
        await waitUntil("the hello") { room.preview.speakRequests.contains { $0.text == "Hi, I'm Quill." } && !room.model.audio.isSpeaking }
        XCTAssertEqual(room.preview.speakRequests.last?.voice, AgentVoice(engine: "kokoro", voiceID: "bm_george"))
        room.capture.hear(HeardPhrase(words: "I led a team."))
        await waitUntil("the first part") { room.store.pending == "I led a team." }
        room.capture.hearSoFar("It had")
        await waitUntil("the second part") { room.store.hearing == "It had" }
        room.capture.hear(HeardPhrase(words: "It had nine people."))
        await waitUntil("the answer") { !room.log.said.isEmpty && room.store.pending.isEmpty }
        guard case let .say("p1", "I led a team. It had nine people.", 1, false, turn, _)? = room.log.said.first else {
            return XCTFail("Both phrases must travel together")
        }
        XCTAssertNotNil(UUID(uuidString: turn))
        XCTAssertEqual(room.log.said.count, 1)
        XCTAssertTrue(room.preview.sentUtterances.isEmpty, "no agent hears any of it")
        XCTAssertFalse(room.model.call.isOn)
        await waitUntil("the question") { room.preview.speakRequests.contains { $0.text == "How many people?" } }
        await room.store.end()
    }

    func test_cuttingInStopsTheCharacterAndANodDoesNot() async {
        let room = await open()
        room.speaker.holdPlayback()
        await room.store.start(.voice)
        await waitUntil("the hello") { room.model.audio.saying != nil }
        room.capture.hear(HeardPhrase(words: "Yeah"))
        room.capture.hearSoFar("yeah")
        await Task.yield()
        XCTAssertTrue(room.model.audio.isSpeaking)
        XCTAssertEqual(room.store.pending, "")
        room.capture.hearSoFar("yeah but listen")
        await waitUntil("silence") { !room.model.audio.isSpeaking }
        room.capture.hear(HeardPhrase(words: "Yeah but listen"))
        await waitUntil("the phrase") { room.log.said.count == 1 }
        guard case .say("p1", "Yeah but listen", 1, true, _, _)? = room.log.said.first else {
            return XCTFail("A real interruption should count once")
        }
        await room.store.end()
    }

    func test_aDeniedMicrophoneStartsNothing() async {
        let room = await open()
        room.capture.readiness = .microphoneDenied
        await room.store.start(.voice)
        XCTAssertFalse(room.store.isActive)
        XCTAssertEqual(room.model.voice.block, .microphoneDenied)
        XCTAssertEqual(room.log.all, [.room], "the model was not asked")
    }

    func testLeavingPracticeCancelsOnlyThePendingTranscript() async {
        for viaSidebar in [true, false] {
            let (reply, release) = AsyncStream<Void>.makeStream()
            let room = await open { request in
                guard case .one = request else { return nil }
                for await _ in reply { break }
                return Self.practice([(false, "Good afternoon.")])
            }
            room.model.selection = .practice
            let opening = Task { await room.store.open("p1") }
            await waitUntil("transcript request") { room.log.all.contains(.one("p1")) }

            room.model.selection = .practice
            XCTAssertTrue(room.store.isLoading)
            if viaSidebar { room.model.go(.chat) } else { room.model.newConversation() }
            XCTAssertEqual(room.model.selection, .chat)
            XCTAssertFalse(room.store.isLoading)
            room.model.selection = .practice
            release.finish()
            await opening.value
            XCTAssertNil(room.store.shown)

            await room.store.open("p1")
            room.model.selection = .chat
            room.model.selection = .practice
            XCTAssertEqual(room.store.shown?.id, "p1")
        }
    }

    func testSelectionChangesBehindTheOverlayKeepVoicePracticeRunning() async {
        let room = await open()
        room.model.selection = .practice
        room.capture.holdsPrepare = true
        let starting = Task { await room.store.start(.voice) }
        await waitUntil("microphone permission") { room.capture.waiting == 1 }
        room.model.selection = .chat
        room.capture.answer()
        await starting.value
        XCTAssertTrue(room.store.isOn)
        room.model.selection = .practice
        room.model.selection = .inbox
        XCTAssertTrue(room.store.isOn)
        XCTAssertTrue(room.capture.started)
        await room.store.end()
    }

    func testLockDuringResumePreventsLateMicrophoneAccess() async {
        let watcher = FakeSessionWatcher()
        let (release, gate) = AsyncStream<Void>.makeStream()
        defer { gate.finish() }
        let room = await open(watcher: watcher) { request in
            guard case .one = request else { return nil }
            for await _ in release { break }
            return Self.practice([(false, "Good afternoon.")])
        }
        gate.yield(())
        await room.store.open("p1")
        XCTAssertTrue(room.store.canResume)
        let opening = Task { await room.store.resume(.voice) }
        await waitUntil("resume read") { room.log.all.filter { if case .one = $0 { true } else { false } }.count == 2 }
        watcher.fire(locked: true)
        gate.yield(())
        await opening.value
        XCTAssertEqual(room.capture.starts, 0)
        XCTAssertNil(room.model.audio.saying)
        XCTAssertFalse(room.store.isActive)
        XCTAssertFalse(watcher.isWatching)
        XCTAssertTrue(room.store.canResume)
    }

    func test_cancellingWhileTheMicrophoneOpensClosesItAgain() async {
        let room = await open()
        room.capture.holdsPrepare = true
        let starting = Task { await room.store.start(.voice) }
        await waitUntil("macOS asking") { room.capture.waiting == 1 }
        await room.store.end()
        XCTAssertFalse(room.store.isActive)
        room.capture.answer()
        await starting.value
        XCTAssertFalse(room.capture.started)
        XCTAssertFalse(room.model.voice.microphoneIsOn)
        XCTAssertEqual(room.log.all, [.room], "the model was not asked")
    }

    func testLateSpeechDoesNotReachAnAgentAfterPracticeEnds() async {
        let room = await open()
        await room.store.start(.voice)
        XCTAssertTrue(room.capture.started)
        await room.model.voice.toggle()
        XCTAssertTrue(room.capture.started)
        await room.store.end()
        XCTAssertFalse(room.capture.started)
        XCTAssertTrue(room.log.all.contains(.discardEmpty("p1")))
        room.capture.hear(HeardPhrase(words: "Late words from the practice"))
        await room.model.voice.toggle()
        XCTAssertTrue(room.capture.started)
        room.capture.hear(HeardPhrase(words: "A real turn in Talk"))
        await waitUntil("Talk") { !room.preview.sentUtterances.isEmpty }
        XCTAssertEqual(room.preview.sentUtterances.map(\.utterance.text), ["A real turn in Talk"])
        await room.model.voice.toggle()
    }

    func testTextUsesNeitherMicrophoneNorPlayback() async {
        let room = await open()
        await room.store.start(.text)
        room.store.draft = "I have led nine projects."
        await room.store.sendText()
        XCTAssertEqual(room.store.practice?.lines.dropLast().last?.text, "I have led nine projects.")
        XCTAssertEqual(room.capture.starts, 0)
        XCTAssertTrue(room.preview.speakRequests.isEmpty)
        XCTAssertTrue(room.preview.sentUtterances.isEmpty)
        await room.store.end()
    }

    func testPracticeDoesNotTakeAnAgentCallOrStartOne() async {
        let room = await open()
        await room.model.startCall()
        await room.store.start(.voice)
        XCTAssertFalse(room.store.isActive)
        XCTAssertTrue(room.model.call.isOn)
        XCTAssertEqual(room.capture.starts, 1)
        room.model.call.hangUp()
        await room.store.start(.voice)
        await room.model.startCall()
        XCTAssertTrue(room.store.isActive)
        XCTAssertFalse(room.model.call.isOn)
        await room.store.end()
    }

    func testTextAndAgentSpeechNeverOverlap() async {
        let room = await open()
        let model = room.model
        await model.voice.toggle()
        await room.store.start(.text)
        XCTAssertFalse(room.store.isActive)
        XCTAssertNotNil(room.store.note)
        await model.voice.toggle()
        await model.startCall()
        await room.store.start(.text)
        XCTAssertFalse(room.store.isActive)
        model.call.hangUp()
        model.selection = .practice
        await room.store.start(.text)
        XCTAssertTrue(room.store.isActive)
        await model.voice.toggle()
        XCTAssertFalse(model.voice.microphoneIsOn)
        model.newConversation()
        model.go(.chat)
        model.runOfficeProp(.focusTimer)
        XCTAssertEqual(model.selection, .practice)
        await model.speakMorningBriefing()
        XCTAssertEqual(model.selection, .practice)
        XCTAssertTrue(model.briefingNote?.contains("Finish") == true)
        await room.store.end()
    }

    func testPrepMyDayAndHelpKeepAnActivePracticeAndChatDraftIntact() async throws {
        let room = await open()
        room.model.selection = .practice
        room.model.chat.composer = "Unsent draft"
        await room.store.start(.text)
        XCTAssertTrue(room.store.isActive)
        let sessions = try await room.preview.sessions(includeScheduled: false)
        await room.model.prepMyDay()
        await room.model.ask("Find this setting")
        let after = try await room.preview.sessions(includeScheduled: false)
        XCTAssertEqual(after.map(\.id), sessions.map(\.id))
        XCTAssertEqual(room.model.selection, .practice)
        XCTAssertEqual(room.model.chat.composer, "Unsent draft")
        XCTAssertTrue(room.store.isActive)
        await room.store.end()
    }

    func testCoreLossClosesPracticeAndDropsLateSpeech() async {
        let room = await open()
        await room.store.start(.voice)
        XCTAssertTrue(room.capture.started)
        room.model.coreStatus = .stopped(details: "Test")
        XCTAssertFalse(room.capture.started)
        room.capture.hear(HeardPhrase(words: "Should go nowhere"))
        await waitUntil("practice ended") { !room.store.isActive }
        XCTAssertTrue(room.log.said.isEmpty)
        XCTAssertTrue(room.preview.sentUtterances.isEmpty)
    }

    func testClosingPracticeWhilePermissionIsPendingDoesNotReopenTheMicrophone() async {
        let room = await open()
        room.capture.holdsPrepare = true
        let start = Task { await room.store.start(.voice) }
        await waitUntil("permission") { room.capture.waiting == 1 }
        room.store.suspend()
        room.capture.answer()
        await start.value
        XCTAssertFalse(room.capture.started)
        XCTAssertFalse(room.store.isActive)
        XCTAssertEqual(room.log.all, [.room])
    }

    func testEchoedGoodbyeDoesNotBecomeTheOwnersLastWords() async {
        let room = await open { request in
            if case .start = request { return Self.practice([(false, "Goodbye.")]) }
            return nil
        }
        room.speaker.holdPlayback()
        await room.store.start(.voice)
        await waitUntil("speaking") { room.model.audio.saying != nil }
        room.capture.hear(HeardPhrase(words: "Goodbye"))
        room.capture.hearSoFar("Actually, hang on")
        await waitUntil("owner interruption") { room.store.hearing == "Actually, hang on" }
        XCTAssertTrue(room.store.isOn)
        XCTAssertTrue(room.log.said.isEmpty)
        room.store.setMuted(true)
        await room.store.end()
        XCTAssertTrue(room.log.said.isEmpty)
    }
}
