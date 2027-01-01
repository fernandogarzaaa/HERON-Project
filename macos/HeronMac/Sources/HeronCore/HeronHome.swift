import Foundation

/// The folder this app's core keeps its data in: `HERON_HOME`, or `~/.heron` when that is unset.
///
/// A copy started with its own `HERON_HOME`, to try a build for example, must leave the usual Heron alone. So what the
/// app itself keeps outside that folder is kept apart too: the note of the core it launched, and its preferences.
public enum HeronHome {
    public static let variable = "HERON_HOME"

    /// The data folder this copy of Heron uses: `HERON_HOME`, or `~/.heron`.
    public static func folder(environment: [String: String] = ProcessInfo.processInfo.environment,
                              userHome: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        separate(environment: environment, userHome: userHome) ?? userHome.appendingPathComponent(".heron", isDirectory: true)
    }

    /// Where copies of the database are kept, beside the data folder.
    public static func backupsFolder(environment: [String: String] = ProcessInfo.processInfo.environment,
                                     userHome: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        folder(environment: environment, userHome: userHome).appendingPathComponent("backups", isDirectory: true)
    }

    /// `HERON_HOME`, when it names another folder than `~/.heron`. nil for the usual Heron.
    public static func separate(environment: [String: String] = ProcessInfo.processInfo.environment,
                                userHome: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL? {
        guard let path = environment[variable], !path.isEmpty else { return nil }
        let home = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
        let usual = userHome.appendingPathComponent(".heron", isDirectory: true).standardizedFileURL
        return home.resolvingSymlinksInPath().path == usual.resolvingSymlinksInPath().path ? nil : home
    }

    /// Where the app notes the core it launched, for the next launch to stop first. With one file for every data
    /// folder, opening a second copy would stop the core of the first.
    public static func corePidFile(separate home: URL? = separate()) -> URL {
        if let home { return home.appendingPathComponent("core.pid") }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Heron/core.pid")
    }

    /// The app's preferences: the usual ones, or a set of their own for each separate data folder.
    public static func defaults(separate home: URL? = separate()) -> UserDefaults {
        guard let home else { return .standard }
        return UserDefaults(suiteName: suiteName(for: home)) ?? .standard
    }

    static func suiteName(for home: URL) -> String {
        // FNV-1a, as the core names a folder's Keychain entries.
        let hash = home.path.utf8.reduce(UInt64(0xcbf29ce484222325)) { ($0 ^ UInt64($1)) &* 0x100000001b3 }
        return "app.heron.desktop.home-" + String(hash, radix: 16)
    }
}
