import Foundation
import HeronCore
import HeronPractice
import Observation
import XCTest
@testable import HeronUI

@MainActor
final class PracticeEchoTests: XCTestCase {
    private let speaker = FakePlaybackEngine()
    private let capture = FakeTalkCapture()
    private let client = PreviewCoreClient()
    private lazy var audio = AudioOut(client: client, engine: speaker, system: FakeSystemVoice(), clock: { 1_000 })
    private lazy var voice = MacPracticeVoice(voice: VoiceStore(capture: capture, watcher: FakeSessionWatcher()), audio: audio)
    private var heard: [String] = []
    private var goodbye: (cutIn: Bool, marks: [SpeechMark])?

    private func hold(_ line: String) async throws -> Task<Void, Error> {
        let json = #"{"id":"quill","name":"Quill","manner":"Precise","voice":{"engine":"kokoro","voiceId":"bm_george"},"look":{"body":"owl"}}"#
        let person = try JSONDecoder().decode(PracticePerson.self, from: Data(json.utf8))
        let preferences = PracticeListening(terms: ["Maple"], reportPace: true)
        try await voice.open(for: person, listening: preferences) { [weak self] event in
            switch event {
            case .partial(let words): if !words.isEmpty { self?.heard.append("partial \(words)") }
            case .phrase(let words, let cut, _): self?.heard.append(cut ? "interrupted \(words)" : words)
            case .goodbye(let words, let cutIn, let marks):
                self?.goodbye = (cutIn, marks)
                self?.heard.append("end \(words)")
            case .lost(let reason): XCTFail(reason)
            }
        }
        XCTAssertEqual(capture.practiceInput, preferences)
        speaker.holdPlayback()
        let began = expectation(description: "Character started speaking")
        withObservationTracking { _ = audio.saying } onChange: { began.fulfill() }
        let playback = Task { try await voice.speak(line, as: person) }
        await fulfillment(of: [began], timeout: 5)
        XCTAssertEqual(audio.saying, line)
        return playback
    }

    func testHeadsetGoodbyeInterruptsTheCharacter() async throws {
        capture.echoCancellationProblem = SharedAudioEngine.headsetSpared
        let playback = try await hold("Tell me about your work.")
        defer { voice.close() }
        voice.hears("Goodbye")
        XCTAssertFalse(audio.isSpeaking)
        let mark = try XCTUnwrap(SpeechMark(words: "Goodbye Quill", start: 200, duration: 600))
        voice.takes(HeardPhrase(words: "Goodbye Quill", marks: [mark]))
        XCTAssertEqual(heard, ["partial Goodbye", "end Goodbye Quill"])
        XCTAssertEqual(goodbye?.cutIn, true)
        XCTAssertEqual(goodbye?.marks, [mark])
        speaker.releaseHeld()
        try await playback.value
    }

    func testEchoedGoodbyeFinalizedAfterPlaybackDoesNotEndPractice() async throws {
        let playback = try await hold("Goodbye.")
        defer { voice.close() }
        voice.hears("Goodbye")
        XCTAssertTrue(audio.isSpeaking)
        speaker.releaseHeld()
        try await playback.value
        voice.takes(HeardPhrase(words: "Goodbye Quill"))
        voice.takes(HeardPhrase(words: "My next example"))
        XCTAssertEqual(heard, ["My next example"])
    }

    func testCorrectedPartialCannotTurnAnEchoIntoAGoodbye() async throws {
        let playback = try await hold("Goodbye.")
        defer { voice.close() }
        voice.hears("Good")
        speaker.releaseHeld()
        try await playback.value
        voice.takes(HeardPhrase(words: "Goodbye"))
        XCTAssertFalse(heard.contains("end Goodbye"))
    }

    func testNodGrowingIntoAnAnswerStillCountsAsAnInterruption() async throws {
        let playback = try await hold("Tell me about your work.")
        defer { voice.close() }
        voice.hears("Yeah")
        XCTAssertTrue(audio.isSpeaking)
        speaker.releaseHeld()
        try await playback.value
        voice.takes(HeardPhrase(words: "Yeah but first I have a question"))
        XCTAssertEqual(heard, ["interrupted Yeah but first I have a question"])
    }

    func testDelayedFinalUsesThePhrasesStartAndKeepsTheNextReply() async throws {
        let playback = try await hold("Tell me about your work.")
        defer { voice.close() }
        speaker.releaseHeld()
        try await playback.value
        voice.takes(HeardPhrase(words: "Tell me about your work", startMs: 1_000))
        voice.takes(HeardPhrase(words: "Yes", startMs: 1_001))
        XCTAssertEqual(heard, ["Yes"])
    }

    func testSettingsPreviewLeavesPracticePlaybackAlone() async throws {
        let playback = try await hold("Tell me about your work.")
        defer { voice.close() }
        await audio.preview(agentName: "Maple", voice: AgentVoice(engine: "kokoro", voiceID: "bf_emma"))
        XCTAssertTrue(audio.isSpeaking)
        XCTAssertEqual(speaker.stops, 0)
        speaker.releaseHeld()
        try await playback.value
        XCTAssertEqual(client.speakRequests.map(\.text), ["Tell me about your work."])
    }
}
