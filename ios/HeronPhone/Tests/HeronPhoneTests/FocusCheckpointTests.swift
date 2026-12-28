import HeronGlance
import XCTest
@testable import HeronPhone

final class FocusCheckpointTests: XCTestCase {
    @MainActor
    func testOneFocusSessionAndBreakPersistOnlyPhaseChanges() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = LivingWorldStore(folder: directory)
        var now = Date(timeIntervalSince1970: 1_000)
        var reloads = 0
        var activities: [String] = []
        let phases = ["focusing", "breakTime", "finished"]
        let signals = phases.map { expectation(description: $0) }
        let focus = PhoneFocus(now: { now }, store: store, activity: { snapshot in
            if activities.count < signals.count { signals[activities.count].fulfill() }
            activities.append(snapshot.phase)
        }, reloadWidget: { reloads += 1 })
        var changes = 0
        var previous: LivingWorldSnapshot?
        focus.start()
        for second in 0...1800 {
            if second > 0 {
                now.addTimeInterval(1)
                focus.refresh()
            }
            if let tick = [0, 1500, 1800].firstIndex(of: second) {
                await fulfillment(of: [signals[tick]], timeout: 2)
                XCTAssertEqual(activities.last, phases[tick])
            }
            let saved = try XCTUnwrap(store.read())
            if saved != previous {
                changes += 1
                previous = saved
            }
            XCTAssertEqual(saved.phase, focus.session.phase.rawValue)
            XCTAssertEqual(saved.display(at: now).clock, focus.session.clock)
            XCTAssertEqual(focus.lastSnapshot.clock, focus.session.clock)
            if second == 1499 { XCTAssertEqual(focus.session.clock, "0:01") }
            if second == 1500 { XCTAssertEqual(focus.session.clock, "5:00") }
        }
        XCTAssertEqual(focus.session.phase, .finished)
        XCTAssertEqual(previous?.clock, "0:00")
        XCTAssertEqual(changes, 3)
        XCTAssertEqual(reloads, 3)
        XCTAssertEqual(activities, phases)
    }
}
