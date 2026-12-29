import Foundation
import HeronCore

/// What the "core stopped" card offers when the details are a schema downgrade or a missing snapshot.
public struct CoreStoppedRecovery: Equatable, Sendable {
    /// A concrete `heron restore '/path/….db'` command, or nil when no real snapshot is known.
    public var restoreCommand: String?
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
            || lower.contains("before-upgrade") || lower.contains("pre-upgrade")
            || (lower.contains("snapshot") && (lower.contains("missing") || lower.contains("backup") || lower.contains("pre-upgrade")))
            || (lower.contains("missing") && lower.contains("backup"))
        guard hit else { return nil }
        let folder = backupsPath(in: details) ?? defaultBackups
        return CoreStoppedRecovery(restoreCommand: command(in: details, folder: folder), backupsFolder: folder)
    }

    /// Newest `heron-before-upgrade-*.db` in `folder`, if the folder is there and holds one.
    public static func newestSnapshot(in folder: URL) -> URL? {
        newestSnapshot(in: folder, matching: nil)
    }

    private static func sourceFormat(_ filename: String) -> Int? {
        firstMatch(filename, #"^heron-(?:before-upgrade-from|pre-upgrade)-v([0-9]+)-"#).flatMap { Int($0) }
    }

    private static func newestSnapshot(in folder: URL, matching format: Int?) -> URL? {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey], options: [.skipsHiddenFiles])) ?? []
        return files
            .filter { file in
                guard file.pathExtension == "db" else { return false }
                let name = file.lastPathComponent
                if let format { return sourceFormat(name) == format }
                return name.hasPrefix("heron-before-upgrade-") || sourceFormat(name) != nil
            }
            .max { left, right in
                let a = (try? left.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                let b = (try? right.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                if a != b { return a < b }
                return left.lastPathComponent < right.lastPathComponent
            }
    }

    private static func command(in details: String, folder: URL) -> String? {
        let limit = firstMatch(details, #"(?i)this version understands up to\s+([0-9]+)\b"#).flatMap { Int($0) }
        if let path = concretePath(in: details) {
            if let limit, let version = sourceFormat((path as NSString).lastPathComponent), version > limit { return nil }
            return restore(path)
        }
        if let snapshot = newestSnapshot(in: folder, matching: limit) {
            return restore(snapshot.standardizedFileURL.resolvingSymlinksInPath().path)
        }
        return nil
    }

    /// A snapshot path named right after `heron restore`. The live `heron.db` and `<...>` placeholders are not accepted.
    private static func concretePath(in details: String) -> String? {
        if let named = firstMatch(details, #"`heron restore\s+([^`]+)`"#), let path = concrete(named) { return path }
        if let named = firstMatch(details, #"heron restore\s+("[^"]+"|'[^']+'|\S+)"#), let path = concrete(named) { return path }
        return nil
    }

    private static func concrete(_ raw: String) -> String? {
        var path = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if (path.hasPrefix("\"") && path.hasSuffix("\"")) || (path.hasPrefix("'") && path.hasSuffix("'")) {
            path = String(path.dropFirst().dropLast())
        }
        guard !path.isEmpty, !path.contains("<"), !path.contains(">") else { return nil }
        let expanded = (path as NSString).expandingTildeInPath
        let name = (expanded as NSString).lastPathComponent
        let inBackups = expanded.contains("/backups/")
        let snapshot = (name.hasPrefix("heron-before-upgrade-") || sourceFormat(name) != nil) && name.hasSuffix(".db")
        guard snapshot || (inBackups && name.hasSuffix(".db") && name != "heron.db") else { return nil }
        return expanded
    }

    private static func restore(_ path: String) -> String {
        "heron restore \(shellQuote(path))"
    }

    /// Single quotes, so a pasted command cannot redirect or split on spaces.
    static func shellQuote(_ path: String) -> String {
        "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private static func backupsPath(in details: String) -> URL? {
        let pattern = #"(?:^|[\s`"'(=:])((?:/|~)(?:(?![ \t][/~])[^\r\n`"<>])+?/backups)(?=$|[/\s`"'<>.,;:)])"#
        guard let path = firstMatch(details, pattern) else { return nil }
        return URL(fileURLWithPath: (path as NSString).expandingTildeInPath, isDirectory: true)
    }

    private static func firstMatch(_ text: String, _ pattern: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(text.startIndex..., in: text)
        guard let match = regex.firstMatch(in: text, range: range), match.numberOfRanges > 1,
              let found = Range(match.range(at: 1), in: text) else { return nil }
        return String(text[found])
    }
}
