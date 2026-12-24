import Foundation

/// What the owner had selected in another app when they called Quick Heron. The words come from that app, so they are
/// outside content: they go to the core as a shared document, never as part of the owner's own message.
public struct QuickSelection: Sendable, Equatable {
    public var app: String
    public var text: String
    /// Only the start is here, because the selection was very long.
    public var isCut: Bool
    /// The app lets its selected text be replaced.
    public var canReplace: Bool

    public static let maxCharacters = 20_000

    /// Nil when there is nothing but blank space.
    public init?(app: String, text: String, canReplace: Bool = false) {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        self.app = app
        isCut = text.count > Self.maxCharacters
        self.text = isCut ? String(text.prefix(Self.maxCharacters)) : text
        // Replacing would throw away the part that is not here.
        self.canReplace = canReplace && !isCut
    }
}

/// What Quick Heron found in the app in front.
public enum QuickReading: Sendable, Equatable {
    case selected(QuickSelection)
    /// Nothing is selected, or the app doesn't say.
    case nothing
    /// macOS doesn't let Heron read other apps yet.
    case noAccess
    /// A password field or a password app. Nothing was read.
    case hidden
}

public enum QuickReplacement: Sendable, Equatable {
    case done
    /// The app took the new text, but reading it back gave something else.
    case unsure
    /// The selection changed, or the app refused. Nothing was written.
    case refused
}

/// Reads and replaces the selection of the app in front. The app target has the real one, so no test reads the screen.
public protocol QuickSource: Sendable {
    /// Called once each time the shortcut is pressed, before the panel shows.
    func read() async -> QuickReading
    /// Puts `text` where the selection of the last `read` is, if that selection is still the same.
    func replace(with text: String) async -> QuickReplacement
    /// Takes back the last `replace`, if its text is still there.
    func putBack() async -> Bool
    /// Shows macOS's own request for access.
    func requestAccess()
}

/// Apps whose selection Heron doesn't touch.
public enum QuickRules {
    /// Text put into a command line could run.
    private static let commandLines: Set<String> = [
        "com.apple.terminal", "com.googlecode.iterm2", "dev.warp.warp-stable", "net.kovidgoyal.kitty", "org.alacritty",
        "com.mitchellh.ghostty", "com.github.wez.wezterm", "co.zeit.hyper",
    ]

    public static func mayRead(bundle: String) -> Bool { !WatchExclusions.bundles.contains(bundle.lowercased()) }
    public static func mayReplace(bundle: String) -> Bool { !commandLines.contains(bundle.lowercased()) }

    /// A reply as it is put into another app: no control characters, and none that hide or reorder text.
    public static func cleaned(_ text: String) -> String {
        let kept = text.unicodeScalars.filter { c in
            if c == "\n" || c == "\t" { return true }
            switch c.value {
            case 0..<0x20, 0x7F..<0xA0, 0x202A...0x202E, 0x2066...0x2069, 0xE0000...0xE007F: return false
            default: return true
            }
        }
        return String(String.UnicodeScalarView(kept)).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
