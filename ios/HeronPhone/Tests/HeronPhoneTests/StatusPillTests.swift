#if os(iOS)
import UIKit
import XCTest
@testable import HeronPhone

final class StatusPillTests: XCTestCase {
    func testTheDemoComputersNameFitsItsPill() {
        let font = UIFont.systemFont(ofSize: UIFont.preferredFont(forTextStyle: .subheadline, compatibleWith: UITraitCollection(preferredContentSizeCategory: .large)).pointSize, weight: .semibold)
        let name = ("Demo computer" as NSString).size(withAttributes: [.font: font]).width
        XCTAssertLessThanOrEqual(name.rounded(.up) + StatusPill.around, StatusPill.widest)
    }
}
#endif
