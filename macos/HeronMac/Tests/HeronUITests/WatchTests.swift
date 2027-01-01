import XCTest
import HeronCore
@testable import HeronUI

@MainActor
final class WatchTests: XCTestCase {
    /// A Mac in a test: what is in front, and the words in it.
    private final class FakeProbe: WatchProbe, @unchecked Sendable {
        private let lock = NSLock()
        private var window: FrontWindow?
        private var reads = 0
        private var requests: [Bool] = []
        /// Shown instead once the words have been read.
        private var afterRead: FrontWindow?
        let canReadTitles = true
        let canReadScreen = false
        let canReadKeys = true
        private var keys = ""
        private var on = false
        var isListening: Bool { lock.withLock { on } }
        func type(_ text: String) { lock.withLock { if on { keys += text } } }
        func listen(_ on: Bool) { lock.withLock { self.on = on; if !on { keys = "" } } }
        func typed(into pid: Int32) -> String { lock.withLock { defer { keys = "" }; return keys } }

        func show(_ w: FrontWindow?, afterRead next: FrontWindow? = nil) { lock.withLock { window = w; afterRead = next } }
        var wordReads: Int { lock.withLock { reads } }
        var asked: [Bool] { lock.withLock { requests } }
        func requestAccess(screen: Bool, keys: Bool) { lock.withLock { requests.append(screen) } }
        func front() async -> FrontWindow? { lock.withLock { window } }
        func words(in window: FrontWindow) async -> String? {
            lock.withLock {
                reads += 1
                if let next = afterRead { self.window = next }
                return "words of \(window.title)"
            }
        }
    }

    private let sheet = FrontWindow(app: "Numbers", bundle: "com.apple.Numbers", title: "Invoices")
    private let mail = FrontWindow(app: "Mail", bundle: "com.apple.mail", title: "Inbox")

    func testMacIgnoresSavedSwitchesAndKeepsHistoryUntilForget() async throws {
        defer { TestDefaults.removeAll() }
        let client = PreviewCoreClient()
        let excluded = ["com.example.diary"]
        _ = try await client.setWatching(WatchChange(apps: true, screen: true, keys: true, exclude: excluded))
        try await client.sendVisits([WatchVisit(start: 10, end: 15, app: "Example", bundle: "com.example.app", title: "Notes")])
        let model = AppModel(client: client, preferences: DisplayPreferences(defaults: TestDefaults.make()), userFirstName: "Sam")
        await model.watch.load()

        XCTAssertEqual(model.watch.settings?.isOn, false)
        XCTAssertEqual(model.watch.settings, WatchSettings(exclude: excluded, held: 1))

        let edited = excluded + ["com.example.other"]
        await model.watch.setExcluded(edited)
        XCTAssertEqual(model.watch.settings, WatchSettings(exclude: edited, held: 1))
        let saved = try await client.watching()
        XCTAssertEqual(saved.exclude, edited)
        XCTAssertEqual(saved.held, 1)

        await model.watch.forget()
        XCTAssertEqual(model.watch.settings, WatchSettings(exclude: edited))
        let afterForget = try await client.watching()
        XCTAssertEqual(afterForget, WatchSettings(exclude: edited))
    }

    func testQuickHeronSkipsTheSelectionAfterAnUnconfirmedExclusionChange() async throws {
        defer { TestDefaults.removeAll() }
        let client = PreviewCoreClient()
        let model = AppModel(client: client, preferences: DisplayPreferences(defaults: TestDefaults.make()), userFirstName: "Sam")
        let first = ["test.diary"]
        let updated = first + ["test.mail"]
        await model.watch.setExcluded(first)
        XCTAssertEqual(model.quick.excluded(), first)
        client.failNextWatchChange(with: .failed("Could not save that change."))
        await model.watch.setExcluded(updated)
        XCTAssertNotNil(model.watch.error)
        XCTAssertEqual(model.watch.settings?.exclude, first)
        XCTAssertNil(model.quick.excluded())
        await model.watch.setExcluded(updated)
        XCTAssertNil(model.watch.error)
        XCTAssertEqual(model.quick.excluded(), updated)
    }

    func testMacCannotOfferOrResumeWatching() async throws {
        defer { TestDefaults.removeAll() }
        let client = PreviewCoreClient()
        let model = AppModel(client: client, preferences: DisplayPreferences(defaults: TestDefaults.make()), userFirstName: "Sam")
        await model.watch.load()
        let fresh = try await client.watching()
        XCTAssertEqual(fresh, WatchSettings())
        let paused = try await client.setWatching(WatchChange(apps: true, pause: .untilResumed))
        await model.watch.load()
        XCTAssertEqual(model.watch.settings, WatchSettings())
        let saved = try await client.watching()
        XCTAssertEqual(saved, paused)
    }

    func testLooksBecomeVisits() async {
        let probe = FakeProbe(), watcher = Watcher(probe: probe)
        let on = WatchSettings(apps: true)
        probe.show(sheet)
        await watcher.look(on, now: 100)
        await watcher.look(on, now: 105)
        probe.show(mail)
        await watcher.look(on, now: 110)
        await watcher.look(on, now: 115)
        let first = await watcher.take()
        XCTAssertEqual(first, [WatchVisit(start: 100, end: 110, app: "Numbers", bundle: "com.apple.Numbers", title: "Invoices"),
                               WatchVisit(start: 110, end: 115, app: "Mail", bundle: "com.apple.mail", title: "Inbox")])
        await watcher.look(on, now: 120)
        let second = await watcher.take()
        XCTAssertEqual(second.map(\.start), [115], "the window still in front goes on where it was")
        XCTAssertEqual(probe.wordReads, 0, "the screen has its own switch")
    }

    func testNothingIsReadWhileOffPausedOrExcluded() async {
        let probe = FakeProbe(), watcher = Watcher(probe: probe)
        let on = WatchSettings(apps: true, screen: true, exclude: ["com.example.diary"])
        let cases: [(WatchSettings, FrontWindow?)] = [
            (WatchSettings(), sheet), (WatchSettings(apps: true, screen: true, paused: true), sheet), (on, nil),
            (on, FrontWindow(app: "1Password", bundle: "com.1password.1password", title: "Vault")),
            (on, FrontWindow(app: "Diary", bundle: "com.example.Diary", title: "Monday")),
            (on, FrontWindow(app: "Safari", bundle: "com.apple.Safari", title: "News, Private Browsing")),
        ]
        for (i, (settings, window)) in cases.enumerated() {
            probe.show(window)
            await watcher.look(settings, now: 1_000 * (i + 1))
            await watcher.look(settings, now: 1_000 * (i + 1) + 5)
        }
        let seen = await watcher.take()
        XCTAssertEqual(seen, [])
        XCTAssertEqual(probe.wordReads, 0)
    }

    func testWordsAreKeptOnlyForTheWindowTheyCameFrom() async {
        let probe = FakeProbe(), watcher = Watcher(probe: probe)
        let on = WatchSettings(apps: true, screen: true)
        probe.show(sheet)
        await watcher.look(on, now: 100)
        await watcher.look(on, now: 105)
        XCTAssertEqual(probe.wordReads, 1, "not on every look")
        let kept = await watcher.take()
        XCTAssertEqual(kept.first?.text, "words of Invoices")
        probe.show(sheet, afterRead: mail)
        await watcher.look(on, now: 140)
        await watcher.look(on, now: 145)
        let dropped = await watcher.take()
        XCTAssertTrue(dropped.allSatisfy { $0.text.isEmpty }, "the window changed while it was read")
        probe.show(FrontWindow(app: "Safari", bundle: "com.apple.Safari", title: ""))
        await watcher.look(on, now: 300)
        XCTAssertEqual(probe.wordReads, 2, "a window without a title may be a private one")
    }

    func testTypingInATerminalIsNeverHeard() async {
        for bundle in ["com.apple.Terminal", "com.microsoft.VSCode", "com.apple.ScreenSharing", "com.jetbrains.pycharm"] {
            let probe = FakeProbe(), watcher = Watcher(probe: probe)
            let on = WatchSettings(apps: true, keys: true)
            probe.show(FrontWindow(app: "App", bundle: bundle, title: "Window"))
            await watcher.look(on, now: 100)
            XCTAssertFalse(probe.isListening, bundle)
            probe.type("hunter2")
            await watcher.look(on, now: 105)
            let seen = await watcher.take()
            XCTAssertEqual(seen.map(\.typed), [""], "the visit is kept, without what was typed")
        }
    }

    func testTypingCountsOnlyWhileOneAllowedWindowStaysInFront() async {
        let probe = FakeProbe(), watcher = Watcher(probe: probe)
        let on = WatchSettings(keys: true)
        probe.show(sheet)
        await watcher.look(on, now: 100)
        probe.type("harbor")
        await watcher.look(on, now: 105)
        probe.type("lost")
        probe.show(mail)
        await watcher.look(on, now: 110)
        let seen = await watcher.take()
        XCTAssertEqual(seen.map(\.typed), ["harbor"], "what was typed around a change of window belongs to neither")
        probe.show(FrontWindow(app: "1Password", bundle: "com.1password.1password", title: "Vault"))
        await watcher.look(on, now: 115)
        XCTAssertFalse(probe.isListening)
        probe.show(FrontWindow(app: "Safari", bundle: "com.apple.Safari", title: ""))
        await watcher.look(on, now: 120)
        XCTAssertFalse(probe.isListening, "a window without a title may be a private one")
        probe.show(sheet)
        await watcher.look(WatchSettings(apps: true), now: 125)
        XCTAssertFalse(probe.isListening, "typing has its own switch")
    }

    func testChangingExclusionsLeavesAnOldCoresPermissionAndPauseAlone() async throws {
        defer { TestDefaults.removeAll() }
        let client = PreviewCoreClient()
        let model = AppModel(client: client, preferences: DisplayPreferences(defaults: TestDefaults.make()), userFirstName: "Sam")
        _ = try await client.setWatching(WatchChange(screen: true, keys: true, pause: .untilResumed))
        await model.watch.load()
        await model.watch.setExcluded(["test.private"])
        XCTAssertEqual(model.watch.settings, WatchSettings(exclude: ["test.private"]))
        let old = try await client.watching()
        XCTAssertTrue(old.paused && old.screen && old.keys)
        XCTAssertEqual(old.exclude, ["test.private"])
        await model.watch.forget()
        XCTAssertEqual(model.watch.settings, WatchSettings(exclude: ["test.private"]))
    }

    func testEarlierSettingsNeverStartAPermissionRequestOrReadAWindow() async throws {
        defer { TestDefaults.removeAll() }
        let client = PreviewCoreClient()
        _ = try await client.setWatching(WatchChange(apps: true, screen: true, keys: true))
        let model = AppModel(client: client, preferences: DisplayPreferences(defaults: TestDefaults.make()), userFirstName: "Sam")
        await model.watch.load()
        let probe = FakeProbe()
        probe.show(sheet)
        let watcher = Watcher(probe: probe)
        let settings = try XCTUnwrap(model.watch.settings)
        await watcher.look(settings, now: 100)
        await watcher.look(settings, now: 105)
        let visits = await watcher.take()
        XCTAssertTrue(visits.isEmpty)
        XCTAssertTrue(probe.asked.isEmpty)
        XCTAssertFalse(probe.isListening)
        XCTAssertEqual(probe.wordReads, 0)
    }

    func testTheMenuBarSaysHeronIsWatching() {
        XCTAssertEqual(MenuBarIcon.image(waiting: false, watching: true).accessibilityDescription, "Heron, watching this Mac")
    }
}
