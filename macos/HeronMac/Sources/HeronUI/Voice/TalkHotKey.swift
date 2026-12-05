import Foundation

/// The Talk hotkey: Control-Option-T. It is the same action as the Talk button.
/// There is no Command shortcut, because the obvious ones are already taken.
public enum TalkHotKey {
    public static let key = "t"
    public static let control = true
    public static let option = true
    public static let command = false
    public static let shift = false

    public static var label: String { "⌃⌥T" }
}
