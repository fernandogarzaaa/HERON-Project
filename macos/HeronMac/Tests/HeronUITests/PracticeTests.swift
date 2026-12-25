import AppKit
import HeronAvatar
import SwiftUI
import XCTest
@testable import HeronCore
@testable import HeronUI

/// The practice room: what is said reaches the character and nobody else, and the feedback follows.
@MainActor
final class PracticeTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_798_100_000)

    override func tearDown() {
        TestDefaults.removeAll()
        super.tearDown()
    }

    nonisolated private static let room = #"{"kinds":[{"id":"interview","title":"Interview","ask":"What is the job?","example":"Designer."},{"id":"pitch","title":"Pitch","ask":"What are you pitching, and to whom?","example":"An app."},{"id":"hard_talk","title":"Hard talk","ask":"What do you need to say, and to whom?","example":"A raise."}],"people":[{"id":"maple","name":"Maple","manner":"Kind and patient. Good for a first try.","voice":{"engine":"kokoro","voice_id":"bf_emma"},"look":{"body":"bear","color":"clay","outfit":"cream","wear":"scarf"}},{"id":"quill","name":"Quill","manner":"Precise. Wants numbers and examples.","voice":{"engine":"kokoro","voice_id":"bm_george"},"look":{"body":"owl","outfit":"reed","glasses":"round","wear":"bowtie"}}],"practices":[{"id":"p0","kind":"pitch","person":"maple","about":"An app","minutes":5,"started_at":1798000000,"ended_at":1798000300,"has_feedback":true,"headline":"You got to the point quickly."}]}"#

    nonisolated private static func practice(_ lines: [(Bool, String)], startedAt: Int = 1_798_100_000, feedback: String = "null") -> Data {
        let said = lines.map { #"{"you":\#($0.0),"text":"\#($0.1)"}"# }.joined(separator: ",")
        return Data(#"{"id":"p1","kind":"interview","person":"quill","about":"A design job","minutes":10,"started_at":\#(startedAt),"ended_at":null,"lines":[\#(said)],"feedback":\#(feedback),"numbers":{"your_words":11,"your_share":68,"longest_answer":10,"questions":1,"hedges":3,"cut_in":1}}"#.utf8)
    }

    nonisolated private static let feedback = #"{"summary":"You were clear about what you did, and vague about the result.","good":[{"quote":"I led a team of nine.","note":"A plain fact with a number.","instead":""}],"better":[{"quote":"It went pretty well, I think.","note":"The result is missing.","instead":"We shipped in June, and [your result]."}],"next":"End each answer with what changed because of you."}"#

    /// Every request the core got, in order.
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

    private func open(startedAt: Int = 1_798_100_000, answer: (@Sendable (PracticeRequest) async throws -> Data?)? = nil) async -> Room {
        let preview = PreviewCoreClient(endpoint: CoreEndpoint(port: 1, token: "t", backgroundOwner: true, version: "test"), now: now)
        let log = Log()
        preview.interceptPractice { request in
            log.add(request)
            if let data = try await answer?(request) { return data }
            switch request {
            case .room: return Data(Self.room.utf8)
            case .start: return Self.practice([(false, "Hi, I'm Quill.")], startedAt: startedAt)
            case let .say(_, text, _, _): return Self.practice([(false, "Hi, I'm Quill."), (true, text), (false, "How many people?")], startedAt: startedAt)
            case .one, .finish: return Self.practice([(false, "Hi, I'm Quill."), (true, "I led a team of nine. It went pretty well, I think.")], feedback: Self.feedback)
            case .delete: return Data()
            }
        }
        let capture = FakeTalkCapture(), speaker = FakePlaybackEngine()
        let audio = AudioOut(client: preview, engine: speaker, system: FakeSystemVoice())
        let model = AppModel(client: preview, preferences: DisplayPreferences(defaults: TestDefaults.make()), audio: audio, capture: capture, now: { self.now })
        await model.practice.load()
        model.practice.personID = "quill"
        model.practice.about = "A design job"
        return Room(model: model, preview: preview, capture: capture, speaker: speaker, log: log)
    }

    private func waitUntil(_ what: String, file: StaticString = #filePath, line: UInt = #line, _ condition: () -> Bool) async {
        for _ in 0..<2_500 {
            if condition() { return }
            try? await Task.sleep(nanoseconds: 2_000_000)
        }
        XCTFail("Timed out waiting for \(what)", file: file, line: line)
    }

    func test_theWire() {
        XCTAssertEqual(PracticeRequest.say("a/b", text: "Hi", after: 3, cutIn: true).wire.path, "/practice/a%2Fb/say")
        XCTAssertEqual(PracticeRequest.say("a", text: "Hi", after: 3, cutIn: true).wire.body, .object(["text": .string("Hi"), "after": .number(3), "cut_in": .bool(true)]))
        XCTAssertEqual(PracticeRequest.delete("a").wire.method, "DELETE")
    }

    func test_aPracticeNeedsASubject() async {
        let room = await open()
        XCTAssertTrue(room.store.canStart)
        room.store.about = "  "
        XCTAssertFalse(room.store.canStart)
        await room.store.start()
        XCTAssertFalse(room.capture.started)
    }

    func test_theCharacterSpeaksInItsOwnVoiceAndHearsWholeAnswers() async {
        let room = await open()
        await room.store.start()
        XCTAssertTrue(room.store.isOn)
        await waitUntil("the hello") { room.preview.speakRequests.contains { $0.text == "Hi, I'm Quill." } && !room.model.audio.isSpeaking }
        XCTAssertEqual(room.preview.speakRequests.last?.voice, AgentVoice(engine: "kokoro", voiceID: "bm_george"))
        // A pause for thought is not the end of the answer.
        room.capture.hear(HeardPhrase(words: "I led a team."))
        await waitUntil("the first part") { room.store.pending == "I led a team." }
        room.capture.hearSoFar("It had")
        await waitUntil("the second part") { room.store.hearing == "It had" }
        room.capture.hear(HeardPhrase(words: "It had nine people."))
        await waitUntil("the answer") { !room.log.said.isEmpty && room.store.pending.isEmpty }
        XCTAssertEqual(room.log.said, [.say("p1", text: "I led a team. It had nine people.", after: 1, cutIn: false)])
        XCTAssertTrue(room.preview.sentUtterances.isEmpty, "no agent hears any of it")
        XCTAssertFalse(room.model.call.isOn)
        await waitUntil("the question") { room.preview.speakRequests.contains { $0.text == "How many people?" } }
    }

    func test_goingOnTalkingTakesTheAnswerBack() async {
        let room = await open { request in
            if case .say(_, "I led a team.", _, _) = request { try await Task.sleep(for: .seconds(30)) }
            return nil
        }
        await room.store.start()
        await waitUntil("silence") { room.preview.speakRequests.count > 0 && !room.model.audio.isSpeaking }
        room.capture.hear(HeardPhrase(words: "I led a team."))
        await waitUntil("thinking") { room.store.phase == .thinking }
        room.capture.hearSoFar("And")
        await waitUntil("the owner again") { room.store.phase == .hearing }
        room.capture.hear(HeardPhrase(words: "And we shipped."))
        await waitUntil("the whole answer") { room.log.said.count == 2 && room.store.pending.isEmpty }
        XCTAssertEqual(room.log.said.last, .say("p1", text: "I led a team. And we shipped.", after: 1, cutIn: false))
    }

    func test_cuttingInStopsTheCharacterAndANodDoesNot() async {
        let room = await open()
        room.speaker.holdPlayback()
        await room.store.start()
        await waitUntil("the hello") { room.model.audio.saying != nil }
        room.capture.hear(HeardPhrase(words: "Yeah"))
        room.capture.hearSoFar("yeah")
        await waitUntil("the nod") { room.store.hearing == "yeah" }
        XCTAssertTrue(room.model.audio.isSpeaking)
        XCTAssertEqual(room.store.pending, "")
        room.capture.hearSoFar("yeah but listen")
        await waitUntil("silence") { !room.model.audio.isSpeaking }
        room.capture.hear(HeardPhrase(words: "Yeah but listen"))
        await waitUntil("the phrase") { room.log.said.count == 1 }
        XCTAssertEqual(room.log.said, [.say("p1", text: "Yeah but listen", after: 1, cutIn: true)])
    }

    func test_endingWritesTheFeedbackAndCountsTheLastWords() async {
        let room = await open()
        await room.store.start()
        await waitUntil("silence") { room.preview.speakRequests.count > 0 && !room.model.audio.isSpeaking }
        room.capture.hearSoFar("One last thing")
        await waitUntil("the words") { room.store.hearing == "One last thing" }
        await room.store.end()
        XCTAssertFalse(room.capture.started, "the microphone is closed")
        XCTAssertEqual(room.log.said, [.say("p1", text: "One last thing", after: 1, cutIn: false)])
        XCTAssertEqual(room.store.shown?.feedback?.good.first?.quote, "I led a team of nine.")
        XCTAssertFalse(room.store.isWritingFeedback)
        room.store.repeatShown()
        XCTAssertNil(room.store.shown)
        XCTAssertTrue(room.store.canStart)
    }

    func test_aPracticeWithoutAWordIsNotKept() async {
        let room = await open()
        await room.store.start()
        await room.store.end()
        XCTAssertEqual(room.log.all.last, .delete("p1"))
        XCTAssertNil(room.store.shown)
    }

    func test_aLockedScreenEndsItAndFailuresCanBeTriedAgain() async {
        let failing = Failing()
        let room = await open { request in
            if case .say = request, failing.next() { throw CoreError.failed("The model took too long. Try again.") }
            return nil
        }
        await room.store.start()
        await waitUntil("silence") { room.preview.speakRequests.count > 0 && !room.model.audio.isSpeaking }
        room.capture.hear(HeardPhrase(words: "I led a team."))
        await waitUntil("the problem") { room.store.problem != nil }
        XCTAssertEqual(room.store.pending, "I led a team.", "nothing said is lost")
        room.store.send()
        await waitUntil("the answer") { room.store.pending.isEmpty }
        XCTAssertNil(room.store.problem)
        room.model.voice.endCall()
        await waitUntil("the end") { !room.store.isOn && room.store.shown?.feedback != nil }
        XCTAssertNotNil(room.store.note)
    }

    func test_whenTheTimeIsUpTheCharactersGoodbyeEndsIt() async {
        let room = await open(startedAt: 1_798_100_000 - 601)
        await room.store.start()
        await waitUntil("silence") { room.preview.speakRequests.count > 0 && !room.model.audio.isSpeaking }
        XCTAssertTrue(room.store.isOn, "the hello never ends it")
        room.capture.hear(HeardPhrase(words: "That was all."))
        await waitUntil("the end") { !room.store.isOn }
        await waitUntil("the feedback") { room.store.shown?.feedback != nil }
    }

    func test_aDeniedMicrophoneStartsNothing() async {
        let room = await open()
        room.capture.readiness = .microphoneDenied
        await room.store.start()
        XCTAssertFalse(room.store.isActive)
        XCTAssertEqual(room.model.voice.block, .microphoneDenied)
        XCTAssertEqual(room.log.all, [.room], "the model was not asked")
    }

    func test_cancellingWhileTheMicrophoneOpensClosesItAgain() async {
        let room = await open()
        room.capture.holdsPrepare = true
        let starting = Task { await room.store.start() }
        await waitUntil("macOS asking") { room.capture.waiting == 1 }
        await room.store.end()
        XCTAssertFalse(room.store.isActive)
        room.capture.answer()
        await starting.value
        XCTAssertFalse(room.capture.started)
        XCTAssertFalse(room.model.voice.microphoneIsOn)
        XCTAssertEqual(room.log.all, [.room], "the model was not asked")
    }

    private final class Failing: @unchecked Sendable {
        private let lock = NSLock()
        private var first = true
        func next() -> Bool { lock.withLock { defer { first = false }; return first } }
    }

    /// Writes pictures for a reviewer when `HERON_PROOF_DIR` names a folder, and skips without it.
    func test_renderThePracticeRoom() async throws {
        guard let path = ProcessInfo.processInfo.environment["HERON_PROOF_DIR"], !path.isEmpty else { throw XCTSkip("HERON_PROOF_DIR is not set") }
        let dir = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let room = await open()
        try write(PracticeView(model: room.model), "practice-1-setup", to: dir)
        room.speaker.holdPlayback()
        await room.store.start()
        await waitUntil("the hello") { room.model.audio.saying != nil }
        try write(PracticeCallView(model: room.model), "practice-2-call", to: dir)
        room.model.audio.stop()
        await room.store.end()
        await room.store.open("p1")
        try write(PracticeView(model: room.model), "practice-3-feedback", to: dir)
    }

    private func write(_ view: some View, _ name: String, to dir: URL) throws {
        let size = CGSize(width: 900, height: 900)
        for dark in [false, true] {
            let theme = HeronTheme.resolve(theme: .dusk, accent: .system, isDark: dark)
            let page = view.environment(\.colorScheme, dark ? .dark : .light).environment(\.heronTheme, theme).environment(\.heronSnapshotMode, true)
                .frame(width: size.width, height: size.height).background(theme.window)
            let rep = NSBitmapImageRep(cgImage: try Snapshot.renderHosted(page, size: size, dark: dark))
            try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: dir.appendingPathComponent("\(name)-\(dark ? "dark" : "light").png"))
        }
    }
}
