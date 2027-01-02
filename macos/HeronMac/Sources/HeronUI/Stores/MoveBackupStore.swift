import Foundation
import Observation
import HeronCore

/// Settings › General › Move to another Mac: make one encrypted file, and restore from one.
@MainActor
@Observable
public final class MoveBackupStore {
    public let client: any CoreClientProtocol
    /// Nil until the core has answered.
    public private(set) var status: MoveBackupStatus?
    public private(set) var error: String?
    /// While a file is made, read or restored.
    public private(set) var isWorking = false
    /// The file just saved, and what it holds.
    public private(set) var saved: (file: URL, contents: BackupContents)?

    public init(client: any CoreClientProtocol) { self.client = client }

    public static let about = "Save your conversations, memory, agents, tasks, skills, plugins and settings in one file, and restore it in Heron on another Mac. The file is encrypted with a password you choose."
    public static let keepThePassword = "Keep the password. Without it nobody can open the file, not even Heron."
    public static let replaces = "This replaces what Heron keeps on this Mac. A copy of what is here now stays in Heron's backups folder."

    public var leftOut: [String] { status?.leftOut ?? [] }
    public var minPassword: Int { status?.minPassword ?? 10 }

    /// Why a file can't be made with these two passwords yet. Empty while nothing was typed.
    public func problem(password: String, again: String) -> String? {
        if password.count < minPassword { return "Use at least \(minPassword) characters." }
        return password == again ? nil : "The two passwords are not the same."
    }

    /// "12 conversations, 40 memories, 3 agents, 2 schedules and 5 skills"
    public static func words(_ c: BackupContents) -> String {
        func count(_ n: Int, _ one: String, _ many: String) -> String { "\(n) \(n == 1 ? one : many)" }
        return [count(c.conversations, "conversation", "conversations"), count(c.memories, "memory", "memories"), count(c.agents, "agent", "agents"),
                count(c.schedules, "schedule", "schedules")].joined(separator: ", ") + " and " + count(c.skills, "skill", "skills")
    }

    public func load() async {
        do { status = try await client.moveBackupStatus() } catch { if !calledOff(error) { self.error = describe(error) } }
    }

    public func clearError() { error = nil }

    /// True when the file was saved.
    public func make(to file: URL, password: String) async -> Bool {
        saved = nil
        guard let contents = await working({ try await self.client.makeMoveBackup(path: file.path, password: password) }) else { return false }
        saved = (file, contents)
        await load()
        return true
    }

    /// What `file` holds, or nil with `error` set.
    public func look(at file: URL, password: String) async -> BackupContents? {
        await working { try await self.client.lookAtMoveBackup(path: file.path, password: password) }
    }

    /// Set `file` ready. True when the core has to restart for it.
    public func restore(_ file: URL, password: String) async -> Bool {
        await working { try await self.client.restoreMoveBackup(path: file.path, password: password) } != nil
    }

    public func cancelRestore() async {
        _ = await working { try await self.client.cancelRestore() }
        await load()
    }

    public func forgetReport() async {
        _ = await working { try await self.client.forgetRestoreReport() }
        await load()
    }

    private func working<T>(_ work: () async throws -> T) async -> T? {
        guard !isWorking else { return nil }
        isWorking = true
        error = nil
        defer { isWorking = false }
        do { return try await work() } catch { self.error = describe(error); return nil }
    }
}
