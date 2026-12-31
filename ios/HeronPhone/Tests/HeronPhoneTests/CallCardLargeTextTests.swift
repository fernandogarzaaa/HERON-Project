#if os(iOS)
import XCTest
@testable import HeronPhone

final class CallCardLargeTextTests: XCTestCase {
    func testACardOnACallIsShortWithVeryLargeText() {
        XCTAssertFalse(CallCardView.showsDetails(on: .call, largeText: true))
        XCTAssertTrue(CallCardView.showsDetails(on: .call, largeText: false))
        XCTAssertTrue(CallCardView.showsDetails(on: .chat, largeText: true), "In the conversation the card scrolls, so it stays whole")
    }
}
#endif
