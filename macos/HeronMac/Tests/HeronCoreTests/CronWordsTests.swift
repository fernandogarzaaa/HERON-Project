import XCTest
@testable import HeronCore

final class CronWordsTests: XCTestCase {
    func testCommonTimetablesAreSaidInWords() {
        for (cron, words) in [
            ("30 7 * * *", "Every day at 07:30"), ("0 8,18 * * *", "Every day at 08:00 and 18:00"),
            ("30 8 * * 1-5", "Weekdays at 08:30"), ("0 10 * * 0,6", "Weekends at 10:00"), ("0 10 * * 6-7", "Weekends at 10:00"),
            ("0 9 * * 1,3,0", "Mondays, Wednesdays and Sundays at 09:00"), ("0 9 1 * *", "On day 1 of each month at 09:00"),
            ("*/15 * * * *", "Every 15 minutes"), ("0 * * * *", "Every hour"), ("5 */2 * * *", "Every 2 hours, 5 min past"),
        ] { XCTAssertEqual(CronWords.describe(cron), words, cron) }
    }

    /// Words that are nearly right would be worse than the code.
    func testAnythingElseIsShownAsItIs() {
        for cron in ["*/7 * * * *", "0 9 1 * 1", "0 9 * 3 *", "0 9-17 * * *", "0 9 * * MON", "0 25 * * *", "0 9 * * 5-1", "0 9 * *"] {
            XCTAssertEqual(CronWords.describe(cron), "On a timetable: \(cron)")
        }
    }
}
