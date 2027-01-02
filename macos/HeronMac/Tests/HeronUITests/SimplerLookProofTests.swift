import XCTest
import SwiftUI
import HeronCore
@testable import HeronUI

/// Home with a day in it, the search and the bank sheet, light and dark, when `HERON_PROOF_DIR` names a folder.
@MainActor
final class SimplerLookProofTests: XCTestCase {
    override func tearDown() {
        TestDefaults.removeAll()
        super.tearDown()
    }

    private static let bills = Data(#"{"bills":[{"id":"b1","name":"Meralco","address":"billing@x.test","write_to":"","subscription":false,"amount":{"cents":245000,"currency":"PHP"},"every":"month","last_paid":null,"next":null,"events":[{"what":"due","day":"2030-01-04","amount":{"cents":245000,"currency":"PHP"},"before":null,"guessed":false}],"is_new":false,"asked_to_cancel":null,"ended":null,"draft":"","quote":null,"subject":"Bill","at":1,"where_to_cancel":null}],"a_month":[],"on":true,"days":3,"can_read_mail":true,"looked_at":1767300000,"note":"","statements":{"accounts":[],"in_chat":false,"problem":null,"mail":{"on":true,"ready":true,"looked_at":1767300000,"note":"","waiting":[{"bank":"GCash","files":3,"at":1767200000}],"left":[{"id":"f1","bank":"BPI","at":1767100000,"why":"Not a statement."}]}}}"#.utf8)

    private static let crypto = Data(#"{"accounts":[{"id":"a","name":"Binance","kind":"Binance","wallet":false,"address":null,"explorer":null,"standing":"Not licensed in the Philippines. If something goes wrong, you have little local protection.","can_trade":true,"pretend":false,"live":false,"usd":"1240.50","unknown_tokens":0,"at":1795003200,"problem":"","holdings":[{"coin":"BTC","amount":"0.0185","usd":"1110.00"},{"coin":"USDT","amount":"130.5","usd":"130.50"}]},{"id":"w","name":"Phantom","kind":"Solana","wallet":true,"address":"So11111111111111111111111111111111111111112","explorer":"https://solscan.io/","standing":"","can_trade":false,"pretend":false,"live":false,"usd":"300.00","unknown_tokens":3,"at":1795003200,"problem":"","holdings":[{"coin":"SOL","amount":"2","usd":"300.00"}]}],"platforms":[{"id":"binance","name":"Binance","trades":true,"passphrase":false,"standing":"Not licensed in the Philippines."}],"chains":[{"id":"solana","name":"Solana"}],"alerts":[{"id":"x","coin":"BTC","above":true,"price":"70000"}],"trades":[{"id":"t","account":"Practice money","at":1795003200,"text":"Bought 0.001 BTC."}],"practice":[{"coin":"PHP","amount":"100000"},{"coin":"USDT","amount":"1000"}],"practised":true,"spent_today":"0.00","can_keep_keys":true,"in_chat":false,"tell_changes":true,"stopped":false,"per_trade":"20","per_day":"50"}"#.utf8)

    private func makeModel(_ preferences: DisplayPreferences) async throws -> AppModel {
        let client = PreviewCoreClient()
        client.seedLongConversation()
        client.interceptBills { _ in Self.bills }
        client.interceptCrypto { _ in Self.crypto }
        try await client.acceptRiskNotice(version: 3)
        let model = AppModel(client: client, preferences: preferences, userFirstName: "Sam")
        await model.bootstrap()
        await model.finishFirstRun()
        model.showsWayAround = false
        await model.inbox.load()
        await model.tasks.load()
        await model.runs.load()
        await model.bills.load()
        await model.crypto.load()
        await model.settings.load()
        return model
    }

    func testDrawTheNewPlaces() async throws {
        guard let path = ProcessInfo.processInfo.environment["HERON_PROOF_DIR"], !path.isEmpty else { throw XCTSkip("HERON_PROOF_DIR is not set") }
        let dir = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for dark in [false, true] {
            let preferences = DisplayPreferences(defaults: TestDefaults.make())
            let model = try await makeModel(preferences)
            let end = dark ? "dark" : "light"
            for page in [Destination.today, .chat, .projects, .agents, .jobs, .office, .settings, .bills, .inbox, .schedules, .evolution] {
                model.go(page)
                try await write(window(model), preferences, dir.appendingPathComponent("look-\(page)-\(end).png"), CGSize(width: 1200, height: 800), dark)
            }
            model.go(.today)
            try await write(window(model), preferences, dir.appendingPathComponent("look-home-small-\(end).png"), WindowMinimum.main, dark)
            for (name, query) in [("empty", ""), ("old-name", "follow-ups"), ("reminder", "remind me to call mum at 5pm tomorrow"), ("setting", "quiet")] {
                model.search.open()
                model.search.query = query
                try await write(window(model), preferences, dir.appendingPathComponent("look-search-\(name)-\(end).png"), CGSize(width: 1200, height: 800), dark)
            }
            model.search.close()
            preferences.advancedSettings = true
            model.go(.settings)
            try await write(window(model), preferences, dir.appendingPathComponent("look-advanced-\(end).png"), CGSize(width: 1200, height: 800), dark)
            model.openSettings(.connections)
            try await write(window(model), preferences, dir.appendingPathComponent("look-connectors-\(end).png"), CGSize(width: 1200, height: 1500), dark)
            try await write(StatementsConnectorSheet(store: model.bills), preferences, dir.appendingPathComponent("look-banks-\(end).png"), CGSize(width: 560, height: 460), dark)
        }
    }

    private func window(_ model: AppModel) -> some View {
        HStack(spacing: 0) {
            SidebarView(model: model).frame(width: 240)
            DestinationView(model: model).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .overlay { if model.search.isOpen { SearchPalette(model: model) } }
    }

    private struct OnWindow<V: View>: View {
        @ViewBuilder let view: () -> V
        @Environment(\.heronTheme) private var theme
        var body: some View { view().background(theme.window) }
    }

    private func write<V: View>(_ view: V, _ preferences: DisplayPreferences, _ file: URL, _ size: CGSize, _ dark: Bool) async throws {
        let content = HeronThemed(preferences: preferences) { OnWindow { view } }.environment(\.colorScheme, dark ? .dark : .light).environment(\.heronSnapshotMode, true)
            .frame(width: size.width, height: size.height, alignment: .topLeading)
        let shown = Snapshot.makeHosted(content, size: size)
        Snapshot.settle(shown.view)
        try await Task.sleep(for: .milliseconds(500))
        withExtendedLifetime(shown) {}
        try Snapshot.pngData(try Snapshot.renderHosted(content, size: size, dark: dark)).write(to: file)
    }
}
