import Foundation

/// What the code on the Mac says: where to find Heron, the one certificate to accept, and a code that
/// works once. `heron://pair?v=1&h=<address>&h=<address>&p=<port>&f=<sha256>&c=<code>`
public struct PairLink: Equatable, Sendable {
    public var hosts: [String]
    public var port: Int
    /// The certificate's SHA-256, as 64 uppercase hex digits.
    public var fingerprint: String
    public var code: String
    /// Where to go when no address answers: `&r=<host>&m=<room>&j=<key>`. Older codes have none.
    public var relay: Relay?

    /// Nil for anything that isn't a complete pairing link of a version this app knows.
    public init?(_ text: String) {
        guard let parts = URLComponents(string: text.trimmingCharacters(in: .whitespacesAndNewlines)),
              parts.scheme?.lowercased() == "heron", parts.host?.lowercased() == "pair" else { return nil }
        let items = parts.queryItems ?? []
        func one(_ name: String) -> String { items.first { $0.name == name }?.value ?? "" }
        let hosts = items.filter { $0.name == "h" }.compactMap(\.value).filter(Self.isHost)
        let fingerprint = one("f").uppercased()
        guard one("v") == "1", !hosts.isEmpty, let port = Int(one("p")), (1...65535).contains(port),
              fingerprint.count == 64, fingerprint.allSatisfy(\.isHexDigit), !one("c").isEmpty else { return nil }
        (self.hosts, self.port, self.fingerprint, code) = (hosts, port, fingerprint, one("c"))
        let way = Relay(url: one("r"), room: one("m"), key: one("j"))
        relay = way.isUsable ? way : nil
    }

    /// The relay that Heron's makers run. It carries the connection and can't read it.
    static let ownRelay = "heron-relay.heronpro.workers.dev"

    /// Every place in this code that is not on the owner's own network. The owner sees them all before pairing.
    var farHosts: [String] {
        hosts.filter { !Self.isNear($0) } + [relay?.host].compactMap { $0 }.filter { $0.lowercased() != Self.ownRelay }
    }

    /// On this network, or in the owner's own Tailscale network.
    static func isNear(_ host: String) -> Bool {
        let name = host.lowercased()
        let parts = name.split(separator: ".", omittingEmptySubsequences: false).map { UInt8($0) }
        if parts.count == 4, let a = parts[0], let b = parts[1], parts[2] != nil, parts[3] != nil {
            return a == 10 || a == 127 || (a == 172 && (16...31).contains(b)) || (a == 192 && b == 168) || (a == 169 && b == 254) || (a == 100 && (64...127).contains(b))
        }
        // A name without a dot is a computer on this network. A number without one is an address in disguise.
        return name.hasSuffix(".local") || name.hasSuffix(".ts.net") || (!name.contains(".") && name.contains { $0.isLetter } && !name.hasPrefix("0x"))
    }

    /// A name or an address and nothing more, so a link can't slip in a path, a user or another port.
    static func isHost(_ text: String) -> Bool {
        !text.isEmpty && text.count <= 253 && text.unicodeScalars.allSatisfy { $0.isASCII && ($0.properties.isAlphabetic || ("0"..."9").contains($0) || $0 == "." || $0 == "-") }
    }
}
