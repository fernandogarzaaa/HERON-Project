import Foundation
import Observation
import HeronCore

/// The Crypto part of the Bills screen.
@MainActor
@Observable
public final class CryptoStore {
    /// Where a message about something that went wrong belongs.
    public enum Part: Hashable, Sendable { case page, connect, remove, trade, alert, limits, account(String) }

    public let client: any CoreClientProtocol
    public private(set) var list = CryptoList()
    public private(set) var hasLoaded = false
    public private(set) var busy = false
    public private(set) var problems: [Part: String] = [:]
    /// The trade that waits for the owner's yes.
    public private(set) var preview: CryptoPreview?
    /// What became of the last one.
    public private(set) var outcome: String?
    public private(set) var history: [String: [CryptoPast]] = [:]

    public init(client: any CoreClientProtocol) { self.client = client }

    /// Worth of all accounts in US dollars, worthless test coins left out. Nil while nothing is connected or loaded.
    public var total: Decimal? {
        let real = list.accounts.filter { !$0.pretend }
        return real.isEmpty ? nil : real.reduce(0) { $0 + (Decimal(string: $1.usd, locale: Locale(identifier: "en_US_POSIX")) ?? 0) }
    }

    /// Where a trade can be made now, practice money first.
    public var places: [CryptoChoice] {
        let real = list.accounts.filter { $0.canTrade && ($0.live || $0.pretend) }
        return [CryptoChoice(id: "practice", name: "Practice money")] + real.map { CryptoChoice(id: $0.id, name: $0.name) }
    }

    public func quotes(for account: String) -> [String] {
        guard let there = list.accounts.first(where: { $0.id == account }), there.kind != "Coins.ph" else { return ["PHP", "USDT"] }
        return ["USDT", "USDC"]
    }

    public func load() async { await change(.list, .page) }

    /// Ask for a change and take the new list. False when it was refused; what the owner typed stays then.
    @discardableResult
    public func change(_ request: CryptoRequest, _ part: Part) async -> Bool {
        await run(part) { self.list = try await self.client.cryptoList(request) }
    }

    /// Stop or allow trading. It does not wait for anything else that is going on.
    public func stop(_ on: Bool) async {
        do {
            list = try await client.cryptoList(.stopped(on))
            problems[.page] = nil
        } catch {
            problems[.page] = describe(error)
        }
    }

    public func prepare(_ order: CryptoRequest.Order) async {
        preview = nil
        outcome = nil
        await run(.trade) { self.preview = try await self.client.prepareCrypto(order) }
    }

    public func dropPreview() { preview = nil }

    /// The owner's yes. The trade leaves the screen first, so that a second click has nothing to place.
    public func place() async {
        guard !busy, let trade = preview else { return }
        preview = nil
        await run(.trade) { self.outcome = try await self.client.placeCrypto(trade.id).text }
        let problem = problems[.trade]
        await load()
        problems[.trade] = problem
    }

    public func loadHistory(_ account: CryptoAccount) async {
        await run(.account(account.id)) { self.history[account.id] = try await self.client.cryptoHistory(account.id) }
    }

    @discardableResult
    private func run(_ part: Part, _ body: @MainActor () async throws -> Void) async -> Bool {
        guard !busy else { return false }
        busy = true
        defer {
            busy = false
            hasLoaded = true
        }
        do {
            try await body()
            problems[part] = nil
            return true
        } catch {
            problems[part] = describe(error)
            return false
        }
    }
}
