import XCTest
@testable import HeronCore

/// A clock the test moves by hand: each reading advances it by `step`.
final class StepClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current = Date(timeIntervalSince1970: 1_800_000_000)
    private let step: TimeInterval
    init(step: TimeInterval) { self.step = step }
    func now() -> Date {
        lock.withLock {
            defer { current = current.addingTimeInterval(step) }
            return current
        }
    }
}

/// A fake core: a shell script that prints an endpoint line (port 9000 + how many times it has run) and then
/// exits at once, or waits for its stdin to close, as the real core does when its app goes away.
final class FakeCore {
    let directory: URL
    let script: URL

    /// `exitFirst(n)`: the first `n` runs exit at once, later ones wait for stdin.
    /// `crashFirst(n)`: the same, but they end by a segmentation fault.
    enum Behaviour { case exitAtOnce, waitForStdin, exitFirst(Int), crashFirst(Int)
        /// Never prints an endpoint line and never exits by itself.
        case hang
        /// Exits with status 3 without printing an endpoint line.
        case dieBeforeEndpoint
    }

    /// `startDelay` seconds pass before the endpoint line, as when the core backs up and migrates first.
    /// `progress`: stderr lines printed `interval` seconds apart before anything else, as the core does while it works.
    init(_ behaviour: Behaviour, startDelay: Double = 0, progress: (lines: Int, interval: Double)? = nil) throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("heron-fake-core-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        script = directory.appendingPathComponent("heron-cli")
        let tail: String
        switch behaviour {
        case .exitAtOnce: tail = "exit 0"
        case .waitForStdin: tail = "cat > /dev/null\necho closed > \"$dir/stdin-closed\""
        case .exitFirst(let n): tail = "[ $n -le \(n) ] && exit 0\ncat > /dev/null"
        case .crashFirst(let n): tail = "[ $n -le \(n) ] && kill -SEGV $$\ncat > /dev/null"
        case .hang, .dieBeforeEndpoint: tail = ""
        }
        let beforeEndpoint: String
        switch behaviour {
        case .hang: beforeEndpoint = "exec sleep 600"
        case .dieBeforeEndpoint: beforeEndpoint = "exit 3"
        default: beforeEndpoint = ""
        }
        let progressLoop = progress.map { "i=0; while [ $i -lt \($0.lines) ]; do echo \"working $i\" >&2; sleep \($0.interval); i=$((i+1)); done" } ?? ""
        let endpointLine = beforeEndpoint.isEmpty
            ? "echo \"{\\\"port\\\":$((9000+n)),\\\"token\\\":\\\"token$n\\\",\\\"background_owner\\\":true,\\\"version\\\":\\\"0.0.0\\\"}\""
            : beforeEndpoint
        let body = """
        #!/bin/sh
        dir="\(directory.path)"
        n=$(cat "$dir/count" 2>/dev/null || echo 0)
        n=$((n+1))
        echo $n > "$dir/count"
        echo "$@" > "$dir/args"
        \(progressLoop)
        \(startDelay > 0 ? "sleep \(startDelay)" : "")
        \(endpointLine)
        \(tail)
        """
        try body.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
    }

    deinit { try? FileManager.default.removeItem(at: directory) }

    var arguments: String? { try? String(contentsOf: directory.appendingPathComponent("args"), encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines) }
    var stdinClosed: Bool { FileManager.default.fileExists(atPath: directory.appendingPathComponent("stdin-closed").path) }
}

func isStopped(_ s: CoreProcess.Status?) -> Bool { if case .stopped = s { return true } else { return false } }
func isRestarted(_ s: CoreProcess.Status?) -> Bool { if case .restarted = s { return true } else { return false } }
func isRunning(_ s: CoreProcess.Status?) -> Bool { if case .running = s { return true } else { return false } }

/// Reads statuses until `done` says stop; fails after `timeout`. Take the stream (`process.statuses()`)
/// before `start()`, so no status is missed.
func collect(_ stream: AsyncStream<CoreProcess.Status>, until done: @escaping @Sendable ([CoreProcess.Status]) -> Bool,
             timeout: Duration = .seconds(20)) async throws -> [CoreProcess.Status] {
    try await withThrowingTaskGroup(of: [CoreProcess.Status].self) { group in
        group.addTask {
            var seen: [CoreProcess.Status] = []
            for await status in stream {
                seen.append(status)
                if done(seen) { break }
            }
            return seen
        }
        group.addTask {
            try await Task.sleep(for: timeout)
            throw CoreError.failed("timed out waiting for the core's status")
        }
        let first = try await group.next()!
        group.cancelAll()
        return first
    }
}

final class CoreProcessTests: XCTestCase {
    private func endpoint(_ n: Int) -> CoreEndpoint {
        CoreEndpoint(port: 9000 + n, token: "token\(n)", backgroundOwner: true, version: "0.0.0")
    }

    func testStartsTheCoreWithTheServeArgumentsAndReadsTheEndpointLine() async throws {
        let core = try FakeCore(.waitForStdin)
        let process = CoreProcess(launch: .init(executable: core.script))
        defer { process.stop(grace: 0.2) }
        let stream = process.statuses()
        process.start()
        let seen = try await collect(stream, until: { $0.last?.endpoint != nil })
        XCTAssertEqual(seen, [.starting, .running(endpoint(1))])
        XCTAssertEqual(core.arguments, "serve --no-open --port 0 --print-endpoint")
        XCTAssertEqual(CoreProcess.Launch.serveArguments, ["serve", "--no-open", "--port", "0", "--print-endpoint"])
    }

    func testAnExitIsRestartedOnceThenASecondExitWithinTheWindowStopsIt() async throws {
        let core = try FakeCore(.exitAtOnce)
        // A clock that never moves: both exits fall inside the 60 seconds.
        let process = CoreProcess(launch: .init(executable: core.script), restartWindow: 60, now: StepClock(step: 0).now)
        defer { process.stop(grace: 0.2) }
        let stream = process.statuses()
        process.start()
        let seen = try await collect(stream, until: { isStopped($0.last) })
        XCTAssertEqual(Array(seen.dropLast()), [.starting, .running(endpoint(1)), .restarted(endpoint(2))])
        guard case .stopped(let details) = seen.last else { return XCTFail("expected stopped, got \(String(describing: seen.last))") }
        XCTAssertTrue(details.contains("exited with status 0"), details)
        let count = try String(contentsOf: core.directory.appendingPathComponent("count"), encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertEqual(count, "2", "the core was started exactly twice")
    }

    /// The details go to the "Heron's core stopped" card and its Copy button: they keep the exit and the log
    /// lines, never the endpoint line, which carries the token that opens the core's API.
    func testStoppedDetailsNeverCarryTheEndpointToken() async throws {
        let core = try FakeCore(.exitAtOnce)
        let process = CoreProcess(launch: .init(executable: core.script), restartWindow: 60, now: StepClock(step: 0).now)
        defer { process.stop(grace: 0.2) }
        let stream = process.statuses()
        process.start()
        let seen = try await collect(stream, until: { isStopped($0.last) })
        guard case .stopped(let details) = seen.last else { return XCTFail("expected stopped") }
        XCTAssertTrue(details.contains("exited with status 0"), details)
        XCTAssertFalse(details.contains("token"), details)
        XCTAssertFalse(details.contains("\"port\""), details)
    }

    func testExitsMoreThanTheWindowApartKeepRestarting() async throws {
        let core = try FakeCore(.exitAtOnce)
        // Every clock reading is 61 seconds after the last, so no two exits are within 60 seconds.
        let process = CoreProcess(launch: .init(executable: core.script), restartWindow: 60, now: StepClock(step: 61).now)
        defer { process.stop(grace: 0.2) }
        let stream = process.statuses()
        process.start()
        let seen = try await collect(stream, until: { $0.filter { isRestarted($0) }.count >= 3 })
        XCTAssertFalse(seen.contains { isStopped($0) }, "\(seen)")
    }

    func testACoreThatCannotStartIsStopped() async throws {
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent("heron-no-such-core-\(UUID().uuidString)")
        let process = CoreProcess(launch: .init(executable: missing), now: StepClock(step: 0).now)
        defer { process.stop(grace: 0.2) }
        let stream = process.statuses()
        process.start()
        let seen = try await collect(stream, until: { isStopped($0.last) })
        guard case .stopped(let details) = seen.last else { return XCTFail("expected stopped") }
        XCTAssertTrue(details.contains("couldn't start"), details)
    }

    /// Audit D2: backup and migration run before the endpoint line, so a first start after an update can take
    /// longer than the wait. A core that is still alive is not a failed core.
    func testASlowFirstStartIsWaitedForInsteadOfStopped() async throws {
        let core = try FakeCore(.waitForStdin, startDelay: 1.5)
        let process = CoreProcess(launch: .init(executable: core.script), restartWindow: 60, endpointTimeout: 0.5,
                                  now: StepClock(step: 0).now)
        defer { process.stop(grace: 0.2) }
        let stream = process.statuses()
        process.start()
        let seen = try await collect(stream, until: { isStopped($0.last) || $0.last?.endpoint != nil })
        XCTAssertEqual(seen, [.starting, .upgrading, .running(endpoint(1))], "\(seen)")
        let count = try String(contentsOf: core.directory.appendingPathComponent("count"), encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertEqual(count, "1", "the slow core was not killed and started again")
    }

    func testAHungCoreIsTerminatedAfterTheCeiling() async throws {
        let core = try FakeCore(.hang)
        let process = CoreProcess(launch: .init(executable: core.script), restartWindow: 60, endpointTimeout: 0.2,
                                  startCeiling: 0.8, now: StepClock(step: 0).now)
        defer { process.stop(grace: 0.2) }
        let stream = process.statuses()
        process.start()
        let seen = try await collect(stream, until: { isStopped($0.last) })
        XCTAssertTrue(seen.contains(.upgrading), "\(seen)")
        guard case .stopped(let details) = seen.last else { return XCTFail("expected stopped, got \(String(describing: seen.last))") }
        XCTAssertTrue(details.contains("No endpoint line within"), details)
        let count = try String(contentsOf: core.directory.appendingPathComponent("count"), encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertEqual(count, "2", "the hung core was terminated once and started once more")
    }

    /// Each hung start takes longer than the window, so the window alone would restart it for ever.
    func testASecondHungStartStopsTheCoreHoweverFarApart() async throws {
        let core = try FakeCore(.hang)
        let process = CoreProcess(launch: .init(executable: core.script), restartWindow: 60, endpointTimeout: 0.2,
                                  startCeiling: 0.5, now: StepClock(step: 600).now)
        defer { process.stop(grace: 0.2) }
        let stream = process.statuses()
        process.start()
        let seen = try await collect(stream, until: { isStopped($0.last) })
        XCTAssertTrue(isStopped(seen.last), "\(seen)")
    }

    func testProgressLinesFromTheCoreExtendTheCeiling() async throws {
        let core = try FakeCore(.waitForStdin, progress: (lines: 6, interval: 0.4))
        let process = CoreProcess(launch: .init(executable: core.script), restartWindow: 60, endpointTimeout: 0.2,
                                  startCeiling: 1.0, now: StepClock(step: 0).now)
        defer { process.stop(grace: 0.2) }
        let stream = process.statuses()
        process.start()
        let seen = try await collect(stream, until: { isStopped($0.last) || $0.last?.endpoint != nil })
        XCTAssertEqual(seen.last, .running(endpoint(1)), "\(seen)")
        let count = try String(contentsOf: core.directory.appendingPathComponent("count"), encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertEqual(count, "1")
    }

    func testACoreThatDiesDuringTheSlowStartWaitStopsWithTheExitRecorded() async throws {
        let core = try FakeCore(.dieBeforeEndpoint, startDelay: 0.8)
        let process = CoreProcess(launch: .init(executable: core.script), restartWindow: 60, endpointTimeout: 0.2,
                                  startCeiling: 30, now: StepClock(step: 0).now)
        defer { process.stop(grace: 0.2) }
        let stream = process.statuses()
        process.start()
        let seen = try await collect(stream, until: { isStopped($0.last) })
        XCTAssertTrue(seen.contains(.upgrading), "\(seen)")
        guard case .stopped(let details) = seen.last else { return XCTFail("expected stopped, got \(String(describing: seen.last))") }
        XCTAssertTrue(details.contains("exited with status 3"), details)
    }

    func testQuittingClosesTheCoresStdin() async throws {
        let core = try FakeCore(.waitForStdin)
        let process = CoreProcess(launch: .init(executable: core.script))
        let stream = process.statuses()
        process.start()
        _ = try await collect(stream, until: { $0.last?.endpoint != nil })
        XCTAssertFalse(core.stdinClosed)
        process.stop(grace: 10) // returns as soon as the core has exited on its own
        XCTAssertTrue(core.stdinClosed, "the core saw its stdin close")
    }

    func testTheUserCanRestartAStoppedCore() async throws {
        let core = try FakeCore(.exitAtOnce)
        let process = CoreProcess(launch: .init(executable: core.script), now: StepClock(step: 0).now)
        defer { process.stop(grace: 0.2) }
        let first = process.statuses()
        process.start()
        _ = try await collect(first, until: { isStopped($0.last) })

        let after = process.statuses()
        process.restart()
        let seen = try await collect(after, until: { $0.contains { isRunning($0) } })
        XCTAssertTrue(seen.contains(.starting), "\(seen)")
        XCTAssertTrue(seen.contains { isRunning($0) }, "\(seen)")
    }

    func testDevelopmentBuildsCanPointAtAnotherBinary() {
        let launch = CoreProcess.Launch.bundled(environment: ["HERON_CLI_PATH": "/opt/heron/heron-cli"])
        XCTAssertEqual(launch.executable.path, "/opt/heron/heron-cli")
        XCTAssertEqual(launch.arguments, CoreProcess.Launch.serveArguments)
        let bundled = CoreProcess.Launch.bundled(environment: [:])
        XCTAssertEqual(bundled.executable, Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/heron-cli"))
    }
}
