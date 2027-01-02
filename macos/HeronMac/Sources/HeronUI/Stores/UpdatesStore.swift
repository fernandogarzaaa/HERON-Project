import Foundation
import Observation

/// What Settings › General › Updates needs from the updater. The app target gives the real one (`AppUpdates`, on Sparkle)
/// when the build carries an update key; HeronUI and its tests do not link Sparkle.
@MainActor
public protocol UpdateSystem: AnyObject {
    /// False while a check is already running.
    var canCheck: Bool { get }
    /// The updater keeps this choice itself, so Heron stores no copy of it.
    var checksAutomatically: Bool { get set }
    /// The owner ticked "Automatically download and install updates in the future" in the updater's own window.
    var installsAutomatically: Bool { get }
    var lastCheck: Date? { get }
    /// Looks for a new version now, in the updater's own window.
    func check()
    /// Calls `changed` each time one of the values above changes.
    func onChange(_ changed: @escaping @MainActor () -> Void)
}

/// Settings › General › Updates: the installed version, a check now, and whether Heron checks by itself.
@MainActor
@Observable
public final class UpdatesStore {
    /// The version in Info.plist. Nil when Heron runs outside an app bundle.
    public let version: String?
    /// False when this build carries no update key, so it could never accept an update.
    public private(set) var isSetUp = false
    public private(set) var canCheck = false
    public private(set) var checksAutomatically = false
    public private(set) var installsAutomatically = false
    public private(set) var lastCheck: Date?

    @ObservationIgnored private var system: (any UpdateSystem)?

    public init(version: String? = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) {
        self.version = version
    }

    public func connect(_ system: any UpdateSystem) {
        self.system = system
        isSetUp = true
        system.onChange { [weak self] in self?.refresh() }
        refresh()
    }

    public func refresh() {
        guard let system else { return }
        canCheck = system.canCheck
        checksAutomatically = system.checksAutomatically
        installsAutomatically = system.installsAutomatically
        lastCheck = system.lastCheck
    }

    public func check() {
        guard let system, system.canCheck else { return }
        system.check()
        refresh()
    }

    public func setChecksAutomatically(_ on: Bool) {
        system?.checksAutomatically = on
        refresh()
    }

    /// What happens without the owner asking, in a sentence under the switch.
    public var automaticNote: String {
        if !checksAutomatically { return "Heron looks for a new version only when you ask." }
        if installsAutomatically { return "Once a day, Heron looks for a new version, downloads it and installs it when you quit." }
        return "Once a day, Heron looks for a new version and asks before it installs one."
    }
}
