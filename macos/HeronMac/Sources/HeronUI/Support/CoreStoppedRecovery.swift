import Foundation
import HeronCore

/// What the "core stopped" card offers when the details are a schema downgrade or a missing snapshot.
public struct CoreStoppedRecovery: Equatable, Sendable {
    /// The command to put a saved copy back, as the details named it or a fallback.
    public var restoreCommand: String
    /// The folder to open, from the details when they named one.
    public var backupsFolder: URL

    /// Nil when the details are an ordinary stop, so the card stays as it was.
    public static func parse(details: String, defaultBackups: URL = HeronHome.backupsFolder()) -> CoreStoppedRecovery? {
        let lower = details.lowercased()
        let hit = lower.contains("heron restore")
            || lower.contains("data format")
            || lower.contains("newer version of heron")
            || lower.contains("schema")
            || lower.contains("downgrade")
            || lower.contains("before-upgrade")
            || (lower.contains("snapshot") && (lower.contains("missing") || lower.contains("backup") || lower.contains("pre-upgrade")))
            || (lower.contains("missing") && lower.contains("backup"))
        guard hit else { return nil }
        let folder = backupsPath(in: details) ?? defaultBackups
        return CoreStoppedRecovery(restoreCommand: command(in: details, folder: folder), backupsFolder: folder)
    }

    private static func command(in details: String, folder: URL) -> String {
        if let named = firstMatch(details, #"`(heron restore[^`]*)`"#) { return named }
        if let named = firstMatch(details, #"(heron restore(?:\s+(?:"[^"]+"|'[^']+'|\S+))?)"#) {
            let trimmed = named.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed != "heron restore" { return trimmed }
        }
        if let file = firstMatch(details, #"((?:/|~)[^\s`"]+\.db)"#) {
            return "heron restore \(quote(file))"
        }
        let fallback = folder.appendingPathComponent("heron-before-upgrade.db").path
        return details.lowercased().contains("heron restore") ? "heron restore" : "heron restore \(quote(fallback))"
    }

    private static func backupsPath(in details: String) -> URL? {
        if let path = firstMatch(details, #"((?:/|~)[^\s`"]+/backups)\b"#) {
            return URL(fileURLWithPath: (path as NSString).expandingTildeInPath, isDirectory: true)
        }
        if let file = firstMatch(details, #"((?:/|~)[^\s`"]+/backups/[^\s`"]+)"#) {
            return URL(fileURLWithPath: (file as NSString).expandingTildeInPath).deletingLastPathComponent()
        }
        return nil
    }

    private static func firstMatch(_ text: String, _ pattern: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(text.startIndex..., in: text)
        guard let match = regex.firstMatch(in: text, range: range), match.numberOfRanges > 1,
              let found = Range(match.range(at: 1), in: text) else { return nil }
        return String(text[found])
    }

    private static func quote(_ path: String) -> String {
        path.contains(where: \.isWhitespace) ? "\"\(path)\"" : path
    }
}
