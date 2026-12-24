import Foundation

/// The phones paired with this Heron: the routes under `/api/phones`. A phone comes in by a door of
/// its own (`src/server/phones.rs`); these are the Mac's side of it.
public enum PhoneRequest: Sendable, Equatable {
    case list
    /// A new code to scan. It replaces one still waiting.
    case startPairing
    case stopPairing
    case remove(id: String)

    var wire: (method: String, path: String) {
        switch self {
        case .list: ("GET", "/phones")
        case .startPairing: ("POST", "/phones/pair")
        case .stopPairing: ("DELETE", "/phones/pair")
        case .remove(let id): ("DELETE", "/phones/" + (id.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""))
        }
    }
}

public struct PairedPhone: Decodable, Equatable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var added: Double
    public var lastSeen: Double
}

public struct PhoneListing: Decodable, Equatable, Sendable {
    public var phones: [PairedPhone]
    /// Why phones can't reach Heron, in the core's words.
    public var problem: String?
    public var hosts: [String]

    /// Whether one of this Mac's addresses is Tailscale's (100.64.0.0/10), which reaches it from anywhere.
    public var reachableFromAway: Bool {
        hosts.contains { host in
            let parts = host.split(separator: ".").compactMap { Int($0) }
            return parts.count == 4 && parts[0] == 100 && (64...127).contains(parts[1])
        }
    }
}

/// What the phone scans, and when it stops working.
public struct PairingCode: Decodable, Equatable, Sendable {
    public var link: String
    public var until: Double
    public init(link: String, until: Double) { (self.link, self.until) = (link, until) }
}

public extension CoreClientProtocol {
    func pairedPhones() async throws -> PhoneListing { try CoreWire.decode(PhoneListing.self, try await phones(.list)) }
    func pairingCode() async throws -> PairingCode { try CoreWire.decode(PairingCode.self, try await phones(.startPairing)) }
    func stopPairing() async throws { _ = try await phones(.stopPairing) }
    func removePhone(id: String) async throws { _ = try await phones(.remove(id: id)) }
}
