import XCTest
@testable import HeronCore
@testable import HeronUI

@MainActor
final class OwnCodeTests: XCTestCase {
    private nonisolated static func reply(folder: String?, opens: Bool) -> Data {
        let at = folder.map { "\"\($0)\"" } ?? "null"
        return Data(#"{"version":"0.4.3","commit":"b40259d16df1","repository":"https://github.com/fernandogarzaaa/HERON-Project","folder":\#(at),"missing":false,"suggested":["/Users/u/Heron"],"official":true,"open_pull_request":\#(opens),"changes":[{"session_id":"s1","title":"Teach Heron to count","stage":"its pull request is open","pull_request":"https://github.com/o/r/pull/9","release":null,"created_at":1},{"session_id":"s2","title":"Odd","stage":"started","pull_request":"https://evil.example/pull/9","release":"0.4.4","created_at":1}],"gaps":[{"what":"export a calendar","count":2}]}"#.utf8)
    }

    func testTheFolderAndTheSwitchAreSavedAsTheyWereChosen() async throws {
        let sent = Sent()
        let store = OwnCodeStore { request in
            let wire = request.wire
            sent.add("\(wire.method) \(wire.path) \(String(decoding: wire.body ?? Data(), as: UTF8.self))")
            guard case .setOwnCode(let folder, let opens) = request else { return Self.reply(folder: nil, opens: false) }
            return Self.reply(folder: folder ?? "/Users/u/Heron", opens: opens ?? false)
        }
        await store.load()
        let code = try XCTUnwrap(store.code)
        XCTAssertNil(code.folder)
        XCTAssertEqual(code.gaps.first?.count, 2)
        XCTAssertEqual(code.changes.map(\.page?.absoluteString), ["https://github.com/o/r/pull/9", nil], "only GitHub is opened")
        await store.use(folder: "/Users/u/Heron")
        XCTAssertEqual(store.code?.folder, "/Users/u/Heron")
        await store.setOpensPullRequest(true)
        XCTAssertEqual(store.code?.openPullRequest, true)
        XCTAssertEqual(sent.all, ["GET /evolution/code ", #"POST /evolution/code {"folder":"\/Users\/u\/Heron"}"#, #"POST /evolution/code {"open_pull_request":true}"#])
    }

    func testARefusedFolderIsExplainedAndNothingShownIsLost() async {
        let store = OwnCodeStore { request in
            if case .setOwnCode = request { throw CoreError.failed("That folder is not a copy of Heron's code.") }
            return Self.reply(folder: "/Users/u/Heron", opens: false)
        }
        await store.load()
        await store.use(folder: "/tmp")
        XCTAssertEqual(store.error, "That folder is not a copy of Heron's code.")
        XCTAssertEqual(store.code?.folder, "/Users/u/Heron")
        XCTAssertFalse(store.isSaving)
    }
}

private final class Sent: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []
    var all: [String] { lock.withLock { lines } }
    func add(_ line: String) { lock.withLock { lines.append(line) } }
}
