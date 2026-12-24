import Foundation

/// The phones paired with this Heron: the routes under `/api/phones`. A phone comes in by a door of
/// its own (`src/server/phones.rs`); these are the Mac's side of it.
public enum PhoneRequest: Sendable, Equatable {
    case list
    /// A new code to scan. It replaces one still waiting.
    case startPairing
    case stopPairing
    case remove(id: String)
    /// The six numbers the phone shows for its new key. With them the phone may allow with a signature.
    case confirm(id: String, digits: String)
    case stopApproving(id: String)

    var wire: (method: String, path: String, body: [String: PhoneAnswer]?) {
        switch self {
        case .list: ("GET", "/phones", nil)
        case .startPairing: ("POST", "/phones/pair", nil)
        case .stopPairing: ("DELETE", "/phones/pair", nil)
        case .remove(let id): ("DELETE", Self.path(id), nil)
        case .confirm(let id, let digits): ("POST", Self.path(id) + "/approving", ["digits": .text(digits)])
        case .stopApproving(let id): ("POST", Self.path(id) + "/approving", ["on": .flag(false)])
        }
    }

    private static func path(_ id: String) -> String { "/phones/" + (id.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "") }
}

enum PhoneAnswer: Equatable, Sendable {
    case text(String), flag(Bool)
    var json: Any {
        switch self {
        case .text(let text): text
        case .flag(let on): on
        }
    }
}

public struct PairedPhone: Decodable, Equatable, Identifiable, Sendable {
    /// Whether the phone may allow with a signature. While it waits, its six numbers are to be typed here.
    public enum Approving: String, Decodable, Sendable { case off, waiting, on }

    public var id: String
    public var name: String
    public var added: Double
    public var lastSeen: Double
    public var approving: Approving?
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
    func confirmPhone(id: String, digits: String) async throws { _ = try await phones(.confirm(id: id, digits: digits)) }
    func stopPhoneApproving(id: String) async throws { _ = try await phones(.stopApproving(id: id)) }
    func removePhone(id: String) async throws { _ = try await phones(.remove(id: id)) }
}
