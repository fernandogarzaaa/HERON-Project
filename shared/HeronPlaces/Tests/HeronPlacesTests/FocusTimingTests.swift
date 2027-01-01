import XCTest
@testable import HeronPlaces

final class FocusTimingTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 100)
    private let duration = FocusDuration(workSeconds: 60, breakSeconds: 30)

    func testLateTickCrossesWorkAndBreakOnce() {
        var session = FocusSession(duration: duration)
        session.start(at: start)
        session.advance(to: start.addingTimeInterval(9.75))
        XCTAssertEqual(session.remaining, 51)
        session.advance(to: start.addingTimeInterval(10))
        XCTAssertEqual(session.clock, "0:50")
        session.advance(to: start.addingTimeInterval(67))
        XCTAssertEqual(session.phase, .breakTime)
        XCTAssertEqual(session.remaining, 23)
        session.advance(to: start.addingTimeInterval(67))
        XCTAssertEqual(session.remaining, 23)
        session.advance(to: start.addingTimeInterval(90))
        XCTAssertEqual(session.phase, .finished)
        XCTAssertEqual(session.clock, "0:00")
    }

    func testPauseCatchesUpAndResumesTheRestoredBreak() throws {
        var session = FocusSession(duration: duration)
        session.start(at: start)
        session.pause(at: start.addingTimeInterval(72))
        XCTAssertEqual(session.phase, .paused)
        XCTAssertEqual(session.remaining, 18)
        let data = try JSONEncoder().encode(session.wire)
        var restored = FocusSession()
        restored.apply(try JSONDecoder().decode(FocusWire.self, from: data), at: start.addingTimeInterval(500))
        restored.resume(at: start.addingTimeInterval(700))
        XCTAssertEqual(restored.phase, .breakTime)
        XCTAssertEqual(restored.cue.posture, "lounge")
        XCTAssertEqual(restored.remaining, 18)
        restored.advance(to: start.addingTimeInterval(718))
        XCTAssertEqual(restored.phase, .finished)
    }

    func testEarlierRecordsGetANewDeadlineAndNeverInheritAPausedBreak() throws {
        var session = FocusSession(duration: duration)
        session.start(at: start)
        session.pause(at: start.addingTimeInterval(64))
        let old = Data(#"{"phase":"paused","remaining":17,"workSeconds":60,"breakSeconds":30}"#.utf8)
        let wire = try JSONDecoder().decode(FocusWire.self, from: old)
        session.apply(wire, at: start)
        session.resume(at: start)
        XCTAssertEqual(session.phase, .focusing)
        XCTAssertEqual(session.remaining, 17)
        let active = Data(#"{"phase":"focusing","remaining":10,"workSeconds":60,"breakSeconds":30}"#.utf8)
        session.apply(try JSONDecoder().decode(FocusWire.self, from: active), at: start)
        session.advance(to: start.addingTimeInterval(11))
        XCTAssertEqual(session.phase, .breakTime)
        XCTAssertEqual(session.remaining, 29)
    }

    func testRestoringAnExpiredSessionDoesNotRestartIt() {
        var session = FocusSession(duration: duration)
        session.start(at: start)
        var other = FocusSession()
        other.apply(session.wire, at: start.addingTimeInterval(1_000))
        XCTAssertEqual(other.phase, .finished)
        XCTAssertEqual(other.remaining, 0)
        other.reset()
        other.advance(to: start.addingTimeInterval(1_200))
        XCTAssertEqual(other.phase, .idle)
        XCTAssertEqual(other.remaining, 60)
    }
}
