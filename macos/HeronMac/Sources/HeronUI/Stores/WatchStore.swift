import Foundation
import Observation
import HeronCore

/// The switches for watching this Mac, and the loop that does it while one is on.
@MainActor
@Observable
public final class WatchStore {
    public enum Switch: String, Sendable, Identifiable { case apps, screen, keys; public var id: String { rawValue } }

    /// Nil until the core has answered.
    public private(set) var settings: WatchSettings?
    public private(set) var error: String?
    /// The switch whose explanation is on screen, waiting for Continue.
    public private(set) var asking: Switch?
    /// macOS permissions the running switches still need.
    public private(set) var missingTitles = false
    public private(set) var missingScreen = false
    public private(set) var missingKeys = false

    /// Heron itself is paused: nothing is watched.
    @ObservationIgnored public var isHeronPaused: () -> Bool = { false }

    /// A switch was turned on or off: the core may have changed what offers are made from.
    @ObservationIgnored public var onSwitched: () -> Void = {}

    private let client: any CoreClientProtocol
    @ObservationIgnored private let probe: (any WatchProbe)?
    @ObservationIgnored private let watcher: Watcher?
    @ObservationIgnored private var loop: Task<Void, Never>?
    static let lookEvery = 5
    static let sendEvery = 60

    public init(client: any CoreClientProtocol, probe: (any WatchProbe)?) {
        self.client = client
        self.probe = probe
        watcher = probe.map { Watcher(probe: $0) }
    }

    public var isOn: Bool { settings?.isOn ?? false }
    public var isPaused: Bool { settings?.paused ?? false }
    /// Whether something is being recorded, for the menu bar.
    public var isWatching: Bool { isOn && !isPaused && !isHeronPaused() && probe != nil }

    public func load() async {
        do { apply(try await client.watching()); error = nil } catch { self.error = describe(error) }
    }

    /// Turning a switch on explains itself first; off is at once.
    public func set(_ which: Switch, _ on: Bool) async {
        if on { asking = which } else { await change(Self.change(which, false)) }
    }

    public func cancel() { asking = nil }

    public func confirm() async {
        guard let which = asking else { return }
        asking = nil
        // Words and typing are only taken from a window whose title is known, so those switches need Accessibility too.
        probe?.requestAccess(screen: which == .screen, keys: which == .keys)
        await change(Self.change(which, true))
    }

    private static func change(_ which: Switch, _ on: Bool) -> WatchChange {
        switch which {
        case .apps: WatchChange(apps: on)
        case .screen: WatchChange(screen: on)
        case .keys: WatchChange(keys: on)
        }
    }

    public func isOn(_ which: Switch) -> Bool {
        switch which {
        case .apps: settings?.apps ?? false
        case .screen: settings?.screen ?? false
        case .keys: settings?.keys ?? false
        }
    }

    public func pause(_ pause: WatchChange.Pause) async { await change(WatchChange(pause: pause)) }

    public func setExcluded(_ bundles: [String]) async { await change(WatchChange(exclude: bundles)) }

    /// Turns every switch off and deletes everything recorded.
    public func forget() async {
        loop?.cancel()
        loop = nil
        await watcher?.drop()
        do { apply(try await client.forgetWatched()); error = nil } catch {
            self.error = describe(error)
            await load()
        }
    }

    private func change(_ change: WatchChange) async {
        do { apply(try await client.setWatching(change)); error = nil } catch { self.error = describe(error) }
        if !isOn || isPaused { await watcher?.drop() }
    }

    private func apply(_ new: WatchSettings) {
        let switched = settings != nil && settings?.isOn != new.isOn
        settings = new
        if switched { onSwitched() }
        refreshPermissions()
        if new.isOn, watcher != nil {
            if loop == nil { loop = Task { [weak self] in await self?.run() } }
        } else {
            loop?.cancel()
            loop = nil
        }
    }

    public func refreshPermissions() {
        guard let probe, isOn else { missingTitles = false; missingScreen = false; missingKeys = false; return }
        missingTitles = !probe.canReadTitles
        missingScreen = settings?.screen == true && !probe.canReadScreen
        missingKeys = settings?.keys == true && !probe.canReadKeys
    }

    private func run() async {
        var sinceSend = 0
        while !Task.isCancelled {
            await look(now: Int(Date().timeIntervalSince1970))
            sinceSend += Self.lookEvery
            if sinceSend >= Self.sendEvery {
                sinceSend = 0
                await send()
                // A timed pause may have ended.
                if isPaused { await load() }
                refreshPermissions()
            }
            try? await Task.sleep(for: .seconds(Self.lookEvery))
        }
    }

    /// One look at the front window. Public so a test can take one without waiting.
    public func look(now: Int) async {
        guard let settings, let watcher else { return }
        if isHeronPaused() { await watcher.drop() } else { await watcher.look(settings, now: now) }
    }

    public func send() async {
        guard let watcher, isWatching else { return }
        let visits = await watcher.take()
        guard !visits.isEmpty else { return }
        do { try await client.sendVisits(visits) } catch { await watcher.putBack(visits) }
    }

    public static func title(_ s: Switch) -> String {
        switch s {
        case .apps: "Apps and windows"
        case .screen: "Words on the screen"
        case .keys: "What you type"
        }
    }

    /// What the owner agrees to, one sentence each.
    public static func consent(_ s: Switch) -> [String] {
        switch s {
        case .apps: [
            "Heron notes which app and window is in front, and for how long.",
            "It uses this to offer help with what you're working on and to spot routines it could automate.",
            "When it looks for something to offer, app names, window titles, times and the matching emails and tasks go to your model provider.",
            "Notes are encrypted on this Mac and deleted after 14 days. Password managers, private browser windows and banking windows are left out as far as Heron can tell.",
            "macOS will ask you to allow Accessibility, which lets Heron read window titles.",
        ]
        case .screen: [
            "Every 30 seconds Heron reads the words in the window in front, on this Mac. The picture is dropped at once.",
            "The words decide which of your emails and tasks your work is about. They are not sent to your model provider.",
            "Heron takes out card numbers, codes and passwords it recognises, but it can miss some.",
            "The words are encrypted on this Mac and deleted after 14 days.",
            "macOS will ask you to allow Accessibility and Screen Recording.",
        ]
        case .keys: [
            "Heron records the text you type, in every app it doesn't leave out. That can include private messages.",
            "Password fields, terminals, code editors with a terminal and remote desktops are never recorded. Heron takes out card numbers, codes and passwords it recognises elsewhere, but it can miss some.",
            "The text decides which of your emails and tasks your work is about. It is not sent to your model provider.",
            "It is encrypted on this Mac and deleted after 14 days.",
            "macOS will ask you to allow Accessibility and Input Monitoring.",
        ]
        }
    }
}
