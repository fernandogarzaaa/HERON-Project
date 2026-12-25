import Foundation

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

    /// Bold, italics, code and links. A link holds its address under Heron's own scheme; anything but a web address is only text.
    static func words(_ text: String) -> AttributedString {
        guard var out = try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)) else { return AttributedString(text) }
        for run in out.runs where run.link != nil || run.imageURL != nil {
            out[run.range].imageURL = nil
            out[run.range].link = run.link.flatMap { ArtifactLink($0.absoluteString) }.flatMap { ArtifactLink.held($0.url.absoluteString) }
        }
        return out
    }
}
