#if os(iOS)
import SwiftUI
import XCTest
@testable import HeronPhone

final class ComfortableTextTests: XCTestCase {
    func testTheUsualSizesAreOneStepLarger() {
        XCTAssertEqual(DynamicTypeSize.large.comfortable, .xLarge)
        XCTAssertEqual(DynamicTypeSize.xxLarge.comfortable, .xxxLarge)
    }

    func testAChosenSmallOrVeryLargeSizeStays() {
        for size in [DynamicTypeSize.xSmall, .small, .medium, .xxxLarge, .accessibility1, .accessibility5] { XCTAssertEqual(size.comfortable, size) }
    }

    /// The names on the lake are measured with one and drawn with the other.
    func testMeasuredAndDrawnWordsTakeTheSameStep() {
        for size in DynamicTypeSize.allCases {
            XCTAssertEqual(DynamicTypeSize(UIContentSizeCategory(size).comfortable), size.comfortable)
        }
    }

    func testLargerNeverBecomesSmaller() {
        let steps = DynamicTypeSize.allCases.sorted().map(\.comfortable)
        XCTAssertEqual(steps, steps.sorted())
    }
}
#endif
