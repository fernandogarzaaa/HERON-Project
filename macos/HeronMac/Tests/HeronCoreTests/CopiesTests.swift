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
        XCTAssertEqual(CopyRequest.start(folder: nil, name: "x", branch: "dev").wire.body?["branch"] as? String, "dev")
        XCTAssertEqual(CopyRequest.branches(folder: "/a b").wire.query, [URLQueryItem(name: "folder", value: "/a b")])
        let care = CopyRequest.lookAfter(id: "s", PullRequestCare(on: true, merge: "merge")).wire
        XCTAssertEqual(care.path, "/copies/s/look-after")
        XCTAssertEqual(care.body?["merge"] as? String, "merge")
        XCTAssertEqual(PullRequestCare(on: false, push: true, merge: "merge"), PullRequestCare(on: false), "off is off")
    }

    func test_thePullRequestOfACopyIsRead() throws {
        let copy = try CoreWire.decode(ProjectCopy.self, Data(#"{"session_id":"s","title":"T","project":"/p","path":"/c","branch":"heron/t","from_branch":"main","conflicts":[],"created_at":1795003200,"doing":"idle","part_of":"Ship the shop","pull_request":{"url":"https://github.com/o/shop/pull/7","on":true,"push":false,"merge":"squash","stage":"watching","note":"Checks are running.","tries":0,"outsiders":0}}"#.utf8))
        XCTAssertEqual(copy.pullRequest?.care, PullRequestCare(on: true, merge: "squash"))
        XCTAssertEqual(copy.pullRequest?.ended, false)
        XCTAssertEqual(copy.partOf, "Ship the shop")
    }
}
