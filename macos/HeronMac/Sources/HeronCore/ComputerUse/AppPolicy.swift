import Foundation

/// Which apps the driver may touch (heron-computer-use.md §4.4). The hard-denied list is
/// compiled in: no setting, permit or approval lifts it. The owner's allow list and extra
/// irreversible words live in the app's own `UserDefaults`, so no client holding the core's
/// token can widen what the driver touches.
public struct AppPolicy: Sendable {
    public static let denied: Set<String> = [
        // Heron itself
        "app.heron.desktop",
        // System and security
        "com.apple.systempreferences", "com.apple.SystemSettings", "com.apple.keychainaccess", "com.apple.Passwords",
        "com.apple.SecurityAgent", "com.apple.loginwindow",
        // Password managers
        "com.1password.1password", "com.agilebits.onepassword7", "com.bitwarden.desktop", "com.lastpass.LastPass",
        "com.dashlane.dashlanephonefinal", "org.keepassxc.keepassxc",
        // Shells and code runners
        "com.apple.Terminal", "com.googlecode.iterm2", "dev.warp.Warp-Stable", "net.kovidgoyal.kitty", "com.mitchellh.ghostty",
        "org.alacritty", "com.github.wez.wezterm", "com.apple.ScriptEditor2", "com.apple.Automator", "com.apple.shortcuts",
        "com.microsoft.VSCode", "com.todesktop.230313mzl4w4u92", "dev.zed.Zed", "com.apple.dt.Xcode",
        "com.vscodium", "com.exafunction.windsurf", "com.sublimetext.4", "co.zeit.hyper",
        // Remote control
        "com.apple.ScreenSharing", "com.teamviewer.TeamViewer", "com.anydesk.anydeskosx",
        // Files
        "com.apple.finder",
        // Mail and messaging
        "com.apple.mail", "com.apple.MobileSMS", "com.tinyspeck.slackmacgap", "net.whatsapp.WhatsApp", "com.microsoft.teams2",
        "ru.keepcoder.Telegram", "com.tdesktop.Telegram", "org.telegram.desktop", "com.facebook.archon", "com.microsoft.Outlook",
        "com.readdle.smartemail-Mac", "com.readdle.SparkDesktop", "com.superhuman.electron", "org.whispersystems.signal-desktop", "com.hnc.Discord",
        // Browsers
        "com.apple.Safari", "com.google.Chrome", "com.microsoft.edgemac", "org.mozilla.firefox", "com.brave.Browser",
        "company.thebrowser.Browser", "org.chromium.Chromium", "com.kagi.kagimacOS", "com.apple.SafariTechnologyPreview",
        "com.duckduckgo.macos.browser",
        // Money
        "com.apple.stocks", "com.apple.Wallet",
    ]
    /// Families: beta and developer builds, and a browser's web apps, have ids of their own.
    public static let deniedPrefixes = ["com.jetbrains.", "com.google.Chrome.", "com.microsoft.edgemac.", "com.brave.Browser.", "org.mozilla.", "com.operasoftware.",
                                        "com.vivaldi.", "com.microsoft.VSCode", "dev.zed.", "dev.warp.", "com.1password.", "com.bitwarden."]
    public static let deniedCategories: Set<String> = ["public.app-category.developer-tools", "public.app-category.social-networking",
                                                       "public.app-category.finance"]
    /// System prompts that, when in front, pause a run even though Heron acts without focus.
    public static let pausesWhenFrontmost: Set<String> = ["com.apple.SecurityAgent", "com.apple.loginwindow"]

    public var allowed: Set<String>
    public var extraWords: [String]

    public init(allowed: Set<String> = [], extraWords: [String] = []) {
        self.allowed = allowed
        self.extraWords = extraWords
    }

    /// Reads the owner's allow list and words from the app's own settings.
    public init(defaults: UserDefaults) {
        allowed = Set(defaults.stringArray(forKey: Self.allowedKey) ?? [])
        extraWords = defaults.stringArray(forKey: Self.wordsKey) ?? []
    }

    public static let allowedKey = "heron.computerUse.allowedApps"
    public static let wordsKey = "heron.computerUse.extraWords"

    /// Hard-denied: no permit can name it and the driver never acts in it.
    public static func isDenied(_ bundleID: String, category: String? = nil) -> Bool {
        if denied.contains(bundleID) { return true }
        if deniedPrefixes.contains(where: { bundleID.hasPrefix($0) }) { return true }
        if let category, deniedCategories.contains(category) { return true }
        return false
    }

    /// Whether a permit may name this app: on the owner's allow list and not denied.
    public func mayPermit(_ bundleID: String, category: String? = nil) -> Bool {
        allowed.contains(bundleID) && !Self.isDenied(bundleID, category: category)
    }
}
