import XCTest
@testable import HeronCore

final class LibraryWireTests: XCTestCase {
    func testOpeningReadsOnlyAndOnlyEnableCarriesConsent() throws {
        let status = FilesRequest.library(.status).wire
        XCTAssertEqual(status.method, "GET")
        XCTAssertEqual(status.path, "/library")
        XCTAssertNil(status.body)
        let changes: [(LibraryCommand, [String: Any])] = [
            (.enable, ["action": "enable", "consent": true]),
            (.refresh, ["action": "refresh"]),
            (.stop, ["action": "stop"]),
            (.disable, ["action": "disable"])
        ]
        for (change, body) in changes {
            let request = FilesRequest.library(.change(change)).wire
            XCTAssertEqual(request.method, "POST")
            XCTAssertEqual(request.path, "/library")
            XCTAssertEqual(NSDictionary(dictionary: try XCTUnwrap(request.body)), NSDictionary(dictionary: body))
        }
    }

    func testSearchBindsTheRequestToTheReviewedScope() throws {
        XCTAssertNil(LibraryQuery("lookup", scopeRevision: " "))
        let revision = String(repeating: "a", count: 64)
        let query = try XCTUnwrap(LibraryQuery("lookup", scopeRevision: revision))
        let request = FilesRequest.library(.search(query: query, source: .email)).wire
        XCTAssertEqual(request.body?["scope_revision"] as? String, revision)
        XCTAssertEqual(request.body?["query"] as? String, "lookup")
        XCTAssertEqual(request.path, "/library/search")
    }

    func testSearchIsAnExplicitBoundedPostForEachLocalSource() throws {
        let query = try XCTUnwrap(LibraryQuery("  café & plans?  "))
        XCTAssertEqual(LibrarySource.allCases.map(\.rawValue), ["all", "mac", "email", "calendar", "documents", "history", "chats"])
        for source in LibrarySource.allCases {
            let request = FilesRequest.library(.search(query: query, source: source)).wire
            XCTAssertEqual(request.method, "POST")
            XCTAssertEqual(request.path, "/library/search")
            XCTAssertEqual(NSDictionary(dictionary: try XCTUnwrap(request.body)),
                           NSDictionary(dictionary: ["query": "café & plans?", "source": source.rawValue, "limit": 20]))
        }
        for invalid in ["", "  ", "???", "a\tb", "a\nb", "a\u{0000}", String(repeating: "家", count: 257)] {
            XCTAssertNil(LibraryQuery(invalid))
        }
        XCTAssertNotNil(LibraryQuery(String(repeating: "家", count: 256)))
    }

    func testPartialCoverageAndUnknownCountsAreDistinctFromZero() throws {
        let raw = """
        {"enabled":true,"scope_revision":"access-A","state":"partial","started_at":100,"finished_at":103,
         "files":41,"folders":3,"content":7,"unreadable":2,"omitted":10,"cloud_only":8,"roots":1,
         "sources":[{"id":"email","name":"Email","status":"indexed","count":0,"updated_at":99,"detail":"Mailbox"},
                    {"id":"app:gitlab","name":"GitLab","status":"on_request","count":null,"updated_at":null,"detail":"Ask first"}],
         "message":"Some folders could not be read."}
        """
        let status = try CoreWire.libraryStatus(Data(raw.utf8))
        XCTAssertEqual(status.scopeRevision, "access-A")
        XCTAssertEqual(status.state, .partial)
        XCTAssertEqual(status.startedAt, 100)
        XCTAssertEqual(status.finishedAt, 103)
        XCTAssertEqual([status.files, status.folders, status.content, status.unreadable, status.omitted, status.cloudOnly, status.roots],
                       [41, 3, 7, 2, 10, 8, 1])
        XCTAssertEqual(status.sources.map(\.count), [0, nil])
        XCTAssertEqual(status.sources.map(\.updatedAt), [99, nil])
        XCTAssertEqual(status.sources.map(\.state), [.indexed, .onRequest])
        let unfamiliar = try CoreWire.libraryStatus(Data(raw.replacingOccurrences(of: "on_request", with: "later").utf8))
        XCTAssertEqual(unfamiliar.sources.last?.state, .unknown)
        XCTAssertEqual(status.message, "Some folders could not be read.")
        for (key, value) in [("partial", "future"), ("\"content\":7", "\"content\":42"),
                             ("\"count\":0", "\"count\":-1"), ("\"cloud_only\":8", "\"cloud_only\":-1"),
                             ("\"enabled\":true", "\"enabled\":false"), ("\"scope_revision\":\"access-A\",", ""),
                             ("\"access-A\"", "null"), ("\"access-A\"", "\"  \"")] {
            XCTAssertThrowsError(try CoreWire.libraryStatus(Data(raw.replacingOccurrences(of: key, with: value).utf8)))
        }
    }

    func testSearchKeepsLiteralDisplayFieldsAndPartialIssues() throws {
        let raw = """
        {"scope_revision":"access-A","matches":[{"kind":"history","title":"[Plan](file:///x)","location":"AI sessions / Test",
        "excerpt":"Look at <this>","updated_at":27}],"issues":["Calendar unavailable"],"limited":true}
        """
        let results = try CoreWire.libraryResults(Data(raw.utf8))
        XCTAssertEqual(results.scopeRevision, "access-A")
        for value in ["null", "\"\"", "\"  \""] {
            XCTAssertThrowsError(try CoreWire.libraryResults(Data(raw.replacingOccurrences(of: "\"access-A\"", with: value).utf8)))
        }
        let missing = raw.replacingOccurrences(of: "\"scope_revision\":\"access-A\",", with: "")
        XCTAssertThrowsError(try CoreWire.libraryResults(Data(missing.utf8)))
        XCTAssertEqual(results.matches.first?.kind, .history)
        XCTAssertEqual(results.matches.first?.title, "[Plan](file:///x)")
        XCTAssertEqual(results.matches.first?.location, "AI sessions / Test")
        XCTAssertEqual(results.matches.first?.excerpt, "Look at <this>")
        XCTAssertEqual(results.matches.first?.updatedAt, 27)
        XCTAssertEqual(results.issues, ["Calendar unavailable"])
        XCTAssertTrue(results.limited)
    }

    func testPreviewHasSeparateFolderAndMacScopes() async throws {
        let client = PreviewCoreClient()
        let folder = "/sample/Papers"
        _ = try await client.fileFolders(.add(path: folder))
        guard case let .status(initial) = try await client.library(.status) else { return XCTFail("Missing status") }
        XCTAssertFalse(initial.enabled)
        XCTAssertNil(initial.scopeRevision)
        let query = try XCTUnwrap(LibraryQuery("budget"))
        do {
            _ = try await client.library(.search(query: query, source: .all))
            XCTFail("Search must be off before consent")
        } catch let error as CoreError {
            guard case .failed = error else { return XCTFail("Expected a disabled search") }
        }
        guard case let .status(start) = try await client.library(.change(.enable)) else { return XCTFail("No scan") }
        XCTAssertEqual(start.state, .scanning)
        XCTAssertNotNil(start.scopeRevision)
        guard case let .status(stopped) = try await client.library(.change(.stop)) else { return XCTFail("No status") }
        XCTAssertEqual(stopped.state, .stopped)
        XCTAssertTrue(stopped.enabled)
        guard case let .status(next) = try await client.library(.change(.refresh)) else { return XCTFail("No new scan") }
        XCTAssertNotEqual(next.scopeRevision, start.scopeRevision)
        guard case let .results(files) = try await client.library(.search(query: query, source: .mac)) else { return XCTFail("No files") }
        XCTAssertEqual(files.matches.map(\.kind), [.file])
        XCTAssertEqual(files.scopeRevision, next.scopeRevision)
        guard case let .status(progress) = try await client.library(.status) else { return XCTFail("No status") }
        XCTAssertEqual(progress.state, .partial)
        XCTAssertEqual(progress.scopeRevision, next.scopeRevision)
        guard case let .status(off) = try await client.library(.change(.disable)) else { return XCTFail("No status") }
        XCTAssertFalse(off.enabled)
        XCTAssertNil(off.scopeRevision)
        XCTAssertEqual(off.files, 0)
        let folders = try await client.fileFolders(.list)
        XCTAssertEqual(folders.folders.map(\.path), [folder])
    }
}
