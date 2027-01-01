import Foundation

public enum VMPathPolicy {
    public static func requireIdentifier(_ value: String, label: String) throws {
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_-")
        guard (1...64).contains(value.count), value.unicodeScalars.allSatisfy({ allowed.contains($0) }) else {
            throw VMError.rejected("\(label) must be 1 to 64 letters, digits, dashes or underscores")
        }
    }

    public static func requireVMIdentifier(_ value: String) throws {
        try requireIdentifier(value, label: "vm id")
        if ["golden", "images", "ephemeral"].contains(value) {
            throw VMError.rejected("vm id '\(value)' is reserved")
        }
    }

    public static func ephemeralDirectory(home: URL, taskId: String) throws -> URL {
        try requireIdentifier(taskId, label: "task id")
        let root = home.appendingPathComponent("vms/ephemeral", isDirectory: true)
        let dir = root.appendingPathComponent(taskId, isDirectory: true)
        let rootPath = root.standardizedFileURL.path
        let dirPath = dir.standardizedFileURL.path
        guard dirPath.hasPrefix(rootPath + "/"), !dirPath.contains("..") else {
            throw VMError.rejected("refusing to use an ephemeral path outside \(rootPath)")
        }
        return dir
    }

    /// Both platforms keep their one-task clones in the same place, so one is removed only by the platform that made it.
    /// A folder without a config is left from a clone that was never finished, and belongs to neither.
    static func requireOwnClone(_ directory: URL, kind: VMBackendKind, taskId: String) throws {
        guard let data = try? Data(contentsOf: directory.appendingPathComponent("config.json")) else { return }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard let instance = try? decoder.decode(VMInstance.self, from: data), instance.kind == kind, instance.ephemeral, instance.taskId == taskId else {
            throw VMError.rejected("that task belongs to another kind of VM")
        }
    }

    public static func machineDirectory(home: URL, id: String) throws -> URL {
        try requireVMIdentifier(id)
        return home.appendingPathComponent("vms/linux/\(id)", isDirectory: true)
    }

    public static func goldenDisk(home: URL) -> URL {
        home.appendingPathComponent("vms/linux/golden/disk.img")
    }

    public static func defaultImage(home: URL) -> URL {
        home.appendingPathComponent("vms/linux/images/ubuntu-24.04-server-cloudimg-arm64.img")
    }

    public static func macosMachineDirectory(home: URL, id: String) throws -> URL {
        try requireVMIdentifier(id)
        return home.appendingPathComponent("vms/macos/\(id)", isDirectory: true)
    }

    public static func macosGoldenDirectory(home: URL) -> URL {
        home.appendingPathComponent("vms/macos/golden", isDirectory: true)
    }

    public static func macosImageDirectory(home: URL) -> URL {
        home.appendingPathComponent("vms/macos/images", isDirectory: true)
    }

    /// A shared folder must already exist inside the working folder, and must not be or cover
    /// Heron's home, a personal store, or a secret-named path.
    public static func checkShare(path: URL, workspace: URL, heronHome: URL, userHome: URL?) throws {
        let raw = path.path
        guard path.isFileURL, raw.hasPrefix("/") else {
            throw VMError.rejected("a shared folder must be an absolute path inside the working folder")
        }
        if raw.split(separator: "/").contains("..") {
            throw VMError.rejected("a shared folder must be an absolute path inside the working folder")
        }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path.path, isDirectory: &isDir), isDir.boolValue else {
            throw VMError.rejected("a shared folder must be an existing directory")
        }
        let share = path.resolvingSymlinksInPath().standardizedFileURL
        let root = workspace.resolvingSymlinksInPath().standardizedFileURL
        guard share.path == root.path || share.path.hasPrefix(root.path + "/") else {
            throw VMError.rejected("only a directory inside the working folder can be shared")
        }
        for part in share.pathComponents {
            if secretComponent(part) {
                throw VMError.rejected("that path is named like a secret, so it cannot be shared")
            }
        }
        for secret in secretRoots(heronHome: heronHome, userHome: userHome) {
            if overlaps(share, secret) {
                throw VMError.rejected("that folder would expose \(secret.path) and cannot be shared")
            }
        }
    }

    public static func requirePoint(_ x: Int, _ y: Int) throws {
        guard (0...10_000).contains(x), (0...10_000).contains(y) else {
            throw VMError.rejected("that point is outside the guest display")
        }
    }

    public static func requireURL(_ url: String) throws {
        guard url.count <= 2000, !url.contains("\n"), !url.contains("\r"), !url.contains(" ") else {
            throw VMError.rejected("that url is not allowed")
        }
        guard url.hasPrefix("https://") || url.hasPrefix("http://") else {
            throw VMError.rejected("only http and https urls can be opened in the guest")
        }
        let rest = url.hasPrefix("https://") ? String(url.dropFirst("https://".count)) : String(url.dropFirst("http://".count))
        guard !rest.isEmpty, !rest.contains("@") else { throw VMError.rejected("that url is not allowed") }
    }

    public static func secretComponent(_ name: String) -> Bool {
        let n = name.lowercased()
        let exact: Set<String> = [
            ".ssh", ".aws", ".gnupg", ".kube", ".docker", ".env", ".netrc", ".npmrc", ".pypirc", ".git-credentials",
            "credentials", "credentials.json", "credentials.toml", "secrets.json", "heron.db", "heron.db-wal", "heron.db-shm",
            "keychains", "id_rsa", "id_ed25519", "id_ecdsa", "id_rsa.pub", "id_ed25519.pub", "id_ecdsa.pub",
        ]
        return exact.contains(n) || n.hasPrefix(".env.") || n.hasSuffix(".pem") || n.hasSuffix(".key")
    }

    private static func secretRoots(heronHome: URL, userHome: URL?) -> [URL] {
        var roots = [heronHome]
        guard let userHome else { return roots }
        for name in [".ssh", ".aws", ".gnupg", ".kube", ".docker"] {
            roots.append(userHome.appendingPathComponent(name))
        }
        for rel in ["Library/Keychains", "Library/Cookies", "Library/Safari", "Library/Messages", "Library/Mail"] {
            roots.append(userHome.appendingPathComponent(rel))
        }
        return roots
    }

    private static func overlaps(_ share: URL, _ secret: URL) -> Bool {
        let a = share.standardizedFileURL.path
        let b = secret.standardizedFileURL.path
        return a == b || b.hasPrefix(a + "/") || a.hasPrefix(b + "/")
    }
}
