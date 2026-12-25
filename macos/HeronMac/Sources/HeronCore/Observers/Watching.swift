import Foundation

// What Heron may watch on this Mac (docs/designs/heron-harness2.md §8): the app and window in front, and with its
// own switches the words on the screen and what is typed. The core keeps it sealed and decides what is offered from it (`src/observe.rs`).

/// `GET /api/observe`.
public struct WatchSettings: Sendable, Equatable, Decodable {
    public var apps: Bool
    public var screen: Bool
    public var keys: Bool
    /// Bundle ids the owner added to the ones never watched.
    public var exclude: [String]
    public var paused: Bool
    /// When a pause ends by itself, in Unix seconds; nil while paused means until resumed.
    public var pausedUntil: Int?
    /// How many visits the core keeps.
    public var held: Int
    public var retentionDays: Int

    public init(apps: Bool = false, screen: Bool = false, keys: Bool = false, exclude: [String] = [], paused: Bool = false, pausedUntil: Int? = nil, held: Int = 0, retentionDays: Int = 14) {
        self.apps = apps
        self.screen = screen
        self.keys = keys
        self.exclude = exclude
        self.paused = paused
        self.pausedUntil = pausedUntil
        self.held = held
        self.retentionDays = retentionDays
    }

    public var isOn: Bool { apps || screen || keys }
}

/// A change to what is watched. Only what is set is sent.
public struct WatchChange: Sendable, Equatable {
    public enum Pause: Sendable, Equatable { case resume, minutes(Int), untilResumed }
    public var apps: Bool?
    public var screen: Bool?
    public var keys: Bool?
    public var exclude: [String]?
    public var pause: Pause?

    public init(apps: Bool? = nil, screen: Bool? = nil, keys: Bool? = nil, exclude: [String]? = nil, pause: Pause? = nil) {
        self.apps = apps
        self.screen = screen
        self.keys = keys
        self.exclude = exclude
        self.pause = pause
    }

    var body: [String: Any] {
        var out: [String: Any] = [:]
        if let apps { out["apps"] = apps }
        if let screen { out["screen"] = screen }
        if let keys { out["keys"] = keys }
        if let exclude { out["exclude"] = exclude }
        switch pause {
        case .resume: out["pause_minutes"] = 0
        case .minutes(let m): out["pause_minutes"] = m
        case .untilResumed: out["pause_minutes"] = NSNull()
        case nil: break
        }
        return out
    }
}

/// One stretch of time with one window in front, as the core takes it.
public struct WatchVisit: Sendable, Equatable {
    public var start: Int
    public var end: Int
    public var app: String
    public var bundle: String
    public var title: String
    public var text: String
    public var typed: String

    public init(start: Int, end: Int, app: String, bundle: String, title: String, text: String = "", typed: String = "") {
        self.start = start
        self.end = end
        self.app = app
        self.bundle = bundle
        self.title = title
        self.text = text
        self.typed = typed
    }

    var body: [String: Any] { ["start": start, "end": end, "app": app, "bundle": bundle, "title": title, "text": text, "typed": typed] }
}

extension CoreWire {
    public static func watching(_ data: Data) throws -> WatchSettings { try decode(WatchSettings.self, data) }
}

/// The window in front.
public struct FrontWindow: Sendable, Equatable {
    public var app: String
    public var bundle: String
    /// Empty without the Accessibility permission.
    public var title: String
    public var pid: Int32

    public init(app: String, bundle: String, title: String, pid: Int32 = 0) {
        self.app = app
        self.bundle = bundle
        self.title = title
        self.pid = pid
    }
}

/// What reads the Mac. The app target has the real one, so no test can look at a screen.
public protocol WatchProbe: Sendable {
    var canReadTitles: Bool { get }
    var canReadScreen: Bool { get }
    var canReadKeys: Bool { get }
    /// Shows macOS's own prompts for what is missing.
    func requestAccess(screen: Bool, keys: Bool)
    /// Nil while the screen is locked or asleep, or nobody has touched the Mac for a while.
    func front() async -> FrontWindow?
    /// The words in that window, read on this Mac. The picture is dropped at once.
    func words(in window: FrontWindow) async -> String?
    /// Starts or stops listening to the keyboard. Never hears a password field.
    func listen(_ on: Bool)
    /// What was typed into the app with this process id since the last call. The rest is thrown away.
    func typed(into pid: Int32) -> String
}

/// What is never recorded, checked before anything is read from a window. The core checks the same list again.
public enum WatchExclusions {
    public static let bundles: Set<String> = [
        "com.1password.1password", "com.agilebits.onepassword7", "com.bitwarden.desktop", "com.lastpass.lastpass",
        "com.apple.keychainaccess", "com.apple.passwords", "com.apple.systempreferences", "com.dashlane.dashlanephonefinal",
        "org.keepassxc.keepassxc", "com.nordsec.nordpass", "me.proton.pass.electron", "in.sinew.enpass-desktop.app",
    ]
    /// Other password managers, by a part of the app's id: their small pop-up windows are apps of their own.
    static let passwordManagers = ["1password", "bitwarden", "lastpass", "dashlane", "keepass", "enpass", "nordpass", "strongbox", "protonpass", "proton.pass"]
    static let titles = ["private browsing", "incognito", "inprivate", "navigation privée", "navegación privada", "navegação privada", "navigazione privata",
                         "incógnito", "inkognito", "privates surfen", "privates fenster", "プライベート", "シークレット", "시크릿", "无痕", "無痕", "隐身", "bank", "health", "patient", "pharmacy", "1password", "bitwarden", "lastpass", "paypal"]
    /// Password apps by name, for the ones with several bundle ids.
    static let names = ["1password", "bitwarden", "lastpass", "dashlane", "nordpass", "proton pass", "keepass", "strongbox", "enpass", "keeper password", "roboform"]
    /// Apps with a terminal or another computer inside: a password typed there is in no password field, so macOS can't
    /// tell Heron to look away. The keyboard is never listened to while one of them is in front.
    static let silentBundles: Set<String> = [
        "com.apple.terminal", "com.googlecode.iterm2", "dev.warp.warp-stable", "net.kovidgoyal.kitty", "com.mitchellh.ghostty",
        "org.alacritty", "io.alacritty", "com.github.wez.wezterm", "co.zeit.hyper", "org.tabby",
        "com.microsoft.vscode", "com.microsoft.vscodeinsiders", "com.vscodium", "com.todesktop.230313mzl4w4u92", "com.exafunction.windsurf",
        "dev.zed.zed", "com.panic.nova", "com.google.android.studio",
        "com.apple.screensharing", "com.apple.remotedesktop", "com.teamviewer.teamviewer", "com.anydesk.anydeskosx", "com.philandro.anydesk",
        "com.microsoft.rdc.macos", "com.realvnc.vncviewer", "com.p5sys.jump.mac.viewer", "com.lemonmojo.royaltsx.app", "com.termius-dmg.mac",
        "com.parallels.desktop.console", "com.vmware.fusion", "com.utmapp.utm",
    ]

    public static func neverHearsKeys(_ window: FrontWindow) -> Bool {
        let bundle = window.bundle.lowercased()
        return silentBundles.contains(bundle) || bundle.hasPrefix("com.jetbrains.")
    }

    public static func excludes(_ window: FrontWindow, extra: [String]) -> Bool {
        let title = window.title.lowercased()
        return excludes(app: window.app, bundle: window.bundle, extra: extra) || titles.contains { title.contains($0) }
    }

    /// The app alone, whatever its window. `extra` is the owner's own list.
    public static func excludes(app: String, bundle: String, extra: [String]) -> Bool {
        let app = app.lowercased(), bundle = bundle.lowercased()
        return bundles.contains(bundle) || passwordManagers.contains { bundle.contains($0) } || extra.contains { $0.lowercased() == bundle } || bundle.contains("bank")
            || app.contains("bank") || names.contains { app.contains($0) }
    }
}

/// Turns looks at the front window into visits. It holds at most a few minutes, in memory.
public actor Watcher {
    /// Between two reads of the words on the screen.
    public static let wordsEvery = 30
    static let maxHeld = 200

    private let probe: any WatchProbe
    private var visits: [WatchVisit] = []
    private var lastLook: Int?
    private var lastWords = 0
    private var lastWindow: FrontWindow?

    public init(probe: any WatchProbe) { self.probe = probe }

    /// One look. `now` is in Unix seconds.
    public func look(_ settings: WatchSettings, now: Int) async {
        let gap = lastLook.map { now - $0 } ?? .max
        guard settings.isOn, !settings.paused, let window = await probe.front(), !WatchExclusions.excludes(window, extra: settings.exclude) else {
            probe.listen(false)
            lastLook = nil
            lastWindow = nil
            return
        }
        // Typing counts only when the same allowed window was in front at both looks around it, and the listener is
        // off outside allowed windows. Without a title a private window can't be told from any other.
        let types = settings.keys && !window.title.isEmpty && !WatchExclusions.neverHearsKeys(window)
        probe.listen(types)
        let heard = types ? probe.typed(into: window.pid) : ""
        let typed = lastWindow == window && gap <= 20 ? heard : ""
        lastWindow = window
        lastLook = now
        if let last = visits.last, last.bundle == window.bundle, last.title == window.title, gap <= 20 {
            visits[visits.count - 1].end = now
        } else {
            // The time since the last look goes to the window that was in front then.
            if !visits.isEmpty, gap <= 20 { visits[visits.count - 1].end = now }
            visits.append(WatchVisit(start: now, end: now, app: window.app, bundle: window.bundle, title: window.title))
            if visits.count > Self.maxHeld { visits.removeFirst() }
        }
        if !typed.isEmpty { visits[visits.count - 1].typed += typed }
        // For the same reason its words are not read.
        guard settings.screen, !window.title.isEmpty, now - lastWords >= Self.wordsEvery else { return }
        lastWords = now
        guard let words = await probe.words(in: window) else { return }
        // Kept only if the same window is still in front: a tab may have turned private while it was read.
        guard await probe.front() == window, let i = visits.indices.last, visits[i].bundle == window.bundle, visits[i].title == window.title else { return }
        visits[i].text = words
    }

    /// What was seen since the last call. The window still in front goes on from here as the same visit.
    public func take() -> [WatchVisit] {
        let out = visits
        visits = []
        if var last = out.last, lastLook != nil {
            last.start = last.end
            last.text = ""
            last.typed = ""
            visits = [last]
        }
        return out.filter { $0.end > $0.start }
    }

    /// Puts back what could not be sent.
    public func putBack(_ old: [WatchVisit]) { visits = Array((old + visits).suffix(Self.maxHeld)) }

    public func drop() {
        probe.listen(false)
        visits = []
        lastLook = nil
        lastWindow = nil
    }
}
