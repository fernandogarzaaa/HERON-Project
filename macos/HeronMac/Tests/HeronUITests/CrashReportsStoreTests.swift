import XCTest
import HeronCore
@testable import HeronUI

@MainActor
final class CrashReportsStoreTests: XCTestCase {
    /// A core that remembers the switch and holds two reports.
    private final class FakeCore: @unchecked Sendable {
        private let lock = NSLock()
        private var enabled = false
        private var ids = ["b", "a"]

        func answer(_ request: CrashReportRequest) throws -> Data {
            try lock.withLock {
                switch request {
                case .list, .coreEnded: break
                case .set(let on): enabled = on
                case .delete(let id):
                    guard ids.contains(id) else { throw CoreError.failed("That report is not there any more.") }
                    ids.removeAll { $0 == id }
                case .send(let id, let text):
                    guard text.contains("panic") else { throw CoreError.failed("It is not the text that was shown.") }
                    if id == "a" { throw CoreError.failed("The report could not be sent.") }
                case .deleteAll: ids = []
                }
                let reports = ids.map { #"{"id":"\#($0)","title":"Report \#($0)","text":"{\n  \"what\": \"panic\"\n}\n"}"# }.joined(separator: ",")
                return Data(#"{"enabled":\#(enabled),"can_send":true,"reports":[\#(reports)]}"#.utf8)
            }
        }
    }

    private func makeStore() -> CrashReportsStore {
        let core = FakeCore(), client = PreviewCoreClient()
        client.interceptCrashReports { try core.answer($0) }
        return CrashReportsStore(client: client)
    }

    func test_reportsAreOffUntilThePersonTurnsThemOn() async {
        let store = CrashReportsStore(client: PreviewCoreClient())
        XCTAssertFalse(store.isOn)
        await store.load()
        XCTAssertFalse(store.isOn)
        XCTAssertTrue(store.reports.isEmpty)
        let switched = makeStore()
        await switched.setOn(true)
        XCTAssertTrue(switched.isOn)
        await switched.setOn(false)
        XCTAssertFalse(switched.isOn)
        XCTAssertEqual(switched.reports.count, 2, "turning it off keeps the reports that are there")
    }

    func test_onlyTheReportThatWasSentCountsAsSent() async {
        let store = makeStore()
        await store.load()
        XCTAssertTrue(store.canSend)
        XCTAssertTrue(store.sent.isEmpty, "loading sends nothing")
        for report in store.reports { await store.send(report) }
        XCTAssertEqual(store.sent, ["b"])
        XCTAssertEqual(store.error, "The report could not be sent.")
        XCTAssertNil(store.sending)
        XCTAssertEqual(store.reports.count, 2, "a sent report stays on this Mac")
        let without = CrashReportsStore(client: PreviewCoreClient())
        await without.load()
        XCTAssertFalse(without.canSend)
    }

    func test_reportsAreDeletedOneByOneOrAll() async throws {
        let store = makeStore()
        await store.load()
        XCTAssertEqual(store.reports.map(\.id), ["b", "a"])
        let first = try XCTUnwrap(store.reports.first)
        await store.delete(first)
        XCTAssertEqual(store.reports.map(\.id), ["a"])
        await store.delete(first)
        XCTAssertEqual(store.error, "That report is not there any more.")
        await store.deleteAll()
        XCTAssertTrue(store.reports.isEmpty)
        XCTAssertNil(store.error)
    }

    func test_aSavedReportIsExactlyTheTextThatWasShown() async throws {
        let store = makeStore()
        await store.load()
        let report = try XCTUnwrap(store.reports.first)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("heron-crash-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        store.save(report, to: file)
        XCTAssertNil(store.error)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), report.text)
        store.save(report, to: file.appendingPathComponent("no-such-folder"))
        XCTAssertNotNil(store.error)
    }
}
