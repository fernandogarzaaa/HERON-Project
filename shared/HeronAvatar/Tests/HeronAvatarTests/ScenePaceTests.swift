import XCTest
@testable import HeronAvatar

final class ScenePaceTests: XCTestCase {
    /// Runs a scene on a screen for five seconds, with the small errors a real screen's clock has, and gives the time
    /// between its steps in whole pictures of the screen.
    private func steps(_ pace: ScenePace, hz: Double, sparing: Bool = false) -> Set<Int> {
        let refresh: Double = 1 / hz
        var last: Double = 0, gaps: Set<Int> = []
        for i in 1...Int(hz * 5) {
            let wobble: Double = [0, 0.0004, -0.0004, 0.0002, -0.0003][i % 5]
            let now: Double = Double(i) * refresh + wobble
            guard pace.isDue(passed: now - last, refresh: refresh, sparing: sparing) else { continue }
            gaps.insert(Int(((now - last) / refresh).rounded()))
            last = now
        }
        return gaps
    }

    func testEveryStepLastsEquallyLongOnEveryScreen() {
        let screens: [(hz: Double, smooth: Int, calm: Int)] = [(50, 1, 2), (60, 1, 2), (75, 1, 3), (100, 2, 3), (120, 2, 4), (144, 2, 5), (165, 3, 6), (240, 4, 8)]
        for screen in screens {
            XCTAssertEqual(steps(.smooth, hz: screen.hz), [screen.smooth], "\(screen.hz) Hz")
            XCTAssertEqual(steps(.calm, hz: screen.hz), [screen.calm], "\(screen.hz) Hz")
            XCTAssertEqual(steps(.smooth, hz: screen.hz, sparing: true), [screen.calm], "a hot or sparing computer, \(screen.hz) Hz")
        }
    }

    func testAScreenThatSaysNothingIsFollowed() {
        XCTAssertTrue(ScenePace.smooth.isDue(passed: 0.001, refresh: 0))
        XCTAssertEqual(ScenePace.calm.pictures(refresh: 0), 1)
    }
}
