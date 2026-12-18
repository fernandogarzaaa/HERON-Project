import Darwin
import Foundation

public struct CloneOutcome: Equatable, Sendable {
    public var usedClonefile: Bool
}

/// APFS copy-on-write clone of a golden disk. Falls back to a full copy when
/// `clonefile` cannot (another volume, or a filesystem that is not APFS).
public enum EphemeralClone {
    public static func copyOnWrite(from source: URL, to destination: URL) throws -> CloneOutcome {
        if FileManager.default.fileExists(atPath: destination.path) {
            throw VMError.rejected("refusing to replace an existing ephemeral disk")
        }
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        let cloned = source.path.withCString { src in
            destination.path.withCString { dst in
                clonefile(src, dst, 0) == 0
            }
        }
        if cloned {
            return CloneOutcome(usedClonefile: true)
        }
        try FileManager.default.copyItem(at: source, to: destination)
        return CloneOutcome(usedClonefile: false)
    }
}
