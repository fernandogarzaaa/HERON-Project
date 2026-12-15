import Darwin
import Foundation

/// The clean sandbox Mac (heron-copilot-display.md §5): an opt-in, clean macOS guest the owner
/// sets up, for risky or throwaway jobs. It is never a copy of the owner's Mac.
///
/// This file is the pure part: the spec and its closed defaults, where its files live, the
/// lifecycle, the two-VM licence limit, the shared-folder rules, and the APFS clone used for
/// "reset to clean". The Virtualization.framework code is in the app target.
public enum SandboxVM {
    public static let enabledKey = "heron.sandboxVM.enabled"
    /// Apple's macOS licence allows up to two additional copies of macOS in virtual machines
    /// on each Mac (§5.2).
    public static let maxMachines = 2
    /// The vsock port the guest helper connects on (§5.3).
    public static let guestHelperPort: UInt32 = 7843
    public static let intelMessage = "The sandbox Mac needs a Mac with Apple silicon."

    /// Off unless the owner turned it on.
    public static func enabled(_ defaults: UserDefaults) -> Bool { defaults.bool(forKey: enabledKey) }

    /// Heron's home: `$HERON_HOME`, else `~/.heron`, as the core's `default_home`.
    public static func heronHome(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        if let h = environment["HERON_HOME"], !h.isEmpty { return URL(fileURLWithPath: h, isDirectory: true) }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".heron", isDirectory: true)
    }
}

/// Whether this Mac can run a macOS guest.
public enum VMHost {
    /// True on Apple silicon, including an Intel build running under Rosetta.
    public static func isAppleSilicon() -> Bool {
        var value: Int32 = 0
        var size = MemoryLayout<Int32>.size
        if sysctlbyname("hw.optional.arm64", &value, &size, nil, 0) == 0 { return value == 1 }
        #if arch(arm64)
        return true
        #else
        return false
        #endif
    }

    /// Nil when a VM can run here, else the message to show.
    public static func refusal(appleSilicon: Bool = isAppleSilicon()) -> String? {
        appleSilicon ? nil : SandboxVM.intelMessage
    }

    /// CPUs and memory for a new VM: 4 CPUs (at most host − 2, at least 2), 8 GB (at most half the host).
    public static func defaults(hostCPUs: Int = ProcessInfo.processInfo.activeProcessorCount,
                                hostMemoryGB: Int = Int(ProcessInfo.processInfo.physicalMemory / 1_073_741_824)) -> (cpus: Int, memoryGB: Int) {
        (max(2, min(4, hostCPUs - 2)), max(4, min(8, hostMemoryGB / 2)))
    }
}

/// What a VM is. Everything that opens it to the owner's Mac starts closed.
public struct VMSpec: Codable, Sendable, Equatable {
    public var name: String
    public var cpus: Int
    public var memoryGB: Int
    public var diskGB: Int
    /// The one directory shared into the guest, if any.
    public var sharedFolder: String?
    public var sharedReadOnly: Bool
    public var clipboard: Bool
    public var network: Bool

    public init(name: String, cpus: Int = 4, memoryGB: Int = 8, diskGB: Int = 64, sharedFolder: String? = nil,
                sharedReadOnly: Bool = true, clipboard: Bool = false, network: Bool = false) {
        self.name = name
        self.cpus = cpus
        self.memoryGB = memoryGB
        self.diskGB = diskGB
        self.sharedFolder = sharedFolder
        self.sharedReadOnly = sharedReadOnly
        self.clipboard = clipboard
        self.network = network
    }
}

/// Where one VM's files are.
public struct VMPaths: Sendable, Equatable {
    public let folder: URL
    public var disk: URL { folder.appendingPathComponent("disk.img") }
    public var auxiliary: URL { folder.appendingPathComponent("aux.img") }
    public var hardwareModel: URL { folder.appendingPathComponent("hardware.bin") }
    public var machineIdentifier: URL { folder.appendingPathComponent("machine.bin") }
    public var spec: URL { folder.appendingPathComponent("spec.json") }
    public var clean: URL { folder.appendingPathComponent("clean", isDirectory: true) }
    public var cleanDisk: URL { clean.appendingPathComponent("disk.img") }
    public var cleanAuxiliary: URL { clean.appendingPathComponent("aux.img") }
}

public enum VMState: String, Sendable, Equatable, Codable {
    case notInstalled = "not_installed", installing, stopped, starting, running, stopping

    /// The lifecycle's allowed moves.
    public func canMove(to next: VMState) -> Bool {
        switch (self, next) {
        case (.notInstalled, .installing), (.installing, .stopped), (.installing, .notInstalled),
             (.stopped, .starting), (.starting, .running), (.starting, .stopped),
             (.running, .stopping), (.stopping, .stopped), (.running, .stopped):
            return true
        default:
            return false
        }
    }
}

public enum VMError: Error, Equatable, LocalizedError {
    case limitReached
    case badName
    case exists
    case notFound
    case running
    case noCleanState
    case cloneUnsupported
    case shareRefused(String)
    case intel

    public var errorDescription: String? {
        switch self {
        case .limitReached: return "Apple's licence allows two sandbox Macs on this Mac. Delete one first."
        case .badName: return "Use letters, numbers, spaces, dashes or underscores for the name."
        case .exists: return "A sandbox Mac with that name already exists."
        case .notFound: return "That sandbox Mac isn't there any more."
        case .running: return "Stop the sandbox Mac first."
        case .noCleanState: return "Save a clean state first."
        case .cloneUnsupported: return "This disk can't make instant copies."
        case .shareRefused(let why): return why
        case .intel: return SandboxVM.intelMessage
        }
    }
}

/// Which folder may be shared into the guest (§5.2): one directory, never the owner's home
/// itself, their Library, or anything holding Heron's own files.
public enum SharePolicy {
    public static func check(_ folder: URL, home: URL = FileManager.default.homeDirectoryForCurrentUser,
                             heronHome: URL = SandboxVM.heronHome()) -> VMError? {
        let path = folder.standardizedFileURL.resolvingSymlinksInPath().path
        let homePath = home.standardizedFileURL.resolvingSymlinksInPath().path
        let heronPath = heronHome.standardizedFileURL.resolvingSymlinksInPath().path
        func within(_ p: String, _ root: String) -> Bool { p == root || p.hasPrefix(root.hasSuffix("/") ? root : root + "/") }
        if path == "/" || path == homePath { return .shareRefused("Share one folder, not your whole home folder.") }
        if within(path, homePath + "/Library") { return .shareRefused("Your Library folder can't be shared.") }
        if within(path, heronPath) || within(heronPath, path) || path.split(separator: "/").contains(".heron") {
            return .shareRefused("A folder holding Heron's own files can't be shared.")
        }
        // A folder that contains the home folder would share all of it.
        if within(homePath, path) { return .shareRefused("Share one folder, not your whole home folder.") }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue else {
            return .shareRefused("Choose a folder that exists.")
        }
        return nil
    }
}

/// The VMs under `~/.heron/vm/`.
public final class VMLibrary: @unchecked Sendable {
    public let root: URL
    private let fm = FileManager.default

    public init(root: URL = SandboxVM.heronHome().appendingPathComponent("vm", isDirectory: true)) {
        self.root = root
    }

    public func paths(_ name: String) -> VMPaths { VMPaths(folder: root.appendingPathComponent(name, isDirectory: true)) }

    public static func validName(_ name: String) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, trimmed.count <= 40, trimmed == name, !name.hasPrefix(".") else { return false }
        return name.unicodeScalars.allSatisfy { CharacterSet.alphanumerics.contains($0) || " -_".unicodeScalars.contains($0) }
    }

    public func list() -> [VMSpec] {
        guard let names = try? fm.contentsOfDirectory(atPath: root.path) else { return [] }
        return names.sorted().compactMap { name in
            guard let data = try? Data(contentsOf: paths(name).spec) else { return nil }
            return try? JSONDecoder().decode(VMSpec.self, from: data)
        }
    }

    /// Makes the VM's folder, its spec and a sparse disk. Installing macOS is the app's part.
    @discardableResult
    public func create(_ spec: VMSpec, appleSilicon: Bool = VMHost.isAppleSilicon()) throws -> VMPaths {
        guard appleSilicon else { throw VMError.intel }
        guard Self.validName(spec.name) else { throw VMError.badName }
        guard list().count < SandboxVM.maxMachines else { throw VMError.limitReached }
        let p = paths(spec.name)
        guard !fm.fileExists(atPath: p.folder.path) else { throw VMError.exists }
        if let shared = spec.sharedFolder, let refusal = SharePolicy.check(URL(fileURLWithPath: shared)) { throw refusal }
        try fm.createDirectory(at: p.folder, withIntermediateDirectories: true)
        try save(spec)
        // Sparse: blocks are used only as the guest writes them.
        fm.createFile(atPath: p.disk.path, contents: nil)
        let handle = try FileHandle(forWritingTo: p.disk)
        try handle.truncate(atOffset: UInt64(spec.diskGB) * 1_073_741_824)
        try handle.close()
        return p
    }

    public func save(_ spec: VMSpec) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(spec).write(to: paths(spec.name).spec, options: .atomic)
    }

    /// Changes the closed-by-default switches. A share is checked again.
    public func update(_ spec: VMSpec, state: VMState) throws {
        guard state != .running, state != .starting else { throw VMError.running }
        guard fm.fileExists(atPath: paths(spec.name).spec.path) else { throw VMError.notFound }
        if let shared = spec.sharedFolder, let refusal = SharePolicy.check(URL(fileURLWithPath: shared)) { throw refusal }
        try save(spec)
    }

    public func delete(_ name: String, state: VMState) throws {
        guard state != .running, state != .starting, state != .stopping else { throw VMError.running }
        let p = paths(name)
        guard fm.fileExists(atPath: p.folder.path) else { throw VMError.notFound }
        try fm.removeItem(at: p.folder)
    }

    public func hasCleanState(_ name: String) -> Bool { fm.fileExists(atPath: paths(name).cleanDisk.path) }

    /// Save clean state: an APFS clone of the disk and auxiliary storage, instant and free until blocks change.
    public func saveClean(_ name: String, state: VMState) throws {
        guard state == .stopped else { throw VMError.running }
        let p = paths(name)
        if fm.fileExists(atPath: p.clean.path) { try fm.removeItem(at: p.clean) }
        try fm.createDirectory(at: p.clean, withIntermediateDirectories: true)
        try Self.clone(p.disk, to: p.cleanDisk)
        if fm.fileExists(atPath: p.auxiliary.path) { try Self.clone(p.auxiliary, to: p.cleanAuxiliary) }
    }

    /// Reset to clean: everything since the saved state is thrown away.
    public func resetToClean(_ name: String, state: VMState) throws {
        guard state == .stopped else { throw VMError.running }
        let p = paths(name)
        guard fm.fileExists(atPath: p.cleanDisk.path) else { throw VMError.noCleanState }
        try fm.removeItem(at: p.disk)
        try Self.clone(p.cleanDisk, to: p.disk)
        if fm.fileExists(atPath: p.cleanAuxiliary.path) {
            if fm.fileExists(atPath: p.auxiliary.path) { try fm.removeItem(at: p.auxiliary) }
            try Self.clone(p.cleanAuxiliary, to: p.auxiliary)
        }
    }

    /// `clonefile(2)`: copy-on-write on APFS. No fallback to a full copy: a 64 GB copy is not "instant".
    static func clone(_ src: URL, to dst: URL) throws {
        guard clonefile(src.path, dst.path, 0) == 0 else {
            if errno == ENOTSUP || errno == EXDEV { throw VMError.cloneUnsupported }
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
    }
}
