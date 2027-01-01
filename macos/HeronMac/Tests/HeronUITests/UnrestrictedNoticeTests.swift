import XCTest
@testable import HeronUI

final class UnrestrictedNoticeTests: XCTestCase {
    func testTheBannerShowsOnlyWhileUnrestrictedModeIsOn() {
        XCTAssertFalse(UnrestrictedCopy.showsBanner(unrestricted: nil))
        XCTAssertFalse(UnrestrictedCopy.showsBanner(unrestricted: false))
        XCTAssertTrue(UnrestrictedCopy.showsBanner(unrestricted: true))
    }

    func testTheBannerNamesTheModeAndWhenItEnds() {
        XCTAssertTrue(UnrestrictedCopy.banner.contains("Unrestricted mode is on"))
        XCTAssertEqual(UnrestrictedCopy.status(UnrestrictedCopy.banner, window: nil), UnrestrictedCopy.banner)
    }
}
