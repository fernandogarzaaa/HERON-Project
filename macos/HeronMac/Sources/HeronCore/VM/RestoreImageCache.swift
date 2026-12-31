import Foundation

/// The macOS restore image Heron keeps in its own folder. A download takes its place only after it was read as one, so a bad
/// answer is never what the next try finds.
enum RestoreImageCache {
    /// Reads the image at `saved`. Without one that can be read, downloads it, once. The old file stays until then.
    static func image<Image>(saved: URL, load: (URL) async throws -> Image, download: (URL) async throws -> Void) async throws -> Image {
        let files = FileManager.default
        if files.fileExists(atPath: saved.path), let image = try? await load(saved) { return image }
        let fresh = saved.deletingLastPathComponent().appendingPathComponent("new-" + saved.lastPathComponent)
        try? files.removeItem(at: fresh)
        defer { try? files.removeItem(at: fresh) }
        try await download(fresh)
        _ = try await load(fresh)
        if files.fileExists(atPath: saved.path) { try files.removeItem(at: saved) }
        try files.moveItem(at: fresh, to: saved)
        return try await load(saved)
    }

    /// Why an answer to a download is not the file.
    static func refusal(_ response: URLResponse?) -> VMError? {
        guard let status = (response as? HTTPURLResponse)?.statusCode, !(200..<300).contains(status) else { return nil }
        return .unavailable("the macOS download failed (HTTP \(status))")
    }
}
