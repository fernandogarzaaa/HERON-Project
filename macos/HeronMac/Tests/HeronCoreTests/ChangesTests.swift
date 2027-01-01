import XCTest
@testable import HeronCore

final class ChangesTests: XCTestCase {
    func test_theCoresAnswersAreRead() throws {
        let page = try CoreWire.decode(ChangePage.self, Data(#"{"changes":[{"id":9,"ts":1795003200,"session_id":"s1","run_id":"turn:1","job":"Tidy the budget","origin":"user","tool":"edit_file","kind":"file","title":"Changed budget.md","path":"/Users/sam/budget.md","finished":true,"outside":true,"undo":"available","why":null,"undone_at":null},{"id":8,"ts":1795003100,"session_id":"s1","run_id":"turn:1","job":"Tidy the budget","origin":"user","tool":"send_email","kind":"message","title":"Sent an email","path":null,"finished":true,"outside":false,"undo":"never","why":"It was sent.","undone_at":null}],"next":8}"#.utf8))
        XCTAssertEqual(page.next, 8)
        XCTAssertEqual(page.changes.map(\.undo), [.available, .never])
        XCTAssertEqual(page.changes[0].runId, "turn:1")
        XCTAssertEqual(page.changes[0].path, "/Users/sam/budget.md")
        XCTAssertTrue(page.changes[0].outside)
        XCTAssertEqual(page.changes[1].why, "It was sent.")
        XCTAssertEqual(page.changes[0].date, Date(timeIntervalSince1970: 1_795_003_200))
    }

    func test_eachRequestNamesWhatItIsAbout() {
        let list = ChangeRequest.list(before: 7, run: "turn:1", undoable: true).wire
        XCTAssertEqual(list.path, "/changes")
        XCTAssertEqual(list.query, [URLQueryItem(name: "limit", value: "100"), URLQueryItem(name: "before", value: "7"),
                                    URLQueryItem(name: "run", value: "turn:1"), URLQueryItem(name: "undoable", value: "true")])
        XCTAssertEqual(ChangeRequest.list(before: nil, run: nil, undoable: false).wire.query, [URLQueryItem(name: "limit", value: "100")])
        XCTAssertEqual(ChangeRequest.preview(id: 9).wire.path, "/changes/9/preview")
        XCTAssertEqual(ChangeRequest.undo(ids: [9, 8]).wire.method, "POST")
        XCTAssertEqual(ChangeRequest.undo(ids: [9, 8]).wire.body?["ids"] as? [Int], [9, 8])
    }
}
