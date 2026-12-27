#if os(macOS)
import HeronGlance
import XCTest
@testable import HeronPhone

final class FocusCheckpointTests: XCTestCase {
    @MainActor
    func testOneFocusSessionAndBreakPersistOnlyPhaseChanges() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = LivingWorldStore(folder: directory)
        guard Bundle.main.object(forInfoDictionaryKey: "HeronGroup") == nil else {
            XCTFail("Use a host test without an App Group.")
            return
        }
        let focus = PhoneFocus()
        focus.store = store
        var changes = 0
        var previous: LivingWorldSnapshot?
        focus.start()
        for second in 0...1800 {
            if second > 0 {
                focus.step()
            }
            let saved = try XCTUnwrap(store.read())
            if saved != previous {
                changes += 1
                previous = saved
            }
            XCTAssertEqual(saved.phase, focus.session.phase.rawValue)
            if second == 1499 { XCTAssertEqual(focus.session.clock, "0:01") }
            if second == 1500 { XCTAssertEqual(focus.session.clock, "5:00") }
        }
        XCTAssertEqual(focus.session.phase, .finished)
        XCTAssertEqual(previous?.clock, "0:00")

        print("HeronFocus elapsed_seconds=1800 snapshot_changes=\(changes)")
    }
}
#endif
