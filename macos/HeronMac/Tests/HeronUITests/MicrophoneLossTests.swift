import AVFoundation
import HeronCore
import HeronPractice
import XCTest
@testable import HeronUI

@MainActor
final class MicrophoneLossTests: XCTestCase {
    func testLosingTheMicrophoneEndsPracticeAndReleasesPlayback() async throws {
        let input = TestMicrophone()
        let voice = VoiceStore(capture: input, watcher: FakeSessionWatcher())
        let audio = AudioOut(client: PreviewCoreClient(), engine: FakePlaybackEngine(), system: FakeSystemVoice())
        let ended = expectation(description: "Practice stopped listening")
        let dropped = expectation(description: "Playback no longer waits for the old device")
        let store = PracticeStore(voice: MacPracticeVoice(voice: voice, audio: audio),
                                  now: { Date(timeIntervalSince1970: 1_000) },
                                  activityChanged: { if !$0.isActive { ended.fulfill() } }) { request in
            switch request {
            case .room:
                return Data(#"{"kinds":[{"id":"interview","title":"Interview","ask":"What job?","example":"Designer"}],"people":[{"id":"maple","name":"Maple","manner":"Kind","voice":{"engine":"kokoro","voice_id":"bf_emma"},"look":{"body":"bear"}}],"practices":[]}"#.utf8)
            case .start:
                return Data(#"{"id":"p","kind":"interview","person":"maple","about":"Designer","minutes":10,"started_at":1000,"lines":[],"rubric":{"earned":0,"possible":0,"criteria":[]},"numbers":{"your_words":0,"your_share":0,"longest_answer":0,"questions":0,"hedges":0,"cut_in":0}}"#.utf8)
            case .discardEmpty("p"): return Data()
            default: throw URLError(.badURL)
            }
        }
        await store.load()
        store.about = "Designer"
        await store.start(.voice)
        XCTAssertTrue(store.isOn)
        XCTAssertTrue(voice.microphoneIsOn)
        let session = try XCTUnwrap(input.session)
        let notify = session.recover(at: 100, dropping: [{ played in
            XCTAssertFalse(played)
            dropped.fulfill()
        }], restart: { throw VoiceSessionError.noMicrophone }, stop: { [] })
        notify()
        await fulfillment(of: [ended, dropped], timeout: 2)
        XCTAssertFalse(store.isActive)
        XCTAssertFalse(voice.microphoneIsOn)
        XCTAssertNil(input.session)
        XCTAssertTrue(store.note?.lowercased().contains("microphone") == true)
    }

    func testASoundDeviceThatChangesWhileHeronOnlySpeaksReleasesTheWaitingSpeech() async throws {
        var engines: [AVAudioEngine] = []
        let shared = SharedAudioEngine {
            let engine = AVAudioEngine()
            try? engine.enableManualRenderingMode(.offline, format: SharedAudioEngine.playbackFormat, maximumFrameCount: 4096)
            XCTAssertTrue(engine.isInManualRenderingMode)
            engines.append(engine)
            return engine
        }
        try shared.startPlayback()
        let released = expectation(description: "The sentence no longer waits for the old device")
        shared.schedule([Float](repeating: 0.1, count: 2400)) { played in
            XCTAssertFalse(played)
            released.fulfill()
        }
        let old = try XCTUnwrap(engines.first)
        old.stop()
        NotificationCenter.default.post(name: .AVAudioEngineConfigurationChange, object: old)
        await fulfillment(of: [released], timeout: 2)
        try shared.startPlayback()
        XCTAssertEqual(engines.count, 2)
        XCTAssertEqual(engines.last?.isRunning, true)
        shared.idle()
    }

    func testRepeatedDeviceChangesDropWaitingPlaybackAndOnlyEndTheOldCapture() async {
        let lost = expectation(description: "The old capture failed")
        let dropped = expectation(description: "The old buffer was dropped")
        let session = SharedAudioEngine.Capture(handler: { _ in }, onProblem: { _ in lost.fulfill() })
        for tick in 0..<3 {
            session.recover(at: Int64(tick), dropping: [], restart: {}, stop: {
                XCTFail("The device recovered")
                return []
            })()
        }
        var stopped = false
        let notify = session.recover(at: 3, dropping: [{ played in
            XCTAssertFalse(played)
            dropped.fulfill()
        }], restart: { XCTFail("The restart limit was reached") }, stop: {
            stopped = true
            return []
        })
        XCTAssertTrue(stopped)
        let next = SharedAudioEngine.Capture(handler: { _ in }, onProblem: { _ in XCTFail("A new session gets its own attempts") })
        next.recover(at: 4, dropping: [], restart: {}, stop: {
            XCTFail("The new device recovered")
            return []
        })()
        notify()
        await fulfillment(of: [lost, dropped], timeout: 2)
    }
}

private final class TestMicrophone: TalkCapture, @unchecked Sendable {
    private let lock = NSLock()
    private var current: SharedAudioEngine.Capture?
    var session: SharedAudioEngine.Capture? { lock.withLock { current } }
    func prepare() async -> TalkReadiness { .ready }
    func start(onUtterance: @escaping @Sendable (HeardPhrase) -> Void) throws { XCTFail("Expected a call") }
    func startCall(practice: PracticeListening?, onWords: @escaping @Sendable (String) -> Void, onUtterance: @escaping @Sendable (HeardPhrase) -> Void,
                   onProblem: @escaping @Sendable (String) -> Void) throws {
        lock.withLock { current = .init(handler: { _ in }, onProblem: onProblem) }
    }
    func stop() { lock.withLock { current = nil } }
}
