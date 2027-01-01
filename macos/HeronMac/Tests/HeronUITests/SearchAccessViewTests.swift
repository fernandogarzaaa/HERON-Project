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

    private func render<V: View>(_ view: V, _ name: String, dark: Bool, width: CGFloat = 670, height: CGFloat? = nil) throws -> Data {
        let theme = HeronTheme.resolve(theme: .dusk, accent: .system, isDark: dark)
        let page = view.environment(\.colorScheme, dark ? .dark : .light)
            .environment(\.heronTheme, theme).environment(\.heronSnapshotMode, true)
            .frame(width: width, height: height, alignment: .topLeading)
            .fixedSize(horizontal: false, vertical: height == nil).background(theme.surface)
        let measured = height ?? NSHostingView(rootView: page).fittingSize.height.rounded(.up)
        XCTAssertGreaterThan(measured, 90, name)
        let image = try Snapshot.renderHosted(page, size: CGSize(width: width, height: measured), dark: dark)
        let data = try Snapshot.pngData(image)
        if let path = ProcessInfo.processInfo.environment["HERON_PROOF_DIR"], !path.isEmpty {
            let folder = URL(fileURLWithPath: path, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try data.write(to: folder.appendingPathComponent("search-\(name).png"))
        }
        return data
    }

    func testAProjectSourceIsNotLabeledAsACopyableFileLocation() throws {
        for (kind, action) in [("history", "Copy source"), ("chat", "Copy source"), ("email", "Copy source"),
                               ("calendar", "Copy source"), ("file", "Copy location"), ("folder", "Copy location"),
                               ("document", "Copy location")] {
            let data = Data(#"""
            {"scope_revision":"sample","matches":[{"kind":"\#(kind)","title":"Budget","location":"Sample","excerpt":""}],"issues":[],"limited":false}
            """#.utf8)
            let page = try CoreWire.libraryResults(data)
            let row = LibraryResultRow(match: try XCTUnwrap(page.matches.first), openSessions: nil)
            XCTAssertEqual(row.copyLabel, action, kind)
        }
    }

    func testLeavingSessionsClearsTheFocusedSearchEvenBeforeTheOldViewDisappears() throws {
        let model = AppModel(client: PreviewCoreClient(), preferences: DisplayPreferences(defaults: TestDefaults.make()), userFirstName: "Sam")
        let results = try CoreWire.libraryResults(Data(#"""
        {"scope_revision":"sample","matches":[{"kind":"history","title":"Budget","location":"Codex","excerpt":"","updated_at":2,"session_ref":"selected"}],"issues":[],"limited":false}
        """#.utf8))
        model.inherit.focusLibraryResult(try XCTUnwrap(results.matches.first))
        model.selection = .sessions
        XCTAssertTrue(model.inherit.showingLibraryResult)
        model.selection = .today
        XCTAssertFalse(model.inherit.showingLibraryResult)
        model.selection = .sessions
        XCTAssertFalse(model.inherit.showingLibraryResult)
    }

    func testASessionFoundThroughSearchIdentifiesItsParentProjectOnScreen() async throws {
        let activity = Int(Date().timeIntervalSince1970) - 7200
        let matches = try CoreWire.libraryResults(Data(#"""
        {"scope_revision":"sample","matches":[{"kind":"history","title":"Prepare budget","location":"Codex · Forecast","excerpt":"","updated_at":\#(activity),"session_ref":"selected"}],"issues":[],"limited":false}
        """#.utf8))
        func project(_ name: String) async throws -> Data {
            let client = PreviewCoreClient()
            let model = AppModel(client: client, preferences: DisplayPreferences(defaults: TestDefaults.make()), userFirstName: "Sam")
            model.selection = .sessions
            await model.settings.load()
            let fixture = Data(#"""
            {"enabled":true,"days":14,"on_limit":"ask","tools":[{"id":"work","name":"Codex","present":true,"readable":true}],"sessions":[
                {"key":"work:1","tool":"Codex","title":"Prepare budget","folder":"/Projects/\#(name)/Forecast","branch":"review","model":"","stop":{"why":"finished"},"last_activity":\#(activity),"session_ref":"selected"}
            ]}
            """#.utf8)
            client.interceptInherit { request in
                guard case .sessions = request else { XCTFail("Unexpected continuation"); return nil }
                return fixture
            }
            model.inherit.focusLibraryResult(try XCTUnwrap(matches.matches.first))
            await model.inherit.load()
            XCTAssertEqual(model.inherit.sessions.map(\.folder), ["/Projects/\(name)/Forecast"])
            let image = try render(InheritView(model: model).padding(), "project-" + name.lowercased(),
                                   dark: false, width: 780, height: 435)
            XCTAssertEqual(model.inherit.sessions.map(\.folder), ["/Projects/\(name)/Forecast"])
            XCTAssertTrue(model.inherit.showingLibraryResult)
            return image
        }
        let north = try await project("North")
        let south = try await project("South")
        XCTAssertNotEqual(north, south, "A hover hint alone cannot distinguish these two projects.")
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
        let idle = try render(LibraryPanel(store: store, agentName: "Mira"), "off", dark: false)
        _ = try render(AwarenessPanel(model: model).padding(), "activity", dark: false)
        XCTAssertEqual(model.settings.awarenessStatus?.enabled, access.enabled)
        XCTAssertEqual(model.settings.awarenessStatus?.evidence?.reflectionEnabled, access.evidence?.reflectionEnabled)
        for action in [LibraryStore.Review.enable, .disable] {
            let sheet = LibraryConsentSheet(review: action, agentName: "Mira",
                cancel: { XCTFail("Unexpected cancel") }, confirm: { XCTFail("Unexpected confirmation") })
            _ = try render(sheet, action.id, dark: action == .disable, width: 490)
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
        _ = try render(panel, "coverage", dark: true)
        store.query = "budget"
        store.search()
        await store.searchTask?.value
        guard case .found(let result) = store.results else { return XCTFail("Missing results") }
        XCTAssertTrue(result.matches.contains { $0.kind == .file })
        let results = try render(LibraryPanel(store: store, agentName: "Mira"), "results", dark: false)
        XCTAssertNotEqual(idle, results)
        XCTAssertEqual(client.pluginsRequests, requests)
        XCTAssertTrue(model.chat.composer.isEmpty)
        store.leave()
        XCTAssertEqual(store.results, .idle)
    }
}
