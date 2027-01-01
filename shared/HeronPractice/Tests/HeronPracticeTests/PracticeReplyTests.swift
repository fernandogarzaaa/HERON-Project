import Foundation
import XCTest
@testable import HeronPractice

final class PracticeReplyTests: XCTestCase {
    func testRustPracticeReplyOpensWithAllGoalsAndFeedback() throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "PracticeReply", withExtension: "json"))
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let item = try decoder.decode(Practice.self, from: Data(contentsOf: url))
        XCTAssertEqual(item.id, "p1")
        XCTAssertEqual(item.revision, 1)
        XCTAssertEqual(item.lines.count, 3)
        XCTAssertEqual(item.rubric.earned, 2)
        XCTAssertEqual(item.rubric.possible, 4)
        XCTAssertEqual(item.rubric.criteria.filter(\.met).map(\.id), ["role", "number"])
        XCTAssertEqual(item.numbers.cutIn, 1)
        XCTAssertEqual(item.feedback?.good.first?.quote, item.lines[1].text)
        XCTAssertEqual(item.rubric.criteria.last?.evidence, item.lines[1].text)
    }
}
