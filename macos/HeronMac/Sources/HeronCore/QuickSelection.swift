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
    /// A password field, a password app, or an app the owner excluded. Nothing was read.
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
    /// Called once each time the shortcut is pressed, before the panel shows. `excluded` is the owner's own list of
    /// apps to leave alone.
    func read(excluded: [String]) async -> QuickReading
    /// Puts `text` where the selection of the last `read` is, if that selection is still the same.
    func replace(with text: String) async -> QuickReplacement
    /// Takes back the last `replace`, if its text is still there.
    func putBack() async -> Bool
    /// Shows macOS's own request for access.
    func requestAccess()
}

/// Apps whose selection Heron doesn't touch, and what it may put in the others.
public enum QuickRules {
    /// Text put into a command line could run. Code editors are here for the terminal inside them, which can't be told
    /// from the rest of the window.
    private static let commandLines: Set<String> = [
        "com.apple.terminal", "com.googlecode.iterm2", "dev.warp.warp-stable", "net.kovidgoyal.kitty", "org.alacritty",
        "com.mitchellh.ghostty", "com.github.wez.wezterm", "co.zeit.hyper",
        "com.microsoft.vscode", "com.todesktop.230313mzl4w4u92", "dev.zed.zed",
    ]
    private static let commandLineNames = ["tabby", "rio", "hyper", "warp", "vscodium", "windsurf", "cursor", "zed"]
    private static let commandLinePrefixes = ["com.jetbrains.", "com.microsoft.vscode", "dev.zed.", "dev.warp."]

    public static func mayRead(app: String, bundle: String, excluded: [String] = []) -> Bool {
        !WatchExclusions.excludes(app: app, bundle: bundle, extra: excluded)
    }

    public static func mayReplace(app: String, bundle: String) -> Bool {
        let app = app.lowercased(), bundle = bundle.lowercased()
        return !commandLines.contains(bundle) && !commandLineNames.contains(app) && !commandLinePrefixes.contains { bundle.hasPrefix($0) }
    }

    /// New text with line breaks doesn't take the place of a single line: in a command line, a line break runs it.
    public static func addsLines(_ new: String, over old: String) -> Bool {
        new.contains(where: \.isNewline) && !old.trimmingCharacters(in: .whitespacesAndNewlines).contains(where: \.isNewline)
    }

    /// A reply as the panel shows it and puts it into another app: no control characters, and none that hide or
    /// reorder text. Joiners and direction marks stay, because emoji and some languages need them.
    public static func cleaned(_ text: String) -> String {
        let kept = text.unicodeScalars.compactMap { c -> Unicode.Scalar? in
            if c == "\n" || c == "\t" { return c }
            switch c.value {
            case 0x2028, 0x2029: return "\n"
            case 0..<0x20, 0x7F..<0xA0, 0xAD, 0x61C, 0x200B, 0x202A...0x202E, 0x2060...0x2064, 0x2066...0x2069, 0xFEFF,
                 0xE0000...0xE007F, 0xE0100...0xE01EF: return nil
            default: return c
            }
        }
        return String(String.UnicodeScalarView(kept)).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
