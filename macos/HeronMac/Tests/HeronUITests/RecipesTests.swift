import XCTest
import SwiftUI
import HeronCore
@testable import HeronUI

/// Heron recipes (Phase 2): the sheet's store fills placeholders, shows what a recipe needs, offers Import only after a
/// dry run of the same values, and imports the automation turned off.
@MainActor
final class RecipesTests: XCTestCase {
    private func chosen() async -> (RecipesStore, PreviewCoreClient) {
        let client = PreviewCoreClient()
        let store = RecipesStore(client: client)
        await store.load()
        await store.choose(.bundled(store.bundled[0].id))
        return (store, client)
    }

    func testFillingPlaceholdersShowsWhatTheRecipeNeeds() async {
        let (store, _) = await chosen()
        XCTAssertEqual(store.preview?.missing, ["url", "phrase"])
        XCTAssertFalse(store.canDryRun)
        XCTAssertFalse(store.canImport)
        store.values["url"] = "https://example.com/tickets"
        store.values["phrase"] = "sold out"
        await store.refreshPreview()
        XCTAssertEqual(store.preview?.needs?.map(\.tool), ["web_fetch"])
        XCTAssertTrue(store.canDryRun)
        XCTAssertFalse(store.canImport, "no import before a dry run")
    }

    func testImportNeedsADryRunOfTheSameValuesAndSavesTheScheduleOff() async throws {
        let (store, client) = await chosen()
        store.values["url"] = "https://example.com/tickets"
        store.values["phrase"] = "sold out"
        await store.runDry()
        XCTAssertEqual(store.dryRun?.status, "ok")
        XCTAssertTrue(store.canImport)
        store.values["phrase"] = "available"
        XCTAssertNil(store.dryRun, "a changed value drops the dry run")
        XCTAssertFalse(store.canImport)
        await store.runDry()
        await store.importRecipe()
        XCTAssertNil(store.error)
        let id = try XCTUnwrap(store.importedID)
        let saved = try await client.schedules()
        let schedule = try XCTUnwrap(saved.first { $0.id == id })
        XCTAssertFalse(schedule.enabled, "an imported recipe starts off")
        XCTAssertFalse(store.canImport, "imported once")
    }

    func testPastedTextThatIsNotARecipeShowsTheReason() async {
        let client = PreviewCoreClient()
        let store = RecipesStore(client: client)
        store.pastedText = "hello"
        await store.usePasted()
        XCTAssertEqual(store.error, "this is not a Heron recipe")
        store.pastedText = "   "
        await store.usePasted()
        XCTAssertNotNil(store.error)
    }

    func testPerCallIsDecodedForAnAgentStep() throws {
        let json = """
        {"name":"n","description":"d","when":"daily","placeholders":[],"missing":[],"needs":[
          {"step":"work","tool":"agent","effect":"agent","sentence":"works on its own and can use any tool","waits":false,"blocked":false,"per_call":true},
          {"step":"page","tool":"web_fetch","effect":"network","sentence":"reads a web page you named","waits":false,"blocked":false,"per_call":false}
        ]}
        """
        let preview = try CoreWire.recipePreview(Data(json.utf8))
        let needs = try XCTUnwrap(preview.needs)
        XCTAssertEqual(needs.map(\.perCall), [true, false])
        XCTAssertEqual(RecipeNeed.perCallTag, "checked each time")
        XCTAssertTrue(needs[0].perCall)
        XCTAssertFalse(needs[1].perCall)
    }

    func testTheAppModelHoldsTheRecipeStore() {
        let model = AppModel(client: PreviewCoreClient(), preferences: DisplayPreferences(defaults: TestDefaults.make()), userFirstName: "Sam")
        XCTAssertNil(model.recipes.source)
        TestDefaults.removeAll()
    }

    // MARK: Snapshot

    func testRecipeSheetAfterADryRunLight() async throws {
        let (store, _) = await chosen()
        store.values["url"] = "https://example.com/tickets"
        store.values["phrase"] = "sold out"
        await store.runDry()
        try snapshotOnceRecorded(RecipesView(store: store, onDone: {}), name: "recipes-dry-run-light", size: CGSize(width: 620, height: 640), dark: false)
    }

    /// The usual record-and-fail-once snapshot once a reference exists for any macOS. Until the owner records one
    /// (`HERON_RECORD_SNAPSHOTS=1 swift test` on their Mac, then review the PNGs), the view must still render, and the
    /// comparison is skipped, so CI on another macOS major doesn't record a picture nobody reviewed.
    private func snapshotOnceRecorded<V: View>(_ view: V, name: String, size: CGSize, dark: Bool) throws {
        let recorded = (try? FileManager.default.contentsOfDirectory(atPath: Snapshot.directory.path))?
            .contains { $0.hasPrefix("\(name).macos") && $0.hasSuffix(".png") } ?? false
        if recorded || ProcessInfo.processInfo.environment["HERON_RECORD_SNAPSHOTS"] != nil {
            try assertSnapshot(view, name: name, size: size, dark: dark)
            return
        }
        let theme = HeronTheme.resolve(theme: .dusk, accent: .system, isDark: dark)
        let themed = view.environment(\.colorScheme, dark ? .dark : .light).environment(\.heronTheme, theme)
            .environment(\.heronSnapshotMode, true).environment(\.heronFlatScroll, true)
            .frame(width: size.width, height: size.height, alignment: .topLeading).background(theme.window)
        let image = try Snapshot.render(themed, width: size.width, height: size.height)
        XCTAssertGreaterThan(image.width, 0)
        XCTAssertGreaterThan(image.height, 0)
        throw XCTSkip("No reference for \(name) yet: record it on the owner's Mac with HERON_RECORD_SNAPSHOTS=1.")
    }

    func testADryRunOfOldValuesDoesNotAllowImport() async throws {
        let (store, client) = await chosen()
        store.values["url"] = "https://example.com/tickets"
        store.values["phrase"] = "red"
        let gate = Gate()
        client.beforeCalls { if $0 == "dryRunRecipe" { await gate.wait() } }
        let slow = Task { await store.runDry() }
        await gate.reached()
        store.values["phrase"] = "blue"
        await gate.open()
        await slow.value
        XCTAssertNil(store.dryRun)
        XCTAssertFalse(store.canImport)
        await store.runDry()
        XCTAssertTrue(store.canImport)
    }
}
