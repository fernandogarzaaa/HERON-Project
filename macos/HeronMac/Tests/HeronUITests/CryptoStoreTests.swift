import XCTest
@testable import HeronCore
@testable import HeronUI

@MainActor
final class CryptoStoreTests: XCTestCase {
    private func makeStore(_ hook: @escaping @Sendable (CryptoRequest) async throws -> Data?) -> CryptoStore {
        let client = PreviewCoreClient(endpoint: CoreEndpoint(port: 1, token: "t", backgroundOwner: true, version: "test"), now: Date(timeIntervalSince1970: 1_795_003_200))
        client.interceptCrypto(hook)
        return CryptoStore(client: client)
    }

    private nonisolated static func list(live: Bool = true) -> Data {
        Data(#"{"accounts":[{"id":"a","name":"Binance","kind":"Binance","wallet":false,"address":null,"explorer":null,"standing":"Not licensed.","can_trade":true,"pretend":false,"live":\#(live),"usd":"36100.00","unknown_tokens":0,"at":1,"problem":"","holdings":[{"coin":"BTC","amount":"0.12345678","usd":null}]},{"id":"w","name":"Phantom","kind":"Solana","wallet":true,"address":"So1","explorer":"https://solscan.io/account/So1","standing":"","can_trade":false,"pretend":false,"live":false,"usd":"0.00","unknown_tokens":2,"at":1,"problem":"","holdings":[]}],"platforms":[],"chains":[],"alerts":[],"trades":[],"practice":[],"practised":true,"spent_today":"0.00","can_keep_keys":true,"in_chat":false,"tell_changes":false,"stopped":false,"per_trade":"20","per_day":"50"}"#.utf8)
    }

    func test_eachRequestNamesItsRouteAndBody() {
        XCTAssertEqual(CryptoRequest.place("a/b").wire.path, "/crypto/trades/a%2Fb/place")
        XCTAssertEqual(CryptoRequest.remove("a").wire.method, "DELETE")
        XCTAssertEqual(CryptoRequest.connect(.wallet(address: "x", chain: "", name: "")).wire.body, .object(["wallet": .object(["address": .string("x"), "chain": .null, "name": .string("")])]))
        let sell = CryptoRequest.prepare(.init(account: "a", buy: false, coin: "BTC", quote: "USDT", much: "1,000.5")).wire.body
        XCTAssertEqual(sell, .object(["account": .string("a"), "buy": .bool(false), "coin": .string("BTC"), "quote": .string("USDT"), "amount": .string("1000.5")]))
    }

    func test_onlyAccountsWithRealTradesOnCanBeTradedWith() async {
        let store = makeStore { _ in Self.list() }
        await store.load()
        XCTAssertEqual(store.problems, [:])
        XCTAssertEqual(store.places.map(\.id), ["practice", "a"])
        XCTAssertEqual(store.quotes(for: "a"), ["USDT", "USDC"])
        XCTAssertEqual(store.list.accounts[0].holdings[0].amount, "0.12345678", "every digit stays")
        let off = makeStore { _ in Self.list(live: false) }
        await off.load()
        XCTAssertEqual(off.places.map(\.id), ["practice"])
    }

    func test_aTradeIsPlacedOnceAndOnlyAfterItWasShown() async {
        let placed = Counter()
        let store = makeStore { request in
            switch request {
            case .prepare: return Data(#"{"id":"p","pretend":true,"text":"Total: at most 500 PHP"}"#.utf8)
            case .place:
                await placed.add()
                return Data(#"{"id":"p","account":"Practice money","at":1,"text":"Practice trade done."}"#.utf8)
            default: return Self.list()
            }
        }
        await store.place()
        var count = await placed.count
        XCTAssertEqual(count, 0)
        await store.prepare(.init(account: "practice", buy: true, coin: "BTC", quote: "PHP", much: "500"))
        XCTAssertEqual(store.preview?.text, "Total: at most 500 PHP")
        await store.place()
        await store.place()
        count = await placed.count
        XCTAssertEqual(count, 1)
        XCTAssertEqual(store.outcome, "Practice trade done.")
    }

    func test_aRefusedKeySaysWhyAndKeepsTheList() async {
        let store = makeStore { request in
            if case .connect = request { throw CoreError.failed("This key can move coins out of your account.") }
            return Self.list()
        }
        await store.load()
        let worked = await store.change(.connect(.exchange(platform: "binance", key: "k", secret: "s", passphrase: "")), .connect)
        XCTAssertFalse(worked)
        XCTAssertEqual(store.problems[.connect]?.contains("move coins out"), true)
        XCTAssertEqual(store.list.accounts.count, 2)
    }
}

private actor Counter {
    private(set) var count = 0
    func add() { count += 1 }
}
