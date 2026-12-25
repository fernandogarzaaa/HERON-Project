import Carbon
import Foundation

/// Registers Control-Option-T with the system. It needs no extra permission.
/// The in-app menu shortcut is the same chord, so Talk still works if registration fails.
@MainActor
enum TalkHotKeyInstaller {
    static func install(_ onPress: @escaping @MainActor () -> Void) {
        GlobalHotKeys.set(.talk, key: kVK_ANSI_T, modifiers: controlKey | optionKey, action: onPress)
    }
}
