import AppKit
import AVFoundation
import CoreAudio
import CoreGraphics
import Foundation
import Observation
import SoundAnalysis
import Speech
import HeronCore

// MARK: Sound gate

/// The first of three gates in front of recognition (agent-link.md §6): the built-in sound classifier's confidence that
/// what the microphone hears is speech. At 0.6 or more the gate opens; it closes after the confidence has stayed below
/// that for a moment, so a pause between two words does not cut a phrase in half.
public struct SoundGate: Sendable, Equatable {
    public static let threshold = 0.6
    /// How long the confidence must stay below the threshold before the gate closes.
    public static let hangoverMs: Int64 = 1_500

    public private(set) var isOpen = false
    private var quietSince: Int64?

    public init() {}

    /// One classifier window. Returns true when the gate just opened, false when it just closed, nil when nothing changed.
    public mutating func feed(speechConfidence: Double, atMs now: Int64) -> Bool? {
        if speechConfidence >= Self.threshold {
            quietSince = nil
            guard !isOpen else { return nil }
            isOpen = true
            return true
        }
        guard isOpen else { return nil }
        let since = quietSince ?? now
        quietSince = since
        guard now - since >= Self.hangoverMs else { return nil }
        isOpen = false
        quietSince = nil
        return false
    }

    public mutating func reset() {
        isOpen = false
        quietSince = nil
    }
}

// MARK: Calls

/// One process Core Audio knows about, and what it is doing with audio.
public struct AudioProcess: Sendable, Equatable {
    public var pid: Int32
    public var bundleID: String?
    public var runningInput: Bool
    public var runningOutput: Bool

    public init(pid: Int32, bundleID: String?, runningInput: Bool, runningOutput: Bool) {
        self.pid = pid
        self.bundleID = bundleID
        self.runningInput = runningInput
        self.runningOutput = runningOutput
    }
}

/// The titles of one app's windows. Reading another app's titles needs Screen Recording access, so the detector only asks
/// while that is allowed. A title is compared and dropped: it is never stored, logged or sent anywhere.
public protocol WindowTitleSource: Sendable {
    /// Titles of the windows owned by `ownerPID`, or by another process of the same browser (`bundleID` is the browser's
    /// own id): audio comes from a helper process, while the windows belong to the app itself. A window that is not on
    /// screen at the moment (another Space, behind others) counts: the call goes on in it.
    func onScreenTitles(ownerPID: Int32, bundleID: String) -> [String]
}

/// `CGWindowListCopyWindowInfo`: `kCGWindowName` of each window, filtered by `kCGWindowOwnerPID`. Without Screen Recording
/// macOS leaves other apps' names out, so this returns nothing then. Creating one reads nothing.
public struct CGWindowTitleSource: WindowTitleSource {
    public init() {}

    public func onScreenTitles(ownerPID: Int32, bundleID: String) -> [String] {
        var owners: Set<Int32> = [ownerPID]
        for app in NSRunningApplication.runningApplications(withBundleIdentifier: bundleID) { owners.insert(app.processIdentifier) }
        // Not `.optionOnScreenOnly`: a Meet tab in a window on another Space or behind others is still a call in progress.
        guard let windows = CGWindowListCopyWindowInfo([.excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
        else { return [] }
        return windows.compactMap { window in
            guard let pid = (window[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value, owners.contains(pid) else { return nil }
            return window[kCGWindowName as String] as? String
        }
    }
}

/// When to leave a call alone (agent-link.md §6, step 3): any other process capturing audio is a call, or a recording, so
/// Heron does not transcribe it. A call can also play through the speakers with its microphone muted, so a process on the
/// list of call apps that is playing audio counts too. Other playback (music, video) does not: that is the owner's
/// choice, and a call app missing from this list is an accepted risk. A browser playing audio counts only while one of its
/// windows has a title naming Google Meet, and only when titles can be read (Screen Recording allowed).
public enum CallDetection {
    /// Bundle ids of apps that make calls. A helper process of one (`us.zoom.xos.…`) counts as the app.
    public static let callApps: [String] = [
        "com.apple.facetime",
        // FaceTime's conference daemon: a FaceTime call plays from it, not from the FaceTime app.
        "com.apple.avconferenced",
        "us.zoom.xos",
        "com.microsoft.teams",
        "com.microsoft.teams2",
        "com.cisco.webexmeetingsapp",
        "com.webex.meetingmanager",
        "cisco-systems.spark",
        "com.tinyspeck.slackmacgap",
        "com.hnc.discord",
        "net.whatsapp.whatsapp",
        "desktop.whatsapp",
        "com.skype.skype",
    ]

    /// Parts of macOS that read what other apps play, never a microphone. Core Audio lists that as capturing too, and it can
    /// stay so for hours: the moving bars beside a playing song come from here.
    private static let soundMeters: Set<String> = ["com.apple.mediaremoteuiservice"]

    public static func isSoundMeter(bundleID: String?) -> Bool {
        bundleID.map { soundMeters.contains($0.lowercased()) } ?? false
    }

    public static func isCallApp(bundleID: String?) -> Bool {
        guard let id = bundleID?.lowercased(), !id.isEmpty else { return false }
        return callApps.contains { id == $0 || id.hasPrefix($0 + ".") }
    }

    /// Bundle ids of browsers, where a Google Meet call is a tab. A helper process of one counts as the browser.
    public static let browserApps: [String] = [
        "com.apple.Safari",
        "com.google.Chrome",
        "company.thebrowser.Browser",
        "com.microsoft.edgemac",
        "com.brave.Browser",
        "org.mozilla.firefox",
    ]

    /// Where a browser's sound comes from when it is not a process named after the browser: Safari plays through WebKit's
    /// shared processes (`com.apple.WebKit.GPU`, `com.apple.WebKit.WebContent`, …), Firefox through its plugin container.
    private static let browserSoundProcesses: [(prefix: String, browser: String)] = [
        ("com.apple.webkit.", "com.apple.Safari"),
        ("org.mozilla.plugincontainer", "org.mozilla.firefox"),
    ]

    /// The browser a process belongs to, by its id as macOS spells it. Nil for anything that is not one.
    public static func browser(bundleID: String?) -> String? {
        guard let id = bundleID?.lowercased(), !id.isEmpty else { return nil }
        if let named = browserApps.first(where: { id == $0.lowercased() || id.hasPrefix($0.lowercased() + ".") }) { return named }
        return browserSoundProcesses.first { id.hasPrefix($0.prefix) }?.browser
    }

    /// A window title naming Google Meet: "Meet" with "Google Meet" or "meet.google.com", in any case, or the title of a
    /// call in progress, "Meet - abc-defg-hij" (a hyphen or an en dash), which is how Meet names the tab once you are in.
    public static func namesGoogleMeet(_ title: String) -> Bool {
        let lowered = title.lowercased()
        if lowered.contains("meet") && (lowered.contains("google meet") || lowered.contains("meet.google.com")) { return true }
        let trimmed = lowered.trimmingCharacters(in: .whitespaces)
        guard let prefix = ["meet - ", "meet – "].first(where: { trimmed.hasPrefix($0) }) else { return false }
        return startsWithMeetingCode(trimmed.dropFirst(prefix.count))
    }

    /// A Meet meeting code: three letters, four letters, three letters, joined by hyphens, and not the start of a longer word.
    private static func startsWithMeetingCode(_ text: Substring) -> Bool {
        let parts = [3, 4, 3]
        var rest = text
        for (index, length) in parts.enumerated() {
            let letters = rest.prefix(length)
            guard letters.count == length, letters.allSatisfy({ $0 >= "a" && $0 <= "z" }) else { return false }
            rest = rest.dropFirst(length)
            if index < parts.count - 1 {
                guard rest.first == "-" else { return false }
                rest = rest.dropFirst()
            }
        }
        return !(rest.first?.isLetter ?? false)
    }

    /// True when a call is in progress. `ownPID` is Heron's own process, whose capture is not a call. `windowTitles` is nil
    /// when titles can't be read (Screen Recording is not allowed): the Meet rule is then off, and no title is asked for.
    public static func inCall(_ processes: [AudioProcess], ownPID: Int32, windowTitles: (any WindowTitleSource)? = nil) -> Bool {
        processes.contains { process in
            guard process.pid != ownPID else { return false }
            if process.runningInput, !isSoundMeter(bundleID: process.bundleID) { return true }
            guard process.runningOutput else { return false }
            if isCallApp(bundleID: process.bundleID) { return true }
            // Titles are asked for only while a browser plays audio, and all that is kept of them is "Meet or not".
            guard let windowTitles, let browserID = browser(bundleID: process.bundleID) else { return false }
            return windowTitles.onScreenTitles(ownerPID: process.pid, bundleID: browserID).contains(where: namesGoogleMeet)
        }
    }
}

public protocol CallDetecting: Sendable {
    /// Why calls can't be told apart on this Mac, in words for Settings. Nil when they can. Hands-free listening stays off
    /// while this is set: a call can't be ruled out.
    var unavailableReason: String? { get }
    /// True while another app is capturing audio, or a call app is playing it.
    func callInProgress() -> Bool
}

/// Every process Core Audio knows about, with what each is doing. Nil when the list can't be read.
public protocol AudioProcessListing: Sendable {
    func processes() -> [AudioProcess]?
}

/// Core Audio's process objects (`kAudioHardwarePropertyProcessObjectList`): who is capturing and who is playing, per
/// process, so Heron's own use of the microphone is told apart from a call's. Older macOS versions don't have them.
public struct CoreAudioProcessList: AudioProcessListing {
    public init() {}

    public func processes() -> [AudioProcess]? {
        guard let objects = processObjects() else { return nil }
        return objects.compactMap { object -> AudioProcess? in
            guard let pid: Int32 = number(object, kAudioProcessPropertyPID) else { return nil }
            let input: UInt32 = number(object, kAudioProcessPropertyIsRunningInput) ?? 0
            let output: UInt32 = number(object, kAudioProcessPropertyIsRunningOutput) ?? 0
            return AudioProcess(pid: pid, bundleID: bundleID(object), runningInput: input != 0, runningOutput: output != 0)
        }
    }

    func microphoneIsExclusive(to ownPID: Int32) -> Bool {
        Self.microphoneIsExclusive(to: ownPID, objects: processObjects,
                                   input: { number($0, kAudioProcessPropertyIsRunningInput) },
                                   pid: { number($0, kAudioProcessPropertyPID) }, bundleID: bundleID)
    }

    static func microphoneIsExclusive(to ownPID: Int32, objects: () -> [AudioObjectID]?,
                                      input: (AudioObjectID) -> UInt32?, pid: (AudioObjectID) -> Int32?,
                                      bundleID: (AudioObjectID) -> String? = { _ in nil }) -> Bool {
        guard let listed = objects() else { return false }
        return listed.allSatisfy { object in
            if let running = input(object) {
                return running == 0 || pid(object) == ownPID || CallDetection.isSoundMeter(bundleID: bundleID(object))
            }
            // An app that just quit can't be read, and is no longer in the list.
            return objects()?.contains(object) == false
        }
    }

    private func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    }

    private func processObjects() -> [AudioObjectID]? {
        let system = AudioObjectID(kAudioObjectSystemObject)
        var property = address(kAudioHardwarePropertyProcessObjectList)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &property, 0, nil, &size) == noErr else { return nil }
        var objects = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard !objects.isEmpty else { return [] }
        guard AudioObjectGetPropertyData(system, &property, 0, nil, &size, &objects) == noErr else { return nil }
        // The list may have become shorter since its size was read.
        return Array(objects.prefix(Int(size) / MemoryLayout<AudioObjectID>.size))
    }

    private func number<T: FixedWidthInteger>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> T? {
        var property = address(selector)
        var value: T = 0
        var size = UInt32(MemoryLayout<T>.size)
        guard AudioObjectGetPropertyData(object, &property, 0, nil, &size, &value) == noErr,
              size == UInt32(MemoryLayout<T>.size) else { return nil }
        return value
    }

    private func bundleID(_ object: AudioObjectID) -> String? {
        var property = address(kAudioProcessPropertyBundleID)
        var name: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(object, &property, 0, nil, &size, &name) == noErr, let name else { return nil }
        return name.takeRetainedValue() as String
    }
}

/// The call rules over a process list: who is capturing audio, which call apps are playing it, and, while Screen Recording
/// allows reading window titles, whether a browser playing audio has a Google Meet window. Creating one reads nothing.
public final class CoreAudioCallDetector: CallDetecting, @unchecked Sendable {
    private let list: any AudioProcessListing
    private let titles: any WindowTitleSource
    private let screenRecording: any ScreenRecordingAccess

    public init(list: any AudioProcessListing = CoreAudioProcessList(), titles: any WindowTitleSource = CGWindowTitleSource(),
                screenRecording: any ScreenRecordingAccess) {
        self.list = list
        self.titles = titles
        self.screenRecording = screenRecording
    }

    public var unavailableReason: String? {
        list.processes() == nil
            ? "This version of macOS doesn't say which apps are using the microphone, so Heron can't tell when you are on a call."
            : nil
    }

    public func callInProgress() -> Bool {
        // A list that can't be read is not "no call": nothing is listened to until it can.
        guard let processes = list.processes() else { return true }
        // Without Screen Recording the Meet rule is off: no title is asked for.
        return CallDetection.inCall(processes, ownPID: ProcessInfo.processInfo.processIdentifier,
                                    windowTitles: screenRecording.screenRecordingGranted ? titles : nil)
    }
}

// MARK: Capture

/// The microphone, the sound gate and on-device recognition behind one start. The audio lives only in the recognition
/// request: it is not written anywhere.
public protocol DeskCapture: Sendable {
    /// Opens the microphone. `onPhrase` gets each final phrase, on any thread. Throws when it can't listen.
    func start(onPhrase: @escaping @Sendable (HeardPhrase) -> Void) throws
    /// The same, and `onProblem` says why it can't go on listening.
    func start(onPhrase: @escaping @Sendable (HeardPhrase) -> Void, onProblem: @escaping @Sendable (String) -> Void) throws
    /// Closes the microphone. Phrases that were still being recognized are dropped.
    func stop()
    /// The names a phrase may begin with, so recognition knows how they are spelled.
    func expect(names: [String])
    /// The Mac's microphones changed (a headset came or went), so the open one should be closed and chosen again.
    var needsReopening: Bool { get }
}

public extension DeskCapture {
    var needsReopening: Bool { false }
    func expect(names: [String]) {}
    func start(onPhrase: @escaping @Sendable (HeardPhrase) -> Void, onProblem: @escaping @Sendable (String) -> Void) throws { try start(onPhrase: onPhrase) }
}

/// Why hands-free listening could not start, in words for Settings.
public struct DeskCaptureError: Error, Sendable, Equatable {
    public var message: String
    public init(_ message: String) { self.message = message }
}

// MARK: Listener

/// Hands-free listening at the desk (agent-link.md §6). It runs only while the camera sees someone, and steps aside for
/// Pause, a locked screen, an open Talk, and any call. Every final transcript goes to `POST /api/voice/utterance` as
/// `source: "desk"`; the core drops what is not addressed to Heron, mutes on "not now", and treats everything that is kept
/// as outside content. Nothing heard here can approve anything.
@MainActor
@Observable
public final class DeskListener {
    /// Someone who just left the frame is still listened to for this long, so one missed detection does not flap the microphone.
    public static let absentGraceMs: Int64 = 5_000

    public enum State: Equatable, Sendable {
        /// Agent Link is off, or the listener was stopped.
        case off
        /// On, with nobody at the desk: the microphone is closed.
        case waiting
        case listening
        case pausedForCall
        case pausedForTalk
        /// Pause Agent Link, or a locked screen.
        case paused
        /// Listening can't start, with the reason.
        case unavailable(String)
    }

    public private(set) var state: State = .off
    /// True while the microphone is open for hands-free listening.
    public private(set) var isCapturing = false
    /// Another app was capturing audio, or a call app playing it, at the last look. False on a Mac that can't say.
    public var isOnCall: Bool { unavailable == nil && inCall }
    /// Why the last phrase did not reach the core, in words. Nil once one does.
    public private(set) var sendError: String?

    /// Heron's own voice: what a phrase reports about it (`heron_speaking`, `last_playback_end_ms`).
    @ObservationIgnored public var playback: (any PlaybackTiming)?
    /// A phrase started a run; its reply is read aloud when it arrives.
    @ObservationIgnored public var onReplyStarted: (@MainActor (_ runID: String, _ agent: String?) -> Void)?
    /// A stop command was heard: playback ends.
    @ObservationIgnored public var onStop: (@MainActor () -> Void)?
    /// "Not now" was heard: spoken alerts are muted until this wall-clock time, in milliseconds since 1970.
    @ObservationIgnored public var onMuted: (@MainActor (_ untilMs: Int64) -> Void)?
    /// The core wants the risk notice accepted before it takes any turn.
    @ObservationIgnored public var onRiskNotice: (@MainActor () -> Void)?
    /// Face and voice scores for a phrase, once the owner is enrolled (U10). Nil: the phrase goes without evidence.
    @ObservationIgnored public var evidence: (@MainActor (SpokenUtterance) async -> UtteranceEvidence?)?
    /// Whether a phrase that began then is read aloud for enrollment, and so meant for no agent.
    @ObservationIgnored public var isReadingAloud: ((Int64) -> Bool)?

    /// Whether another app plays sound; nil when macOS can't say. A phrase reports it, so the core does not take a video's
    /// words for a follow-up: only a phrase that calls an agent by name goes through then.
    @ObservationIgnored public var othersPlay: (@MainActor () -> Bool?)?
    /// How often `tick` comes, about: a sound heard at one look may have gone on until just before the next.
    private static let lookEveryMs: Int64 = 2_000
    /// Host time other sound was last noticed.
    @ObservationIgnored private var othersPlayedAtMs: Int64?

    @ObservationIgnored private let capture: any DeskCapture
    @ObservationIgnored private let calls: any CallDetecting
    @ObservationIgnored private let client: any CoreClientProtocol
    @ObservationIgnored private let clock: @Sendable () -> Int64
    @ObservationIgnored private var wanted = false
    @ObservationIgnored private var present = false
    @ObservationIgnored private var absentSinceMs: Int64?
    @ObservationIgnored private var paused = false
    @ObservationIgnored private var locked = false
    @ObservationIgnored private var talkOpen = false
    @ObservationIgnored private var inCall = false
    @ObservationIgnored private var unavailable: String?
    /// Why listening ended by itself, until it is tried again at `retryAtMs`.
    @ObservationIgnored private var trouble: (reason: String, retryAtMs: Int64)?
    private static let retryAfterMs: Int64 = 30_000
    /// Bumped each time the microphone closes, so a phrase that was on its way is dropped.
    @ObservationIgnored private var generation = 0
    /// Host time the last phrase ended: the earliest the next one can have started.
    @ObservationIgnored private var heardUntilMs: Int64?

    public init(capture: any DeskCapture, calls: any CallDetecting, client: any CoreClientProtocol,
                playback: (any PlaybackTiming)? = nil, clock: @escaping @Sendable () -> Int64 = { HostClock.nowMs() }) {
        self.capture = capture
        self.calls = calls
        self.client = client
        self.playback = playback
        self.clock = clock
    }

    // MARK: Inputs

    /// Agent Link is on: listen whenever someone is at the desk and nothing blocks it.
    public func start() {
        wanted = true
        trouble = nil
        unavailable = calls.unavailableReason
        inCall = unavailable == nil && calls.callInProgress()
        reconcile()
    }

    /// Agent Link is off: the microphone closes now.
    public func stop() {
        wanted = false
        present = false
        absentSinceMs = nil
        reconcile()
    }

    /// Whether the camera sees someone. Appearing opens the microphone at once; leaving waits out a short grace. When the
    /// camera itself closed (`graceful: false`) nobody can be seen, so there is no grace.
    public func setPresent(_ on: Bool, graceful: Bool = true) {
        if on {
            present = true
            absentSinceMs = nil
        } else if !graceful {
            present = false
            absentSinceMs = nil
        } else if present, absentSinceMs == nil {
            absentSinceMs = clock()
        }
        reconcile()
    }

    public func setPaused(_ on: Bool) {
        paused = on
        reconcile()
    }

    public func setLocked(_ on: Bool) {
        locked = on
        reconcile()
    }

    /// Talk is opening or open: it needs the microphone, so hands-free listening steps aside until it closes.
    public func setTalkOpen(_ on: Bool) {
        talkOpen = on
        reconcile()
    }

    /// Looks again at calls and at whoever just left. The app calls it every couple of seconds while Agent Link is on.
    public func tick() {
        guard wanted, unavailable == nil else { return }
        inCall = calls.callInProgress()
        noteOtherSound()
        if isCapturing, capture.needsReopening { rest(.waiting) }
        reconcile()
    }

    // MARK: Deciding

    /// Someone is at the desk, counting the grace after they left.
    private var deskIsOccupied: Bool {
        guard present else { return false }
        guard let since = absentSinceMs else { return true }
        if clock() - since < Self.absentGraceMs { return true }
        present = false
        absentSinceMs = nil
        return false
    }

    private func reconcile() {
        guard wanted else { return rest(.off) }
        if let reason = unavailable { return rest(.unavailable(reason)) }
        if paused || locked { return rest(.paused) }
        if talkOpen { return rest(.pausedForTalk) }
        if inCall { return rest(.pausedForCall) }
        guard deskIsOccupied else { return rest(.waiting) }
        listen()
    }

    private func rest(_ next: State) {
        if isCapturing {
            generation += 1
            capture.stop()
            isCapturing = false
        }
        state = next
    }

    private func listen() {
        if isCapturing {
            state = .listening
            return
        }
        if let trouble {
            if clock() < trouble.retryAtMs {
                state = .unavailable(trouble.reason)
                return
            }
            self.trouble = nil
        }
        // A call can start between two ticks: look again before the microphone opens.
        inCall = calls.callInProgress()
        if inCall {
            state = .pausedForCall
            return
        }
        // There is no echo canceller here: the microphone does not open onto Heron's own voice.
        let now = clock()
        if playback?.heronSpeaking(from: now, to: now) == true {
            state = .waiting
            return
        }
        generation += 1
        let gen = generation
        do {
            try capture.start(onPhrase: { [weak self] phrase in
                Task { @MainActor in self?.heard(phrase, generation: gen) }
            }, onProblem: { [weak self] reason in
                Task { @MainActor in self?.lost(reason, generation: gen) }
            })
            isCapturing = true
            heardUntilMs = now
            state = .listening
            Task { [client, capture] in
                guard let agents = try? await client.agents() else { return }
                capture.expect(names: agents.flatMap { [$0.name] + $0.callNames })
            }
        } catch let error as DeskCaptureError {
            state = .unavailable(error.message)
        } catch {
            state = .unavailable(error.localizedDescription)
        }
    }

    /// The microphone is open, but nothing can be made of what it hears: close it, say why, and try again later.
    private func lost(_ reason: String, generation gen: Int) {
        guard isCapturing, gen == generation else { return }
        trouble = (reason, clock() + Self.retryAfterMs)
        rest(.unavailable(reason))
    }

    // MARK: Phrases

    private func noteOtherSound() {
        if let othersPlay, othersPlay() ?? true { othersPlayedAtMs = clock() }
    }

    private func heard(_ phrase: HeardPhrase, generation gen: Int) {
        guard isCapturing, gen == generation else { return }
        let words = phrase.words.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty else { return }
        // A call can start while a phrase is being recognized: it is not sent, and the microphone closes.
        if calls.callInProgress() {
            inCall = true
            reconcile()
            return
        }
        let end = clock()
        let earliest = max(heardUntilMs ?? end, playback?.lastPlaybackEndMs ?? .min)
        let start = min(phrase.startMs ?? earliest, end)
        heardUntilMs = end
        // The microphone stays open, because it records what is read.
        if isReadingAloud?(start) == true { return }
        noteOtherSound()
        var spoken = SpokenUtterance(text: words, source: .desk, startMs: start, endMs: end,
                                     heronSpeaking: playback?.heronSpeaking(from: start, to: end) ?? false,
                                     lastPlaybackEndMs: playback?.lastPlaybackEndMs)
        // `heronSpeaking` adds its margin before the start; this asks about the phrase itself.
        spoken.overlapsPlayback = playback?.heronSpeaking(from: start + AudioOut.echoMarginMs + 1, to: end) ?? false
        spoken.othersPlaying = othersPlayedAtMs.map { $0 + Self.lookEveryMs >= start } ?? false
        Task { [spoken] in await send(spoken) }
    }

    private func send(_ phrase: SpokenUtterance) async {
        var spoken = phrase
        if let evidence { spoken.evidence = await evidence(phrase) }
        do {
            switch try await client.sendUtterance(spoken, sessionID: nil, agent: nil) {
            case .started(let verdict, let runID):
                onReplyStarted?(runID, verdict.agentID)
            case .stop(let mutedUntilMs):
                onStop?()
                if let mutedUntilMs { onMuted?(mutedUntilMs) }
            case .dropped, .draft:
                break
            }
            sendError = nil
        } catch CoreError.riskNoticeNotAccepted {
            onRiskNotice?()
        } catch {
            sendError = describe(error)
        }
    }
}

/// What hands-free recognition is told to expect. Without it "Heron" is often written as "Karen".
enum DeskNames {
    /// Apple advises at most 100 phrases.
    private static let most = 100

    static func hints(_ names: [String]) -> [String] {
        var seen = Set<String>()
        let clean = (["Heron"] + names).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
        return Array(clean.flatMap { [$0, "Hey \($0)"] }.prefix(most))
    }
}

// MARK: The real microphone

/// `DeskCapture` on a microphone read beside the app's audio engine, without voice processing, because that would lower
/// every other app's sound for as long as Heron listens. Heron's own voice is kept out by what each phrase reports about
/// playback, and by the core's echo drop. The sound classifier watches every buffer; while it hears speech a recognition request on
/// this Mac takes the audio, and a short run of audio from before the gate opened goes with it, so the start of a phrase is
/// not lost. When the gate closes the request ends and its final transcript is the phrase.
///
/// Creating one touches nothing. Starting needs the microphone and speech recognition already allowed: asking is the
/// Settings switch's job.
public final class SystemDeskCapture: DeskCapture, @unchecked Sendable {
    /// Audio kept from before the gate opened.
    private static let prerollSeconds = 1.2

    private let shared: SharedAudioEngine
    /// Everything below is touched only on this queue, except `generation`.
    private let queue = DispatchQueue(label: "app.heron.desk.capture")
    private let lock = NSLock()
    private var generation = 0
    private var analyzer: SNAudioStreamAnalyzer?
    private var observer: GateObserver?
    private var gate = SoundGate()
    private var recognizer: SFSpeechRecognizer?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var preroll: [AVAudioPCMBuffer] = []
    private var prerollFrames: AVAudioFrameCount = 0
    private var framePosition: AVAudioFramePosition = 0
    private var requestStartMs: Int64 = 0
    private var onPhrase: (@Sendable (HeardPhrase) -> Void)?
    private var onProblem: (@Sendable (String) -> Void)?
    /// Recognitions in a row that failed. A single one is a cough or a passing hiccup.
    private var failures = 0
    private static let maxFailures = 5
    private var names = DeskNames.hints([])

    public init(shared: SharedAudioEngine) { self.shared = shared }

    public func start(onPhrase: @escaping @Sendable (HeardPhrase) -> Void) throws { try start(onPhrase: onPhrase, onProblem: { _ in }) }

    public func start(onPhrase: @escaping @Sendable (HeardPhrase) -> Void, onProblem: @escaping @Sendable (String) -> Void) throws {
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
            throw DeskCaptureError("Heron can't use the microphone. Turn it on in System Settings.")
        }
        guard SFSpeechRecognizer.authorizationStatus() == .authorized else {
            throw DeskCaptureError("Heron can't use speech recognition. Turn it on in System Settings.")
        }
        guard let recognizer = SFSpeechRecognizer(), recognizer.supportsOnDeviceRecognition else {
            throw DeskCaptureError("Speech recognition on this Mac isn't available, so Heron can't listen hands-free.")
        }
        let gen = lock.withLock { () -> Int in
            generation += 1
            return generation
        }
        queue.sync {
            self.recognizer = recognizer
            self.onPhrase = onPhrase
            self.onProblem = onProblem
            self.failures = 0
            self.gate.reset()
            self.preroll = []
            self.prerollFrames = 0
            self.framePosition = 0
        }
        do {
            try shared.startCapture(for: .desk) { [weak self] buffer in
                self?.queue.async { self?.process(buffer, generation: gen) }
            }
        } catch let error as DeskCaptureError {
            queue.sync { self.clearLocked() }
            throw error
        } catch {
            queue.sync { self.clearLocked() }
            throw DeskCaptureError("The microphone would not open: \(error.localizedDescription)")
        }
    }

    public func stop() {
        lock.withLock { generation += 1 }
        shared.stopCapture()
        queue.sync { self.clearLocked() }
    }

    public var needsReopening: Bool { shared.deskMicrophoneIsStale }

    public func expect(names: [String]) { queue.async { self.names = DeskNames.hints(names) } }

    // MARK: On the queue

    private func clearLocked() {
        analyzer?.removeAllRequests()
        analyzer = nil
        observer = nil
        task?.cancel()
        task = nil
        request?.endAudio()
        request = nil
        recognizer = nil
        onPhrase = nil
        onProblem = nil
        preroll = []
        prerollFrames = 0
        gate.reset()
    }

    private func isCurrent(_ gen: Int) -> Bool { lock.withLock { generation == gen } }

    private func process(_ buffer: AVAudioPCMBuffer, generation gen: Int) {
        guard isCurrent(gen), onPhrase != nil else { return }
        if analyzer == nil && !makeAnalyzer(format: buffer.format) { return }
        let position = framePosition
        framePosition += AVAudioFramePosition(buffer.frameLength)
        // The classifier answers a little later, on this queue. The gate then opens, and what was kept so far goes to the request.
        analyzer?.analyze(buffer, atAudioFramePosition: position)
        if let request {
            request.append(buffer)
        } else {
            preroll.append(buffer)
            prerollFrames += buffer.frameLength
            let limit = AVAudioFrameCount(buffer.format.sampleRate * Self.prerollSeconds)
            while prerollFrames > limit, preroll.count > 1 {
                prerollFrames -= preroll.removeFirst().frameLength
            }
        }
    }

    private func makeAnalyzer(format: AVAudioFormat) -> Bool {
        let analyzer = SNAudioStreamAnalyzer(format: format)
        let gen = lock.withLock { generation }
        let observer = GateObserver(onSpeech: { [weak self] confidence in
            self?.queue.async { self?.speechHeard(confidence) }
        }, onFailure: { [weak self] in
            self?.queue.async { self?.giveUp("Heron can't tell speech from other sound on this Mac right now.", generation: gen) }
        })
        do {
            let classify = try SNClassifySoundRequest(classifierIdentifier: .version1)
            try analyzer.add(classify, withObserver: observer)
        } catch {
            giveUp("Heron can't tell speech from other sound on this Mac right now.", generation: gen)
            return false
        }
        self.analyzer = analyzer
        self.observer = observer
        return true
    }

    /// Says once why listening ended. Runs on the queue. The listener closes the microphone.
    private func giveUp(_ reason: String, generation gen: Int) {
        guard isCurrent(gen), let onProblem else { return }
        self.onProblem = nil
        onPhrase = nil
        onProblem(reason)
    }

    private func recognized(_ ok: Bool, generation gen: Int) {
        guard isCurrent(gen) else { return }
        failures = ok ? 0 : failures + 1
        if failures >= Self.maxFailures { giveUp("Speech recognition stopped working.", generation: gen) }
    }

    /// The recognizer found no words in the sound, or was told to stop. Neither is a failure.
    private static func isHarmless(_ error: any Error) -> Bool {
        let error = error as NSError
        return (error.domain == "kAFAssistantErrorDomain" && [203, 216, 1110].contains(error.code)) || (error.domain == "kLSRErrorDomain" && error.code == 301)
    }

    /// One classifier window's confidence that it heard speech. Runs on the queue, after the buffer it describes.
    private func speechHeard(_ confidence: Double) {
        guard let change = gate.feed(speechConfidence: confidence, atMs: HostClock.nowMs()) else { return }
        if change { openRequest() } else { closeRequest() }
    }

    private func openRequest() {
        guard request == nil, let recognizer, let deliver = onPhrase else { return }
        let next = SFSpeechAudioBufferRecognitionRequest()
        next.requiresOnDeviceRecognition = true
        next.shouldReportPartialResults = false
        // The core looks for a name at the start, and for the pause after it: "Karen said" is not "Karen, ...".
        next.addsPunctuation = true
        next.contextualStrings = names
        let rate = preroll.first?.format.sampleRate ?? 48_000
        let startMs = HostClock.nowMs() - Int64(Double(prerollFrames) / max(rate, 1) * 1_000)
        for buffer in preroll { next.append(buffer) }
        preroll = []
        prerollFrames = 0
        request = next
        requestStartMs = startMs
        let gen = lock.withLock { generation }
        task = recognizer.recognitionTask(with: next) { [weak self] result, error in
            guard let self, self.isCurrent(gen) else { return }
            if let error, !Self.isHarmless(error) { self.queue.async { self.recognized(false, generation: gen) } }
            guard let result, result.isFinal else { return }
            self.queue.async { self.recognized(true, generation: gen) }
            let transcription = result.bestTranscription
            let first = transcription.segments.first.flatMap { $0.duration > 0 ? $0.timestamp : nil }
            deliver(HeardPhrase(words: transcription.formattedString, startMs: first.map { startMs + Int64($0 * 1_000) }))
        }
    }

    private func closeRequest() {
        request?.endAudio()
        request = nil
    }
}

/// Hands each classifier window's speech confidence to a closure.
private final class GateObserver: NSObject, SNResultsObserving {
    private let onSpeech: (Double) -> Void
    private let onFailure: () -> Void

    init(onSpeech: @escaping (Double) -> Void, onFailure: @escaping () -> Void) {
        self.onSpeech = onSpeech
        self.onFailure = onFailure
    }

    func request(_ request: SNRequest, didProduce result: SNResult) {
        guard let result = result as? SNClassificationResult else { return }
        onSpeech(result.classification(forIdentifier: "speech")?.confidence ?? 0)
    }

    func request(_ request: SNRequest, didFailWithError error: Error) { onFailure() }

    func requestDidComplete(_ request: SNRequest) {}
}
