import XCTest
@testable import HeronGlance

final class FocusWidgetTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 100)

    func testWidgetAndCardUseTheSamePhaseDeadlines() throws {
        let workEnd = start.addingTimeInterval(60)
        let breakEnd = start.addingTimeInterval(90)
        let snapshot = LivingWorldSnapshot(phase: "focusing", remaining: 60, clock: "1:00", mood: "focused",
                                           briefing: "Private title", waiting: 2, at: start,
                                           breakSeconds: 30, deadline: workEnd)
        let now = start.addingTimeInterval(15)
        let entries = LivingWorldEntry.timeline(for: snapshot, at: now)
        XCTAssertEqual(entries.map(\.date), [now, workEnd, breakEnd])
        XCTAssertEqual(entries.map(\.title), ["Focus", "Break", "Focus done"])
        XCTAssertEqual(entries.map(\.countdown), [now...workEnd, workEnd...breakEnd, nil])
        XCTAssertEqual(entries.map { $0.state.clock }, ["0:45", "0:30", "0:00"])
        XCTAssertTrue(try XCTUnwrap(entries.first).hasBriefing)

        let card = HeronLiveActivityState(snapshot)
        for entry in entries {
            let live = LivingWorldEntry(state: card, date: entry.date)
            XCTAssertEqual(live.title, entry.title)
            XCTAssertEqual(live.countdown, entry.countdown)
            XCTAssertEqual(live.state.mood, entry.state.mood)
            XCTAssertFalse(live.hasBriefing)
        }
    }

    func testLateWidgetUsesOriginalBreakEndAndSkipsPastEntries() {
        let snapshot = LivingWorldSnapshot(phase: "focusing", remaining: 60, clock: "1:00", mood: "focused",
                                           briefing: "", waiting: 0, at: start, breakSeconds: 30)
        let now = start.addingTimeInterval(75)
        let end = start.addingTimeInterval(90)
        let entries = LivingWorldEntry.timeline(for: snapshot, at: now)
        XCTAssertEqual(entries.map(\.date), [now, end])
        XCTAssertEqual(entries.map(\.countdown), [now...end, nil])
        XCTAssertEqual(LivingWorldEntry.timeline(for: snapshot, at: end).map(\.title), ["Focus done"])
    }

    func testPreviouslyIssuedCountdownUsesItsOriginalDateAndBreak() throws {
        let data = Data(#"{"headline":"Focus 1:00","clock":"1:00","mood":"focused","phase":"focusing","remaining":60,"at":100}"#.utf8)
        let legacy = try JSONDecoder().decode(HeronLiveActivityState.self, from: data)
        let first = Date(timeIntervalSinceReferenceDate: 100)
        let workEnd = first.addingTimeInterval(60)
        let breakEnd = workEnd.addingTimeInterval(300)
        XCTAssertEqual(legacy.endDate, workEnd)
        let during = LivingWorldEntry(state: legacy, date: first.addingTimeInterval(30), stale: true)
        XCTAssertEqual(during.state.clock, "0:30")
        XCTAssertEqual(during.countdown?.upperBound, workEnd)
        let rest = LivingWorldEntry(state: legacy, date: workEnd, stale: true)
        var current = legacy
        current.deadline = workEnd
        XCTAssertEqual(LivingWorldEntry(state: current, date: workEnd.addingTimeInterval(-0.1), stale: true).title, "Break until")
        XCTAssertEqual(rest.title, "Break until", "the sleeping app draws it once more and never again, so it names the time")
        XCTAssertEqual(rest.breakEnd, breakEnd)
        XCTAssertNil(during.breakEnd)
        XCTAssertEqual(rest.countdown, workEnd...breakEnd)
        let done = LivingWorldEntry(state: legacy, date: breakEnd, stale: true)
        XCTAssertEqual(done.title, "Focus done")
        XCTAssertNil(done.countdown)
        let paused = HeronLiveActivityState(headline: "Paused 0:20", clock: "0:20", mood: "waiting",
                                            phase: "paused", remaining: 20, at: first)
        XCTAssertNil(paused.endDate)
        XCTAssertEqual(LivingWorldEntry(state: paused, date: breakEnd, stale: true).state.clock, "0:20")
    }

    func testPausedIdleAndLegacyCardsStayStatic() throws {
        let paused = LivingWorldSnapshot(phase: "paused", remaining: 20, clock: "0:20", mood: "waiting",
                                         briefing: "", waiting: 0, at: start)
        let entries = LivingWorldEntry.timeline(for: paused, at: start.addingTimeInterval(700))
        XCTAssertEqual(entries.map(\.title), ["Paused"])
        let entry = try XCTUnwrap(entries.first)
        XCTAssertNil(entry.countdown)
        XCTAssertEqual(entry.state.clock, "0:20")
        var idle = LivingWorldSnapshot.quiet
        idle.waiting = 2
        XCTAssertEqual(LivingWorldEntry.timeline(for: idle, at: start).map(\.title), ["2 need you"])

        let data = Data(#"{"headline":"Paused 0:20","clock":"0:20","mood":"waiting"}"#.utf8)
        let state = try JSONDecoder().decode(HeronLiveActivityState.self, from: data)
        let legacy = LivingWorldEntry(state: state, date: start)
        XCTAssertNil(legacy.countdown)
        XCTAssertEqual(legacy.title, "Paused 0:20")
    }
}
