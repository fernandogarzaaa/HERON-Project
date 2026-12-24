import Foundation

/// Whether Heron is bought: the routes under `/api/license`.
public enum LicenseRequest: Sendable, Equatable {
    case show
    case activate(key: String)
    case remove

    var wire: (method: String, path: String, body: [String: Any]?) {
        switch self {
        case .show: ("GET", "/license", nil)
        case .activate(let key): ("POST", "/license/activate", ["key": key])
        case .remove: ("POST", "/license/remove", nil)
        }
    }
}

/// What the core says about the purchase. `name`, `price` and `message` are its words, shown as they are.
public struct License: Sendable, Equatable, Decodable {
    /// `not_sold`, `early`, `to_buy`, `bought` or `ended`.
    public var state: String
    /// New AI work may start.
    public var works: Bool
    public var message: String
    public var name: String
    public var price: String
    public var buyUrl: String
    /// Purchases are pretend.
    public var test: Bool
    /// `website` or `apple`, once bought.
    public var source: String?
    /// The end of the key. The core never sends the whole key.
    public var keyHint: String?

    /// While Heron is not sold there is nothing to say about it.
    public var isSold: Bool { state != "not_sold" }
    public var canBuy: Bool { state == "to_buy" || state == "ended" }
    public var buyPage: URL? { canBuy ? URL(string: buyUrl).flatMap { $0.scheme == "https" ? $0 : nil } : nil }
}

public extension CoreClientProtocol {
    func currentLicense() async throws -> License { try CoreWire.decode(License.self, try await license(.show)) }
    func activateLicense(key: String) async throws -> License { try CoreWire.decode(License.self, try await license(.activate(key: key))) }
    func removeLicense() async throws -> License { try CoreWire.decode(License.self, try await license(.remove)) }
}
