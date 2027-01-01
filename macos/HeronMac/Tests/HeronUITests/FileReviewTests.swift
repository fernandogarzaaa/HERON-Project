import XCTest
@testable import HeronCore
@testable import HeronUI

final class FileReviewTests: XCTestCase {
    private func snapshot(_ head: String, count: Int? = 10, limit: Int = 10, complete: Bool = true,
                          duplicate: Bool = false, url: String = "https://github.com/demo/example/pull/4",
                          base: String = "d", patch: String? = nil) throws -> PullEvidence {
        let sha = String(repeating: head, count: 40)
        var files = (0..<limit).map { index in
            ["path": duplicate ? "file" : "file-\(index)", "status": "modified",
             "sha": index == 4 ? sha : String(repeating: "a", count: 40)]
        }
        if let patch { files[0]["patch_hash"] = patch }
        var data: [String: Any] = [
            "url": url, "head": sha, "base": String(repeating: base, count: 40), "files_complete": complete, "files": files,
            "expected_checks": 1, "checks_complete": true,
            "checks": [["run_id": 42, "name": "mac", "state": "passed", "head": sha] as [String: Any]]
        ]
        data["expected_files"] = count
        return try CoreWire.decode(PullEvidence.self, JSONSerialization.data(withJSONObject: data))
    }

    func testTwoReviewWindowsCannotRestoreAFileMarkedUnread() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let head = try snapshot("b", count: 2, limit: 2)
        var first = FileReview(snapshot: head, defaults: defaults)
        for file in head.files { first.mark(file, read: true) }
        var second = FileReview(snapshot: head, defaults: defaults)
        first.mark(head.files[0], read: false)
        second.mark(head.files[1], read: false)
        XCTAssertEqual(FileReview(snapshot: head, defaults: defaults).unread, head.files)
        first.mark(head.files[0], read: true)
        second.mark(head.files[1], read: true)
        XCTAssertTrue(FileReview(snapshot: head, defaults: defaults).complete)
    }

    func testOnlyChangedFileReopensAndChecksNeverMarkRead() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var first = FileReview(snapshot: try snapshot("b"), defaults: defaults)
        XCTAssertTrue(first.snapshot.hasFullChecks)
        XCTAssertEqual(first.unread.count, 10)
        for file in first.snapshot.files { first.mark(file, read: true) }
        XCTAssertTrue(first.complete)
        var next = FileReview(snapshot: try snapshot("c"), defaults: defaults)
        XCTAssertEqual(next.unread.map(\.path), ["file-4"])
        next.mark(first.snapshot.files[4], read: true)
        XCTAssertFalse(next.complete)
        next.mark(next.snapshot.files[4], read: true)
        XCTAssertTrue(next.complete)
        next.mark(next.snapshot.files[0], read: false)
        XCTAssertEqual(FileReview(snapshot: next.snapshot, defaults: defaults).unread.map(\.path), ["file-0"])
        XCTAssertEqual(FileReview(snapshot: try snapshot("c", url: "another"), defaults: defaults).unread.count, 10)
    }

    func testRebaseWithANewPatchReopensOnlyTheChangedReviewEvenWhenTheBlobMatches() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let original = try snapshot("b", count: 2, limit: 2, patch: String(repeating: "1", count: 64))
        let revised = try snapshot("c", count: 2, limit: 2, patch: String(repeating: "2", count: 64))
        XCTAssertEqual(original.files.map(\.sha), revised.files.map(\.sha))
        var first = FileReview(snapshot: original, defaults: defaults)
        for file in original.files { first.mark(file, read: true) }
        XCTAssertTrue(first.complete)
        var refreshed = FileReview(snapshot: revised, defaults: defaults)
        XCTAssertEqual(refreshed.unread.map(\.path), ["file-0"])
        refreshed.mark(original.files[0], read: true)
        XCTAssertFalse(refreshed.complete)
        refreshed.mark(revised.files[0], read: true)
        XCTAssertTrue(refreshed.complete)
    }

    func testRetargetingTheSameHeadReopensReviewEvenWithIdenticalBlobs() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var original = FileReview(snapshot: try snapshot("b"), defaults: defaults)
        for file in original.snapshot.files { original.mark(file, read: true) }
        XCTAssertTrue(FileReview(snapshot: original.snapshot, defaults: defaults).complete)
        let changed = FileReview(snapshot: try snapshot("b", base: "e"), defaults: defaults)
        XCTAssertFalse(changed.complete)
        XCTAssertEqual(changed.unread.count, 10)
    }

    func testMissingDuplicateAndPartialListsCannotFinish() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var full = FileReview(snapshot: try snapshot("b"), defaults: defaults)
        for file in full.snapshot.files { full.mark(file, read: true) }
        for partial in try [snapshot("b", count: 0, limit: 0), snapshot("b", count: nil),
                            snapshot("b", limit: 9), snapshot("b", complete: false), snapshot("b", duplicate: true),
                            snapshot("b", patch: "invalid")] {
            XCTAssertFalse(partial.hasFullFileList)
            XCTAssertFalse(FileReview(snapshot: partial, defaults: defaults).complete)
        }
        XCTAssertTrue(FileReview(snapshot: full.snapshot, defaults: defaults).complete)
    }

    func testNestedEvidenceDecodesLocalAndRemoteHeadsAndRejectsMalformedIdentity() async throws {
        let client = PreviewCoreClient(endpoint: CoreEndpoint(port: 1, token: "test", backgroundOwner: true, version: "test"),
                                       now: Date(timeIntervalSince1970: 1))
        let head = String(repeating: "a", count: 40)
        let base = String(repeating: "b", count: 40)
        client.interceptCopies { request in
            guard request == .evidence(id: "s") else { throw CoreError.notFound }
            return Data(#"""
                {"local_head":"\#(base)","pull":{"url":"https://github.com/demo/example/pull/4","head":"\#(head)","base":"\#(base)",
                "files_complete":true,"expected_files":1,"files":[{"path":"a","sha":"\#(head)","status":"renamed","previous_path":"b"}],
                "checks_complete":true,"expected_checks":1,"checks":[{"name":"build","state":"skipped","head":"\#(head)"}]}}
                """#.utf8)
        }
        let response = try await client.repositoryEvidence(session: "s")
        XCTAssertEqual(response.localHead, base)
        XCTAssertEqual(response.pull?.head, head)
        XCTAssertEqual(response.pull?.files.first?.previousPath, "b")
        XCTAssertEqual(response.pull?.currentChecks.first?.state, .skipped)
        client.interceptCopies { _ in Data(#"{"local_head":"unverified","pull":null}"#.utf8) }
        do {
            _ = try await client.repositoryEvidence(session: "s")
            XCTFail("Malformed commit must be rejected")
        } catch CoreError.failed { }
    }

    func testEvidenceRequestIsReadOnlyAndScoped() {
        let wire = CopyRequest.evidence(id: "s/1").wire
        XCTAssertEqual(wire.method, "GET")
        XCTAssertEqual(wire.path, "/copies/s%2F1/evidence")
        XCTAssertNil(wire.body)
        XCTAssertTrue(wire.query.isEmpty)
    }
}
