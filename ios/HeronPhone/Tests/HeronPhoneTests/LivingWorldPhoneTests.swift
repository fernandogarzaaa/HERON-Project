import HeronGlance
import HeronPlaces
import HeronPush
import XCTest
@testable import HeronPhone

struct OfficeKeys: PushKeys {
    func key(for computer: String) throws -> Data { throw LinkError.unreachable }
    func forget(_ computer: String) {}
}

@MainActor
final class LivingWorldPhoneTests: XCTestCase {
    func testSnapshotStoreRoundTripAndHeadline() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "living-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = LivingWorldStore(folder: folder)
        let snapshot = LivingWorldSnapshot(phase: "focusing", remaining: 90, clock: "1:30", mood: "focused", briefing: "Good morning.", waiting: 1)
        XCTAssertTrue(store.write(snapshot))
        XCTAssertEqual(store.read(), snapshot)
        XCTAssertEqual(snapshot.headline, "Focus 1:30")
        XCTAssertEqual(LivingWorldSnapshot.quiet.headline, "Focus timer")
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
        let focus = PhoneFocus(now: { Date(timeIntervalSince1970: 100) })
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

    func testBriefingUsesTodayWithoutAComputer() throws {
        let suite = "phone-briefing-\(UUID().uuidString)"
        let settings = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { settings.removePersistentDomain(forName: suite) }
        let folder = FileManager.default.temporaryDirectory.appending(path: "phone-outbox-\(UUID().uuidString)")
        let reach = PhoneReach(data: NoPhoneData(), places: PlaceJobs(), settings: settings)
        let model = PhoneModel(vault: MemoryVault([]), pushKeys: OfficeKeys(), signer: OpenSigner(),
                               settings: settings, outbox: Outbox(folder: folder), reach: reach, connect: { _ in DemoLink() })
        let words = PhoneBriefing.compose(model: model)
        XCTAssertFalse(words.isEmpty)
        XCTAssertTrue(words.contains("calendar") || words.contains("Good"))
    }

    func testOfficePropRoutingOnThePhone() {
        XCTAssertEqual(OfficePropShortcut.action(for: "macbook"), .newChat)
        XCTAssertEqual(OfficePropShortcut.action(for: "coffee_mug"), .focusTimer)
        XCTAssertEqual(OfficePropShortcut.action(for: "paper_airplane"), .inbox)
        XCTAssertEqual(OfficePropShortcut.action(for: "task-card"), .schedules)
        XCTAssertNil(OfficePropShortcut.action(for: "desktop-icon"))
    }

    func testPublishKeepsBriefingAndWaitingAcrossTicksAndPause() {
        let folder = FileManager.default.temporaryDirectory.appending(path: "living-focus-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = LivingWorldStore(folder: folder)
        let focus = PhoneFocus(now: { Date(timeIntervalSince1970: 100) }, store: store)
        focus.reset()
        focus.publish(briefing: "Good morning. Design review.", waiting: 3)
        XCTAssertEqual(store.read()?.briefing, "Morning briefing")
        XCTAssertEqual(store.read()?.waiting, 3)
        focus.start()
        focus.step()
        XCTAssertEqual(focus.lastSnapshot.briefing, "Morning briefing")
        XCTAssertEqual(focus.lastSnapshot.waiting, 3)
        XCTAssertEqual(store.read()?.waiting, 3)
        focus.pause()
        XCTAssertEqual(store.read()?.briefing, "Morning briefing")
        XCTAssertEqual(store.read()?.waiting, 3)
        focus.resume()
        focus.step()
        XCTAssertEqual(store.read()?.briefing, "Morning briefing")
        XCTAssertEqual(store.read()?.waiting, 3)
        focus.reset()
        XCTAssertEqual(store.read()?.waiting, 3, "reset keeps the last inbox count")
    }

    func testHearAppliesACompanionFocusWire() {
        let focus = PhoneFocus(now: { Date(timeIntervalSince1970: 100) })
        focus.reset()
        var remote = FocusSession()
        remote.start(at: Date(timeIntervalSince1970: 100))
        remote.tick()
        focus.hear(remote.wire)
        XCTAssertEqual(focus.session.phase, .focusing)
        XCTAssertEqual(focus.session.remaining, remote.remaining)
        XCTAssertEqual(focus.session.cue.posture, "desk")
        focus.reset()
    }

    func testSecondTicksDoNotReloadWidgetsWhileBoundariesDo() {
        let folder = FileManager.default.temporaryDirectory.appending(path: "living-reload-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = LivingWorldStore(folder: folder)
        let now = Date(timeIntervalSince1970: 100)
        var reloads = 0
        var activities: [String] = []
        let focus = PhoneFocus(now: { now }, store: store, reloadWidget: { reloads += 1 }) {
            activities.append($0.phase)
        }
        focus.start()
        focus.reset()
        let afterReset = reloads
        XCTAssertEqual(afterReset, 2)
        focus.reset()
        XCTAssertEqual(reloads, afterReset)

        focus.start()
        let afterStart = reloads
        XCTAssertGreaterThan(afterStart, afterReset)

        focus.step()
        focus.step()
        focus.step()
        XCTAssertEqual(reloads, afterStart, "1-second ticks during focusing must not reload widgets or Live Activities")
        XCTAssertEqual(focus.lastSnapshot.phase, "focusing")
        XCTAssertEqual(store.read()?.phase, "focusing")

        focus.pause()
        let afterPause = reloads
        XCTAssertGreaterThan(afterPause, afterStart)

        focus.step()
        XCTAssertEqual(reloads, afterPause, "ticks while paused must not reload widgets")

        focus.resume()
        let afterResume = reloads
        XCTAssertGreaterThan(afterResume, afterPause)
        focus.step()
        XCTAssertEqual(reloads, afterResume)

        focus.publish(briefing: "Good morning. Design review.", waiting: 2)
        let afterBriefing = reloads
        XCTAssertGreaterThan(afterBriefing, afterResume)
        focus.step()
        XCTAssertEqual(reloads, afterBriefing, "briefing and waiting survive ticks without another reload")
        XCTAssertEqual(focus.lastSnapshot.briefing, "Morning briefing")
        XCTAssertEqual(focus.lastSnapshot.waiting, 2)

        focus.takeBreak()
        let afterBreak = reloads
        XCTAssertGreaterThan(afterBreak, afterBriefing)
        focus.step()
        XCTAssertEqual(reloads, afterBreak, "1-second ticks during break must not reload widgets")

        var remote = FocusSession()
        remote.start(at: now)
        remote.tick()
        focus.hear(remote.wire)
        XCTAssertEqual(reloads, afterBreak + 1)

        focus.reset()
        XCTAssertEqual(activities, ["focusing", "idle", "focusing", "paused", "focusing",
                                    "focusing", "breakTime", "focusing", "idle"])
        XCTAssertEqual(reloads, activities.count)
    }
}
