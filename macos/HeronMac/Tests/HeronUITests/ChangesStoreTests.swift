import XCTest
import HeronCore
@testable import HeronUI

/// A stand-in for the core's timeline: what it holds, and what was asked of it.
private final class Ledger: @unchecked Sendable {
    private let lock = NSLock()
    private var asked: [ChangeRequest] = []
    private var undone: Set<Int> = []
    let base = 1_795_003_200

    var requests: [ChangeRequest] { lock.withLock { asked } }

    private func row(_ id: Int, _ ago: Int, _ run: String, _ job: String, _ title: String, _ undo: String, why: String? = nil) -> String {
        let state = undone.contains(id) ? "undone" : undo
        return #"{"id":\#(id),"ts":\#(base - ago),"session_id":"s-\#(run)","run_id":"\#(run)","job":"\#(job)","origin":"user","tool":"edit_file","kind":"file","title":"\#(title)","path":null,"finished":true,"outside":false,"undo":"\#(state)","why":\#(why.map { "\"\($0)\"" } ?? "null"),"undone_at":null}"#
    }

    func answer(_ request: ChangeRequest) throws -> Data {
        lock.lock(); defer { lock.unlock() }
        asked.append(request)
        switch request {
        case .list(let before, _, _):
            let rows = before == nil
                ? [row(9, 0, "a", "Tidy the budget", "Changed budget.md", "available"),
                   row(8, 10, "a", "Tidy the budget", "Created notes.md", "blocked", why: "It was changed since."),
                   row(7, 20, "b", "⏰ Morning digest", "Sent an email", "never", why: "It was sent.")]
                : [row(6, 200_000, "b", "⏰ Morning digest", "Added a task", "available")]
            return Data(#"{"changes":[\#(rows.joined(separator: ","))],"next":\#(before == nil ? "7" : "null")}"#.utf8)
        case .preview(let id):
            guard id == 9 else { throw CoreError.failed("This can't be taken back now.") }
            return Data(#"{"files":[{"path":"budget.md","status":"changed","added":1,"removed":1,"lines":["@@ -1 +1 @@","-b","+a"],"truncated":false,"note":null}],"text":"budget.md goes back."}"#.utf8)
        case .undo(let ids):
            undone.formUnion(ids.filter { $0 != 8 })
            let results = ids.map { $0 == 8 ? #"{"id":8,"undone":false,"why":"It was changed since."}"# : #"{"id":\#($0),"undone":true,"why":null}"# }
            return Data(#"{"results":[\#(results.joined(separator: ","))]}"#.utf8)
        }
    }
}

@MainActor
final class ChangesStoreTests: XCTestCase {
    private func make() -> (ChangesStore, Ledger) {
        let client = PreviewCoreClient(endpoint: CoreEndpoint(port: 1, token: "t", backgroundOwner: true, version: "test"),
                                       now: Date(timeIntervalSince1970: 1_795_003_200))
        let ledger = Ledger()
        client.interceptChanges { try ledger.answer($0) }
        return (ChangesStore(client: client), ledger)
    }

    private var utc: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    func testChangesAreGroupedByDayAndJob() async {
        let (store, _) = make()
        await store.load()
        await store.loadOlder()
        XCTAssertNil(store.next)
        let days = store.days(calendar: utc)
        XCTAssertEqual(days.map { $0.jobs.map(\.title) }, [["Tidy the budget", "Morning digest"], ["Morning digest"]])
        XCTAssertEqual(days[0].jobs[0].changes.map(\.id), [9, 8])
        XCTAssertTrue(days[0].jobs[0].offersUndoAll)
        XCTAssertFalse(days[0].jobs[1].offersUndoAll, "a sent email can't be taken back")
        XCTAssertFalse(days[1].jobs[0].offersUndoAll, "one change has its own button")
    }

    func testNothingIsUndoneBeforeTheOwnerHasSeenWhatHappens() async throws {
        let (store, ledger) = make()
        await store.load()
        XCTAssertFalse(store.canConfirm)
        await store.ask(store.changes[0])
        XCTAssertEqual(store.preview?.files.map(\.path), ["budget.md"])
        XCTAssertFalse(ledger.requests.contains { if case .undo = $0 { true } else { false } })
        await store.confirm()
        XCTAssertEqual(store.outcome, "Took back 1 change.")
        XCTAssertEqual(store.changes[0].undo, .undone)
        XCTAssertFalse(store.canConfirm, "a second press does nothing")
        store.close()
        XCTAssertNil(store.asking)
    }

    func testUndoAllSaysWhatWasLeftAlone() async {
        let (store, ledger) = make()
        await store.load()
        store.askAll(store.days(calendar: utc)[0].jobs[0])
        await store.confirm()
        XCTAssertTrue(ledger.requests.contains(.undo(ids: [9, 8])))
        XCTAssertEqual(store.outcome, "Took back 1 change.\nNot undone: Created notes.md. It was changed since.")
    }

    func testAChangeThatCanNoLongerBeUndoneSaysSo() async {
        let (store, _) = make()
        await store.load()
        await store.ask(store.changes[1])
        XCTAssertEqual(store.failure, "This can't be taken back now.")
        XCTAssertFalse(store.canConfirm)
    }

    func testTheTimelineOpensAtOneJob() async {
        let (store, ledger) = make()
        store.run = "a"
        store.onlyUndoable = true
        await store.load()
        XCTAssertEqual(ledger.requests, [.list(before: nil, run: "a", undoable: true)])
    }
}
