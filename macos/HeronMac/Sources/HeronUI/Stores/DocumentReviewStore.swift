import Foundation
import Observation
import HeronCore

@MainActor
@Observable
final class DocumentReviewStore {
    private let client: any CoreClientProtocol
    private let now: () -> Date
    var document = ReviewDocument() {
        didSet {
            if document.text != oldValue.text { document.reviewed = false }
            prices = nil
            storageOK = false
            notice = nil
        }
    }
    var storageOK = false
    private(set) var saved: [ReviewReceipt] = []
    private(set) var prices: ReviewPrices?
    private(set) var busy = false
    private(set) var problem: String?
    private(set) var notice: String?

    init(client: any CoreClientProtocol, now: @escaping () -> Date = Date.init) {
        self.client = client
        self.now = now
    }

    var canCompare: Bool {
        !busy && document.reviewed && !document.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && document.text.utf8.count <= 65536
    }

    func canSubmit(_ choice: ReviewChoice, at date: Date) -> Bool {
        guard canCompare, let prices, prices.check != nil, let expiry = prices.expires,
              expiry > date.timeIntervalSince1970, prices.choices.contains(choice), choice.blocked == nil else { return false }
        return choice.window == .standard || (document.nonurgent && !document.strictRetention && storageOK)
    }

    func load() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        problem = nil
        do { saved = try await client.savedReviews() }
        catch { if !calledOff(error) { problem = describe(error) } }
    }

    func compare() async {
        guard canCompare else { return }
        busy = true
        prices = nil
        problem = nil
        notice = nil
        storageOK = false
        let original = document
        defer { busy = false }
        do {
            let quote = try await client.reviewPrices(original)
            guard original == document else { return }
            if let previous = quote.existing {
                save(previous)
                notice = "This text already has a saved review. Heron won’t submit it again."
            } else if quote.choices.isEmpty {
                guard quote.reason?.isEmpty == false else { throw CoreError.failed("No review prices were returned.") }
                prices = quote
            } else {
                guard quote.model?.isEmpty == false, quote.check?.isEmpty == false, quote.expires != nil,
                      Set(quote.choices.map(\.window)).count == quote.choices.count,
                      quote.choices.allSatisfy({ $0.estimateUsd > 0 && $0.reservedUsd >= $0.estimateUsd }) else {
                    throw CoreError.failed("The review estimate is incomplete. Compare prices again.")
                }
                prices = quote
            }
        } catch { problem = describe(error) }
    }

    func submit(_ choice: ReviewChoice) async {
        guard canSubmit(choice, at: now()), let check = prices?.check else { return }
        busy = true
        let original = document
        prices = nil
        problem = nil
        notice = nil
        defer { busy = false }
        do {
            let result = try await client.submitReview(original, check: check, window: choice.window,
                                                       storageOK: choice.window != .standard && storageOK)
            if original == document { document = ReviewDocument() }
            storageOK = false
            save(result)
            notice = result.status == .unconfirmed
                ? "No receipt yet. A charge is possible. Check the provider bill. Heron won’t submit this document again."
                : "Review saved on this Mac. Check its status below."
        } catch {
            if let current = try? await client.savedReviews() { saved = current }
            problem = "\(describe(error)) Check saved reviews and Usage. Heron won’t retry."
        }
    }

    func check(_ receipt: ReviewReceipt) async {
        guard !busy, receipt.canCheck, saved.contains(receipt) else { return }
        busy = true
        problem = nil
        defer { busy = false }
        do {
            let current = try await client.refreshReview(receipt.id)
            guard current.id == receipt.id else { throw CoreError.failed("That response belongs to another review.") }
            save(current)
        } catch { problem = describe(error) }
    }

    /// Gives up on a review without an answer. The text can be sent again afterwards.
    func remove(_ receipt: ReviewReceipt, charged: Bool) async {
        guard !busy, receipt.canRemove(at: now()), saved.contains(receipt) else { return }
        busy = true
        problem = nil
        notice = nil
        defer { busy = false }
        do {
            try await client.discardReview(receipt.id, charged: charged)
            saved.removeAll { $0.id == receipt.id }
            notice = "Review removed. You can send this text again."
        } catch {
            if let current = try? await client.savedReviews() { saved = current }
            problem = describe(error)
        }
    }

    private func save(_ result: ReviewReceipt) {
        saved.removeAll { $0.id == result.id }
        saved.insert(result, at: 0)
    }
}
