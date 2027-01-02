import AVFoundation
import CoreGraphics
import Foundation
import Observation
import Speech
import AppKit
import HeronCore

// MARK: Permissions

/// What macOS has to allow before Agent Link can run.
public enum LinkPermission: String, CaseIterable, Sendable, Equatable {
    case camera, microphone, speechRecognition, screenRecording

    public var title: String {
        switch self {
        case .camera: "Camera"
        case .microphone: "Microphone"
        case .speechRecognition: "Speech Recognition"
        case .screenRecording: "Screen Recording"
        }
    }

    /// Without this one Agent Link can't run. Screen Recording is the exception: it is only used to read browser window
    /// titles, and without it Agent Link still works, minus the Google Meet rule.
    public var isRequired: Bool { self != .screenRecording }

    public var settingsURL: URL? {
        switch self {
        case .camera: URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera")
        case .microphone: URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")
        case .speechRecognition: URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_SpeechRecognition")
        case .screenRecording: URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")
        }
    }
}

/// Whether Heron may read other apps' window titles. Checking never asks.
public protocol ScreenRecordingAccess: Sendable {
    var screenRecordingGranted: Bool { get }
}

public protocol AgentLinkPermissions: ScreenRecordingAccess {
    /// What is not allowed now, optional permissions included. Never asks.
    func missing() -> [LinkPermission]
    /// Asks macOS for what has not been decided yet (its own prompts), and returns what is still not allowed.
    func request() async -> [LinkPermission]
}

/// The real permissions. Creating one asks nothing: only `request()` shows macOS's prompts, and only the Agent Link
/// switch calls it, after the owner pressed Continue on the consent sheet.
public struct SystemAgentLinkPermissions: AgentLinkPermissions {
    public init() {}

    public func missing() -> [LinkPermission] {
        var out: [LinkPermission] = []
        if AVCaptureDevice.authorizationStatus(for: .video) != .authorized { out.append(.camera) }
        if AVCaptureDevice.authorizationStatus(for: .audio) != .authorized { out.append(.microphone) }
        if SFSpeechRecognizer.authorizationStatus() != .authorized { out.append(.speechRecognition) }
        if !screenRecordingGranted { out.append(.screenRecording) }
        return out
    }

    /// `CGPreflightScreenCaptureAccess`: never prompts.
    public var screenRecordingGranted: Bool { CGPreflightScreenCaptureAccess() }

    public func request() async -> [LinkPermission] {
        if AVCaptureDevice.authorizationStatus(for: .video) == .notDetermined {
            _ = await AVCaptureDevice.requestAccess(for: .video)
        }
        if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
            _ = await AVCaptureDevice.requestAccess(for: .audio)
        }
        if SFSpeechRecognizer.authorizationStatus() == .notDetermined {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                SFSpeechRecognizer.requestAuthorization { _ in continuation.resume() }
            }
        }
        // Last, and only for reading browser window titles, and not once Agent Link is staying off anyway. A refusal is not
        // fatal: it only turns the Meet rule off.
        if !screenRecordingGranted, missing().allSatisfy({ !$0.isRequired }) { _ = CGRequestScreenCaptureAccess() }
        return missing()
    }
}

// MARK: Screen lock

/// Tells the store when the screen locks or the display sleeps, and when that ends.
@MainActor
public protocol SessionWatching: AnyObject {
    func start(onLockChange: @escaping @MainActor (_ isLocked: Bool) -> Void)
    func stop()
}

/// The real watcher. Nothing is observed until `start`.
@MainActor
public final class SystemSessionWatcher: SessionWatching {
    private var tokens: [(center: NotificationCenter, token: NSObjectProtocol)] = []
    private var locked = false
    private var asleep = false
    private var away = false

    public init() {}

    public func start(onLockChange: @escaping @MainActor (_ isLocked: Bool) -> Void) {
        stop()
        func watch(_ center: NotificationCenter, _ name: Notification.Name, _ apply: @escaping @MainActor (SystemSessionWatcher) -> Void) {
            let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    apply(self)
                    onLockChange(self.locked || self.asleep || self.away)
                }
            }
            tokens.append((center, token))
        }
        let distributed = DistributedNotificationCenter.default()
        let workspace = NSWorkspace.shared.notificationCenter
        watch(distributed, Notification.Name("com.apple.screenIsLocked")) { $0.locked = true }
        watch(distributed, Notification.Name("com.apple.screenIsUnlocked")) { $0.locked = false }
        watch(workspace, NSWorkspace.screensDidSleepNotification) { $0.asleep = true }
        // Another user of this Mac took over the screen.
        watch(workspace, NSWorkspace.sessionDidResignActiveNotification) { $0.away = true }
        watch(workspace, NSWorkspace.sessionDidBecomeActiveNotification) { $0.away = false }
        watch(workspace, NSWorkspace.screensDidWakeNotification) { $0.asleep = false }
    }

    public func stop() {
        for entry in tokens { entry.center.removeObserver(entry.token) }
        tokens = []
        locked = false
        asleep = false
        away = false
    }
}

// MARK: Store

/// Agent Link in the app (agent-link.md §5, §6): the one switch with its consent sheet and permission prompts, Pause, "Not now",
/// the state the menu bar shows, urgent senders, and the alerts Heron says on its own. It owns the camera side
/// (`PresenceObserver`) and the microphone side (`DeskListener`) and keeps the rule that everything stops, camera and
/// microphone first, when the switch goes off, Pause is on, or the screen locks.
@MainActor
@Observable
public final class AgentLinkStore {
    /// The consent record (agent-link.md §5, "Controls"). It is kept while Agent Link is on and removed when it goes off.
    public static let consentKey = "observe_consent:agent_link:1"
    /// The brief, the meetings and urgent mail were turned on with Agent Link once.
    static let headsUpsKey = "agent_link_heads_ups"
    /// How long "Not now" mutes spoken alerts.
    public static let notNowMinutes = 60
    /// Settings says this until the Mac can tell whose face and voice it hears: nothing heard is the owner's.
    public static let notEnrolledLine = "Not enrolled: Heron will ask before changing anything you say."
    /// Settings says this while Screen Recording is not allowed.
    public static let meetRuleOffLine = "Google Meet calls are not noticed: Screen Recording is off. Everything else works."

    /// Settings says this while the camera and microphone are left to another app.
    public static let steppingAsideLine = "Another app is using the camera or microphone, so Heron can’t see or hear you now. It comes back by itself when that app is done."

    /// What the menu bar shows.
    public enum Status: Equatable, Sendable { case off, paused, locked, steppingAside, watching, listening, speaking }

    /// What the core last said about the desk (`presence` event).
    public struct DeskPresence: Equatable, Sendable {
        public var faces: Int
        public var owner: Bool
    }

    /// The switch, as the core has it.
    public private(set) var isOn = false
    public private(set) var isPaused = false
    public private(set) var isLocked = false
    /// The consent sheet shows while this is set.
    public var showsConsent = false
    /// Waiting for macOS's own prompts after Continue.
    public private(set) var isTurningOn = false
    /// What macOS did not allow when the owner last tried, so Settings names it and offers System Settings.
    public private(set) var missingPermissions: [LinkPermission] = []
    /// Screen Recording is off, so the Google Meet rule is off: Agent Link itself runs. Settings says so in one line.
    public private(set) var screenRecordingOff = false
    /// Spoken alerts are muted until this time ("Not now"). Nil when they are not.
    public private(set) var mutedUntil: Date?
    public private(set) var isUpdatingMute = false
    public private(set) var muteError: String?
    public private(set) var pauseError: String?
    @ObservationIgnored private var isUpdatingPause = false
    public private(set) var urgentSenders: [String] = []
    public private(set) var urgentError: String?
    /// Why the last change did not go through, in the core's words.
    public private(set) var error: String?
    public private(set) var deskPresence: DeskPresence?

    public let observer: PresenceObserver
    public let listener: DeskListener
    /// Enrollment, face and voice scores, and "look at this" (U10).
    public let identity: IdentityStore

    @ObservationIgnored private let client: any CoreClientProtocol
    @ObservationIgnored private let audio: AudioOut?
    @ObservationIgnored private let permissions: any AgentLinkPermissions
    @ObservationIgnored private let watcher: any SessionWatching
    @ObservationIgnored private let mac: any MacInUse
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let tickEvery: Duration?
    @ObservationIgnored private var tickTask: Task<Void, Never>?
    /// The highest `speak` event already said, so one never plays twice. A core that restarted numbers from 1 again.
    @ObservationIgnored private var lastSpokenSeq = 0

    /// - Parameters:
    ///   - tickEvery: how often calls and an empty desk are looked at again. Nil in tests, which call `tick()` themselves.
    public init(client: any CoreClientProtocol, observer: PresenceObserver, listener: DeskListener, audio: AudioOut?,
                permissions: any AgentLinkPermissions, watcher: any SessionWatching, mac: any MacInUse = IdleMac(),
                identity: IdentityStore? = nil,
                defaults: UserDefaults = .standard, now: @escaping () -> Date = Date.init, tickEvery: Duration? = .seconds(2)) {
        self.client = client
        self.observer = observer
        self.listener = listener
        let identity = identity ?? IdentityStore(client: client, scorer: nil, voices: VoiceRing(), frames: nil)
        self.identity = identity
        self.audio = audio
        self.permissions = permissions
        self.watcher = watcher
        self.mac = mac
        self.defaults = defaults
        self.now = now
        self.tickEvery = tickEvery
        listener.playback = audio
        // Whoever is in front of the camera opens the microphone; nobody closes it after a short grace, and a camera that is
        // off (Pause, lock, switched off) sees nobody at all.
        observer.onFaces = { [weak self] faces in
            guard let faces else { self?.listener.setPresent(false, graceful: false); return }
            self?.listener.setPresent(faces > 0)
        }
        observer.neededElsewhere = { [weak self] heronHasIt in
            guard let self else { return false }
            return self.listener.isOnCall || self.mac.cameraIsTaken(heronHasIt: heronHasIt)
        }
        listener.othersPlay = { [weak self] in self?.mac.soundIsPlaying() }
        listener.onStop = { [weak self] in self?.audio?.stop() }
        listener.onMuted = { [weak self] untilMs in self?.muted(untilMs: untilMs) }
        // Only scores leave the Mac: presence carries the latest one-face score, a phrase its face span and voice score.
        observer.identity = { [weak identity] in identity?.presenceScore() }
        listener.evidence = { [weak identity] phrase in await identity?.evidence(for: phrase) }
        listener.isReadingAloud = { [weak identity] startMs in identity?.isReadingAloud(startMs: startMs) ?? false }
    }

    /// The store the running app uses: the real camera, microphone, permissions and lock watcher. All of them are inert until
    /// the switch is on.
    public static func system(client: any CoreClientProtocol, audio: AudioOut, shared: SharedAudioEngine,
                              defaults: UserDefaults = .standard) -> AgentLinkStore {
        let camera = CameraPresenceSource()
        let observer = PresenceObserver(source: camera, client: client, clock: { HostClock.nowMs() }, idleSeconds: {
            CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
        })
        let permissions = SystemAgentLinkPermissions()
        let calls = CoreAudioCallDetector(screenRecording: permissions)
        let listener = DeskListener(capture: SystemDeskCapture(shared: shared), calls: calls, client: client)
        // Identity models ship in the app (Contents/Resources/identity). Without them nothing is scored or looked at, and
        // Settings says so.
        var scorer: CoreMLIdentityScorer?
        var unavailable: String?
        if let directory = CoreMLIdentityScorer.defaultDirectory() {
            do { scorer = try CoreMLIdentityScorer(directory: directory) } catch {
                unavailable = (error as? IdentityError)?.message ?? "Identity models couldn't be loaded."
            }
        }
        var identityCamera: IdentityCamera?
        let store = Holder()
        if let scorer {
            let tap = IdentityCamera(scorer: scorer) { faces, embedding, atMs in
                Task { @MainActor in store.identity?.faceSampled(faces: faces, embedding: embedding, atMs: atMs) }
            }
            camera.frameTap = { pixels, faces in tap.process(pixels, faces: faces) }
            identityCamera = tap
        }
        let identity = IdentityStore(client: client, scorer: scorer, voices: shared.heard, frames: identityCamera,
                                     unavailable: unavailable, shutter: { NSSound(named: "Grab")?.play() })
        store.identity = identity
        return AgentLinkStore(client: client, observer: observer, listener: listener, audio: audio,
                              permissions: permissions, watcher: SystemSessionWatcher(), mac: SystemMacInUse(), identity: identity,
                              defaults: defaults)
    }

    // MARK: What the menu and Settings show

    public var status: Status {
        guard isOn else { return .off }
        if isLocked { return .locked }
        if isPaused { return .paused }
        if audio?.isSpeaking == true { return .speaking }
        if observer.isSteppingAside { return .steppingAside }
        return listener.isCapturing ? .listening : .watching
    }

    public var statusText: String {
        if identity.showsSentAFrame { return "Sent a frame" }
        return switch status {
        case .off: "Agent Link is off"
        case .paused: "Paused"
        case .locked: "Locked"
        case .steppingAside: "Waiting for another app"
        case .watching: "Watching"
        case .listening: "Listening"
        case .speaking: "Speaking"
        }
    }

    /// "Muted until 10:42" while "Not now" holds, else nil.
    public var mutedLine: String? {
        guard let until = mutedUntil, until > now() else { return nil }
        return "Muted until \(until.formatted(.dateTime.hour().minute()))"
    }

    /// Whether Heron sees and hears the owner now, in one sentence. Nil while Agent Link is off, paused or speaking.
    public var sensesLine: String? {
        if status == .steppingAside { return Self.steppingAsideLine }
        if isOn, !isPaused, !isLocked, let problem = observer.problem {
            return "Heron can’t see you, so it doesn’t listen either. \(problem)"
        }
        return switch status {
        case .listening: "Heron can see and hear you."
        case .watching where handsFreeNote == nil: "Heron listens once it sees someone at the desk."
        case .watching, .off, .paused, .locked, .speaking, .steppingAside: nil
        }
    }

    /// Under the switch while it is off: why no question from macOS may appear.
    public static let permissionLine = "macOS asks for the camera and the microphone the first time you turn this on. It doesn’t ask again if you already answered, also in an older Heron."

    /// Why hands-free listening can't run, in words. Nil when it can (or Agent Link is off).
    public var handsFreeNote: String? {
        if case .unavailable(let reason) = listener.state { return reason }
        return nil
    }

    /// Why the owner can't enroll now, in words. Enrolling uses the camera and microphone Agent Link has open. Nil when it
    /// can, also while nobody is in view yet.
    public var enrollBlock: String? {
        if !isOn || isPaused || isLocked { return "Resume Agent Link to enroll." }
        if listener.state == .pausedForTalk { return "End Talk or the call to enroll." }
        if status == .steppingAside || listener.state == .pausedForCall || observer.problem != nil || handsFreeNote != nil {
            return "You can enroll when Heron can see and hear you."
        }
        return nil
    }

    public func beginEnrollment() {
        guard enrollBlock == nil else { return }
        identity.beginEnrollment()
    }

    // MARK: Start and stop

    /// At launch: if the core says Agent Link is on and macOS still allows everything and the owner consented, it starts
    /// again. If not, it is switched off, and Settings names what is missing. Never prompts.
    public func load() async {
        guard let core = try? await client.settings() else { return }
        urgentSenders = core.urgentSenders
        guard core.agentLink, !isOn else { return }
        await identity.load()
        let missing = permissions.missing().filter(\.isRequired)
        guard defaults.bool(forKey: Self.consentKey), missing.isEmpty else {
            missingPermissions = missing
            try? await client.setAgentLink(false)
            return
        }
        isOn = true
        screenRecordingOff = !permissions.screenRecordingGranted
        begin()
    }

    /// The Settings switch. Turning it on asks for consent first (unless it was given and is still recorded), then macOS's own
    /// prompts. Turning it off stops the camera and the microphone before it tells the core.
    public func setSwitch(_ on: Bool) async {
        if on { await askToTurnOn() } else { await turnOff() }
    }

    private func askToTurnOn() async {
        guard !isOn, !isTurningOn else { return }
        error = nil
        if defaults.bool(forKey: Self.consentKey) {
            await confirmConsent()
        } else {
            showsConsent = true
        }
    }

    /// "Continue" on the consent sheet.
    public func confirmConsent() async {
        showsConsent = false
        guard !isOn, !isTurningOn else { return }
        defaults.set(true, forKey: Self.consentKey)
        isTurningOn = true
        defer { isTurningOn = false }
        let missing = await permissions.request()
        missingPermissions = missing.filter(\.isRequired)
        guard missingPermissions.isEmpty else {
            // The switch stays off, and the consent is not kept for something that did not start.
            defaults.removeObject(forKey: Self.consentKey)
            return
        }
        do {
            try await client.setAgentLink(true)
        } catch {
            self.error = describe(error)
            defaults.removeObject(forKey: Self.consentKey)
            return
        }
        isOn = true
        screenRecordingOff = missing.contains(.screenRecording)
        begin()
        if !defaults.bool(forKey: Self.headsUpsKey) {
            // The sheet said Heron tells these on its own. Only the first time: one the owner turned off stays off.
            defaults.set(true, forKey: Self.headsUpsKey)
            for change in [HeadsUpChoices.Change.brief(true), .meetings(true), .mail(true)] { _ = try? await client.incomingCalls(.headsUp(change)) }
        }
        await identity.load()
    }

    /// "Cancel" on the consent sheet.
    public func cancelConsent() { showsConsent = false }

    private func begin() {
        isPaused = false
        isLocked = false
        watcher.start { [weak self] locked in self?.screenLockChanged(locked) }
        // The listener first: it finds out whether a call is on, which the camera stays out of too.
        listener.start()
        observer.start()
        startTicking()
    }

    /// Camera and microphone first, synchronously, then the core: a refused request can't leave either one on.
    public func turnOff() async {
        halt()
        isOn = false
        isPaused = false
        isLocked = false
        deskPresence = nil
        missingPermissions = []
        screenRecordingOff = false
        defaults.removeObject(forKey: Self.consentKey)
        do { try await client.setAgentLink(false) } catch { self.error = describe(error) }
        // The core deleted the face and voice templates with the switch.
        identity.linkTurnedOff()
        await tellCoreAboutPause()
    }

    private func halt() {
        observer.stop()
        listener.stop()
        audio?.stop()
        watcher.stop()
        tickTask?.cancel()
        tickTask = nil
    }

    // MARK: Pause and lock

    /// "Pause Agent Link" and "Resume": camera and microphone off until resumed. The core is told, so it speaks nothing first.
    public func setPaused(_ on: Bool) async {
        guard isOn else { return }
        isPaused = on
        observer.setPaused(on)
        listener.setPaused(on)
        if on { audio?.stop() }
        await tellCoreAboutPause()
    }

    /// The screen locked or the display went to sleep (or that ended). Everything stops, and resumes on unlock.
    public func screenLockChanged(_ locked: Bool) {
        guard isOn else { return }
        isLocked = locked
        observer.setLocked(locked)
        listener.setLocked(locked)
        if locked { audio?.stop() }
        Task { await tellCoreAboutPause() }
    }

    func tellCoreAboutPause() async {
        guard !isUpdatingPause else { return }
        isUpdatingPause = true
        defer { isUpdatingPause = false }
        repeat {
            let paused = isPaused || isLocked
            pauseError = nil
            do {
                try await client.setLinkPaused(paused)
            } catch {
                if paused != (isPaused || isLocked) { continue }
                pauseError = "Couldn’t sync Agent Link’s pause setting."
            }
            if paused == (isPaused || isLocked) { return }
        } while true
    }

    // MARK: Not now

    /// "Not now": playback stops, and spoken alerts are muted for an hour. They arrive as their usual notifications instead.
    public func notNow() async {
        audio?.stop()
        await setMute(minutes: Self.notNowMinutes)
    }

    public func clearNotNow() async {
        await setMute(minutes: 0)
    }

    private func setMute(minutes: Int) async {
        guard !isUpdatingMute else { return }
        isUpdatingMute = true
        defer { isUpdatingMute = false }
        muteError = nil
        let previous = mutedUntil
        do {
            let until = try await client.muteSpokenAlerts(minutes: minutes)
            guard mutedUntil == previous else { return }
            mutedUntil = until.map(Self.date(fromMs:))
        } catch {
            // The core could not be told, so the app holds its own alerts back for the same hour.
            guard mutedUntil == previous else { return }
            if minutes > 0 {
                let until = now().addingTimeInterval(TimeInterval(minutes * 60))
                mutedUntil = max(until, previous ?? until)
                muteError = "Alerts are muted locally. Couldn’t sync that choice."
            } else {
                muteError = "Couldn’t confirm unmute. Try again."
            }
        }
    }


    public func muted(untilMs: Int64) {
        muteError = nil
        mutedUntil = Self.date(fromMs: untilMs)
    }
    /// A spoken "not now" muted alerts in the core until this wall-clock time, in milliseconds since 1970.

    private static func date(fromMs ms: Int64) -> Date { Date(timeIntervalSince1970: TimeInterval(ms) / 1_000) }

    // MARK: Events

    /// A `speak` event: something Heron says unasked. Said once, and only while Agent Link runs and is neither paused, locked
    /// nor muted. The core has checked quiet hours, the hourly limit and its own mute; the app keeps to the screen and Pause.
    /// Returns false when it was kept quiet because the owner is on a call or another app plays sound: the event's
    /// `line` is to be shown.
    @discardableResult
    public func speak(_ text: String, seq: Int) -> Bool {
        if seq > 0 {
            guard seq > lastSpokenSeq else { return true }
            lastSpokenSeq = seq
        }
        guard isOn, !isPaused, !isLocked, mutedLine == nil else { return true }
        if listener.isOnCall || mac.soundIsPlaying() == true { return false }
        audio?.enqueue(text)
        return true
    }

    /// Another app uses the microphone or the camera, or a call app plays sound, so the owner may be sharing this screen.
    /// True as well when macOS can't say. Works with the switch off, and opens neither device.
    public func othersMaySeeTheScreen(_ list: any AudioProcessListing = CoreAudioProcessList()) -> Bool {
        guard let processes = list.processes() else { return true }
        return CallDetection.inCall(processes, ownPID: ProcessInfo.processInfo.processIdentifier)
            || mac.cameraIsTaken(heronHasIt: observer.isWatching)
    }

    /// The event stream restarted its numbering.
    public func resynchronized() { lastSpokenSeq = 0 }

    public func presenceChanged(faces: Int, owner: Bool) { deskPresence = DeskPresence(faces: faces, owner: owner) }

    /// Talk is about to open (true) or has closed (false): hands-free listening steps aside while it has the microphone.
    public func talkOpened(_ open: Bool) { listener.setTalkOpen(open) }

    /// Looks again at the camera, at calls and at an empty desk.
    public func tick() {
        // Screen Recording can be given or taken away in System Settings while Agent Link runs.
        if isOn { screenRecordingOff = !permissions.screenRecordingGranted }
        // The listener first: it finds out whether a call is on, which the camera leaves too. A camera that closes empties the
        // desk at once, and the microphone closes with it.
        listener.tick()
        observer.tick()
        if enrollBlock != nil { identity.interruptEnrollment("Enrolling stopped, because Heron could no longer see and hear you.") }
    }

    private func startTicking() {
        tickTask?.cancel()
        guard let interval = tickEvery else { return }
        tickTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: interval)
                guard !Task.isCancelled, let self else { return }
                self.tick()
            }
        }
    }

    // MARK: Urgent senders

    /// Adds an address smart triage always treats as urgent. The core checks it; its sentence shows if it refuses.
    @discardableResult
    public func addUrgentSender(_ text: String) async -> Bool {
        let address = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !address.isEmpty else { return false }
        if urgentSenders.contains(where: { $0.caseInsensitiveCompare(address) == .orderedSame }) {
            urgentError = "\(address) is already on the list."
            return false
        }
        return await saveUrgent(urgentSenders + [address])
    }

    public func removeUrgentSender(_ address: String) async {
        await saveUrgent(urgentSenders.filter { $0 != address })
    }

    @discardableResult
    private func saveUrgent(_ list: [String]) async -> Bool {
        do {
            try await client.setUrgentSenders(list)
        } catch {
            urgentError = describe(error)
            return false
        }
        urgentError = nil
        if let fresh = try? await client.settings() {
            urgentSenders = fresh.urgentSenders
        } else {
            urgentSenders = list.map { $0.lowercased() }
        }
        return true
    }
}

/// Lets the camera's face callback reach the identity store made after it.
@MainActor
private final class Holder {
    weak var identity: IdentityStore?
}
