import Foundation

/// Whether Quick Ask answers a global hotkey, and which keys. Registration itself stays in the app target.
public struct QuickAskHotKeyConfig: Equatable, Sendable {
    public var isEnabled: Bool
    public var shortcut: QuickShortcut

    public init(isEnabled: Bool = true, shortcut: QuickShortcut = .controlOptionH) {
        (self.isEnabled, self.shortcut) = (isEnabled, shortcut)
    }

    /// The keys the manager should register. Off, or a shortcut of Off, registers nothing.
    public var wantsRegistration: Bool { isEnabled && shortcut != .off }

    /// What Settings shows after a registration attempt. A refused key is said out loud.
    public static func note(enabled: Bool, shortcut: QuickShortcut, registered: Bool?) -> String? {
        guard enabled, shortcut != .off else { return nil }
        guard let registered else { return "Quick Ask keys are not registered in this environment." }
        return registered ? nil : "Another app is using \(shortcut.label). Choose other keys."
    }
}

/// Safe, non-blocking registration. Tests and sandboxes that cannot take a hotkey report that, and never hang.
@MainActor
public enum QuickAskHotKey {
    /// `register` is the Carbon call, or a stand-in in tests. Nil means this process cannot register keys.
    public static func apply(_ config: QuickAskHotKeyConfig, register: ((QuickShortcut) -> Bool)?) -> String? {
        guard config.wantsRegistration else {
            _ = register?(.off)
            return nil
        }
        guard let register else {
            return QuickAskHotKeyConfig.note(enabled: true, shortcut: config.shortcut, registered: nil)
        }
        let ok = register(config.shortcut)
        return QuickAskHotKeyConfig.note(enabled: true, shortcut: config.shortcut, registered: ok)
    }
}
