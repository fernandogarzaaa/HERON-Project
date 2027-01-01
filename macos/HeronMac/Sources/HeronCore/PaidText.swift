import Foundation

public enum PaidTextRequest: Equatable, Sendable {
    case savedReviews
    case reviewPrices(ReviewDocument)
    case submitReview(ReviewDocument, check: String, window: ReviewWindow, storageOK: Bool)
    case refreshReview(String)
    case discardReview(String, charged: Bool)
    case unconfirmedCosts
    case settleCost(UnconfirmedCost, charged: Bool)
    case status(session: String?)
    case quote(session: String?, message: String, model: String)
    case confirm(session: String?, message: String?, check: String)

    var wire: (method: String, path: String, query: [URLQueryItem], body: [String: Any]?) {
        switch self {
        case .savedReviews:
            return ("GET", "/document-reviews", [], nil)
        case let .reviewPrices(document):
            return ("POST", "/document-reviews/quote", [], document.body)
        case let .submitReview(document, check, window, storageOK):
            return ("POST", "/document-reviews", [], [
                "document": document.body, "check": check, "window": window.rawValue, "storage_ok": storageOK
            ])
        case let .refreshReview(id):
            return ("POST", "/document-reviews/\(Self.review(id))/refresh", [], nil)
        case let .discardReview(id, charged):
            return ("POST", "/document-reviews/\(Self.review(id))/discard", [], ["charged": charged])
        case .unconfirmedCosts:
            return ("GET", "/spend/unconfirmed", [], nil)
        case let .settleCost(cost, charged):
            return ("POST", "/spend/unconfirmed/\(cost.id)", [], ["at": cost.at, "charged": charged])
        case let .status(session):
            return ("GET", "/chat/text", session.map { [URLQueryItem(name: "session_id", value: $0)] } ?? [], nil)
        case let .quote(session, message, model):
            var body = ["message": message, "model": model]
            body["session_id"] = session
            return ("POST", "/chat/text/quote", [], body)
        case let .confirm(session, message, check):
            var body = ["check": check]
            body["session_id"] = session
            body["message"] = message
            return ("POST", "/chat/text", [], body)
        }
    }

    private static func review(_ id: String) -> String {
        id.count == 64 && id.allSatisfy(\.isHexDigit) ? id : "invalid"
    }
}

/// A paid request whose cost the provider never reported. Heron counts the estimate until the owner says whether it was charged.
public struct UnconfirmedCost: Decodable, Sendable, Equatable, Identifiable {
    public let id: Int
    public let provider: String
    public let model: String
    public let estimateUsd: Double
    public let at: Int
}

private struct UnconfirmedCosts: Decodable {
    let requests: [UnconfirmedCost]
}

public struct TextOffer: Decodable, Sendable, Equatable {
    public let check: String
    public let model: String
    public let reservedUsd: Double
    public let expires: TimeInterval
    public let outputLimit: Int
}

public struct TextAvailability: Decodable, Sendable {
    public let model: String?
    public let offer: TextOffer?
}

public struct TextReceipt: Decodable, Sendable {
    public let sessionId: String
    public let paused: Bool
    public let available: Bool
}

public extension CoreClientProtocol {
    func unconfirmedCosts() async throws -> [UnconfirmedCost] {
        try CoreWire.decode(UnconfirmedCosts.self, try await paidText(.unconfirmedCosts)).requests
    }

    func settle(_ cost: UnconfirmedCost, charged: Bool) async throws {
        _ = try await paidText(.settleCost(cost, charged: charged))
    }

    func textAvailability(session: String?) async throws -> TextAvailability {
        try CoreWire.decode(TextAvailability.self, try await paidText(.status(session: session)))
    }

    func textQuote(session: String?, message: String, model: String) async throws -> TextOffer {
        try CoreWire.decode(TextOffer.self, try await paidText(.quote(session: session, message: message, model: model)))
    }

    func confirmText(session: String?, message: String?, check: String) async throws -> TextReceipt {
        try CoreWire.decode(TextReceipt.self, try await paidText(.confirm(session: session, message: message, check: check)))
    }
}
