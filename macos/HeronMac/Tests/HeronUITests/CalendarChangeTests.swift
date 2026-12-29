import XCTest
@testable import HeronCore
@testable import HeronUI

@MainActor
final class CalendarChangeTests: XCTestCase {
    func testOriginalOccurrenceDistinguishesAdjacentWeeks() {
        let first = Date(timeIntervalSince1970: 1_800_000_000)
        let second = first.addingTimeInterval(7 * 86_400)
        let key = SystemCalendarAccess.occurrenceID(calendar: "one", item: "series", original: first)
        XCTAssertEqual(key, SystemCalendarAccess.occurrenceID(calendar: "one", item: "series", original: first))
        XCTAssertNotEqual(key, SystemCalendarAccess.occurrenceID(calendar: "one", item: "series", original: second))
        XCTAssertNotEqual(key, SystemCalendarAccess.occurrenceID(calendar: "two", item: "series", original: first))
        XCTAssertNotEqual(key, SystemCalendarAccess.occurrenceID(calendar: "one", item: "series", original: nil))
    }

    func testTodayReadsChangesWithoutAddingMeetingsOnOlderComputers() throws {
        let day = #"{"events":[],"due_tasks":[],"open_tasks":0,"heron_tasks":0,"waiting":0,"unconfirmed":0,"new_mail":0,"unread":0,"paused":false}"#
        let old = try CoreWire.today(Data(day.utf8))
        XCTAssertTrue(old.calendarChanges.isEmpty)
        let body = day.dropLast() + #","calendar_changes":["Moved A · 09:00 UTC+10:00 → 10:00 UTC+10:00","Canceled B"]}"#
        let current = try CoreWire.today(Data(body.utf8))
        XCTAssertEqual(current.calendarChanges, ["Moved A · 09:00 UTC+10:00 → 10:00 UTC+10:00", "Canceled B"])
        XCTAssertTrue(current.events.isEmpty)
    }
}
