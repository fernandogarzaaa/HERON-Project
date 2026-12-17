import Foundation

/// A key press the model asked for, such as `cmd+shift+z` (heron-computer-use.md §4.3).
public struct KeyChord: Sendable, Equatable, Hashable, CustomStringConvertible {
    public var cmd: Bool
    public var shift: Bool
    public var key: String

    public init(cmd: Bool = false, shift: Bool = false, key: String) {
        self.cmd = cmd
        self.shift = shift
        self.key = key
    }

    public var description: String {
        (cmd ? "cmd+" : "") + (shift ? "shift+" : "") + key
    }

    /// Parses `keys`: modifiers first, then one key. `option`, `ctrl` and `fn` are never accepted.
    public static func parse(_ keys: String) -> KeyChord? {
        let parts = keys.lowercased().split(separator: "+").map { $0.trimmingCharacters(in: .whitespaces) }
        guard let key = parts.last, !key.isEmpty else { return nil }
        var chord = KeyChord(key: key)
        for m in parts.dropLast() {
            switch m {
            case "cmd", "command": chord.cmd = true
            case "shift": chord.shift = true
            default: return nil
            }
        }
        return chord
    }
}

public enum KeyChords {
    static let plainKeys: Set<String> = ["tab", "escape", "space", "up", "down", "left", "right", "home", "end", "pageup",
                                         "pagedown", "return", "enter", "delete", "forwarddelete"]
    static let shiftKeys: Set<String> = ["up", "down", "left", "right", "tab"]
    static let cmdKeys: Set<String> = ["a", "b", "c", "f", "i", "n", "s", "u", "v", "x", "z"]

    /// Only these chords run; anything else answers `key_not_allowed`. That keeps out system-wide
    /// chords such as cmd+space, cmd+tab and other apps' hotkeys.
    public static func allowed(_ c: KeyChord) -> Bool {
        switch (c.cmd, c.shift) {
        case (false, false): return plainKeys.contains(c.key)
        case (false, true): return shiftKeys.contains(c.key)
        case (true, false): return cmdKeys.contains(c.key)
        case (true, true): return c.key == "z"
        }
    }

    /// Cmd+V types the clipboard, so it goes through the typing rules first.
    public static func pastes(_ c: KeyChord) -> Bool { c.cmd && !c.shift && c.key == "v" }

    /// Key presses that show a step card. `focused` is the class and role of the focused element.
    public static func irreversible(_ c: KeyChord, focusedClass: ElementClass?, focusedRole: String?) -> Bool {
        guard !c.cmd, !c.shift else { return false }
        switch c.key {
        case "return", "enter":
            // Submitting a search is fine; in anything else Return can send or confirm.
            return !(focusedRole == "AXSearchField" || focusedRole == "AXComboBox")
        case "delete", "forwarddelete":
            // Deleting characters is fine; on a selected note, reminder or event it deletes the item.
            return focusedClass != .textInput
        default:
            return false
        }
    }
}
