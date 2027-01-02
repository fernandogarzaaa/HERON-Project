import Foundation

/// Crypto accounts: the routes under `/api/crypto`.
public enum CryptoRequest: Sendable, Equatable {
    /// What the owner typed to connect. The key goes to the password store and is not kept here.
    public enum Connection: Sendable, Equatable {
        case exchange(platform: String, key: String, secret: String, passphrase: String)
        /// A public address. An empty chain lets Heron find it out.
        case wallet(address: String, chain: String, name: String)
    }

    public struct Order: Sendable, Equatable {
        public var account: String
        public var buy: Bool
        public var coin: String
        public var quote: String
        /// Buying: the money to spend. Selling: the amount of the coin.
        public var much: String

        public init(account: String, buy: Bool, coin: String, quote: String, much: String) {
            (self.account, self.buy, self.coin, self.quote, self.much) = (account, buy, coin, quote, much)
        }
    }

    case list
    case refresh
    case connect(Connection)
    case remove(String)
    case history(String)
    case inChat(Bool)
    case tellChanges(Bool)
    case stopped(Bool)
    case live(account: String, on: Bool)
    case limits(perTrade: String, perDay: String)
    case addAlert(coin: String, above: Bool, price: String)
    case removeAlert(String)
    case prepare(Order)
    /// The owner's yes to one prepared trade.
    case place(String)

    /// "1,500" as the core reads it.
    static func number(_ typed: String) -> IntelligenceJSON {
        .string(typed.filter { !$0.isWhitespace && $0 != "," })
    }

    var wire: (method: String, path: String, body: IntelligenceJSON?) {
        func item(_ kind: String, _ id: String, _ rest: String = "") -> String {
            "/crypto/\(kind)/" + (id.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "") + rest
        }
        switch self {
        case .list: return ("GET", "/crypto", nil)
        case .refresh: return ("POST", "/crypto/refresh", .object([:]))
        case let .connect(.exchange(platform, key, secret, passphrase)):
            return ("POST", "/crypto/accounts", .object(["exchange": .object(["platform": .string(platform), "key": .string(key), "secret": .string(secret), "passphrase": .string(passphrase)])]))
        case let .connect(.wallet(address, chain, name)):
            return ("POST", "/crypto/accounts", .object(["wallet": .object(["address": .string(address), "chain": chain.isEmpty ? .null : .string(chain), "name": .string(name)])]))
        case let .remove(id): return ("DELETE", item("accounts", id), nil)
        case let .history(id): return ("GET", item("accounts", id, "/history"), nil)
        case let .inChat(on): return ("POST", "/crypto", .object(["in_chat": .bool(on)]))
        case let .tellChanges(on): return ("POST", "/crypto", .object(["tell_changes": .bool(on)]))
        case let .stopped(on): return ("POST", "/crypto", .object(["stopped": .bool(on)]))
        case let .live(account, on): return ("POST", "/crypto", .object(["live": .object(["account": .string(account), "on": .bool(on)])]))
        case let .limits(perTrade, perDay): return ("POST", "/crypto", .object(["per_trade": Self.number(perTrade), "per_day": Self.number(perDay)]))
        case let .addAlert(coin, above, price): return ("POST", "/crypto/alerts", .object(["coin": .string(coin), "above": .bool(above), "price": Self.number(price)]))
        case let .removeAlert(id): return ("DELETE", item("alerts", id), nil)
        case let .prepare(order):
            return ("POST", "/crypto/trades", .object(["account": .string(order.account), "buy": .bool(order.buy), "coin": .string(order.coin), "quote": .string(order.quote), (order.buy ? "money" : "amount"): Self.number(order.much)]))
        case let .place(id): return ("POST", item("trades", id, "/place"), .object([:]))
        }
    }
}

/// Amounts stay text: a `Double` would lose digits.
public struct CryptoHolding: Sendable, Equatable, Decodable {
    public var coin: String
    public var amount: String
    /// Worth in US dollars, when a price was found.
    public var usd: String?
}

public struct CryptoAccount: Sendable, Equatable, Decodable, Identifiable {
    public var id: String
    public var name: String
    /// The exchange, or the wallet's network.
    public var kind: String
    public var wallet: Bool
    public var address: String?
    public var explorer: String?
    /// Where the exchange stands in the Philippines.
    public var standing: String
    public var canTrade: Bool
    public var pretend: Bool
    public var live: Bool
    public var usd: String
    public var unknownTokens: Int
    public var at: Int
    public var problem: String
    public var holdings: [CryptoHolding]
}

public struct CryptoPlatform: Sendable, Equatable, Decodable, Identifiable {
    public var id: String
    public var name: String
    public var trades: Bool
    public var passphrase: Bool
    public var standing: String
}

/// Something to pick from a list: a network, or where to trade.
public struct CryptoChoice: Sendable, Equatable, Decodable, Identifiable {
    public var id: String
    public var name: String

    public init(id: String, name: String) { (self.id, self.name) = (id, name) }
}

public struct CryptoAlert: Sendable, Equatable, Decodable, Identifiable {
    public var id: String
    public var coin: String
    public var above: Bool
    public var price: String
}

public struct CryptoTrade: Sendable, Equatable, Decodable, Identifiable {
    public var id: String
    public var account: String
    public var at: Int
    public var text: String
}

/// A trade worked out and not placed: what the owner says yes to.
public struct CryptoPreview: Sendable, Equatable, Decodable, Identifiable {
    public var id: String
    public var pretend: Bool
    public var text: String
}

public struct CryptoPast: Sendable, Equatable, Decodable {
    public var at: Int
    public var pair: String
    public var buy: Bool
    public var amount: String
    public var price: String
    public var fee: String
}

public struct CryptoHistory: Sendable, Equatable, Decodable {
    public var history: [CryptoPast]
}

public struct CryptoList: Sendable, Equatable, Decodable {
    public var accounts: [CryptoAccount] = []
    public var platforms: [CryptoPlatform] = []
    public var chains: [CryptoChoice] = []
    public var alerts: [CryptoAlert] = []
    public var trades: [CryptoTrade] = []
    public var practice: [CryptoHolding] = []
    public var practised = false
    public var spentToday = "0"
    public var canKeepKeys = true
    public var inChat = false
    public var tellChanges = false
    public var stopped = false
    public var perTrade = ""
    public var perDay = ""

    public init() {}
}

public extension CoreClientProtocol {
    /// Any request that answers with the whole list.
    func cryptoList(_ request: CryptoRequest = .list) async throws -> CryptoList {
        try CoreWire.decoder().decode(CryptoList.self, from: try await crypto(request))
    }

    func prepareCrypto(_ order: CryptoRequest.Order) async throws -> CryptoPreview {
        try CoreWire.decoder().decode(CryptoPreview.self, from: try await crypto(.prepare(order)))
    }

    func placeCrypto(_ id: String) async throws -> CryptoTrade {
        try CoreWire.decoder().decode(CryptoTrade.self, from: try await crypto(.place(id)))
    }

    func cryptoHistory(_ id: String) async throws -> [CryptoPast] {
        try CoreWire.decoder().decode(CryptoHistory.self, from: try await crypto(.history(id))).history
    }
}
