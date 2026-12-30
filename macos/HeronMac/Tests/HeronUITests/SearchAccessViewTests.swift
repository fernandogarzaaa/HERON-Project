import AppKit
import SwiftUI
import XCTest
import HeronCore
@testable import HeronUI

@MainActor
final class SearchAccessViewTests: XCTestCase {
    override func tearDown() {
        TestDefaults.removeAll()
        super.tearDown()
    }

    private func render<V: View>(_ view: V, _ name: String, dark: Bool, width: CGFloat = 670, height: CGFloat) throws -> Data {
        let theme = HeronTheme.resolve(theme: .dusk, accent: .system, isDark: dark)
        let page = view.environment(\.colorScheme, dark ? .dark : .light)
            .environment(\.heronTheme, theme).environment(\.heronSnapshotMode, true)
            .frame(width: width, height: height, alignment: .topLeading).background(theme.surface)
        let image = try Snapshot.renderHosted(page, size: CGSize(width: width, height: height), dark: dark)
        let data = try Snapshot.pngData(image)
        if let path = ProcessInfo.processInfo.environment["HERON_PROOF_DIR"], !path.isEmpty {
            let folder = URL(fileURLWithPath: path, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try data.write(to: folder.appendingPathComponent("search-\(name).png"))
        }
        return data
    }

    func testSessionLinksFromConnectionsWaitUntilTheMainPageCanBeShown() async throws {
        let client = PreviewCoreClient()
        try await client.acceptRiskNotice(version: 3)
        let model = AppModel(client: client, preferences: DisplayPreferences(defaults: TestDefaults.make()), userFirstName: "Sam")
        model.firstRun.step = .next
        model.selection = .today
        TourLink.settings(.connections).open(on: model, settings: {}, window: { _ in XCTFail("Opened main") })
        XCTAssertEqual(model.settingsTab, .connections)
        XCTAssertTrue(model.showsSetup)
        var windows: [String] = []
        func openSessions() {
            SettingsMainAction.sessions.perform(on: model, existing: { nil }) { windows.append($0) }
        }
        openSessions()
        XCTAssertTrue(windows.isEmpty)
        XCTAssertTrue(model.showsSetup)
        XCTAssertEqual(model.selection, .today)
        await model.finishFirstRun(opening: .chat)
        await model.recap.openNow()
        XCTAssertTrue(model.recap.isOpen)
        openSessions()
        XCTAssertTrue(windows.isEmpty)
        XCTAssertEqual(model.selection, .chat)
        await model.recap.close()
        openSessions()
        XCTAssertEqual(windows, ["main"])
        XCTAssertEqual(model.selection, .sessions)
    }

    func testReviewInChatWaitsForSetupAndRecapThenOpensAnUnsentDraft() async throws {
        let client = PreviewCoreClient()
        try await client.acceptRiskNotice(version: 3)
        let model = AppModel(client: client, preferences: DisplayPreferences(defaults: TestDefaults.make()), userFirstName: "Sam")
        model.firstRun.step = .next
        model.selection = .inbox
        _ = try await client.library(.change(.enable))
        let store = model.settings.library
        await store.load()
        let app = try XCTUnwrap(store.status?.sources.first { $0.id == "app:gitlab" })
        store.query = "budget"
        func review() async {
            store.prepareDraft(for: app, using: model.prepareLibraryDraft)
            await store.draftTask?.value
        }

        XCTAssertTrue(model.showsSetup)
        await review()
        XCTAssertEqual(model.selection, .inbox)
        XCTAssertTrue(model.chat.composer.isEmpty)
        XCTAssertEqual(store.query, "budget")
        await model.finishFirstRun(opening: .inbox)
        XCTAssertFalse(model.showsSetup)
        await model.recap.openNow()
        XCTAssertTrue(model.recap.isOpen)
        await review()
        XCTAssertEqual(model.selection, .inbox)
        XCTAssertTrue(model.chat.composer.isEmpty)
        XCTAssertTrue(model.recap.isOpen)
        XCTAssertEqual(store.query, "budget")
        await model.recap.close()
        model.chat.composer = "Keep my draft"
        await review()
        XCTAssertEqual(model.chat.composer, "Keep my draft")
        XCTAssertEqual(model.selection, .inbox)
        model.chat.composer = ""
        await review()
        XCTAssertEqual(model.selection, .chat)
        XCTAssertTrue(model.chat.composer.contains("GitLab"))
        XCTAssertTrue(model.chat.composer.contains("budget"))
        XCTAssertNil(store.draftProblem)
        XCTAssertTrue(client.sentMessages.isEmpty)
    }

    func testReviewInChatRechecksTheMainPageAfterVerifyingAccess() async throws {
        let client = PreviewCoreClient()
        try await client.acceptRiskNotice(version: 3)
        let model = AppModel(client: client, preferences: DisplayPreferences(defaults: TestDefaults.make()), userFirstName: "Sam")
        await model.finishFirstRun(opening: .inbox)
        _ = try await client.library(.change(.enable))
        var duringRead: (@MainActor () async -> Void)?
        let store = LibraryStore { request in
            if request == .status { await duringRead?() }
            return try await client.library(request)
        }
        await store.load()
        let app = try XCTUnwrap(store.status?.sources.first { $0.id == "app:gitlab" })
        store.query = "budget"
        duringRead = { await model.runSetupAgain() }
        store.prepareDraft(for: app, using: model.prepareLibraryDraft)
        await store.draftTask?.value
        XCTAssertTrue(model.showsSetup)
        XCTAssertEqual(model.selection, .inbox)
        XCTAssertTrue(model.chat.composer.isEmpty)
        model.cancelSetupAgain()
        duringRead = { await model.recap.openNow() }
        store.prepareDraft(for: app, using: model.prepareLibraryDraft)
        await store.draftTask?.value
        XCTAssertTrue(model.recap.isOpen)
        XCTAssertEqual(model.selection, .inbox)
        XCTAssertTrue(model.chat.composer.isEmpty)
        XCTAssertTrue(client.sentMessages.isEmpty)
    }

    func testShowingTheControlsDoesNotEnableSearchOrStartAnAppLookup() async throws {
        let client = PreviewCoreClient()
        let model = AppModel(client: client, preferences: DisplayPreferences(defaults: TestDefaults.make()), userFirstName: "Sam")
        await model.settings.load()
        await model.settings.refreshAwareness()
        let store = model.settings.library
        await store.load()
        let requests = client.pluginsRequests
        let access = try XCTUnwrap(model.settings.awarenessStatus)
        let idle = try render(LibraryPanel(store: store, agentName: "Mira"), "off", dark: false, height: 240)
        _ = try render(AwarenessPanel(model: model).padding(), "activity", dark: false, height: 640)
        XCTAssertEqual(model.settings.awarenessStatus?.enabled, access.enabled)
        XCTAssertEqual(model.settings.awarenessStatus?.evidence?.reflectionEnabled, access.evidence?.reflectionEnabled)
        for action in [LibraryStore.Review.enable, .disable] {
            let sheet = LibraryConsentSheet(review: action, agentName: "Mira",
                cancel: { XCTFail("Unexpected cancel") }, confirm: { XCTFail("Unexpected confirmation") })
            _ = try render(sheet, action.id, dark: action == .disable, width: 490, height: action == .enable ? 440 : 300)
        }
        XCTAssertEqual(store.status?.enabled, false)
        XCTAssertNil(store.operation)
        store.requestToggle(true)
        XCTAssertEqual(store.review, .enable)
        XCTAssertNil(store.operation)
        store.confirm(.enable)
        await store.operation?.value
        await store.load()
        XCTAssertEqual(store.status?.enabled, true)
        let panel = LibraryPanel(store: store, expanded: true, agentName: "Mira",
                                 draft: { _ in XCTFail("Unexpected chat"); return false })
        _ = try render(panel, "coverage", dark: true, height: 1100)
        store.query = "budget"
        store.search()
        await store.searchTask?.value
        guard case .found(let result) = store.results else { return XCTFail("Missing results") }
        XCTAssertTrue(result.matches.contains { $0.kind == .file })
        let results = try render(LibraryPanel(store: store, agentName: "Mira"), "results", dark: false, height: 800)
        XCTAssertNotEqual(idle, results)
        XCTAssertEqual(client.pluginsRequests, requests)
        XCTAssertTrue(model.chat.composer.isEmpty)
        store.leave()
        XCTAssertEqual(store.results, .idle)
    }
}
