import AppKit
import SwiftUI
import XCTest
import HeronCore
@testable import HeronUI

@MainActor
final class FeatureTourTests: XCTestCase {
    override func tearDown() {
        TestDefaults.removeAll()
        super.tearDown()
    }

    private func makeModel(_ client: PreviewCoreClient = PreviewCoreClient()) -> AppModel {
        AppModel(client: client, preferences: DisplayPreferences(defaults: TestDefaults.make()), userFirstName: "Sam")
    }

    func testEveryGoalCanBeReachedAndEachTopicLinksToItsControls() {
        let tour = FeatureTour(model: makeModel())
        var visited: Set<TourGoal> = []
        var current: TourGoal? = .ask
        XCTAssertNil(TourGoal.ask.previous)
        while let goal = current {
            guard visited.insert(goal).inserted else { return XCTFail("Navigation loop") }
            let page = tour.page(goal)
            XCTAssertFalse(page.links.isEmpty)
            XCTAssertEqual(Set(page.links).count, page.links.count)
            XCTAssertEqual(Set(page.readings.map(\.label)).count, page.readings.count)
            if let next = goal.next { XCTAssertEqual(next.previous, goal) }
            current = goal.next
        }
        XCTAssertEqual(visited, Set(TourGoal.allCases))
        XCTAssertEqual(tour.page(.permissions).links, [.settings(.permissions), .page(.inbox)])
        XCTAssertEqual(tour.page(.model).links, [.settings(.model), .settings(.usage)])
        XCTAssertEqual(tour.page(.accounts).links, [.settings(.connections)])
        XCTAssertEqual(tour.page(.files).links, [.settings(.connections)])
        XCTAssertEqual(tour.page(.history).links, [.page(.sessions), .page(.memory)])
        XCTAssertEqual(tour.page(.teach).links, [.page(.shown), .page(.evolution)])
        XCTAssertEqual(tour.page(.suggestions).links, [.settings(.connections), .page(.inbox)])
        XCTAssertEqual(tour.page(.voice).links, [.settings(.voice), .settings(.agentLink)])
        XCTAssertEqual(tour.page(.phone).links, [.settings(.phone)])
    }

    func testTourNamesTheUsersBotAndShowsEachNewDestination() async throws {
        let client = PreviewCoreClient()
        let model = makeModel(client)
        model.firstRun.botName = "Juno"
        let tour = FeatureTour(model: model)
        XCTAssertTrue(tour.page(.permissions).heading.contains("Juno"))
        XCTAssertEqual(tour.page(.appearance).readings.map(\.value), ["Juno"])
        XCTAssertEqual(tour.page(.apps).links, [.page(.plugins), .settings(.connections)])
        XCTAssertEqual(tour.page(.review).links, [.page(.activity), .page(.debugger)])
        XCTAssertEqual(tour.page(.practice).links, [.page(.practice), .settings(.voice)])
        try await client.acceptRiskNotice(version: 3)
        await model.finishFirstRun(opening: .chat)
        model.persona.receive(try await client.setPersona(name: "Mira", text: nil))
        XCTAssertTrue(tour.page(.ask).choice.contains("Mira"))
        XCTAssertTrue(tour.page(.memory).choice.contains("Mira"))
        XCTAssertTrue(tour.page(.teach).heading.contains("Mira"))
        XCTAssertEqual(tour.page(.appearance).readings.map(\.value), ["Mira"])
    }

    func testMemoryTourNamesTheAutomaticChoiceAndLimitsReviewToLoadedRows() {
        let page = FeatureTour(model: makeModel()).page(.memory)
        XCTAssertTrue(page.links.contains(.settings(.general)))
        XCTAssertTrue(page.choice.contains("Learn about me from conversations"))
        XCTAssertTrue(page.boundary.contains("existing memories"))
        XCTAssertTrue(page.readings.contains(TourReading("Learn about me from conversations", nil)))
        XCTAssertTrue(page.readings.contains(TourReading("To review in loaded memories", nil)))
    }

    func testMemoryChoiceIsReadBackAcrossWindowsWithoutChangingFolderAwareness() async throws {
        let client = PreviewCoreClient()
        let model = makeModel(client)
        let tour = FeatureTour(model: model)
        await model.settings.load()
        let original = try XCTUnwrap(model.settings.automaticMemory)
        let awareness = model.settings.settings?.awareness
        await model.settings.setAutomaticMemory(!original)
        XCTAssertEqual(tour.page(.memory).readings.first?.value, original ? "Off" : "On")
        XCTAssertNil(model.settings.memoryIssue)
        let next = makeModel(client)
        await next.settings.load()
        XCTAssertEqual(next.settings.automaticMemory, !original)
        XCTAssertEqual(next.settings.settings?.awareness, awareness)
        await next.settings.setAutomaticMemory(original)
        await model.settings.reloadSettings()
        XCTAssertEqual(model.settings.automaticMemory, original)
    }

    func testUnconfirmedMemoryChangeShowsUnknownAndRecoversOnReload() async throws {
        let client = PreviewCoreClient()
        let model = makeModel(client)
        await model.settings.load()
        let original = try XCTUnwrap(model.settings.automaticMemory)
        client.failNextSettingsRead(with: .failed("Unavailable"))
        await model.settings.setAutomaticMemory(!original)
        XCTAssertNotNil(model.settings.memoryIssue)
        XCTAssertNil(model.settings.automaticMemory)
        XCTAssertNil(FeatureTour(model: model).page(.memory).readings.first?.value)
        await model.settings.reloadSettings()
        XCTAssertEqual(model.settings.automaticMemory, !original)
        XCTAssertNil(model.settings.memoryIssue)
    }

    func testAChangedAwarenessSettingNeedsARefreshBeforeTheTourUsesIt() async throws {
        let client = PreviewCoreClient()
        let model = makeModel(client)
        var current = ProactivitySettings(level: "off")
        current.settingsRevision = "first"
        client.seedOffers([], settings: current)
        await model.settings.load()
        await model.settings.refreshAwareness()
        let tour = FeatureTour(model: model)
        let status = try XCTUnwrap(model.settings.awarenessStatus)
        XCTAssertNotNil(tour.page(.suggestions).readings.last?.value)
        current.settingsRevision = "external"
        client.seedOffers([], settings: current)
        await model.settings.setAwareness(!status.enabled)
        XCTAssertNotNil(model.settings.awarenessIssue)
        XCTAssertNil(tour.page(.suggestions).readings.last?.value)
        await model.settings.refreshAwareness()
        XCTAssertEqual(tour.page(.suggestions).readings.last?.value, status.enabled ? "On" : "Off")
    }

    func testMissingFailedAndExplicitlyOffAreDistinct() async throws {
        let client = PreviewCoreClient()
        let model = makeModel(client)
        let tour = FeatureTour(model: model)
        for goal in [TourGoal.accounts, .model, .history, .files, .voice, .phone, .suggestions, .schedules, .permissions, .reminders] {
            XCTAssertTrue(tour.page(goal).readings.allSatisfy { $0.value == nil }, goal.title)
        }
        try await client.setAwareness(true)
        try await client.setSwitchAccounts(false)
        _ = try await client.setSpending(SpendingChange(day: nil, month: 18))
        client.seedOffers([], settings: ProactivitySettings(level: "off", sources: [.calendar]))
        await model.settings.load()
        await model.offers.load()
        XCTAssertEqual(tour.page(.suggestions).readings.map(\.value), ["Off", "On"])
        XCTAssertEqual(tour.page(.model).readings.map(\.value), ["Off", "No limit", "$18.00"])
        await model.offers.setOn(true)
        await model.settings.setAwareness(false)
        XCTAssertEqual(tour.page(.suggestions).readings.map(\.value), ["On", "Off"])
        client.failNextSettingsRead(with: .failed("Unavailable"))
        await model.settings.load()
        XCTAssertEqual(tour.page(.suggestions).readings.map(\.value), ["On", nil])
        XCTAssertTrue(tour.page(.model).readings.allSatisfy { $0.value == nil })
        XCTAssertTrue(tour.page(.files).readings.allSatisfy { $0.value == nil })
    }

    func testUnrestrictedOverrideAndStandardModeAreShownSeparately() async throws {
        let client = PreviewCoreClient()
        let model = makeModel(client)
        try await client.setMode(.ask)
        try await client.setUnrestricted(true)
        await model.settings.load()
        let tour = FeatureTour(model: model)
        XCTAssertEqual(tour.page(.permissions).readings.map(\.value), ["Ask first", "On"])
        await model.settings.setMode(.readonly)
        XCTAssertEqual(tour.page(.permissions).readings.map(\.value), ["Read only", "Off"])
    }

    func testAppTourChecksIndividualNeverChoicesBeforeCountingAutomaticReaders() async throws {
        let client = PreviewCoreClient()
        let model = makeModel(client)
        let tour = FeatureTour(model: model)
        _ = try await client.plugins(.appLookups("notion", true))
        for (tool, choice, expected) in [("create_page", "never", "1"), ("search", "never", "0"), ("search", "ask", "1")] {
            _ = try await client.plugins(.appTool("notion", tool: tool, setting: choice))
            await model.plugins.load()
            XCTAssertEqual(tour.page(.apps).readings.map(\.value), ["1", expected])
        }
    }

    func testAppTourSeparatesSavedAppsFromActiveAutomaticLookups() async throws {
        let client = PreviewCoreClient()
        let model = makeModel(client)
        let tour = FeatureTour(model: model)
        _ = try await client.plugins(.appLookups("notion", true))
        for enabled in [false, true] {
            _ = try await client.plugins(.appEnabled("notion", enabled))
            await model.plugins.load()
            XCTAssertEqual(tour.page(.apps).readings.map(\.value), ["1", enabled ? "1" : "0"])
        }
        _ = try await client.plugins(.disconnect("notion"))
        await model.plugins.load()
        XCTAssertEqual(tour.page(.apps).readings.map(\.value), ["0", "0"])
    }

    func testSessionLinkWaitsForTheSameSaveAsSettings() async throws {
        let client = PreviewCoreClient()
        let model = makeModel(client)
        try await client.acceptRiskNotice(version: 3)
        await model.finishFirstRun(opening: .chat)
        let link = TourLink.page(.sessions)
        XCTAssertNil(link.unavailableReason(in: model))
        defer { client.interceptInherit(nil) }
        client.interceptInherit { request in
            guard case .set = request else { return nil }
            await MainActor.run {
                XCTAssertTrue(model.inherit.busy)
                XCTAssertNotNil(model.sessionNavigationIssue)
                XCTAssertEqual(link.unavailableReason(in: model), model.sessionNavigationIssue)
                XCTAssertNil(TourLink.settings(.connections).unavailableReason(in: model))
            }
            return Data("{}".utf8)
        }
        await model.inherit.setAsksFirst(true)
        XCTAssertNil(model.inherit.error)
        XCTAssertNil(link.unavailableReason(in: model))
    }

    func testAppTourCountsSavedConnectionsEvenWhenThePluginSearchHidesThem() async throws {
        let client = PreviewCoreClient()
        let model = makeModel(client)
        _ = try await client.plugins(.appLookups("notion", true))
        await model.plugins.load()
        model.plugins.search = "unrelated"
        XCTAssertTrue(model.plugins.connected.isEmpty)
        let requests = client.pluginsRequests
        let page = FeatureTour(model: model).page(.apps)
        XCTAssertEqual(page.readings.map(\.value), ["1", "1"])
        XCTAssertEqual(model.plugins.search, "unrelated")
        XCTAssertEqual(client.pluginsRequests, requests)
    }

    func testTheTourDistinguishesLocalSearchFromTheProfileWithoutStartingAScan() async throws {
        let client = PreviewCoreClient()
        let model = makeModel(client)
        let tour = FeatureTour(model: model)
        await model.settings.load()
        let library = model.settings.library
        let page = tour.page(.files)
        XCTAssertTrue(page.choice.contains("Search across this Mac and connected accounts"))
        XCTAssertTrue(page.boundary.contains("system profile"))
        XCTAssertEqual(page.readings.map(\.label), ["Your files", "This Mac", "Mac-wide search"])
        XCTAssertNil(library.status)
        await library.load()
        XCTAssertEqual(tour.page(.files).readings.last?.value, "Off")
        _ = try await client.library(.change(.enable))
        await library.load()
        XCTAssertEqual(tour.page(.files).readings.last?.value, "On")
        library.leave()
        XCTAssertNil(tour.page(.files).readings.last?.value)
    }

    func testLegacyWorkShowsWhatCanStartBeforeApprovalAndHowToStopIt() async throws {
        let client = PreviewCoreClient()
        let model = makeModel(client)
        let tour = FeatureTour(model: model)
        for (level, enabled, action) in [("takeover", true, "start work automatically"),
                                         ("prepare", false, "prepare work automatically"),
                                         ("suggest", true, "suggest work for approval")] {
            try await client.setAwareness(enabled)
            client.seedOffers([], settings: ProactivitySettings(level: level))
            await model.settings.load()
            await model.offers.load()
            let page = tour.page(.suggestions)
            XCTAssertEqual(page.readings.first, TourReading("Legacy work", "On"))
            XCTAssertTrue(page.choice.contains(action))
            XCTAssertTrue(page.choice.contains(enabled ? "Awareness is on" : "paused because Awareness is off"))
            XCTAssertTrue(page.choice.contains("turn off Legacy work"))
            XCTAssertFalse(page.choice.contains("Bring me tasks to approve"))
        }
        await model.offers.set(.calendar, true)
        let updated = tour.page(.suggestions)
        XCTAssertEqual(updated.readings.first, TourReading("Bring me tasks to approve", "On"))
        XCTAssertFalse(updated.choice.contains("Legacy work"))
    }

    func testFileTourExplainsHowToCheckAccessAfterLeavingConnections() async throws {
        let client = PreviewCoreClient()
        let model = makeModel(client)
        let tour = FeatureTour(model: model)
        await model.settings.load()
        let library = model.settings.library
        await library.load()
        XCTAssertTrue(tour.page(.files).choice.contains("turn on Search across this Mac"))
        _ = try await client.library(.change(.enable))
        await library.load()
        XCTAssertTrue(tour.page(.files).choice.contains("turn off Search across this Mac"))
        library.leave()
        let before = client.filesRequests
        let page = tour.page(.files)
        XCTAssertNil(page.readings.last?.value)
        XCTAssertTrue(page.choice.contains("In Connectors, check Search across this Mac"))
        XCTAssertEqual(client.filesRequests, before)
    }

    func testReadingEveryPageLeavesConsentDraftsAndSourcesAlone() async throws {
        let client = PreviewCoreClient()
        let model = makeModel(client)
        model.firstRun.step = .next
        model.chat.composer = "Saved draft"
        client.seedOAuthAccounts(.google, [OAuthAccount(id: "private-id", label: "private@example.com")])
        client.interceptInherit { _ in XCTFail("Viewing the tour scanned AI sessions"); return nil }
        client.interceptShow { _ in XCTFail("Viewing the tour accessed recordings"); return nil }
        await model.settings.load()
        let settings = try await client.settings()
        let grants = try await client.grants()
        let offers = try await client.proactivity()
        let tour = FeatureTour(model: model)
        let readings = TourGoal.allCases.flatMap { tour.page($0).readings }.compactMap(\.value)
        XCTAssertEqual(tour.page(.accounts).readings.first?.value, "Connected")
        XCTAssertFalse(readings.contains { $0.contains("@") || $0.contains("private-id") })
        XCTAssertEqual(tour.page(.files).readings.map(\.value), ["Not connected", "Not connected", nil])
        XCTAssertNil(model.inherit.found)
        XCTAssertFalse(model.inherit.isAsking)
        XCTAssertFalse(model.show.isShowing)
        XCTAssertFalse(model.firstRun.isFinished)
        XCTAssertEqual(model.firstRun.step, .next)
        XCTAssertEqual(model.chat.composer, "Saved draft")
        XCTAssertTrue(client.oauthStartRequests.isEmpty)
        XCTAssertTrue(client.sourceRequests.isEmpty)
        let unchanged = try await client.settings()
        let remaining = try await client.grants()
        let after = try await client.proactivity()
        XCTAssertEqual(unchanged, settings)
        XCTAssertEqual(remaining, grants)
        XCTAssertEqual(after, offers)
    }

    func testSessionDiscoveryReflectsOnlyTheLastSuccessfulRead() async {
        let client = PreviewCoreClient()
        let model = makeModel(client)
        let tour = FeatureTour(model: model)
        XCTAssertEqual(tour.page(.history).readings.map(\.value), [nil, nil])
        await model.inherit.load()
        XCTAssertEqual(tour.page(.history).readings.map(\.value), ["Off", "Off"])
        client.interceptInherit { _ in Data(#"{"enabled":true,"days":14,"on_limit":"ask","tools":[],"sessions":[]}"#.utf8) }
        await model.inherit.load()
        XCTAssertEqual(tour.page(.history).readings.map(\.value), ["On", "On"])
        client.interceptInherit { _ in throw CoreError.failed("Unavailable") }
        await model.inherit.load()
        XCTAssertEqual(tour.page(.history).readings.map(\.value), [nil, nil])
    }

    func testControlLinksSelectTheRequestedTabAndNeverBypassSetup() {
        let model = makeModel()
        var tabs: [SettingsTab] = []
        let page = TourLink.page(.sessions)
        model.firstRun.step = .risks
        page.open(on: model, window: { _ in XCTFail("Skipped the risk notice") })
        XCTAssertEqual(model.firstRun.step, .risks)
        model.firstRun.step = .next
        XCTAssertEqual(page.actionTitle(in: model), "Finish setup and open Coding tools")
        for tab in [SettingsTab.connections, .permissions, .voice, .usage] {
            model.settingsOverSetup = false
            TourLink.settings(tab).open(on: model, window: { _ in XCTFail("Opened the main window") })
            if model.settingsOverSetup { tabs.append(model.settingsTab) }
        }
        XCTAssertEqual(tabs, [.connections, .permissions, .voice, .usage])
        XCTAssertTrue(model.showsSetup)
        XCTAssertEqual(model.firstRun.step, .next)
        XCTAssertFalse(model.firstRun.isFinished)
    }

    func testFinishingSetupInDebuggerLoadsTheSelectedPage() async throws {
        let client = PreviewCoreClient()
        let model = makeModel(client)
        try await client.acceptRiskNotice(version: 3)
        await model.finishFirstRun(opening: .debugger)
        XCTAssertEqual(model.selection, .debugger)
        XCTAssertEqual(model.debugger.loadState, .loaded)
        await model.recap.openNow()
        XCTAssertTrue(model.recap.isOpen)
        let link = TourLink.page(.sessions)
        XCTAssertNotNil(link.unavailableReason(in: model))
        link.open(on: model, window: { _ in XCTFail("Covered by recap") })
        XCTAssertEqual(model.selection, .debugger)
        XCTAssertNil(TourLink.settings(.connections).unavailableReason(in: model))
    }

    func testMainWindowLinksPreserveTheCurrentDraft() async throws {
        let client = PreviewCoreClient()
        let model = makeModel(client)
        try await client.acceptRiskNotice(version: 3)
        await model.finishFirstRun(opening: .chat)
        model.chat.composer = "Keep this question"
        var opened: [String] = []
        SettingsMainAction.tour(.memory).perform(on: model, existing: { nil }) { opened.append($0) }
        XCTAssertEqual(opened, ["main"])
        XCTAssertEqual(model.selection, .memory)
        XCTAssertEqual(model.chat.composer, "Keep this question")
    }

    func testHostedTourShowsUniqueGoalsWithoutStartingAConnection() async throws {
        let client = PreviewCoreClient()
        let model = makeModel(client)
        model.firstRun.step = .next
        model.firstRun.botName = "Mira"
        model.chat.composer = "Keep my draft"
        await model.settings.load()
        let before = try await client.settings()
        let goals: [TourGoal] = [.ask, .accounts, .apps, .suggestions, .phone]
        let output = ProcessInfo.processInfo.environment["HERON_PROOF_DIR"].flatMap { path in
            path.isEmpty ? nil : URL(fileURLWithPath: path, isDirectory: true)
        }
        if let output { try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true) }
        var images = Set<Data>()
        for goal in output == nil ? goals : TourGoal.allCases {
            let dark = [.accounts, .suggestions, .permissions, .practice, .history, .review].contains(goal)
            let theme = HeronTheme.resolve(theme: .dusk, accent: .system, isDark: dark)
            let view = FeatureTourView(model: model, start: goal) { _ in XCTFail("Rendering opened a control") }
                .environment(\.colorScheme, dark ? .dark : .light).environment(\.heronTheme, theme)
                .environment(\.heronSnapshotMode, true).environment(\.heronFlatScroll, false)
            let size = CGSize(width: 744, height: 510)
            let image = try Snapshot.renderHosted(view, size: size, dark: dark)
            let data = try Snapshot.pngData(image)
            XCTAssertTrue(images.insert(data).inserted, goal.title)
            if let output { try data.write(to: output.appendingPathComponent("tour-\(goal).png")) }
        }
        let after = try await client.settings()
        XCTAssertEqual(before, after)
        XCTAssertEqual(model.chat.composer, "Keep my draft")
        XCTAssertTrue(client.sourceRequests.isEmpty)
        XCTAssertTrue(client.oauthStartRequests.isEmpty)
        XCTAssertNil(model.inherit.found)
        XCTAssertTrue(model.showsSetup)
    }

    func testReturnAdvancesOrFinishesAndEscapeSkipsWithoutOpeningControls() throws {
        let model = makeModel()
        model.firstRun.step = .next
        for start in [TourGoal.ask, .voice, .phone] {
            var dismissed: [TourLink?] = []
            let content = FeatureTourView(model: model, start: start) { dismissed.append($0) }
            let hosted = Snapshot.makeHosted(content, size: CGSize(width: 744, height: 510))
            Snapshot.settle(hosted.view)
            func press(_ key: String, _ code: UInt16) throws {
                let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                    timestamp: 0, windowNumber: hosted.window.windowNumber, context: nil, characters: key,
                    charactersIgnoringModifiers: key, isARepeat: false, keyCode: code))
                _ = hosted.window.performKeyEquivalent(with: event)
                Snapshot.settle(hosted.view)
            }
            try press("\r", 36)
            if start == .ask {
                XCTAssertTrue(dismissed.isEmpty)
                try press("\u{1b}", 53)
            } else if start == .voice {
                XCTAssertTrue(dismissed.isEmpty)
                try press("\r", 36)
            }
            XCTAssertEqual(dismissed, [nil])
            XCTAssertEqual(model.firstRun.step, .next)
            XCTAssertTrue(model.showsSetup)
        }
    }
}
