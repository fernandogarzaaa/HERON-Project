import Foundation

public enum PaidTextRequest: Equatable, Sendable {
    case savedReviews
    case reviewPrices(ReviewDocument)
    case submitReview(ReviewDocument, check: String, window: ReviewWindow, storageOK: Bool)
    case refreshReview(String)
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
            let safe = id.count == 64 && id.allSatisfy(\.isHexDigit) ? id : "invalid"
            return ("POST", "/document-reviews/\(safe)/refresh", [], nil)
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
