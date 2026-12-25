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

    func testASwitchExplainsItselfBeforeItTurnsOnAndForgetTurnsAllOff() async {
        let client = PreviewCoreClient(), probe = FakeProbe()
        let store = WatchStore(client: client, probe: probe)
        await store.load()
        await store.set(.screen, true)
        XCTAssertEqual(store.asking, .screen)
        XCTAssertFalse(store.isOn)
        store.cancel()
        XCTAssertFalse(store.isOn)
        XCTAssertEqual(probe.asked, [])
        await store.set(.screen, true)
        await store.confirm()
        XCTAssertTrue(store.isWatching)
        XCTAssertEqual(probe.asked, [true])
        XCTAssertTrue(store.missingScreen)
        await store.pause(.untilResumed)
        XCTAssertFalse(store.isWatching)
        await store.pause(.resume)
        XCTAssertTrue(store.isWatching)
        store.isHeronPaused = { true }
        XCTAssertFalse(store.isWatching)
        await store.forget()
        XCTAssertFalse(store.isOn)
    }

    func testConsentSaysWhatLeavesTheMac() {
        XCTAssertTrue(WatchStore.consent(.apps).contains { $0.contains("go to your model provider") })
        XCTAssertTrue(WatchStore.consent(.screen).contains { $0.contains("not sent to your model provider") })
        XCTAssertTrue(WatchStore.consent(.keys).contains { $0.contains("not sent to your model provider") })
    }

    func testTheMenuBarSaysHeronIsWatching() {
        XCTAssertEqual(MenuBarIcon.image(waiting: false, watching: true).accessibilityDescription, "Heron, watching this Mac")
    }
}
