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

    /// Somebody who picked the step below still gets the layout for large words, because the app draws them one step larger.
    func testLargeWordsGetTheirOwnLayout() {
        XCTAssertFalse(DynamicTypeSize.large.comfortable.isLarge)
        XCTAssertTrue(DynamicTypeSize.xxLarge.comfortable.isLarge)
    }

    /// A large sign in a small button ran over its edge, and a list row cut its words short.
    @MainActor func testASignStaysInItsPlaceAndARowMakesRoom() {
        func height(_ view: some View, _ size: DynamicTypeSize) -> CGFloat {
            UIHostingController(rootView: view.dynamicTypeSize(size)).sizeThatFits(in: CGSize(width: 200, height: 2000)).height
        }
        let sign = Image(systemName: "camera").fixedPlace()
        XCTAssertEqual(height(sign, .accessibility5), height(sign, .xxxLarge), accuracy: 0.5)
        XCTAssertLessThan(height(sign, .accessibility5), 44)
        let words = Text("Rehearse or read your feedback whenever you like")
        XCTAssertGreaterThan(height(words.lines(1), .accessibility5), height(words.lineLimit(1), .accessibility5) * 2)
        XCTAssertEqual(height(words.lines(1), .large), height(words.lineLimit(1), .large), accuracy: 0.5)
    }
}
#endif
