import XCTest
import SwiftUI
import HeronCore
@testable import HeronUI

/// "Always ask" rules (heron-parity.md CUJ P-4): the store adds and removes through the core, removal waits for a
/// confirmation, a refused rule shows the core's reason, and the section draws in light and dark Dusk.
@MainActor
final class AskRulesTests: XCTestCase {
    private func loadedStore(seed: [String] = []) async -> (AskRulesStore, PreviewCoreClient) {
        let client = PreviewCoreClient()
        for rule in seed { _ = try? await client.addAskRule(rule: rule) }
        let store = AskRulesStore(client: client)
        await store.load()
        return (store, client)
    }

    func test_askRuleAddAndRemove() async throws {
        let (store, client) = await loadedStore()
        XCTAssertTrue(store.rules.isEmpty)
        store.draft = "  shell:*git push*  "
        await store.add()
        XCTAssertEqual(store.rules, [AskRule(rule: "shell:*git push*", tool: "shell", inFile: true)])
        XCTAssertEqual(store.draft, "", "the field clears once the rule is saved")
        XCTAssertNil(store.error)
        let saved = try await client.askRules()
        XCTAssertEqual(saved.map(\.rule), ["shell:*git push*"])

        // Remove asks first and changes nothing until it is confirmed.
        store.askToRemove(store.rules[0])
        XCTAssertEqual(store.pendingRemoval?.rule, "shell:*git push*")
        let stillThere = try await client.askRules()
        XCTAssertEqual(stillThere.count, 1)
        store.cancelRemoval()
        XCTAssertNil(store.pendingRemoval)
        store.askToRemove(store.rules[0])
        await store.confirmRemoval()
        XCTAssertTrue(store.rules.isEmpty)
        let gone = try await client.askRules()
        XCTAssertTrue(gone.isEmpty)
    }

    func testARefusedRuleShowsTheCoresReasonAndKeepsTheDraft() async {
        let (store, _) = await loadedStore()
        store.draft = "gitpush"
        await store.add()
        XCTAssertEqual(store.error, "an ask rule is tool:pattern, such as shell:*git push*")
        XCTAssertEqual(store.draft, "gitpush", "the owner can fix what they typed")
        XCTAssertTrue(store.rules.isEmpty)
    }

    func testAnEmptyDraftSendsNothing() async {
        let (store, _) = await loadedStore()
        store.draft = "   "
        await store.add()
        XCTAssertNotNil(store.error)
        XCTAssertTrue(store.rules.isEmpty)
    }

    func testRemovingARuleSomeoneElseRemovedShowsTheListAsItIs() async throws {
        let (store, client) = await loadedStore(seed: ["shell:*git push*"])
        store.askToRemove(store.rules[0])
        _ = try await client.removeAskRule(rule: "shell:*git push*")
        await store.confirmRemoval()
        XCTAssertNil(store.error)
        XCTAssertTrue(store.rules.isEmpty)
    }

    func testCopySaysWhatRemovingChanges() {
        let rule = AskRule(rule: "shell:*git push*", tool: "shell", inFile: true)
        XCTAssertTrue(AskRuleCopy.removalSentence(rule).contains("shell:*git push*"))
        XCTAssertEqual(AskRuleCopy.whereItLives(rule), "In config.toml")
        XCTAssertEqual(AskRuleCopy.whereItLives(AskRule(rule: "x:*", tool: "x", inFile: false)), "Held by Heron for now. It isn't in config.toml.")
    }

    func testTheAppModelHoldsOneStoreForTheActivitySheet() {
        let model = AppModel(client: PreviewCoreClient(), preferences: DisplayPreferences(defaults: TestDefaults.make()), userFirstName: "Sam")
        XCTAssertTrue(model.askRules.rules.isEmpty)
        TestDefaults.removeAll()
    }

    // MARK: Snapshots

    private let sectionSize = CGSize(width: 560, height: 0)

    func testSectionWithRulesLight() async throws {
        let (store, _) = await loadedStore(seed: ["shell:*git push*", "web_fetch:*competitor.com*"])
        try snapshotOnceRecorded(AskRulesSection(store: store).padding(Spacing.s6), name: "ask-rules-list-light", size: sectionSize, dark: false)
    }

    func testSectionWithRulesDark() async throws {
        let (store, _) = await loadedStore(seed: ["shell:*git push*", "web_fetch:*competitor.com*"])
        try snapshotOnceRecorded(AskRulesSection(store: store).padding(Spacing.s6), name: "ask-rules-list-dark", size: sectionSize, dark: true)
    }

    func testSectionWithARefusedRuleLight() async throws {
        let (store, _) = await loadedStore()
        store.draft = "gitpush"
        await store.add()
        try snapshotOnceRecorded(AskRulesSection(store: store).padding(Spacing.s6), name: "ask-rules-error-light", size: sectionSize, dark: false)
    }

    func testRemoveConfirmLight() throws {
        let view = AskRuleRemoveConfirmView(rule: AskRule(rule: "shell:*git push*", tool: "shell", inFile: true), onCancel: {}, onConfirm: {}).padding(Spacing.s6)
        try snapshotOnceRecorded(view, name: "ask-rules-confirm-light", size: CGSize(width: 560, height: 0), dark: false)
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
            .frame(width: size.width, alignment: .topLeading).background(theme.window)
        let image = try Snapshot.render(themed, width: size.width, height: size.height)
        XCTAssertGreaterThan(image.width, 0)
        XCTAssertGreaterThan(image.height, 0)
        throw XCTSkip("No reference for \(name) yet: record it on the owner's Mac with HERON_RECORD_SNAPSHOTS=1.")
    }

    func test_aRuleTypedDuringASaveStaysAndIsAddedOnce() async throws {
        let client = PreviewCoreClient()
        let store = AskRulesStore(client: client)
        await store.load()
        let gate = Gate()
        client.beforeCalls { if $0 == "addAskRule shell:*a*" { await gate.wait() } }
        store.draft = "shell:*a*"
        let first = Task { await store.add() }
        await gate.reached()
        store.draft = "shell:*b*"
        await store.add()
        XCTAssertFalse(store.rules.contains { $0.rule == "shell:*b*" }, "one change at a time")
        await gate.open()
        await first.value
        XCTAssertEqual(store.draft, "shell:*b*")
        await store.add()
        XCTAssertEqual(store.rules.filter { ["shell:*a*", "shell:*b*"].contains($0.rule) }.count, 2)
        XCTAssertEqual(store.draft, "")
    }
}
