import Foundation
import Darwin

/// Runs the bundled core: `Contents/MacOS/heron-cli serve --no-open --port 0 --print-endpoint` (heron-v1.md item 40).
///
/// * The core prints one line, `{"port","token","background_owner","version"}`; that is the `CoreEndpoint`.
/// * If the core exits it is started once more (the port and token change, so `Status.restarted` carries the new endpoint).
/// * A second exit within `restartWindow` (60 seconds), or a second start in a row that never got as far as the
///   endpoint line, stops it for good (`Status.stopped`); the app shows the
///   "Heron's core stopped" card and `restart()` is the user's button.
/// * On quit, `stop()` closes the core's stdin, which is how the core knows its app is gone, and waits briefly
///   before terminating it.
///
/// The executable, its arguments and the clock are injected, so tests run a fake core script and move time
/// without sleeping.
public final class CoreProcess: @unchecked Sendable {
    public struct Launch: Sendable, Equatable {
        public var executable: URL
        public var arguments: [String]
        /// Added to the app's environment for the core.
        public var environment: [String: String]

        public static let serveArguments = ["serve", "--no-open", "--port", "0", "--print-endpoint"]

        public init(executable: URL, arguments: [String] = Launch.serveArguments, environment: [String: String] = [:]) {
            self.executable = executable
            self.arguments = arguments
            self.environment = environment
        }

        /// The core inside the app bundle. `HERON_CLI_PATH` points a debug build (`swift run`) at another binary; a release build ignores it.
        /// The bundled Kokoro model and voice sit in `Contents/Resources/kokoro`, and the core finds them through
        /// `HERON_KOKORO_DIR` (agent-link.md §4). A development build has no such folder, so nothing is set and the
        /// core uses the files Heron downloaded.
        public static func bundled(bundle: Bundle = .main, environment: [String: String] = ProcessInfo.processInfo.environment) -> Launch {
            let kokoro = kokoroEnvironment(resources: bundle.resourceURL, environment: environment)
            #if DEBUG
            if let path = environment["HERON_CLI_PATH"], !path.isEmpty {
                return Launch(executable: URL(fileURLWithPath: path), environment: kokoro)
            }
            #endif
            return Launch(executable: bundle.bundleURL.appendingPathComponent("Contents/MacOS/heron-cli"), environment: kokoro)
        }

        public static let kokoroDirectoryVariable = "HERON_KOKORO_DIR"

        /// `HERON_KOKORO_DIR=<resources>/kokoro` for the core, when that folder exists and the environment doesn't already name one.
        public static func kokoroEnvironment(resources: URL?, environment: [String: String]) -> [String: String] {
            guard (environment[kokoroDirectoryVariable] ?? "").isEmpty, let resources else { return [:] }
            let folder = resources.appendingPathComponent("kokoro", isDirectory: true)
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDirectory), isDirectory.boolValue else { return [:] }
            return [kokoroDirectoryVariable: folder.path]
        }

    }

    public enum Status: Sendable, Equatable {
        case starting
        /// The core is alive but has not printed its endpoint within `endpointTimeout`: it is backing up and
        /// migrating the data after an update. It is waited for, not restarted.
        case upgrading
        case running(CoreEndpoint)
        /// The core exited once and is running again, at a new endpoint.
        case restarted(CoreEndpoint)
        /// Two exits within the window (or the core can't start). It stays down until `restart()`.
        case stopped(details: String)

        public var endpoint: CoreEndpoint? {
            switch self {
            case .running(let e), .restarted(let e): e
            case .starting, .upgrading, .stopped: nil
            }
        }
    }

    /// How a core that crashed ended: a signal, or an exit code that isn't 0.
    public struct BadExit: Sendable, Equatable {
        public enum Kind: String, Sendable { case signal, exitCode = "exit_code" }
        public var kind: Kind
        public var number: Int
        public init(kind: Kind, number: Int) {
            self.kind = kind
            self.number = number
        }
    }

    private struct Running {
        var process: Process
        var stdin: FileHandle?
        var generation: Int
        var isRestart: Bool
        var gotEndpoint = false
        /// The last time the core said anything on stderr before its endpoint line. The start ceiling counts from here.
        var lastProgress = DispatchTime.now()
        var outputClosed = false
        var exit: (status: Int32, reason: Process.TerminationReason)?
    }

    /// The core this app launched last time, remembered in a file so the next launch can stop it first.
    ///
    /// After an update the old app is replaced while its core may still be running. A new core upgrades the data
    /// format when it starts, and an older core still writing to the same database would write rows in the old
    /// shape into the new tables. So a new launch stops the previous core before it starts one of its own. The
    /// record is `pid`, then the process's start time, so a process number that was reused since is never signalled.
    public enum PreviousCore {
        public static func record(pid: Int32, at file: URL) {
            guard let started = startTime(of: pid) else { return }
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? "\(pid) \(started.sec) \(started.usec)\n".write(to: file, atomically: true, encoding: .utf8)
        }

        public static func read(at file: URL) -> Int32? {
            guard let text = try? String(contentsOf: file, encoding: .utf8) else { return nil }
            let parts = text.split(whereSeparator: \.isWhitespace).compactMap { Int64($0) }
            guard parts.count == 3, let pid = Int32(exactly: parts[0]), pid > 1,
                  let started = startTime(of: pid), started.sec == parts[1], started.usec == parts[2] else { return nil }
            return pid
        }

        public static func forget(at file: URL) { try? FileManager.default.removeItem(at: file) }

        /// Stops the recorded core if it is still the same process: SIGTERM, then SIGKILL after `grace`.
        /// Returns whether one was running. The record is removed either way.
        @discardableResult
        public static func stop(at file: URL, grace: TimeInterval = 3) -> Bool {
            defer { forget(at: file) }
            guard let pid = read(at: file) else { return false }
            kill(pid, SIGTERM)
            let deadline = Date().addingTimeInterval(grace)
            while alive(pid) && Date() < deadline { usleep(20_000) }
            if alive(pid) {
                kill(pid, SIGKILL)
                let hard = Date().addingTimeInterval(1)
                while alive(pid) && Date() < hard { usleep(20_000) }
            }
            return true
        }

        private static func alive(_ pid: Int32) -> Bool {
            // A child that has exited but was not reaped still answers `kill(pid, 0)`; its start time stays readable too.
            var info = proc_bsdinfo()
            let size = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, Int32(MemoryLayout<proc_bsdinfo>.size))
            return size > 0 && info.pbi_status != UInt32(SZOMB)
        }

        private static func startTime(of pid: Int32) -> (sec: Int64, usec: Int64)? {
            var info = proc_bsdinfo()
            let size = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, Int32(MemoryLayout<proc_bsdinfo>.size))
            guard size > 0 else { return nil }
            return (Int64(info.pbi_start_tvsec), Int64(info.pbi_start_tvusec))
        }
    }

    private let launch: Launch
    private let pidFile: URL?
    private let restartWindow: TimeInterval
    private let endpointTimeout: TimeInterval
    private let startCeiling: TimeInterval
    private let now: @Sendable () -> Date

    private let lock = NSLock()
    private var current: Running?
    private var generation = 0
    private var exits: [Date] = []
    /// Starts in a row that ended without an endpoint line.
    private var failedStarts = 0
    private var stopping = false
    private var badExit: BadExit?
    /// The token of the core that runs now, from its endpoint line until it ends.
    private var liveToken: String?
    private var tail: [String] = []
    private var state: Status = .starting
    private var observers: [UUID: AsyncStream<Status>.Continuation] = [:]

    public init(launch: Launch, pidFile: URL? = nil, restartWindow: TimeInterval = 60, endpointTimeout: TimeInterval = 20,
                startCeiling: TimeInterval = 600, now: @escaping @Sendable () -> Date = Date.init) {
        self.launch = launch
        self.pidFile = pidFile
        self.restartWindow = restartWindow
        self.endpointTimeout = endpointTimeout
        self.startCeiling = startCeiling
        self.now = now
    }

    public var status: Status { lock.withLock { state } }

    /// The current status first, then every change.
    public func statuses() -> AsyncStream<Status> {
        let (stream, continuation) = AsyncStream<Status>.makeStream(bufferingPolicy: .unbounded)
        let id = UUID()
        lock.withLock {
            continuation.yield(state)
            observers[id] = continuation
        }
        continuation.onTermination = { [weak self] _ in
            self?.lock.withLock { _ = self?.observers.removeValue(forKey: id) }
        }
        return stream
    }

    /// The last crash nobody was told about yet, once. The client passes it to the next core that runs. With an
    /// `endpoint`, only while that core runs: word of a start can arrive after that core has crashed itself.
    func takeBadExit(for endpoint: CoreEndpoint? = nil) -> BadExit? {
        lock.withLock {
            if let endpoint, endpoint.token != liveToken { return nil }
            defer { badExit = nil }
            return badExit
        }
    }

    // MARK: Control

    /// Starts the core. Does nothing when it is already running.
    public func start() {
        lock.withLock {
            guard current == nil, !stopping else { return }
            if case .stopped = state { return }
            spawn(isRestart: false)
        }
    }

    /// The user's "Restart Heron's core": forgets the exits and starts again, also after `stopped`.
    public func restart() {
        lock.withLock {
            guard !stopping else { return }
            exits.removeAll()
            failedStarts = 0
            tail.removeAll()
            if let old = current {
                generation += 1 // its exit is no longer news
                old.stdin?.closeFile()
                old.process.terminate()
                current = nil
            }
            publish(.starting)
            spawn(isRestart: false)
        }
    }

    /// The app is quitting: close the core's stdin so it exits by itself, give it `grace` seconds, then terminate it.
    public func stop(grace: TimeInterval = 2) {
        let (running, finished): (Running?, [AsyncStream<Status>.Continuation]) = lock.withLock {
            stopping = true
            generation += 1
            let r = current
            current = nil
            let all = Array(observers.values)
            observers.removeAll()
            return (r, all)
        }
        // Outside the lock: finishing a stream runs its `onTermination`, which takes the lock.
        finished.forEach { $0.finish() }
        guard let running else { return }
        try? running.stdin?.close()
        let deadline = Date().addingTimeInterval(grace)
        while running.process.isRunning && Date() < deadline { usleep(20_000) }
        if running.process.isRunning { running.process.terminate() }
        if let pidFile { PreviousCore.forget(at: pidFile) }
    }

    // MARK: Launch (call with the lock held)

    private func spawn(isRestart: Bool) {
        // The previous launch's core (one this instance does not know, left over from before an update) goes first.
        // A core of this instance that exited is already gone, so this only ever finds a stranger.
        if let pidFile { PreviousCore.stop(at: pidFile) }
        generation += 1
        let gen = generation
        let process = Process()
        process.executableURL = launch.executable
        process.arguments = launch.arguments
        process.environment = ProcessInfo.processInfo.environment.merging(launch.environment) { _, new in new }
        let stdin = Pipe(), stdout = Pipe(), stderr = Pipe()
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = stderr
        process.terminationHandler = { [weak self] p in
            self?.exited(generation: gen, status: p.terminationStatus, reason: p.terminationReason)
        }
        do {
            try process.run()
        } catch {
            current = nil
            recordExit(details: "Heron's core couldn't start (\(launch.executable.path)): \(error.localizedDescription)", hadStarted: false)
            return
        }
        current = Running(process: process, stdin: stdin.fileHandleForWriting, generation: gen, isRestart: isRestart)
        if let pidFile { PreviousCore.record(pid: process.processIdentifier, at: pidFile) }
        // Both pipes are read until the core closes them. After the endpoint line the core goes on writing logs,
        // and a pipe nobody reads fills up and blocks the core.
        read(stdout.fileHandleForReading, generation: gen, isOutput: true)
        read(stderr.fileHandleForReading, generation: gen, isOutput: false)
        let timeout = endpointTimeout
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { [weak self] in
            self?.endpointIsLate(generation: gen)
        }
        scheduleCeilingCheck(generation: gen, after: startCeiling)
    }

    private func read(_ handle: FileHandle, generation gen: Int, isOutput: Bool) {
        Thread.detachNewThread { [weak self] in
            var buffer = Data()
            while true {
                let chunk = handle.availableData
                if chunk.isEmpty { break }
                buffer.append(chunk)
                while let newline = buffer.firstIndex(of: 0x0A) {
                    let line = String(decoding: buffer[buffer.startIndex..<newline], as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                    buffer.removeSubrange(buffer.startIndex...newline)
                    self?.handle(line: line, generation: gen, isOutput: isOutput)
                }
            }
            if isOutput { self?.outputClosed(generation: gen) }
        }
    }

    private func handle(line: String, generation gen: Int, isOutput: Bool) {
        guard !line.isEmpty else { return }
        lock.withLock {
            // The endpoint line carries the token that opens the core's API: it never goes into the tail, which
            // the "Heron's core stopped" card shows and copies.
            guard isOutput, let endpoint = try? CoreWire.endpoint(line: line) else {
                if !isOutput, gen == generation, var running = current, !running.gotEndpoint {
                    running.lastProgress = .now()
                    current = running
                }
                tail.append(line)
                if tail.count > 20 { tail.removeFirst(tail.count - 20) }
                return
            }
            guard gen == generation, var running = current, !running.gotEndpoint else { return }
            running.gotEndpoint = true
            failedStarts = 0
            current = running
            liveToken = endpoint.token
            publish(running.isRestart ? .restarted(endpoint) : .running(endpoint))
        }
    }

    /// Backup and migration run before the endpoint line, so a first start after an update can be slow. A core that
    /// is still alive is not killed at `endpointTimeout`: the app says the start is slow and keeps waiting. A core
    /// that dies meanwhile is handled by `exited`. The wait has a ceiling (`scheduleCeilingCheck`).
    private func endpointIsLate(generation gen: Int) {
        lock.withLock {
            guard gen == generation, let running = current, !running.gotEndpoint, running.exit == nil else { return }
            publish(.upgrading)
        }
    }

    /// A core that prints no endpoint line and no stderr line for `startCeiling` is hung. It is terminated, which
    /// takes the same path as any exit: the first one restarts it, a second in a row stops it for good.
    /// Any stderr line before the endpoint moves the ceiling out again.
    private func scheduleCeilingCheck(generation gen: Int, after delay: TimeInterval) {
        DispatchQueue.global().asyncAfter(deadline: .now() + max(delay, 0.01)) { [weak self] in
            guard let self else { return }
            enum Verdict { case done, wait(TimeInterval), hung(Process) }
            let verdict: Verdict = self.lock.withLock {
                guard gen == self.generation, let running = self.current, !running.gotEndpoint, running.exit == nil else { return .done }
                let idle = Double(DispatchTime.now().uptimeNanoseconds &- running.lastProgress.uptimeNanoseconds) / 1e9
                if idle < self.startCeiling { return .wait(self.startCeiling - idle) }
                self.tail.append("No endpoint line within \(Int(self.startCeiling)) seconds.")
                return .hung(running.process)
            }
            switch verdict {
            case .done: break
            case .wait(let remaining): self.scheduleCeilingCheck(generation: gen, after: remaining)
            case .hung(let process): process.terminate()
            }
        }
    }

    /// The process ended. Its last words may still be in the pipe (the endpoint line of a core that exits at
    /// once), so the exit is handled when stdout has been read to its end, or after a second if something else
    /// holds the pipe open.
    private func exited(generation gen: Int, status: Int32, reason: Process.TerminationReason) {
        lock.withLock {
            guard gen == generation, !stopping, var running = current else { return }
            running.exit = (status, reason)
            current = running
        }
        finishExitIfReady(generation: gen)
        DispatchQueue.global().asyncAfter(deadline: .now() + 1) { [weak self] in
            self?.finishExit(generation: gen)
        }
    }

    private func outputClosed(generation gen: Int) {
        lock.withLock {
            guard gen == generation, var running = current else { return }
            running.outputClosed = true
            current = running
        }
        finishExitIfReady(generation: gen)
    }

    private func finishExitIfReady(generation gen: Int) {
        let ready = lock.withLock { () -> Bool in
            guard gen == generation, let running = current else { return false }
            return running.exit != nil && running.outputClosed
        }
        if ready { finishExit(generation: gen) }
    }

    private func finishExit(generation gen: Int) {
        lock.withLock {
            guard gen == generation, !stopping, let running = current, let exit = running.exit else { return }
            current = nil
            generation += 1 // this run is over; a late callback for it is ignored
            running.stdin?.closeFile()
            liveToken = nil
            if exit.reason == .uncaughtSignal || exit.status != 0 {
                badExit = BadExit(kind: exit.reason == .uncaughtSignal ? .signal : .exitCode, number: Int(exit.status))
            }
            let how = exit.reason == .uncaughtSignal ? "was stopped by signal \(exit.status)" : "exited with status \(exit.status)"
            recordExit(details: "Heron's core \(how).", hadStarted: running.gotEndpoint)
        }
    }

    /// An exit, or a start that failed. The first within the window restarts the core, the second stops it. A
    /// hung start ends long after the window, so starts that failed are counted however far apart they are.
    private func recordExit(details: String, hadStarted: Bool) {
        if !hadStarted { failedStarts += 1 }
        let t = now()
        exits = exits.filter { t.timeIntervalSince($0) < restartWindow } + [t]
        if exits.count >= 2 || failedStarts >= 2 {
            let log = tail.suffix(5).joined(separator: "\n")
            publish(.stopped(details: log.isEmpty ? details : details + "\n" + log))
        } else {
            spawn(isRestart: true)
        }
    }

    private func publish(_ status: Status) {
        state = status
        observers.values.forEach { $0.yield(status) }
    }
}
