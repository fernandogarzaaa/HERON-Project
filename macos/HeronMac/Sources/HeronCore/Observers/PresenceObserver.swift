import Foundation
import Observation

/// What counts the faces in front of the camera (agent-link.md §5). The only thing that comes out of it is a number:
/// a frame is looked at where it is made and released at once, so the observer has nothing to keep and nothing to write.
public protocol PresenceSource: AnyObject, Sendable {
    /// Opens the camera. `onFaces` gets the number of faces in each sampled frame, about `framesPerSecond` times a second,
    /// on any thread. Throws when the camera can't be used (not allowed, none there).
    func start(framesPerSecond: Double, onFaces: @escaping @Sendable (Int) -> Void) throws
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
///   without keyboard or mouse input the camera is sampled once every 5 seconds, to notice a return. After a change it is
///   sampled twice a second for 10 seconds.
/// - The heartbeat comes from fresh samples only. A camera that hangs sends nothing, so the core's 12-second staleness rule
///   turns the desk absent instead of a cached count keeping someone "present".
/// - No frame storage: the source hands over a count and nothing else.
@MainActor
@Observable
public final class PresenceObserver {
    /// A state is posted again after this long without a change, so the core can tell a still desk from a stuck camera.
    public static let heartbeatMs: Int64 = 5_000
    /// Samples arrive a little early or late; a heartbeat is due a little before the 5 seconds are up.
    static let heartbeatDueMs: Int64 = 4_500
    /// No input for this long and the camera is sampled slowly.
    public static let idleAfterSeconds: Double = 600
    public static let activeRate = 1.0
    public static let busyRate = 2.0
    public static let idleRate = 0.2
    /// How long the fast rate lasts after a change.
    public static let busyForMs: Int64 = 10_000

    /// True while the camera is open.
    public private(set) var isWatching = false
    /// The face count of the latest sample. Nil while the camera is off.
    public private(set) var faces: Int?
    /// Why the camera could not open, in words. Nil once it does.
    public private(set) var problem: String?
    /// Called on every sample with the count, and with nil when the camera turns off.
    @ObservationIgnored public var onFaces: (@MainActor (Int?) -> Void)?

    @ObservationIgnored private let source: any PresenceSource
    @ObservationIgnored private let client: any CoreClientProtocol
    @ObservationIgnored private let clock: @Sendable () -> Int64
    @ObservationIgnored private let idleSeconds: @Sendable () -> Double
    @ObservationIgnored private var wanted = false
    @ObservationIgnored private var paused = false
    @ObservationIgnored private var locked = false
    /// Bumped each time the camera closes, so a sample that was already on its way is dropped.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var lastPosted: (faces: Int, atMs: Int64)?
    @ObservationIgnored private var busyUntilMs: Int64 = 0
    @ObservationIgnored private var rate = 0.0
    @ObservationIgnored private var postTail: Task<Void, Never>?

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
        reconcile()
    }

    /// Agent Link is off: the camera closes now.
    public func stop() {
        wanted = false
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

    private func reconcile() {
        let shouldWatch = wanted && !paused && !locked
        if shouldWatch && !isWatching { open() }
        if !shouldWatch && isWatching { close() }
    }

    private func open() {
        let gen = generation
        rate = Self.activeRate
        do {
            try source.start(framesPerSecond: rate) { [weak self] count in
                Task { @MainActor in self?.sampled(count, generation: gen) }
            }
            isWatching = true
            problem = nil
        } catch let error as PresenceSourceError {
            problem = error.message
        } catch {
            problem = error.localizedDescription
        }
    }

    /// Camera first, then everything else: the camera is off before anything is awaited.
    private func close() {
        generation += 1
        source.stop()
        isWatching = false
        faces = nil
        lastPosted = nil
        busyUntilMs = 0
        rate = 0
        onFaces?(nil)
    }

    private func sampled(_ count: Int, generation gen: Int) {
        guard isWatching, gen == generation else { return }
        let now = clock()
        let changed = lastPosted?.faces != count
        let due = lastPosted.map { now - $0.atMs >= Self.heartbeatDueMs } ?? true
        if changed { busyUntilMs = now + Self.busyForMs }
        faces = count
        adjustRate(at: now)
        onFaces?(count)
        if changed || due { post(count, at: now) }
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
        guard target != rate else { return }
        rate = target
        source.setRate(framesPerSecond: target)
    }

    /// In order, one at a time. A refusal (Agent Link switched off in the core) is not an error here.
    private func post(_ count: Int, at ms: Int64) {
        lastPosted = (count, ms)
        let previous = postTail
        postTail = Task { [client] in
            await previous?.value
            _ = try? await client.postPresence(faces: count, faceScore: nil, enrollmentVersion: nil)
        }
    }
}
