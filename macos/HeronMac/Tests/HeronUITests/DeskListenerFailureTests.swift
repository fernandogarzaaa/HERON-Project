import XCTest
import HeronCore
@testable import HeronUI

/// Hands-free listening that can't go on says so, and tries again after a while.
@MainActor
final class DeskListenerFailureTests: XCTestCase {
    func test_aFailureWhileListeningIsShownAndTriedAgain() async {
        let capture = FakeDeskCapture()
        let clock = ManualClock(1_000)
        let listener = DeskListener(capture: capture, calls: FakeCallDetector(), client: PreviewCoreClient(), clock: { clock.now })
        listener.start()
        listener.setPresent(true)
        XCTAssertEqual(listener.state, .listening)
        capture.fail("Heron can't tell speech from other sound.")
        for _ in 0..<200 where listener.isCapturing { await Task.yield() }
        XCTAssertFalse(listener.isCapturing)
        XCTAssertFalse(capture.isRunning, "a microphone that is not listened to is closed")
        XCTAssertEqual(listener.state, .unavailable("Heron can't tell speech from other sound."))
        listener.tick()
        XCTAssertEqual(capture.startCount, 1, "not again at every look")
        XCTAssertEqual(listener.state, .unavailable("Heron can't tell speech from other sound."))
        clock.now += 31_000
        listener.tick()
        XCTAssertEqual(capture.startCount, 2)
        XCTAssertEqual(listener.state, .listening)
        // Turning it off and on tries at once.
        capture.fail("Again.")
        for _ in 0..<200 where listener.isCapturing { await Task.yield() }
        listener.stop()
        listener.start()
        listener.setPresent(true)
        XCTAssertEqual(listener.state, .listening)
        listener.stop()
    }

    func test_recognitionIsToldTheNamesOfTheAgents() async throws {
        let client = PreviewCoreClient()
        _ = try await client.addAgent(name: "Mango", instructions: nil, modeCeiling: nil, identity: nil, look: nil, starter: nil)
        let capture = FakeDeskCapture()
        let listener = DeskListener(capture: capture, calls: FakeCallDetector(), client: client, clock: { 1_000 })
        listener.start()
        listener.setPresent(true)
        for _ in 0..<400 where capture.expected.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(capture.expected.contains("Mango"))
        listener.stop()
    }

    func test_heronIsAlwaysExpectedAndNoNameTwice() {
        XCTAssertEqual(DeskNames.hints([]), ["Heron", "Hey Heron"])
        XCTAssertEqual(DeskNames.hints(["heron", " Mango ", "", "Mango"]), ["Heron", "Hey Heron", "Mango", "Hey Mango"])
        XCTAssertEqual(DeskNames.hints((0..<200).map { "Agent \($0)" }).count, 100)
    }
}
