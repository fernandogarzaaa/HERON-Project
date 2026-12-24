import XCTest
@testable import HeronCore

final class CopiesTests: XCTestCase {
    func test_theCoresAnswersAreRead() throws {
        let copy = try CoreWire.decode(ProjectCopy.self, Data(#"{"session_id":"s","title":"Add a dark mode","project":"/Users/sam/shop","path":"/Users/sam/HeronCopies/shop-add","branch":"heron/add-a-dark-mode","from_branch":"main","conflicts":[],"created_at":1795003200,"doing":"waiting","uncommitted":2}"#.utf8))
        XCTAssertEqual(copy.projectName, "shop")
        XCTAssertEqual(copy.doing, .waiting)
        XCTAssertEqual(copy.uncommitted, 2)

        let changes = try CoreWire.decode(CopyChanges.self, Data(#"{"tree":"t1","files":[{"path":"a.css","status":"changed","added":2,"removed":1,"lines":["@@ -1 +1,2 @@","-a","+b","+c"],"truncated":false},{"path":"logo.png","status":"created","added":null,"removed":null,"lines":[],"truncated":false},{"path":"run.sh","status":"changed","added":0,"removed":0,"lines":[],"truncated":false}],"unsaved":true,"behind":1,"skipped":["vendor/lib"]}"#.utf8))
        XCTAssertEqual([changes.added, changes.removed], [2, 1])
        XCTAssertNil(changes.diffs[0].note)
        XCTAssertEqual(changes.diffs[1].note, "This file is not text, so its changes can't be shown.")
        XCTAssertEqual(changes.diffs[2].note, "Only the file's permissions changed.")
    }

    func test_aRefusalKeepsItsReasonAndAnyOtherFailureIsNotOne() throws {
        let refusal = try XCTUnwrap(CopyRefusal(body: Data(#"{"error":"conflicts","message":"The project changed the same lines in: a.css.","files":["a.css"]}"#.utf8)))
        XCTAssertEqual(refusal.reason, .conflicts)
        XCTAssertEqual(refusal.files, ["a.css"])
        XCTAssertEqual(refusal.localizedDescription, "The project changed the same lines in: a.css.")
        XCTAssertNil(CopyRefusal(body: Data(#"{"error":"session_busy","message":"Heron is still replying."}"#.utf8)))
    }

    func test_eachActionNamesTheChangesItIsAbout() {
        let save = CopyRequest.save(id: "s-1", tree: "t1", message: "Dark mode").wire
        XCTAssertEqual(save.path, "/copies/s%2D1/save")
        XCTAssertEqual(save.body as? [String: String], ["tree": "t1", "message": "Dark mode"])
        XCTAssertEqual(CopyRequest.discard(id: "s", sure: true).wire.query, [URLQueryItem(name: "sure", value: "true")])
        XCTAssertTrue(CopyRequest.discard(id: "s", sure: false).wire.query.isEmpty)
        XCTAssertNil(CopyRequest.start(folder: nil, name: "x").wire.body?["folder"])
    }
}
