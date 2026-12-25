import Foundation

/// How a computer notifies this phone: the phone's address at the relay, and the key to seal with.
public struct PushAddress: Codable, Equatable, Sendable {
    public var address: String
    public var key: Data
}

/// The relay that hands sealed notifications to Apple. The computer says which one it uses.
public enum PushRelay {
    private struct Answer: Decodable { var address: String }
    private struct Ask: Encodable { var token: String; var sandbox: Bool; var kind = "alert" }

    /// Trade this phone's push token for an address that only the relay can read.
    @Sendable public static func register(_ relay: URL, token: String) async throws -> String {
        var request = URLRequest(url: relay.appending(path: "v1/register"), timeoutInterval: 20)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        #if DEBUG
        let sandbox = true
        #else
        let sandbox = false
        #endif
        request.httpBody = try JSONEncoder().encode(Ask(token: token, sandbox: sandbox))
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw LinkError.refused("Notifications could not be turned on. Heron will try again later.") }
        return try JSONDecoder().decode(Answer.self, from: data).address
    }
}
