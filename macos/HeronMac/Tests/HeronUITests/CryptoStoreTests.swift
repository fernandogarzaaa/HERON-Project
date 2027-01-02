import XCTest
import SwiftUI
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
        XCTAssertEqual(store.total, 36100)
        XCTAssertEqual(store.places.map(\.id), ["practice", "a"])
        XCTAssertEqual(store.quotes(for: "a"), ["USDT", "USDC"])
        XCTAssertEqual(store.list.accounts[0].holdings[0].amount, "0.12345678", "every digit stays")
        let off = makeStore { _ in Self.list(live: false) }
        await off.load()
        XCTAssertEqual(off.places.map(\.id), ["practice"])
    }

    func test_theTotalLeavesOutTestCoinsAndIsNilWithNothingConnected() async {
        let empty = makeStore { _ in nil }
        XCTAssertNil(empty.total)
        await empty.load()
        XCTAssertNil(empty.total)
        let pretend = makeStore { _ in Data(String(decoding: Self.list(), as: UTF8.self).replacingOccurrences(of: #""can_trade":true,"pretend":false"#, with: #""can_trade":true,"pretend":true"#).utf8) }
        await pretend.load()
        XCTAssertEqual(pretend.total, 0, "only the empty wallet counts")
    }

    func test_aTradeIsPlacedOnceAndOnlyAfterItWasShown() async {
        let placed = PlacedCount()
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

    /// PNGs for a reviewer, when `HERON_PROOF_DIR` names a folder.
    func test_picturesOfTheCryptoSection() async throws {
        guard let path = ProcessInfo.processInfo.environment["HERON_PROOF_DIR"], !path.isEmpty else { throw XCTSkip("HERON_PROOF_DIR is not set") }
        let dir = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let store = makeStore { request in
            if case .prepare = request {
                return Data(#"{"id":"p","pretend":true,"text":"Practice trade. No real money moves.\nBuy: 0.00013 BTC\nAccount: Practice money\nPrice now: 3600000 PHP, never above 3618000 PHP\nFee: about 1.18 PHP\nTotal: at most 471.52 PHP (about $7.86)"}"#.utf8)
            }
            return Data(#"{"accounts":[{"id":"a","name":"Binance","kind":"Binance","wallet":false,"address":null,"explorer":null,"standing":"Not licensed in the Philippines. If something goes wrong, you have little local protection.","can_trade":true,"pretend":false,"live":false,"usd":"1240.50","unknown_tokens":0,"at":1795003200,"problem":"","holdings":[{"coin":"BTC","amount":"0.0185","usd":"1110.00"},{"coin":"USDT","amount":"130.5","usd":"130.50"}]},{"id":"w","name":"Phantom","kind":"Solana","wallet":true,"address":"So11111111111111111111111111111111111111112","explorer":"https://solscan.io/","standing":"","can_trade":false,"pretend":false,"live":false,"usd":"300.00","unknown_tokens":3,"at":1795003200,"problem":"","holdings":[{"coin":"SOL","amount":"2","usd":"300.00"}]}],"platforms":[{"id":"binance","name":"Binance","trades":true,"passphrase":false,"standing":"Not licensed in the Philippines."}],"chains":[{"id":"solana","name":"Solana"}],"alerts":[{"id":"x","coin":"BTC","above":true,"price":"70000"}],"trades":[{"id":"t","account":"Practice money","at":1795003200,"text":"Bought 0.001 BTC."}],"practice":[{"coin":"PHP","amount":"100000"},{"coin":"USDT","amount":"1000"}],"practised":true,"spent_today":"0.00","can_keep_keys":true,"in_chat":false,"tell_changes":true,"stopped":false,"per_trade":"20","per_day":"50"}"#.utf8)
        }
        await store.load()
        await store.prepare(.init(account: "practice", buy: true, coin: "BTC", quote: "PHP", much: "500"))
        func write<V: View>(_ view: V, _ name: String, _ size: CGSize, dark: Bool = false) throws {
            let theme = HeronTheme.resolve(theme: .dusk, accent: .system, isDark: dark)
            let content = view.padding(24).environment(\.colorScheme, dark ? .dark : .light).environment(\.heronTheme, theme)
                .frame(width: size.width, height: size.height, alignment: .topLeading).background(theme.window)
            let png = try XCTUnwrap(NSBitmapImageRep(cgImage: try Snapshot.renderHosted(content, size: size, dark: dark)).representation(using: .png, properties: [:]))
            XCTAssertGreaterThan(png.count, 2_000, "\(name) drew something")
            try png.write(to: dir.appendingPathComponent("crypto-\(name).png"))
        }
        try write(CryptoSection(store: store), "light", CGSize(width: 760, height: 1900))
        try write(CryptoSection(store: store), "dark", CGSize(width: 760, height: 1900), dark: true)
        try write(CryptoConnectorSection(store: store), "connectors", CGSize(width: 760, height: 220))
        try write(CryptoConnectForm(store: store) {}, "connect", CGSize(width: 760, height: 420))
    }
}

private actor PlacedCount {
    private(set) var count = 0
    func add() { count += 1 }
}
