import XCTest
@testable import HeronCore

/// After an update the app starts a new core while the previous one may still be running on the old data format.
/// Two cores must never be live on one database during an upgrade, so the app stops the core it launched before.
final class StaleCoreTests: XCTestCase {
    private var directory: URL!
    private var pidFile: URL { directory.appendingPathComponent("core.pid") }

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("heron-stale-core-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: directory) }

    private func startStranger() throws -> Process {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sleep")
        p.arguments = ["600"]
        try p.run()
        return p
    }

    func testAStaleCoreIsStoppedBeforeANewOneStarts() async throws {
        let old = try startStranger()
        defer { if old.isRunning { old.terminate() } }
        CoreProcess.PreviousCore.record(pid: old.processIdentifier, at: pidFile)
        let core = try FakeCore(.waitForStdin)
        let process = CoreProcess(launch: .init(executable: core.script), pidFile: pidFile)
        defer { process.stop(grace: 0.2) }
        let stream = process.statuses()
        process.start()
        _ = try await collect(stream, until: { $0.last?.endpoint != nil })
        XCTAssertFalse(old.isRunning, "the previous core was stopped before the new one printed its endpoint")
        XCTAssertEqual(try String(contentsOf: core.directory.appendingPathComponent("count"), encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines), "1")
    }

    func testTheNewCoreIsRecordedAndForgottenOnQuit() async throws {
        let core = try FakeCore(.waitForStdin)
        let process = CoreProcess(launch: .init(executable: core.script), pidFile: pidFile)
        let stream = process.statuses()
        process.start()
        _ = try await collect(stream, until: { $0.last?.endpoint != nil })
        XCTAssertNotNil(CoreProcess.PreviousCore.read(at: pidFile), "a later launch can find this core")
        process.stop(grace: 0.5)
        XCTAssertFalse(FileManager.default.fileExists(atPath: pidFile.path), "a clean quit leaves nothing to stop")
    }

    func testARecycledProcessNumberIsNotStopped() throws {
        let stranger = try startStranger()
        defer { stranger.terminate() }
        // A record made for another process that once had this number: the start time does not match.
        try "\(stranger.processIdentifier) 1 1\n".write(to: pidFile, atomically: true, encoding: .utf8)
        XCTAssertFalse(CoreProcess.PreviousCore.stop(at: pidFile, grace: 0.2))
        XCTAssertTrue(stranger.isRunning, "an unrelated process was left alone")
        XCTAssertFalse(FileManager.default.fileExists(atPath: pidFile.path))
    }

    func testAMissingOrDeadRecordIsHarmless() throws {
        XCTAssertFalse(CoreProcess.PreviousCore.stop(at: pidFile, grace: 0.1))
        try "garbage".write(to: pidFile, atomically: true, encoding: .utf8)
        XCTAssertFalse(CoreProcess.PreviousCore.stop(at: pidFile, grace: 0.1))
        let done = try startStranger()
        CoreProcess.PreviousCore.record(pid: done.processIdentifier, at: pidFile)
        done.terminate(); done.waitUntilExit()
        XCTAssertFalse(CoreProcess.PreviousCore.stop(at: pidFile, grace: 0.1))
    }
}
