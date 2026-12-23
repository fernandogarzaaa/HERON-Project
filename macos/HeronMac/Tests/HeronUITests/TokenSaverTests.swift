import XCTest
import SwiftUI
import HeronCore
@testable import HeronUI

/// Settings › Usage: the AXIOM switch and what it saved.
@MainActor
final class TokenSaverTests: XCTestCase {
    func test_theSwitchChangesTheCoreAndShowsWhatItAnswered() async throws {
        let client = PreviewCoreClient()
        let store = SettingsStore(client: client)
        await store.load()
        let before = try XCTUnwrap(store.usage)
        XCTAssertEqual(before.axiom?.enabled, true, "on by default")
        await store.setAxiom(false)
        XCTAssertEqual(store.usage?.axiom?.enabled, false)
        let held = try await client.usage()
        XCTAssertEqual(held.axiom?.enabled, false, "the core holds it")
        XCTAssertEqual(store.usage?.monthTokens, before.monthTokens)
        XCTAssertNil(store.axiomError)
    }

    func test_aRefusedChangeStaysWhereItWasAndSaysWhy() async throws {
        let client = PreviewCoreClient()
        let store = SettingsStore(client: client)
        await store.load()
        client.failNextAxiomChange(with: .failed("Heron couldn't update config.toml."))
        await store.setAxiom(false)
        XCTAssertEqual(store.usage?.axiom?.enabled, true)
        XCTAssertEqual(store.axiomError, "Heron couldn't update config.toml.")
        await store.setAxiom(false)
        XCTAssertEqual(store.usage?.axiom?.enabled, false)
        XCTAssertNil(store.axiomError)
    }

    /// Writes pictures for a reviewer when `HERON_PROOF_DIR` names a folder, and skips without it.
    func test_renderUsageTab() async throws {
        guard let path = ProcessInfo.processInfo.environment["HERON_PROOF_DIR"], !path.isEmpty else { throw XCTSkip("HERON_PROOF_DIR is not set") }
        let dir = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let model = AppModel(client: PreviewCoreClient(), preferences: DisplayPreferences(defaults: TestDefaults.make()), userFirstName: "Sam")
        await model.settings.load()
        let size = CGSize(width: 720, height: 420)
        for dark in [false, true] {
            let theme = HeronTheme.resolve(theme: .dusk, accent: .system, isDark: dark)
            let view = SettingsTabContent(model: model, tab: .usage)
                .environment(\.colorScheme, dark ? .dark : .light)
                .environment(\.heronTheme, theme)
                .frame(width: size.width, height: size.height, alignment: .topLeading)
                .background(theme.window)
            let rep = NSBitmapImageRep(cgImage: try Snapshot.renderHosted(view, size: size, dark: dark))
            let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
            XCTAssertGreaterThan(png.count, 2_000, "it drew something")
            try png.write(to: dir.appendingPathComponent("usage-axiom-\(dark ? "dark" : "light").png"))
        }
    }
}
