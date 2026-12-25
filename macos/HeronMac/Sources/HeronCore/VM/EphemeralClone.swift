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

    /// Puts what `make` builds in the place of `destination`, which stays as it is until the new one is whole.
    static func replacing(_ destination: URL, make: (URL) throws -> Void) throws {
        let files = FileManager.default
        let fresh = destination.appendingPathExtension("new"), old = destination.appendingPathExtension("old")
        // Left from a time this was cut off. The old one is only in the way when its successor is in place.
        if files.fileExists(atPath: old.path) {
            if files.fileExists(atPath: destination.path) { try files.removeItem(at: old) } else { try files.moveItem(at: old, to: destination) }
        }
        try? files.removeItem(at: fresh)
        do {
            try make(fresh)
            if files.fileExists(atPath: destination.path) { try files.moveItem(at: destination, to: old) }
            do { try files.moveItem(at: fresh, to: destination) } catch {
                try? files.moveItem(at: old, to: destination)
                throw error
            }
        } catch {
            try? files.removeItem(at: fresh)
            throw error
        }
        try? files.removeItem(at: old)
    }
}
