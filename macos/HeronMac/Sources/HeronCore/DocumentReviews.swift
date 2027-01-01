import Foundation

public struct ReviewDocument: Sendable, Equatable {
    public var text = ""
    public var reviewed = false
    public var nonurgent = false
    public var strictRetention = true

    public init() {}

    var body: [String: Any] {
        ["text": text, "reviewed": reviewed, "nonurgent": nonurgent, "strict_retention": strictRetention]
    }
}

public enum ReviewWindow: String, Sendable, Decodable {
    case standard
    case two = "2h"
    case eight = "8h"
}

public struct ReviewChoice: Decodable, Sendable, Equatable {
    public let window: ReviewWindow
    public let estimateUsd: Double
    public let reservedUsd: Double
    public let discount: Int
    public let blocked: String?
}

public struct ReviewPrices: Decodable, Sendable {
    public let check: String?
    public let model: String?
    public let expires: TimeInterval?
    public let expectedOutput: Int?
    public let maxOutput: Int?
    public let choices: [ReviewChoice]
    public let reason: String?
    public let existing: ReviewReceipt?
}

public struct ReviewReceipt: Identifiable, Decodable, Sendable, Equatable {
    public enum Status: String, Decodable, Sendable {
        case unconfirmed, queued, working, completed, stopped
    }
    public let id: String
    public let status: Status
    public let model: String
    public let window: ReviewWindow
    public let created: TimeInterval
    public let reservedUsd: Double
    public let chargedUsd: Double?
    public let text: String?

    public var canCheck: Bool { status == .queued || status == .working }

    /// One without an answer can be removed a quarter of an hour after it was sent.
    public func canRemove(at date: Date) -> Bool {
        status != .completed && date.timeIntervalSince1970 - created >= 900
    }
}

private struct ReviewList: Decodable {
    let reviews: [ReviewReceipt]
}

public extension CoreClientProtocol {
    func savedReviews() async throws -> [ReviewReceipt] {
        try CoreWire.decode(ReviewList.self, try await paidText(.savedReviews)).reviews
    }

    func reviewPrices(_ document: ReviewDocument) async throws -> ReviewPrices {
        try CoreWire.decode(ReviewPrices.self, try await paidText(.reviewPrices(document)))
    }

    func submitReview(_ document: ReviewDocument, check: String, window: ReviewWindow, storageOK: Bool) async throws -> ReviewReceipt {
        let data = try await paidText(.submitReview(document, check: check, window: window, storageOK: storageOK))
        return try CoreWire.decode(ReviewReceipt.self, data)
    }

    func refreshReview(_ id: String) async throws -> ReviewReceipt {
        try CoreWire.decode(ReviewReceipt.self, try await paidText(.refreshReview(id)))
    }

    func discardReview(_ id: String, charged: Bool) async throws {
        _ = try await paidText(.discardReview(id, charged: charged))
    }
}
