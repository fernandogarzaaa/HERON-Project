import Foundation
import HeronCore

/// Saving an artifact as a file the owner chose a place for.
enum ArtifactFile {
    static func name(for title: String, format: String) -> String {
        let bad = CharacterSet(charactersIn: "/:\\").union(.controlCharacters).union(.newlines)
        let clean = title.unicodeScalars.map { bad.contains($0) ? " " : String($0) }.joined()
            .split(separator: " ").joined(separator: " ")
        let base = String(String(clean.drop(while: { $0 == "." })).prefix(80)).trimmingCharacters(in: .whitespaces)
        return (base.isEmpty ? "Artifact" : base) + "." + format
    }

    /// A page can be opened by a browser, and what came from outside stays marked as coming from outside.
    static func needsMark(_ artifact: Artifact, format: String) -> Bool { artifact.outside || format == "html" }

    /// With the mark, macOS treats the file like a download.
    static func write(_ data: Data, to url: URL, marked: Bool, mark: (URL) throws -> Void = mark) throws {
        guard marked else { return try data.write(to: url, options: .atomic) }
        // Marked before it takes its place: an unmarked file would look like any other of the owner's, and a failure leaves
        // the file that was there.
        let files = FileManager.default
        let staging = try files.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: url, create: true)
        defer { try? files.removeItem(at: staging) }
        let staged = staging.appendingPathComponent(url.lastPathComponent)
        try data.write(to: staged)
        try mark(staged)
        guard rename(staged.path, url.path) == 0 else { throw CocoaError(.fileWriteUnknown, userInfo: [NSURLErrorKey: url]) }
    }

    private static func mark(_ url: URL) throws {
        var values = URLResourceValues()
        values.quarantineProperties = ["LSQuarantineType": "LSQuarantineTypeOtherDownload", "LSQuarantineAgentName": "Heron"]
        var file = url
        try file.setResourceValues(values)
    }
}
