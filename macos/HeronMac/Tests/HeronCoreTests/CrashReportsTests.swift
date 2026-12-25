import XCTest
@testable import HeronCore

final class CrashReportsTests: XCTestCase {
    func test_eachRequestNamesItsRouteAndAnExitIsOnlyAKindAndANumber() throws {
        XCTAssertEqual(CrashReportRequest.list.wire.path, "/crash-reports")
        XCTAssertEqual(CrashReportRequest.set(enabled: true).wire.body as? [String: Bool], ["enabled": true])
        XCTAssertEqual(CrashReportRequest.delete(id: "a/b").wire.path, "/crash-reports/a%2Fb")
        XCTAssertEqual(CrashReportRequest.send(id: "a", text: "shown").wire.body as? [String: String], ["text": "shown"])
        XCTAssertEqual(CrashReportRequest.deleteAll.wire.method, "DELETE")
        let ended = CrashReportRequest.coreEnded(.init(kind: .exitCode, number: 3)).wire
        XCTAssertEqual(ended.path, "/crash-reports/exit")
        let body = try XCTUnwrap(ended.body)
        XCTAssertEqual(body.keys.sorted(), ["kind", "number"])
        XCTAssertEqual(body["kind"] as? String, "exit_code")
        XCTAssertEqual(body["number"] as? Int, 3)
    }

    func test_aCoreThatCrashedIsReportedToTheNextOneOnce() async throws {
        let core = try FakeCore(.crashFirst(1))
        let process = CoreProcess(launch: .init(executable: core.script), now: StepClock(step: 0).now)
        defer { process.stop(grace: 0.5) }
        StubProtocol.reset { _ in .init(200, json: #"{"recorded":true}"#) }
        let stream = process.statuses()
        let managed = ManagedCoreClient(process: process, makeClient: { CoreClient(endpoint: $0, session: StubProtocol.session()) })
        process.start()
        _ = try await collect(stream, until: { isRestarted($0.last) })
        for _ in 0..<50 where StubProtocol.seen.isEmpty { try await Task.sleep(for: .milliseconds(100)) }
        XCTAssertEqual(StubProtocol.seen.map(\.path), ["/api/crash-reports/exit"])
        XCTAssertEqual(StubProtocol.seen.first?.token, "token2", "the next core is told, not the one that ended")
        let body = try XCTUnwrap(StubProtocol.seen.first?.body)
        XCTAssertTrue(body.contains(#""kind":"signal""#) && body.contains(#""number":11"#), body)
        XCTAssertNil(process.takeBadExit())
        XCTAssertEqual(managed.endpoint.port, 9002)
    }

    func test_anExitCodeIsKeptUntilACoreRunsAndANormalExitIsNoCrash() async throws {
        let dying = try FakeCore(.dieBeforeEndpoint)
        let failing = CoreProcess(launch: .init(executable: dying.script), now: StepClock(step: 0).now)
        defer { failing.stop(grace: 0.2) }
        var stream = failing.statuses()
        failing.start()
        _ = try await collect(stream, until: { isStopped($0.last) })
        XCTAssertEqual(failing.takeBadExit(), .init(kind: .exitCode, number: 3))
        XCTAssertNil(failing.takeBadExit())

        let core = try FakeCore(.exitAtOnce)
        let ending = CoreProcess(launch: .init(executable: core.script), now: StepClock(step: 0).now)
        defer { ending.stop(grace: 0.2) }
        stream = ending.statuses()
        ending.start()
        _ = try await collect(stream, until: { isStopped($0.last) })
        XCTAssertNil(ending.takeBadExit())
    }
}
