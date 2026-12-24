import Foundation
import Observation

/// What counts the faces in front of the camera (agent-link.md §5). The only thing that comes out of it is a number:
/// a frame is looked at where it is made and released at once, so the observer has nothing to keep and nothing to write.
public protocol PresenceSource: AnyObject, Sendable {
    /// Opens the camera. `onFaces` gets the number of faces in each sampled frame, about `framesPerSecond` times a second,
    /// on any thread, and nil when the camera stopped by itself (a runtime error, an interruption, the device unplugged):
    /// nothing more comes until it is started again. Throws when the camera can't be used (not allowed, none there).
    func start(framesPerSecond: Double, onFaces: @escaping @Sendable (Int?) -> Void) throws
    /// Changes how often frames are sampled while the camera stays open.
    func setRate(framesPerSecond: Double)
    /// Closes the camera. When it returns the camera is off.
    func stop()
}

/// Why the camera did not open, in words for Settings.
public struct PresenceSourceError: Error, Sendable, Equatable {
    public var message: String
    public init(_ message: String) { self.message = message }
}

/// Watches the desk for Agent Link: while the owner has switched Agent Link on, and the Mac is neither locked nor
/// paused, it keeps the camera open at a low rate and tells the core how many faces it sees (`POST /api/presence`),
/// on every change and every 5 seconds. The core decides who is present from that; nothing here decides anything.
///
/// - Cheap gate first: nothing is watched while the screen is locked or asleep, or Agent Link is paused. After 10 minutes
///   without keyboard or mouse input the camera is closed, and opened again once every 5 seconds for a single frame, to
///   notice a return. After a change it is sampled twice a second for 10 seconds.
/// - The heartbeat comes from fresh samples only. A camera that hangs sends nothing, so the core's 12-second staleness rule
///   turns the desk absent instead of a cached count keeping someone "present".
/// - A camera that stops by itself (no frame for 3 seconds, or the source says it was interrupted, failed or unplugged) is
///   closed, which tells the core nobody is there, and is opened again 5 seconds later for as long as nothing blocks watching.
/// - Other apps come first: while one uses the camera, or the owner is on a call, the camera is closed. It is opened again
///   once they are done.
/// - No frame storage: the source hands over a count and nothing else.
@MainActor
@Observable
public final class PresenceObserver {
    /// A state is posted again after this long without a change, so the core can tell a still desk from a stuck camera.
    public static let heartbeatMs: Int64 = 5_000
    /// Samples arrive a little early or late; a heartbeat is due a little before the 5 seconds are up.
    static let heartbeatDueMs: Int64 = 4_500
    /// No input for this long and the camera is only opened for one frame at a time.
    public static let idleAfterSeconds: Double = 600
    public static let activeRate = 1.0
    public static let busyRate = 2.0
    public static let idleRate = 0.2
    /// How long the fast rate lasts after a change.
    public static let busyForMs: Int64 = 10_000
    /// Idle mode takes one frame this often.
    public static let idleSampleMs: Int64 = 5_000
    /// No frame for this long and the camera counts as stopped.
    public static let silenceMs: Int64 = 3_000
    /// A camera that stopped is opened again after this long.
    public static let retryAfterMs: Int64 = 5_000

    /// True while the desk is watched: the camera is open, or idle mode has it closed between two single frames.
    public private(set) var isWatching = false
    /// The face count of the latest sample. Nil while the camera is off.
    public private(set) var faces: Int?
    /// Why the camera could not open, in words. Nil once it does.
    public private(set) var problem: String?
    /// The camera is closed because another app needs it.
    public private(set) var isSteppingAside = false
    /// Whether another app needs the camera. `heronHasIt`: this observer has it open now.
    @ObservationIgnored public var neededElsewhere: (@MainActor (_ heronHasIt: Bool) -> Bool)?
    /// Called on every sample with the count, and with nil when the camera turns off.
    @ObservationIgnored public var onFaces: (@MainActor (Int?) -> Void)?
    /// The owner-match score of the latest one-face sample and the enrollment it was scored against, once the owner is
    /// enrolled (U10). The core applies the threshold; nil sends no score.
    @ObservationIgnored public var identity: (@MainActor () -> (score: Double, version: String)?)?

    @ObservationIgnored private let source: any PresenceSource
    @ObservationIgnored private let client: any CoreClientProtocol
    @ObservationIgnored private let clock: @Sendable () -> Int64
    @ObservationIgnored private let idleSeconds: @Sendable () -> Double
    @ObservationIgnored private var wanted = false
    @ObservationIgnored private var paused = false
    @ObservationIgnored private var locked = false
    /// Bumped each time the camera closes or opens, so a sample that was already on its way is dropped.
    @ObservationIgnored private var generation = 0
    /// Bumped each time the camera closes, so a post still waiting its turn is dropped. The post that says nobody is there
    /// is queued after the bump.
    @ObservationIgnored private var postEpoch = 0
    @ObservationIgnored private var lastPosted: (faces: Int, atMs: Int64)?
    @ObservationIgnored private var busyUntilMs: Int64 = 0
    @ObservationIgnored private var rate = 0.0
    @ObservationIgnored private var postTail: Task<Void, Never>?
    /// Idle mode, between two frames: the camera is closed until `nextIdleSampleMs`.
    @ObservationIgnored private var idleSleeping = false
    @ObservationIgnored private var nextIdleSampleMs: Int64 = 0
    /// When the latest frame came, or the camera was opened while none has yet.
    @ObservationIgnored private var lastSampleMs: Int64 = 0
    /// After the camera stopped by itself: when to open it again.
    @ObservationIgnored private var retryAtMs: Int64?

    /// - Parameters:
    ///   - clock: the host clock in milliseconds (`HostClock.nowMs`).
    ///   - idleSeconds: seconds since the last keyboard or mouse input.
    public init(source: any PresenceSource, client: any CoreClientProtocol,
                clock: @escaping @Sendable () -> Int64 = { HostClock.nowMs() },
                idleSeconds: @escaping @Sendable () -> Double = { 0 }) {
        self.source = source
        self.client = client
        self.clock = clock
        self.idleSeconds = idleSeconds
    }

    /// Agent Link is on: watch whenever nothing blocks it.
    public func start() {
        wanted = true
        isSteppingAside = neededElsewhere?(isWatching) ?? false
        reconcile()
    }

    /// Agent Link is off: the camera closes now.
    public func stop() {
        wanted = false
        isSteppingAside = false
        reconcile()
    }

    /// Pause Agent Link: the camera closes until it is resumed.
    public func setPaused(_ on: Bool) {
        paused = on
        reconcile()
    }

    /// The screen locked or went to sleep (or woke): the camera closes until it is back.
    public func setLocked(_ on: Bool) {
        locked = on
        reconcile()
    }

    /// Looks again at the camera: whether it went quiet (then it is closed and tried again later), whether a camera that
    /// stopped is due to open, and, in idle mode, whether the next frame is. The app calls it every couple of seconds
    /// while Agent Link is on.
    public func tick() {
        guard wanted, !paused, !locked else { return }
        let now = clock()
        // Closed for a moment by itself, the camera may still be winding down: it is looked at when it is due to open.
        let resting = (idleSleeping && now < nextIdleSampleMs) || retryAtMs.map { now < $0 } ?? false
        if !resting {
            let needed = neededElsewhere?(isWatching && !idleSleeping) ?? false
            if needed != isSteppingAside {
                isSteppingAside = needed
                retryAtMs = nil
                if needed { if isWatching { close() } } else { open(retrying: true) }
            }
            if needed { return }
        }
        guard isWatching else {
            if let retry = retryAtMs, now >= retry { open(retrying: true) }
            return
        }
        if idleSleeping {
            if now >= nextIdleSampleMs { wake(at: now) }
        } else if now - lastSampleMs >= Self.silenceMs {
            lose()
        }
    }

    private func reconcile() {
        let shouldWatch = wanted && !paused && !locked && !isSteppingAside
        if shouldWatch && !isWatching { open() }
        if !shouldWatch && isWatching { close() }
    }

    private func open(retrying: Bool = false) {
        retryAtMs = nil
        do {
            try startSource()
            isWatching = true
            idleSleeping = false
            lastSampleMs = clock()
            problem = nil
        } catch let error as PresenceSourceError {
            problem = error.message
            if retrying { retryAtMs = clock() + Self.retryAfterMs }
        } catch {
            problem = error.localizedDescription
            if retrying { retryAtMs = clock() + Self.retryAfterMs }
        }
    }

    private func startSource() throws {
        generation += 1
        let gen = generation
        rate = Self.activeRate
        try source.start(framesPerSecond: rate) { [weak self] count in
            Task { @MainActor in self?.sampled(count, generation: gen) }
        }
    }

    /// Idle mode: the camera opens for the next frame, and closes again once that frame is counted.
    private func wake(at now: Int64) {
        idleSleeping = false
        lastSampleMs = now
        do {
            try startSource()
        } catch {
            problem = (error as? PresenceSourceError)?.message ?? error.localizedDescription
            lose()
        }
    }

    /// Camera first, then everything else: the camera is off before anything is awaited. Posts still waiting are dropped,
    /// and the core is told nobody is there, so it does not go on with the count from before.
    private func close() {
        generation += 1
        source.stop()
        isWatching = false
        idleSleeping = false
        faces = nil
        lastPosted = nil
        busyUntilMs = 0
        rate = 0
        postEpoch += 1
        enqueuePost(0)
        onFaces?(nil)
    }

    /// The camera stopped by itself or went quiet: it is closed, nobody is present, and it is tried again a moment later.
    private func lose() {
        close()
        retryAtMs = clock() + Self.retryAfterMs
        problem = problem ?? "The camera stopped. Heron will try again in a moment."
    }

    private func sampled(_ count: Int?, generation gen: Int) {
        guard isWatching, !idleSleeping, gen == generation else { return }
        guard let count else { return lose() }
        let now = clock()
        let changed = lastPosted?.faces != count
        let due = lastPosted.map { now - $0.atMs >= Self.heartbeatDueMs } ?? true
        if changed { busyUntilMs = now + Self.busyForMs }
        lastSampleMs = now
        faces = count
        adjustRate(at: now)
        onFaces?(count)
        if changed || due {
            lastPosted = (count, now)
            enqueuePost(count)
        }
    }

    private func adjustRate(at now: Int64) {
        let target: Double
        if idleSeconds() >= Self.idleAfterSeconds {
            target = Self.idleRate
        } else if now < busyUntilMs {
            target = Self.busyRate
        } else {
            target = Self.activeRate
        }
        if target == Self.idleRate {
            // One frame is all idle mode wants: the session stops, and the camera light with it, until the next one is due.
            source.stop()
            idleSleeping = true
            nextIdleSampleMs = now + Self.idleSampleMs
            rate = target
            return
        }
        guard target != rate else { return }
        rate = target
        source.setRate(framesPerSecond: target)
    }

    /// In order, one at a time. A refusal (Agent Link switched off in the core) is not an error here.
    private func enqueuePost(_ count: Int) {
        let epoch = postEpoch
        let previous = postTail
        let scored = count == 1 ? identity?() : nil
        postTail = Task { [client, weak self] in
            await previous?.value
            guard let self, epoch == self.postEpoch else { return }
            _ = try? await client.postPresence(faces: count, faceScore: scored?.score, enrollmentVersion: scored?.version)
        }
    }
}
