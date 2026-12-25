import Foundation

/// How a computer notifies this phone: the phone's address at the relay, and the key to seal with.
public struct PushAddress: Codable, Equatable, Sendable {
    public var address: String
    public var key: Data
}

/// How a computer keeps a card on this phone's Lock Screen up to date.
public struct CardAddress: Codable, Equatable, Sendable {
    public var address: String
    /// Made for this one card.
    public var key: Data
    /// Whether it may name agents and conversations.
    public var names: Bool
}

/// The relay that hands sealed notifications to Apple. The computer says which one it uses.
public enum PushRelay {
    private struct Answer: Decodable { var address: String }
    private struct Ask: Encodable { var token: String; var sandbox: Bool; var kind = "alert"; var phone: String? }

    /// Trade this phone's push token for an address that only the relay can read.
    @Sendable public static func register(_ relay: URL, token: String) async throws -> String { try await ask(relay) { Ask(token: token, sandbox: $0) } }

    /// The same for a card. `phone` is this phone's address for notifications.
    @Sendable public static func registerCard(_ relay: URL, token: String, phone: String) async throws -> String {
        try await ask(relay) { Ask(token: token, sandbox: $0, kind: "activity", phone: phone) }
    }

    private static func ask(_ relay: URL, _ what: (Bool) -> Ask) async throws -> String {
        var request = URLRequest(url: relay.appending(path: "v1/register"), timeoutInterval: 20)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        #if DEBUG
        let sandbox = true
        #else
        let sandbox = false
        #endif
        request.httpBody = try JSONEncoder().encode(what(sandbox))
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw LinkError.refused("Notifications could not be turned on. Heron will try again later.") }
        return try JSONDecoder().decode(Answer.self, from: data).address
    }
}
