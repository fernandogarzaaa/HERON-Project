import XCTest
@testable import HeronUI

final class UnrestrictedNoticeTests: XCTestCase {
    func testTheBannerShowsOnlyWhileUnrestrictedModeIsOn() {
        XCTAssertFalse(UnrestrictedCopy.showsBanner(unrestricted: nil))
        XCTAssertFalse(UnrestrictedCopy.showsBanner(unrestricted: false))
        XCTAssertTrue(UnrestrictedCopy.showsBanner(unrestricted: true))
    }

    func testTheBannerNamesTheModeAndAddsRemainingTimeWhenTheComputerSaidWhenItEnds() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertEqual(UnrestrictedCopy.bannerText(now: now), UnrestrictedCopy.banner)
        XCTAssertEqual(UnrestrictedCopy.bannerText(until: now.addingTimeInterval(90 * 60), now: now),
                       "\(UnrestrictedCopy.banner) 1 h 30 min left.")
        XCTAssertEqual(UnrestrictedCopy.bannerText(until: Date(timeIntervalSince1970: 1_800_003_600), now: Date(timeIntervalSince1970: 1_800_000_000)),
                       "\(UnrestrictedCopy.banner) 1 h left.")
        XCTAssertEqual(UnrestrictedCopy.bannerText(until: now.addingTimeInterval(45), now: now),
                       "\(UnrestrictedCopy.banner) less than a minute left.")
        XCTAssertEqual(UnrestrictedCopy.remaining(20 * 60), "20 min")
        XCTAssertTrue(UnrestrictedCopy.banner.contains("Unrestricted mode is on"))
    }
}
