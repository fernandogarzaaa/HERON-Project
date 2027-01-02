import AppKit
import Observation
import HeronCore
import HeronText

/// Display preferences, kept in `UserDefaults` under `avatarStyle`, `theme` and `accentColor`
/// (heron-v1.md item 40), plus `appearance` and `textSize` from Settings › Look.
/// Unknown stored values fall back to the defaults in tokens.json.
@MainActor
@Observable
public final class DisplayPreferences {
    public enum Key {
        public static let avatarStyle = "avatarStyle"
        public static let theme = "theme"
        public static let accentColor = "accentColor"
        public static let appearance = "appearance"
        public static let textSize = "textSize"
        public static let showMenuBarExtra = "showMenuBarExtra"
        public static let quickShortcut = "quickShortcut"
        public static let quickAskEnabled = "quickAskEnabled"
        public static let opensRecap = "opensRecap"
        public static let ownerName = "ownerName"
        public static let setupLeftovers = "setupLeftovers"
        public static let sawWayAround = "sawWayAround"
        public static let advancedSettings = "advancedSettings"
        public static let hidesAmounts = "hidesAmounts"
    }

    /// Where an older build kept Heron's voice. It lives in the core's settings now (`voice_engine`, `voice_id`);
    /// these keys are read once to carry a choice over, and then removed.
    public enum LegacyKey {
        public static let voiceEngine = "voiceEngine"
        public static let voiceID = "voiceID"
    }

    @ObservationIgnored let defaults: UserDefaults

    public var avatarStyle: AvatarStyle { didSet { defaults.set(avatarStyle.rawValue, forKey: Key.avatarStyle) } }
    public var theme: ThemeName { didSet { defaults.set(theme.rawValue, forKey: Key.theme) } }
    public var accentColor: AccentName { didSet { defaults.set(accentColor.rawValue, forKey: Key.accentColor) } }
    public var appearance: AppearanceChoice { didSet { defaults.set(appearance.rawValue, forKey: Key.appearance) } }
    public var textSize: TextSizeChoice {
        didSet {
            defaults.set(textSize.rawValue, forKey: Key.textSize)
            HeronText.scale = textSize.scale
        }
    }
    public var showMenuBarExtra: Bool { didSet { defaults.set(showMenuBarExtra, forKey: Key.showMenuBarExtra) } }
    /// The keys that open Quick Heron from any app.
    public var quickShortcut: QuickShortcut { didSet { defaults.set(quickShortcut.rawValue, forKey: Key.quickShortcut) } }
    /// Whether those keys are registered. Off leaves the chosen keys stored.
    public var quickAskEnabled: Bool { didSet { defaults.set(quickAskEnabled, forKey: Key.quickAskEnabled) } }
    /// Whether "While you were away" opens by itself. Off, it waits as a row on Today.
    public var opensRecap: Bool { didSet { defaults.set(opensRecap, forKey: Key.opensRecap) } }
    /// What the owner asked to be called in the guide. Empty until then: the Mac's own first name is used.
    public var ownerName: String { didSet { defaults.set(ownerName, forKey: Key.ownerName) } }
    /// The optional setup steps the guide left for later, which Today keeps offering.
    public var setupLeftovers: [NextStep] { didSet { defaults.set(setupLeftovers.map(\.rawValue), forKey: Key.setupLeftovers) } }
    /// "Find your way around" has been shown.
    public var sawWayAround: Bool { didSet { defaults.set(sawWayAround, forKey: Key.sawWayAround) } }
    /// Settings shows all of it, and not the ten everyday choices.
    public var advancedSettings: Bool { didSet { defaults.set(advancedSettings, forKey: Key.advancedSettings) } }
    /// Home shows dots where amounts of money stand.
    public var hidesAmounts: Bool { didSet { defaults.set(hidesAmounts, forKey: Key.hidesAmounts) } }
    /// The voice an older build kept in `UserDefaults`, if the owner ever chose one and it is still a voice the core
    /// accepts. Nil when there is nothing to carry over.
    public func legacyVoice() -> AgentVoice? {
        guard let engine = defaults.string(forKey: LegacyKey.voiceEngine), let id = defaults.string(forKey: LegacyKey.voiceID) else { return nil }
        let voice = AgentVoice(engine: engine, voiceID: id)
        return VoiceCatalog.isAllowed(voice) ? voice : nil
    }

    /// Forgets the old keys, once the core has the voice (or the choice was not one it accepts).
    public func removeLegacyVoice() {
        defaults.removeObject(forKey: LegacyKey.voiceEngine)
        defaults.removeObject(forKey: LegacyKey.voiceID)
    }

    /// True while either old key is still stored.
    public var hasLegacyVoice: Bool {
        defaults.object(forKey: LegacyKey.voiceEngine) != nil || defaults.object(forKey: LegacyKey.voiceID) != nil
    }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let d = GeneratedTokens.defaults
        avatarStyle = AvatarStyle(rawValue: defaults.string(forKey: Key.avatarStyle) ?? "") ?? AvatarStyle(rawValue: d["avatarStyle"]!)!
        theme = ThemeName(rawValue: defaults.string(forKey: Key.theme) ?? "") ?? ThemeName(rawValue: d["theme"]!)!
        accentColor = AccentName(rawValue: defaults.string(forKey: Key.accentColor) ?? "") ?? AccentName(rawValue: d["accentColor"]!)!
        appearance = AppearanceChoice(rawValue: defaults.string(forKey: Key.appearance) ?? "") ?? AppearanceChoice(rawValue: d["appearance"]!)!
        textSize = TextSizeChoice(rawValue: defaults.string(forKey: Key.textSize) ?? "") ?? .m
        showMenuBarExtra = defaults.object(forKey: Key.showMenuBarExtra) as? Bool ?? true
        quickShortcut = QuickShortcut(rawValue: defaults.string(forKey: Key.quickShortcut) ?? "") ?? .controlOptionH
        quickAskEnabled = defaults.object(forKey: Key.quickAskEnabled) as? Bool ?? true
        opensRecap = defaults.object(forKey: Key.opensRecap) as? Bool ?? true
        sawWayAround = defaults.bool(forKey: Key.sawWayAround)
        advancedSettings = defaults.bool(forKey: Key.advancedSettings)
        hidesAmounts = defaults.bool(forKey: Key.hidesAmounts)
        ownerName = defaults.string(forKey: Key.ownerName) ?? ""
        setupLeftovers = (defaults.stringArray(forKey: Key.setupLeftovers) ?? []).compactMap(NextStep.init(rawValue:))
        HeronText.scale = textSize.scale
    }

    /// `~/Library/Application Support/Heron/avatar.png`, the picture for the `image` avatar style.
    public nonisolated static var avatarImageURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Heron", isDirectory: true).appendingPathComponent("avatar.png")
    }

    private static var picture: (file: URL, changed: Date, image: NSImage?)?

    /// The picture, read again only when its file changed: Chat asks for it with every row it draws.
    public static func avatarImage(at file: URL = avatarImageURL) -> NSImage? {
        guard let changed = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date else { return nil }
        if let picture, picture.file == file, picture.changed == changed { return picture.image }
        let image = NSImage(contentsOf: file)
        picture = (file, changed, image)
        return image
    }
}
