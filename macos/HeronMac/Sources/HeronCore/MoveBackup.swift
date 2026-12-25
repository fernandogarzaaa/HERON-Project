import Foundation

/// One encrypted file that carries Heron to another Mac: the routes under `/api/move-backup`. The password goes to
/// the core on this Mac and is kept nowhere.
public enum MoveBackupRequest: Sendable, Equatable {
    case status
    case make(path: String, password: String)
    /// What a file holds. Changes nothing.
    case look(path: String, password: String)
    /// Set a file ready. It takes the place of what is here when the core starts next.
    case restore(path: String, password: String)
    case cancelRestore
    case forgetReport

    var wire: (method: String, path: String, body: [String: Any]?) {
        switch self {
        case .status: return ("GET", "/move-backup", nil)
        case .make(let path, let password): return ("POST", "/move-backup", ["path": path, "password": password])
        case .look(let path, let password): return ("POST", "/move-backup/look", ["path": path, "password": password])
        case .restore(let path, let password): return ("POST", "/move-backup/restore", ["path": path, "password": password])
        case .cancelRestore: return ("DELETE", "/move-backup/restore", nil)
        case .forgetReport: return ("DELETE", "/move-backup/report", nil)
        }
    }
}

/// What a backup file holds.
public struct BackupContents: Sendable, Equatable, Decodable {
    public var heron: String
    public var createdAt: Int
    public var conversations: Int
    public var memories: Int
    public var agents: Int
    public var schedules: Int
    public var skills: Int

    enum CodingKeys: String, CodingKey {
        case heron, createdAt = "created_at", conversations, memories, agents, schedules, skills
    }
}

/// How the last restore went.
public struct RestoreReport: Sendable, Equatable, Decodable {
    public var ok: Bool
    public var notes: [String]
}

public struct MoveBackupStatus: Sendable, Equatable, Decodable {
    /// When the last file was made here.
    public var lastMade: Int?
    /// What a file does not hold, in full sentences.
    public var leftOut: [String]
    public var minPassword: Int
    /// Whether a restore waits for the next start.
    public var pending: Bool
    public var report: RestoreReport?

    enum CodingKeys: String, CodingKey {
        case lastMade = "last_made", leftOut = "left_out", minPassword = "min_password", pending, report
    }
}

private struct Held: Decodable { var manifest: BackupContents }

public extension CoreClientProtocol {
    func moveBackupStatus() async throws -> MoveBackupStatus {
        try CoreWire.decode(MoveBackupStatus.self, try await moveBackup(.status))
    }
    func makeMoveBackup(path: String, password: String) async throws -> BackupContents {
        try CoreWire.decode(Held.self, try await moveBackup(.make(path: path, password: password))).manifest
    }
    func lookAtMoveBackup(path: String, password: String) async throws -> BackupContents {
        try CoreWire.decode(Held.self, try await moveBackup(.look(path: path, password: password))).manifest
    }
    func restoreMoveBackup(path: String, password: String) async throws { _ = try await moveBackup(.restore(path: path, password: password)) }
    func cancelRestore() async throws { _ = try await moveBackup(.cancelRestore) }
    func forgetRestoreReport() async throws { _ = try await moveBackup(.forgetReport) }
}
