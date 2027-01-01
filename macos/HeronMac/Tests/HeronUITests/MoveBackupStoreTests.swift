import XCTest
import HeronCore
@testable import HeronUI

@MainActor
final class MoveBackupStoreTests: XCTestCase {
    private static let contents = #"{"format":1,"heron":"0.4.2","created_at":1798119231,"conversations":1,"memories":2,"agents":0,"schedules":0,"skills":3}"#
    private final class Asked: @unchecked Sendable {
        private let lock = NSLock()
        private var requests: [MoveBackupRequest] = []
        func add(_ r: MoveBackupRequest) { lock.withLock { requests.append(r) } }
        var all: [MoveBackupRequest] { lock.withLock { requests } }
    }

    private func makeStore() -> (MoveBackupStore, Asked) {
        let client = PreviewCoreClient(), asked = Asked(), contents = Self.contents
        client.interceptMoveBackup { request in
            asked.add(request)
            switch request {
            case .status:
                return Data(#"{"last_made":1798119231,"left_out":["Sign-ins."],"extension":"heronbackup","min_password":12,"pending":false,"report":{"at":1,"ok":false,"notes":["Why."]}}"#.utf8)
            case .look(_, let password) where password != "river otter 42": throw CoreError.failed("That is not the password of this backup, or the file is damaged.")
            case .make, .look: return Data(#"{"manifest":\#(contents),"left_out":[]}"#.utf8)
            case .restore: return Data(#"{"manifest":\#(contents),"restart_needed":true}"#.utf8)
            case .cancelRestore: return Data(#"{"pending":false}"#.utf8)
            case .forgetReport: return Data(#"{"report":null}"#.utf8)
            }
        }
        return (MoveBackupStore(client: client), asked)
    }

    func testWhatTheCoreSaysIsShown() async {
        let (store, _) = makeStore()
        await store.load()
        XCTAssertEqual(store.leftOut, ["Sign-ins."])
        XCTAssertEqual(store.status?.report?.ok, false)
        XCTAssertEqual(store.status?.report?.notes, ["Why."])
        XCTAssertEqual(store.problem(password: "elevenchars", again: "elevenchars"), "Use at least 12 characters.")
        XCTAssertEqual(store.problem(password: "river otter 42", again: "river otter"), "The two passwords are not the same.")
        XCTAssertNil(store.problem(password: "river otter 42", again: "river otter 42"))
    }

    func testAFileIsMadeAndSaysWhatItHolds() async throws {
        let (store, asked) = makeStore()
        let made = await store.make(to: URL(fileURLWithPath: "/tmp/a b.heronbackup"), password: "river otter 42")
        XCTAssertTrue(made)
        XCTAssertEqual(asked.all.first, .make(path: "/tmp/a b.heronbackup", password: "river otter 42"))
        XCTAssertEqual(MoveBackupStore.words(try XCTUnwrap(store.saved?.contents)), "1 conversation, 2 memories, 0 agents, 0 schedules and 3 skills")
    }

    func testAWrongPasswordIsSaidAndNothingIsRestored() async {
        let (store, asked) = makeStore()
        let file = URL(fileURLWithPath: "/tmp/a.heronbackup")
        let wrong = await store.look(at: file, password: "nope")
        XCTAssertNil(wrong)
        XCTAssertEqual(store.error, "That is not the password of this backup, or the file is damaged.")
        XCTAssertFalse(store.isWorking)
        let right = await store.look(at: file, password: "river otter 42")
        XCTAssertEqual(right?.skills, 3)
        XCTAssertNil(store.error)
        let ready = await store.restore(file, password: "river otter 42")
        XCTAssertTrue(ready)
        XCTAssertEqual(asked.all.last, .restore(path: file.path, password: "river otter 42"))
    }
}
