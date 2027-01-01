import HeronGlance
import HeronPlaces
import Observation
import XCTest
@testable import HeronPhone

@MainActor
final class PhoneFocusTests: XCTestCase {
    func testARepeatedInboxCountDoesNotRetryAFailedWidgetWrite() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = LivingWorldStore(folder: folder)
        try Data().write(to: folder)
        var reloads = 0
        let focus = PhoneFocus(store: store, reloadWidget: { reloads += 1 })
        focus.start()
        XCTAssertTrue(focus.widgetNeedsRetry)
        try FileManager.default.removeItem(at: folder)
        for _ in 0..<30 { focus.publish(waiting: 0) }
        XCTAssertNil(store.read())
        XCTAssertEqual(reloads, 0)
        focus.publish(waiting: 1)
        XCTAssertEqual(store.read()?.waiting, 1)
        XCTAssertEqual(reloads, 1)
        XCTAssertFalse(focus.widgetNeedsRetry)
    }

    func testMissingWidgetContainerRecoversAtTheLatestTime() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        var now = Date(timeIntervalSince1970: 100)
        var available = false
        var reloads = 0
        let store = LivingWorldStore(folder: folder)
        let focus = PhoneFocus(now: { now }, widgetStore: { available ? store : nil }, reloadWidget: { reloads += 1 })
        focus.start()
        XCTAssertNotNil(focus.deliveryProblem)
        XCTAssertEqual(reloads, 0)
        available = true
        now.addTimeInterval(12)
        focus.becameActive()
        focus.becameActive()
        XCTAssertNil(focus.deliveryProblem)
        XCTAssertEqual(reloads, 1)
        XCTAssertEqual(store.read()?.clock, "24:48")
    }

    func testLiveActivityRetriesOnlyOnReturnUsingCurrentTime() async {
        var now = Date(timeIntervalSince1970: 100)
        var attempts: [String] = []
        var reloads = 0
        let focus = PhoneFocus(now: { now }, activity: { snapshot in
            attempts.append(snapshot.clock)
            if attempts.count == 1 { throw CocoaError(.fileWriteUnknown) }
        }, reloadWidget: { reloads += 1 })
        focus.start()
        let failed = expectation(description: "The missing Live Activity is visible")
        withObservationTracking { _ = focus.deliveryProblem } onChange: { failed.fulfill() }
        await fulfillment(of: [failed], timeout: 2)
        XCTAssertNotNil(focus.deliveryProblem)
        for _ in 0..<10 {
            now.addTimeInterval(1)
            focus.refresh()
            focus.publish(waiting: 0)
            await Task.yield()
        }
        XCTAssertEqual(attempts, ["25:00"])
        let recovered = expectation(description: "The Live Activity recovers")
        withObservationTracking { _ = focus.deliveryProblem } onChange: { recovered.fulfill() }
        focus.becameActive()
        focus.becameActive()
        await fulfillment(of: [recovered], timeout: 2)
        XCTAssertNil(focus.deliveryProblem)
        XCTAssertEqual(attempts, ["25:00", "24:50"])
        XCTAssertEqual(reloads, 1)
    }

    func testStoppingBeforeDeliverySuppressesAnObsoleteActivity() async {
        var phases: [String] = []
        let stopped = expectation(description: "Only the final state reaches the Live Activity")
        let focus = PhoneFocus(activity: { snapshot in
            phases.append(snapshot.phase)
            if snapshot.phase == "idle" { stopped.fulfill() }
        })
        focus.start()
        focus.pause()
        focus.clear()
        await fulfillment(of: [stopped], timeout: 2)
        XCTAssertEqual(phases, ["idle"])
        XCTAssertNil(focus.deliveryProblem)
    }

    func testLocalTimersDoNotRestoreOrShareWidgetState() {
        let first = PhoneFocus()
        XCTAssertNil(first.store)
        first.start()
        first.publish(briefing: "Calendar title", waiting: 2)
        let second = PhoneFocus()
        XCTAssertNil(second.store)
        XCTAssertEqual(second.session.phase, .idle)
        XCTAssertEqual(second.lastSnapshot.waiting, 0)
        XCTAssertEqual(first.session.phase, .focusing)
        XCTAssertEqual(first.lastSnapshot.waiting, 2)
    }

    func testAnUnavailableWidgetFolderDoesNotKeepAnOldTimerOrRetryEverySecond() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = LivingWorldStore(folder: folder)
        var now = Date(timeIntervalSince1970: 100)
        var reloads = 0
        var updates = 0
        let focus = PhoneFocus(now: { now }, store: store, reloadWidget: { reloads += 1 }) { _ in
            updates += 1
        }
        try Data().write(to: folder)
        focus.start()
        XCTAssertTrue(focus.widgetNeedsRetry)
        XCTAssertEqual(reloads, 0)
        XCTAssertEqual(updates, 1)
        try FileManager.default.removeItem(at: folder)
        for _ in 0..<5 {
            now.addTimeInterval(1)
            focus.refresh()
        }
        XCTAssertNil(store.read())
        now.addTimeInterval(1)
        focus.publish()
        XCTAssertFalse(focus.widgetNeedsRetry)
        XCTAssertEqual(store.read()?.clock, "24:54")
        XCTAssertEqual(reloads, 1)
        XCTAssertEqual(updates, 1)
        focus.publish()
        XCTAssertEqual(reloads, 1)
    }

    func testRetryAfterStopPersistsOnlyTheLatestStateAndDoesNotRestartTheActivity() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LivingWorldStore(folder: root)
        var now = Date(timeIntervalSince1970: 100)
        var reloads = 0
        var activities: [String] = []
        let focus = PhoneFocus(now: { now }, store: store, reloadWidget: { reloads += 1 }) {
            activities.append($0.phase)
        }
        focus.start()
        focus.publish(briefing: "Agenda", waiting: 2)
        XCTAssertEqual(store.read()?.phase, "focusing")
        let blocked = root.appending(path: "blocked")
        try Data().write(to: blocked)
        focus.store = LivingWorldStore(folder: blocked)
        focus.clear()
        XCTAssertTrue(focus.widgetNeedsRetry)
        XCTAssertEqual(reloads, 2)
        XCTAssertEqual(activities, ["focusing", "focusing", "idle"])
        focus.store = store
        now.addTimeInterval(60)
        focus.publish()
        focus.publish()
        let saved = try XCTUnwrap(store.read())
        XCTAssertEqual(saved.phase, "idle")
        XCTAssertEqual(saved.waiting, 0)
        XCTAssertEqual(saved.briefing, "")
        XCTAssertFalse(focus.widgetNeedsRetry)
        XCTAssertEqual(reloads, 3)
        XCTAssertEqual(activities, ["focusing", "focusing", "idle"])
    }

    func testClockAndSummaryStayTogetherUntilCleared() throws {
        var now = Date(timeIntervalSince1970: 100)
        var updates: [LivingWorldSnapshot] = []
        let focus = PhoneFocus(now: { now }, sink: { updates.append($0) })
        focus.start(duration: FocusDuration(workSeconds: 60, breakSeconds: 30))
        focus.publish(briefing: "Calendar title", waiting: 4)
        now.addTimeInterval(67)
        focus.refresh()
        let snapshot = try XCTUnwrap(updates.last)
        XCTAssertEqual(snapshot.phase, "breakTime")
        XCTAssertEqual(snapshot.clock, "0:23")
        XCTAssertEqual(snapshot.mood, "resting")
        XCTAssertEqual(snapshot.briefing, "Morning briefing")
        XCTAssertEqual(snapshot.waiting, 4)
        XCTAssertEqual(snapshot.at, now)
        focus.refresh()
        focus.publish(waiting: 4)
        XCTAssertEqual(updates.count, 3)
        focus.publish(waiting: 0)
        XCTAssertEqual(updates.last?.briefing, snapshot.briefing)
        XCTAssertEqual(updates.last?.waiting, 0)
        focus.clearContext()
        XCTAssertEqual(updates.last?.briefing, "")
        XCTAssertEqual(updates.last?.clock, "0:23")
        now.addTimeInterval(9)
        focus.refresh()
        XCTAssertEqual(focus.lastSnapshot.clock, "0:14")
        XCTAssertEqual(updates.last?.briefing, "")
    }

    func testSwitchClearsContextAndStopsThePreviousSession() {
        var now = Date(timeIntervalSince1970: 100)
        var updates: [LivingWorldSnapshot] = []
        let focus = PhoneFocus(now: { now }, sink: { updates.append($0) })
        focus.start(duration: .short)
        focus.publish(briefing: "Calendar title", waiting: 2)
        focus.clear()
        now.addTimeInterval(20)
        focus.refresh()
        XCTAssertEqual(focus.session.phase, .idle)
        XCTAssertEqual(updates.count, 3)
        XCTAssertEqual(updates.last?.headline, "Focus timer")
        XCTAssertEqual(updates.last?.briefing, "")
        XCTAssertEqual(updates.last?.waiting, 0)
        focus.start()
        XCTAssertEqual(updates.last?.briefing, "")
        XCTAssertEqual(updates.last?.waiting, 0)
    }

    func testPhoneObservesLateTicksAndPausedBreakReplacement() {
        var now = Date(timeIntervalSince1970: 100)
        let focus = PhoneFocus(now: { now }, sink: { _ in })
        focus.start()
        let change = expectation(description: "The clock changed")
        withObservationTracking {
            _ = focus.session.clock
        } onChange: {
            change.fulfill()
        }
        now.addTimeInterval(9)
        focus.refresh()
        XCTAssertEqual(focus.session.clock, "24:51")
        wait(for: [change], timeout: 0)
        focus.hear(FocusWire(phase: .paused, remaining: 15, workSeconds: 90, breakSeconds: 30, pausedFrom: .breakTime))
        now.addTimeInterval(600)
        focus.resume()
        XCTAssertEqual(focus.session.phase, .breakTime)
        XCTAssertEqual(focus.session.clock, "0:15")
        focus.reset()
        now.addTimeInterval(30)
        focus.refresh()
        XCTAssertEqual(focus.session.phase, .idle)
        XCTAssertEqual(focus.session.clock, "1:30")
    }

    func testWidgetAndActivityAdvanceWithoutRepeatedReloads() throws {
        var now = Date(timeIntervalSince1970: 100)
        var reloads = 0
        var updates: [LivingWorldSnapshot] = []
        let focus = PhoneFocus(now: { now }, reloadWidget: { reloads += 1 }, sink: { updates.append($0) })
        focus.start(duration: FocusDuration(workSeconds: 60, breakSeconds: 30))
        let first = try XCTUnwrap(updates.first)
        let card = HeronLiveActivityState(first)
        now.addTimeInterval(12.5)
        focus.refresh()
        XCTAssertEqual(focus.lastSnapshot.clock, "0:48")
        XCTAssertEqual(first.display(at: now).headline, "Focus 0:48")
        XCTAssertEqual(card.display(at: now).clock, "0:48")
        XCTAssertEqual(updates.count, 1)
        XCTAssertEqual(reloads, 1)
        now.addTimeInterval(50.5)
        XCTAssertEqual(first.display(at: now).headline, "Break 0:27")
        XCTAssertEqual(card.display(at: now).mood, "resting")
        focus.refresh()
        XCTAssertEqual(updates.last?.clock, "0:27")
        XCTAssertEqual(reloads, 2)
        now.addTimeInterval(27)
        XCTAssertEqual(first.display(at: now).headline, "Focus done")
        XCTAssertEqual(card.display(at: now).clock, "0:00")
        focus.refresh()
        XCTAssertEqual(updates.last?.phase, "finished")
        XCTAssertEqual(reloads, 3)
    }

    func testRelaunchKeepsThePausedCustomBreakWithoutPriorComputerContext() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "phone-focus-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = LivingWorldStore(folder: folder)
        var now = Date(timeIntervalSince1970: 100)
        let focus = PhoneFocus(now: { now }, store: store)
        focus.start(duration: FocusDuration(workSeconds: 90, breakSeconds: 45))
        focus.publish(briefing: "Calendar title", waiting: 5)
        now.addTimeInterval(102)
        focus.pause()
        let checkpoint = try XCTUnwrap(store.read())
        XCTAssertEqual(checkpoint.clock, "0:33")
        XCTAssertEqual(checkpoint.waiting, 5)
        XCTAssertEqual(checkpoint.briefing, "Morning briefing")
        now.addTimeInterval(1_000)
        let restored = PhoneFocus(now: { now }, store: store)
        XCTAssertEqual(restored.lastSnapshot.waiting, 0)
        XCTAssertEqual(store.read()?.briefing, "")
        XCTAssertEqual(restored.session.duration, FocusDuration(workSeconds: 90, breakSeconds: 45))
        XCTAssertEqual(restored.session.phase, .paused)
        restored.resume()
        XCTAssertEqual(restored.session.phase, .breakTime)
        XCTAssertEqual(restored.lastSnapshot.clock, "0:33")
        now.addTimeInterval(34)
        let completed = PhoneFocus(now: { now }, store: store)
        XCTAssertEqual(completed.session.phase, .finished)
        XCTAssertEqual(completed.lastSnapshot.clock, "0:00")
    }

    func testLegacySnapshotsDecodeWithoutTimingFields() throws {
        let data = Data(#"{"phase":"paused","remaining":20,"clock":"0:20","mood":"waiting","briefing":"","waiting":0,"at":100}"#.utf8)
        let snapshot = try JSONDecoder().decode(LivingWorldSnapshot.self, from: data)
        XCTAssertEqual(snapshot.display(at: Date(timeIntervalSince1970: 1_000)).headline, "Paused 0:20")
        let active = Data(#"{"phase":"focusing","remaining":20,"clock":"0:20","mood":"focused","briefing":"","waiting":0,"at":100}"#.utf8)
        let legacy = try JSONDecoder().decode(LivingWorldSnapshot.self, from: active)
        XCTAssertEqual(legacy.display(at: legacy.at.addingTimeInterval(25)).headline, "Break 4:55")
        let oldCard = Data(#"{"headline":"Paused 0:20","clock":"0:20","mood":"waiting"}"#.utf8)
        let card = try JSONDecoder().decode(HeronLiveActivityState.self, from: oldCard)
        XCTAssertEqual(card.display(at: Date(timeIntervalSince1970: 1_000)).headline, "Paused 0:20")
    }
}
