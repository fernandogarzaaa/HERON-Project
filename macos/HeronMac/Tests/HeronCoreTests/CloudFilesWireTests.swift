import XCTest
@testable import HeronCore

final class CloudFilesWireTests: XCTestCase {
    func testEveryOperationUsesThePrivatePostBody() throws {
        let requests: [(CloudFilesRequest, [String: Any])] = [
            (.begin(provider: .microsoft, clientID: "desktop", consent: true),
             ["action": "begin", "provider": "microsoft", "client_id": "desktop", "consent": true]),
            (.begin(provider: .google, clientID: "desktop", clientSecret: "made-up", consent: true),
             ["action": "begin", "provider": "google", "client_id": "desktop", "client_secret": "made-up", "consent": true]),
            (.status(session: "session-id"), ["action": "status", "session": "session-id"]),
            (.search(session: "session-id", revision: 1, query: "draft"),
             ["action": "search", "session": "session-id", "revision": 1, "query": "draft"]),
            (.more(session: "session-id", revision: 2, cursor: "page"),
             ["action": "more", "session": "session-id", "revision": 2, "cursor": "page"]),
            (.open(session: "session-id", revision: 3, item: "opaque"),
             ["action": "open", "session": "session-id", "revision": 3, "item": "opaque"]),
            (.cancel(session: "session-id", revision: 3), ["action": "cancel", "session": "session-id", "revision": 3]),
            (.disconnect(session: "session-id"), ["action": "disconnect", "session": "session-id"])
        ]
        for (command, body) in requests {
            let request = FilesRequest.cloud(command).wire
            XCTAssertEqual(request.method, "POST")
            XCTAssertEqual(request.path, "/files/cloud")
            XCTAssertEqual(NSDictionary(dictionary: try XCTUnwrap(request.body)), NSDictionary(dictionary: body))
        }
    }

    func testOriginalCanExplainAnOmittedKeyWithoutReceivingTheKey() throws {
        let link = try XCTUnwrap(URL(string: "https://drive.google.com/drive/folders/B2"))
        let clean = Data(#"{"status":"original","url":"https://drive.google.com/drive/folders/B2","key_removed":true}"#.utf8)
        let ordinary = Data(#"{"status":"original","url":"https://drive.google.com/drive/folders/B2"}"#.utf8)
        XCTAssertEqual(try CoreWire.decode(CloudFilesResponse.self, clean), .original(link, keyRemoved: true))
        XCTAssertEqual(try CoreWire.decode(CloudFilesResponse.self, ordinary), .original(link))
    }

    func testTypedRepliesExposeOnlyDisplayedMetadataAndClosedErrors() throws {
        let ready = try CoreWire.decode(CloudFilesResponse.self, Data(#"{"status":"ready","expires_in":120,"label":"Example"}"#.utf8))
        XCTAssertEqual(ready, .ready(label: "Example", expiresIn: 120))
        let raw = #"{"status":"page","files":[{"id":"opaque","name":"Notes","folder":true,"modified":1735689600,"body":"unused"}],"cursor":"next","incomplete":false}"#
        guard case let .page(files, cursor, incomplete) = try CoreWire.decode(CloudFilesResponse.self, Data(raw.utf8)) else {
            return XCTFail("Expected a page")
        }
        XCTAssertEqual(files.map(\.name), ["Notes"])
        XCTAssertEqual(files.first?.modified, 1735689600)
        XCTAssertEqual(files.first?.folder, true)
        XCTAssertEqual(cursor, "next")
        XCTAssertFalse(incomplete)
        let cancelled = Data(#"{"status":"cancelled"}"#.utf8)
        XCTAssertEqual(try CoreWire.decode(CloudFilesResponse.self, cancelled), .cancelled)
        for (reason, expected) in [("restart_search", CloudFilesIssue.restartSearch), ("cancelled", .cancelled), ("sensitive-extra-data", .provider)] {
            let reply = Data(#"{"status":"failed","reason":"\#(reason)"}"#.utf8)
            XCTAssertThrowsError(try CoreWire.decode(CloudFilesResponse.self, reply)) { error in
                XCTAssertEqual(error as? CloudFilesIssue, expected)
            }
        }
    }
}
