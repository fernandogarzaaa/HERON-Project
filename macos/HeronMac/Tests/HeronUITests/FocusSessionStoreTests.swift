import HeronPlaces
import XCTest
@testable import HeronUI

@MainActor
final class FocusSessionStoreTests: XCTestCase {
    func testRestoresFromTheDeadlineWithoutSavingEachTick() throws {
        var now = Date(timeIntervalSince1970: 1_000)
        var writes: [FocusWire] = []
        let store = FocusSessionStore(now: { now }, save: { writes.append($0) })
        store.start(duration: .custom(minutes: 1, breakMinutes: 1))
        now.addTimeInterval(13.25)
        store.refresh()
        XCTAssertEqual(store.clock, "0:47")
        store.refresh()
        XCTAssertEqual(writes.count, 1)
        let saved = try XCTUnwrap(writes.last)
        now.addTimeInterval(50.75)
        let restored = FocusSessionStore(restoring: saved, now: { now }, save: { writes.append($0) })
        XCTAssertEqual(restored.phase, .breakTime)
        XCTAssertEqual(restored.clock, "0:56")
        XCTAssertEqual(writes.last?.phase, .breakTime)
        restored.pause()
        now.addTimeInterval(1_000)
        let paused = FocusSessionStore(restoring: writes.last, now: { now }, save: { writes.append($0) })
        paused.resume()
        XCTAssertEqual(paused.phase, .breakTime)
        XCTAssertEqual(paused.clock, "0:56")
        now.addTimeInterval(56)
        paused.refresh()
        XCTAssertEqual(paused.phase, .finished)
        XCTAssertEqual(writes.last?.phase, .finished)
    }

    func testFullSessionPersistsOncePerPhaseAndStopsAtTheDeadline() {
        var now = Date(timeIntervalSince1970: 100)
        var writes: [FocusWire] = []
        let store = FocusSessionStore(now: { now }, save: { writes.append($0) })
        store.start()
        for second in 1...1_800 {
            now.addTimeInterval(1)
            store.refresh()
            if second == 1_499 { XCTAssertEqual(store.clock, "0:01") }
            if second == 1_500 { XCTAssertEqual(store.clock, "5:00") }
        }
        store.refresh()
        XCTAssertEqual(store.clock, "0:00")
        XCTAssertEqual(writes.map(\.phase), [.focusing, .breakTime, .finished])
        XCTAssertEqual(writes.map(\.remaining), [1_500, 300, 0])
    }

    func testReplacementAndResetRetireThePreviousClock() {
        var now = Date(timeIntervalSince1970: 800)
        var writes: [FocusWire] = []
        let store = FocusSessionStore(now: { now }, save: { writes.append($0) })
        store.start(duration: .short)
        store.hear(FocusWire(phase: .paused, remaining: 23, workSeconds: 120, breakSeconds: 45, pausedFrom: .breakTime))
        now.addTimeInterval(2_000)
        store.refresh()
        XCTAssertEqual(store.clock, "0:23")
        XCTAssertEqual(store.phase, .paused)
        store.resume()
        store.reset()
        now.addTimeInterval(300)
        store.refresh()
        store.pause()
        store.resume()
        XCTAssertEqual(store.phase, .idle)
        XCTAssertEqual(store.clock, "2:00")
        XCTAssertEqual(writes.map(\.phase), [.focusing, .paused, .breakTime, .idle])
    }
}
