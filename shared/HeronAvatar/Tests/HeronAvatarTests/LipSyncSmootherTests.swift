import XCTest
@testable import HeronAvatar

final class LipSyncSmootherTests: XCTestCase {
    func testSilenceKeepsTheBeakClosed() {
        var smoother = LipSyncSmoother()
        for _ in 0..<30 { smoother.step(level: 0, dt: 1 / 60) }
        XCTAssertEqual(smoother.open, 0, accuracy: 0.01)
        XCTAssertEqual(smoother.beakAngle, 0, accuracy: 0.01)
    }

    func testLoudSpeechOpensTheBeakAndSettles() {
        var smoother = LipSyncSmoother()
        // The critically damped spring needs about half a second at 60 fps to pass 0.7.
        for _ in 0..<30 { smoother.step(level: 1, dt: 1 / 60) }
        XCTAssertGreaterThan(smoother.open, 0.7)
        XCTAssertGreaterThan(smoother.head, 0.2)
        XCTAssertGreaterThan(smoother.crest, 0.1)
        XCTAssertEqual(smoother.beakAngle, smoother.open * 0.18, accuracy: 0.0001)
        for _ in 0..<60 { smoother.step(level: 0, dt: 1 / 60) }
        XCTAssertLessThan(smoother.open, 0.15)
    }

    func testLevelIsClampedAndResetClearsMotion() {
        var smoother = LipSyncSmoother()
        smoother.step(level: 4, dt: 1 / 60)
        XCTAssertLessThanOrEqual(smoother.open, 1)
        smoother.step(level: -2, dt: 1 / 60)
        XCTAssertGreaterThanOrEqual(smoother.open, 0)
        smoother.reset()
        XCTAssertEqual(smoother.open, 0)
        XCTAssertEqual(smoother.head, 0)
        XCTAssertEqual(smoother.crest, 0)
    }
}
