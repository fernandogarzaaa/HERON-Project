import HeronGlance
import HeronPlaces
import XCTest
@testable import HeronPhone

@MainActor
final class LivingWorldPhoneTests: XCTestCase {
    func testSnapshotStoreRoundTripAndHeadline() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "living-\(UUID().uuidString)")
        let store = LivingWorldStore(folder: folder)
        let snapshot = LivingWorldSnapshot(phase: "focusing", remaining: 90, clock: "1:30", mood: "focused", briefing: "Good morning.", waiting: 1)
        XCTAssertTrue(store.write(snapshot))
        XCTAssertEqual(store.read(), snapshot)
        XCTAssertEqual(snapshot.headline, "Focus 1:30")
        XCTAssertEqual(LivingWorldSnapshot.quiet.headline, "Heron is here")
        let waiting = LivingWorldSnapshot(phase: "idle", remaining: 0, clock: "0:00", mood: "ready", briefing: "", waiting: 2)
        XCTAssertEqual(waiting.headline, "2 need you")
    }

    func testLiveActivityStateMirrorsTheSnapshot() {
        let snapshot = LivingWorldSnapshot(phase: "breakTime", remaining: 40, clock: "0:40", mood: "resting", briefing: "", waiting: 0)
        let state = HeronLiveActivityState(snapshot)
        XCTAssertEqual(state.headline, "Break 0:40")
        XCTAssertEqual(state.clock, "0:40")
        XCTAssertEqual(state.mood, "resting")
    }

    func testPhoneFocusStartsAndPausesLocally() {
        let focus = PhoneFocus.shared
        focus.reset()
        focus.start()
        XCTAssertEqual(focus.session.phase, .focusing)
        focus.pause()
        XCTAssertEqual(focus.session.phase, .paused)
        focus.resume()
        XCTAssertEqual(focus.session.phase, .focusing)
        focus.takeBreak()
        XCTAssertEqual(focus.session.phase, .breakTime)
        focus.reset()
        XCTAssertEqual(focus.session.phase, .idle)
    }

    func testBriefingUsesTodayWithoutAComputer() {
        let model = PhoneModel(vault: MemoryVault([]), connect: { _ in DemoLink() })
        let words = PhoneBriefing.compose(model: model)
        XCTAssertFalse(words.isEmpty)
        XCTAssertTrue(words.contains("calendar") || words.contains("Good"))
    }

    func testOfficePropRoutingOnThePhone() {
        XCTAssertEqual(OfficePropShortcut.action(for: "macbook"), .newChat)
        XCTAssertEqual(OfficePropShortcut.action(for: "coffee_mug"), .focusTimer)
        XCTAssertEqual(OfficePropShortcut.action(for: "paper_airplane"), .inbox)
        XCTAssertEqual(OfficePropShortcut.action(for: "task-card"), .schedules)
    }
}
