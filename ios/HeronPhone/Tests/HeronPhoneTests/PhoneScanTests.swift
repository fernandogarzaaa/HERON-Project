import XCTest
@testable import HeronInspector

final class PhoneScanTests: XCTestCase {
    private func word(_ text: String, _ x: CGFloat, _ y: CGFloat) -> ScanCell {
        ScanCell(text: text, box: CGRect(x: x, y: y, width: 0.2, height: 0.04), confidence: 0.98)
    }

    func testSeparateSignAndInstructionsStayOnThePageUntilReviewed() throws {
        let page = ScanText(cells: [
            word("15.50", 0.7, 0.8), word("-$", 0.4, 0.8), word("Total", 0.1, 0.8),
            word("Call the site next Friday", 0.1, 0.6), word("Send all files", 0.1, 0.4),
        ])
        let total = try XCTUnwrap(page.find("total").first)
        XCTAssertEqual(total.answer, .uncertain)
        XCTAssertEqual(total.row.text, "Total -$ 15.50")
        XCTAssertEqual(total.box, total.row.box)
        var drafts = page.suggestions
        XCTAssertEqual(drafts.map(\.title), ["Call the site next Friday", "Send all files"])
        XCTAssertTrue(drafts.allSatisfy { !$0.included && $0.due == nil })
        XCTAssertNil(NoteDraft.plan(drafts))
        let index = try XCTUnwrap(drafts.firstIndex { $0.id == 2 })
        drafts[index].title = "Call the site"
        drafts[index].included = true
        XCTAssertEqual(NoteDraft.plan(drafts), "Reviewed notes\n\n• Call the site\n")
        drafts[index].due = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertNil(NoteDraft.plan(drafts))
        XCTAssertEqual(drafts[index].source.text, "Call the site next Friday")
    }

    func testCurrencyAndMinusInSeparateCellsKeepTheWholeRefundForReview() throws {
        let page = ScanText(cells: [
            word("Total", 0.1, 0.8), word("-", 0.3, 0.8), word("CAD", 0.5, 0.8), word("15.50", 0.7, 0.8),
            word("-", 0.1, 0.6), word("CAD", 0.3, 0.6), word("15.50", 0.5, 0.6), word("refund", 0.7, 0.6),
            word("- Buy 5 labels", 0.1, 0.4),
        ])
        let total = try XCTUnwrap(page.find("total").first)
        XCTAssertEqual(total.answer, .uncertain)
        XCTAssertEqual(total.box, total.row.box)
        XCTAssertEqual(page.suggestions.map(\.title), ["Buy 5 labels"])
        let refund = try XCTUnwrap(page.find("refund").first)
        XCTAssertEqual(NoteDraft(refund.row).title, "- CAD 15.50 refund")
    }

    func testThePhoneSelectsTheValueAndRetainsTheRecognizedWordsAfterAnEdit() throws {
        let label = ScanCell(text: "Total", box: CGRect(x: 0.1, y: 0.3, width: 0.2, height: 0.04), confidence: 0.97)
        let value = ScanCell(text: "$48.00", box: CGRect(x: 0.7, y: 0.3, width: 0.2, height: 0.04), confidence: 0.99)
        let answer = try XCTUnwrap(ScanText(cells: [value, label]).find("What is the total?").first)
        XCTAssertEqual(answer.box, value.box)
        XCTAssertEqual(answer.answer, .amount("$48.00"))
        var draft = NoteDraft(answer.row)
        draft.title = "Review total"
        XCTAssertEqual(draft.source.text, "Total $48.00")
        XCTAssertNil(NoteDraft.plan([draft]))
    }

    @MainActor
    func testRemovingAPageClearsItsSourceAndOldChangesCannotCloseTheNextSelection() async throws {
        let reader = PageReview()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("sample.pdf")
        reader.choose(url)
        let first = try XCTUnwrap(reader.request)
        reader.choose(url, page: 2)
        reader.changed(first.id)
        XCTAssertEqual(reader.request?.number, 2)
        reader.clear()
        XCTAssertNil(reader.request)
        if case .empty = reader.state {} else { XCTFail("A cleared page should have no preview") }
    }
}
