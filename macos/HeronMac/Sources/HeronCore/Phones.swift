import Foundation

/// The phones paired with this Heron: the routes under `/api/phones`, and Telegram's under `/api/telegram`. A phone comes in by a door of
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
    case telegram
    /// The bot's token, from Telegram's BotFather. It goes to the Keychain and never comes back out.
    case connectTelegram(token: String)
    /// The phone that sent the code is the owner's. Asked only when another one was paired before.
    case confirmTelegram
    case disconnectTelegram

    var wire: (method: String, path: String, body: [String: PhoneAnswer]?) {
        switch self {
        case .list: ("GET", "/phones", nil)
        case .startPairing: ("POST", "/phones/pair", nil)
        case .stopPairing: ("DELETE", "/phones/pair", nil)
        case .remove(let id): ("DELETE", Self.path(id), nil)
        case .confirm(let id, let digits): ("POST", Self.path(id) + "/approving", ["digits": .text(digits)])
        case .stopApproving(let id): ("POST", Self.path(id) + "/approving", ["on": .flag(false)])
        case .telegram: ("GET", "/telegram", nil)
        case .connectTelegram(let token): ("POST", "/telegram", ["token": .text(token)])
        case .confirmTelegram: ("POST", "/telegram", ["confirm": .flag(true)])
        case .disconnectTelegram: ("DELETE", "/telegram", nil)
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
    /// Whether the phone told this Mac where to send notifications. Nil from an older core.
    public var notified: Bool?
}

public struct PhoneListing: Decodable, Equatable, Sendable {
    /// The relay phones come in through when they are away from home.
    public struct Relay: Decodable, Equatable, Sendable {
        /// Nil when none is used.
        public var host: String?
        public var on: Bool
        /// Why it is not connected, in the core's words. It tries again by itself.
        public var problem: String?
        /// Nothing more is carried before this moment, in seconds since 1970.
        public var fullUntil: Double?
    }

    public var phones: [PairedPhone]
    /// Why phones can't reach Heron, in the core's words.
    public var problem: String?
    public var hosts: [String]
    /// Nil from a core that knows no relay.
    public var relay: Relay?

    /// What the owner should know about reaching this Mac from away, if anything.
    public var awayNote: String? {
        if let until = relay?.fullUntil {
            let time = Date(timeIntervalSince1970: until).formatted(date: .omitted, time: .shortened)
            return "Heron's free connection for phones away from home is full for today. It works again at \(time). On this Mac's own network your phone still reaches it."
        }
        if relay?.problem != nil { return "Heron can't reach its connection for phones away from home right now. It keeps trying. On this Mac's own network your phone still reaches it." }
        guard relay?.host == nil, !reachableFromAway else { return nil }
        return "Your phone can reach this Mac on your own network now. To reach it from anywhere, install Tailscale on both and sign in with the same account. Then open Heron on the phone once at home, so it learns the new address."
    }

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

/// Heron's bot in Telegram.
public struct TelegramLink: Decodable, Equatable, Sendable {
    /// A bot's token is saved.
    public var configured: Bool
    public var paired: Bool
    /// A phone sent the code, and the owner has to say here that it is theirs.
    public var rebindPending: Bool
    /// What the phone sends to the bot. Nil once it is paired.
    public var code: String?
    /// Opens the bot in Telegram, where pressing Start sends the code. Nil when the bot's name isn't known.
    public var link: String?

    public init(configured: Bool = false, paired: Bool = false, rebindPending: Bool = false, code: String? = nil, link: String? = nil) {
        (self.configured, self.paired, self.rebindPending, self.code, self.link) = (configured, paired, rebindPending, code, link)
    }
}

public extension CoreClientProtocol {
    func telegram(_ request: PhoneRequest = .telegram) async throws -> TelegramLink { try CoreWire.decode(TelegramLink.self, try await phones(request)) }
    func pairedPhones() async throws -> PhoneListing { try CoreWire.decode(PhoneListing.self, try await phones(.list)) }
    func pairingCode() async throws -> PairingCode { try CoreWire.decode(PairingCode.self, try await phones(.startPairing)) }
    func stopPairing() async throws { _ = try await phones(.stopPairing) }
    func confirmPhone(id: String, digits: String) async throws { _ = try await phones(.confirm(id: id, digits: digits)) }
    func stopPhoneApproving(id: String) async throws { _ = try await phones(.stopApproving(id: id)) }
    func removePhone(id: String) async throws { _ = try await phones(.remove(id: id)) }
}
