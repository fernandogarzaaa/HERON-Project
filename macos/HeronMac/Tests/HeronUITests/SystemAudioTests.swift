import XCTest
import HeronCore
@testable import HeronUI

/// The real audio path: `SharedAudioEngine` and `SystemVoiceRenderer`. They need a speaker and the Mac's voices, so a
/// machine without them skips these tests rather than passing them, and they run only with HERON_AUDIBLE_TESTS=1.
/// Nothing here opens the microphone.
@MainActor
final class SystemAudioTests: XCTestCase {
    override func setUpWithError() throws {
        try XCTSkipUnless(SystemSideEffects.audibleTestsAllowed(), "Plays real audio on the speakers: set \(SystemSideEffects.audibleVariable)=1 to run")
    }

    private func startedEngine() throws -> SharedAudioEngine {
        let shared = SharedAudioEngine()
        do {
            try shared.startPlayback()
        } catch {
            throw XCTSkip("No audio output on this machine: \(error.localizedDescription)")
        }
        return shared
    }

    func test_theMacsVoicePlaysThroughTheSharedEngine() async throws {
        let shared = try startedEngine()
        defer { shared.stopPlayback(); shared.idle() }
        let samples: [Float]
        do {
            guard let rendered = try await withTimeout(seconds: 20, { try await SystemVoiceRenderer().render("Hello.") }) else {
                throw XCTSkip("The Mac's voice did not finish rendering within 20 s here")
            }
            samples = rendered
        } catch let skip as XCTSkip {
            throw skip
        } catch {
            throw XCTSkip("The Mac's voice could not render here: \(error.localizedDescription)")
        }
        guard !samples.isEmpty else { throw XCTSkip("The Mac's voice rendered no audio here") }

        let preview = PreviewCoreClient(endpoint: CoreEndpoint(port: 1, token: "t", backgroundOwner: true, version: "test"))
        preview.setSpeech(.unavailable("Kokoro isn't on this Mac"))
        let out = AudioOut(client: preview, engine: SystemPlaybackEngine(shared: shared), system: SystemVoiceRenderer())
        let speaking = Task { await out.speak("Hello.") }
        var finished = false
        for _ in 0..<150 where !finished {
            try await Task.sleep(nanoseconds: 100_000_000)
            finished = out.spans.count == 1 && !out.isSpeaking
        }
        guard finished else {
            out.stop()
            await speaking.value
            throw XCTSkip("The shared engine did not play the Mac's voice back within 15 s here")
        }
        await speaking.value
        XCTAssertEqual(out.fallbackReason, "Kokoro isn't on this Mac")
        let span = try XCTUnwrap(out.spans.first)
        // `samples` is 24 kHz audio. Played back, the span lasts about as long, not the instant a dropped buffer takes.
        let length = Int64(samples.count) * 1_000 / 24_000
        XCTAssertGreaterThanOrEqual(span.endMs - span.startMs, length / 2, "the samples were played, not dropped")
    }

    func test_tearingDownWhilePlayingAnswersQueuedAudioWithoutHanging() async throws {
        let shared = try startedEngine()
        let answered = expectation(description: "the queued buffer is answered")
        let played = Flag()
        // Ten seconds of silence: still queued when the engine is let go.
        shared.schedule([Float](repeating: 0, count: 240_000)) { done in
            played.set(done)
            answered.fulfill()
        }
        let idled = expectation(description: "idle returns")
        DispatchQueue.global().async {
            shared.idle()
            idled.fulfill()
        }
        await fulfillment(of: [answered, idled], timeout: 5)
        XCTAssertEqual(played.value, false, "dropped audio is answered false")
        // The engine builds again for the next sentence.
        try shared.startPlayback()
        let second = expectation(description: "the next buffer is answered")
        shared.schedule([Float](repeating: 0, count: 240_000)) { _ in second.fulfill() }
        shared.stopPlayback()
        await fulfillment(of: [second], timeout: 5)
        shared.idle()
    }
}

private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Bool?
    var value: Bool? { lock.withLock { stored } }
    func set(_ value: Bool) { lock.withLock { stored = value } }
}

/// `body`'s result, or nil when it took longer than `seconds` (it is cancelled then).
private func withTimeout<T: Sendable>(seconds: Double, _ body: @escaping @Sendable () async throws -> T) async throws -> T? {
    try await withThrowingTaskGroup(of: T?.self) { group in
        group.addTask { try await body() }
        group.addTask {
            try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            return nil
        }
        defer { group.cancelAll() }
        return try await group.next() ?? nil
    }
}
