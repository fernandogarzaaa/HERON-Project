import Foundation
import HeronCore

/// A web address in something a bot made. It is opened only after the owner has seen where it goes.
struct ArtifactLink: Identifiable, Equatable {
    let url: URL
    /// The site alone, always in plain letters, so a look-alike name reads as `xn--…`.
    let host: String
    /// The whole address. Anything outside plain visible characters is written out as its code.
    let shown: String
    var id: String { shown }

    /// Nil for anything but a web address, and for one that carries a user name.
    init?(_ address: String) {
        guard let parts = URLComponents(string: address.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = parts.scheme?.lowercased(), scheme == "http" || scheme == "https",
              parts.user == nil, parts.password == nil,
              let host = parts.encodedHost, !host.isEmpty, host.allSatisfy(\.isASCII), !host.contains("%"),
              let url = parts.url else { return nil }
        self.url = url
        self.host = parts.port.map { "\(host):\($0)" } ?? host
        shown = Self.revealed(url.absoluteString)
    }

    static func revealed(_ text: String) -> String {
        text.unicodeScalars.map { (0x21...0x7E).contains($0.value) ? String($0) : "\\u{\(String($0.value, radix: 16))}" }.joined()
    }

    // MARK: Inside text

    /// A link in a document carries its address under Heron's own scheme, which nothing on the Mac opens.
    private static let scheme = "heron-artifact-link"

    static func held(_ address: String) -> URL? {
        address.addingPercentEncoding(withAllowedCharacters: .alphanumerics).flatMap { URL(string: "\(scheme):\($0)") }
    }

    static func from(held url: URL) -> ArtifactLink? {
        let prefix = scheme + ":"
        guard url.absoluteString.hasPrefix(prefix) else { return nil }
        return url.absoluteString.dropFirst(prefix.count).removingPercentEncoding.flatMap(ArtifactLink.init)
    }
}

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
    static func write(_ data: Data, to url: URL, marked: Bool) throws {
        try data.write(to: url, options: .atomic)
        guard marked else { return }
        var values = URLResourceValues()
        values.quarantineProperties = ["LSQuarantineType": "LSQuarantineTypeOtherDownload", "LSQuarantineAgentName": "Heron"]
        var file = url
        do { try file.setResourceValues(values) } catch {
            // An unmarked file would look like any other of the owner's.
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }
}
