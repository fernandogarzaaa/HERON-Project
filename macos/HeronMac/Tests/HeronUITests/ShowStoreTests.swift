import XCTest
import HeronCore
@testable import HeronUI

@MainActor
final class ShowStoreTests: XCTestCase {
    override func tearDown() {
        TestDefaults.removeAll()
        super.tearDown()
    }

    /// Hears what the test puts on its tape.
    private final class FakeProbe: ShowProbe, @unchecked Sendable {
        private let lock = NSLock()
        private var tape = ShowTape()
        private var allowed = true
        private var asked = 0
        private var paused = false
        private var gone = false

        var prompts: Int { lock.withLock { asked } }
        var isPaused: Bool { lock.withLock { paused } }
        func allow(_ on: Bool) { lock.withLock { allowed = on } }
        func click(_ name: String) {
            lock.withLock { tape.click(ShownSpot(window: FrontWindow(app: "Mail", bundle: "com.apple.mail", title: "Inbox"), name: name)) }
        }

        var canSee: Bool { lock.withLock { allowed } }
        var canHear: Bool { true }
        func requestAccess() { lock.withLock { asked += 1 } }
        func start(limits: ShowLimits) -> Bool { lock.withLock { tape = ShowTape(limits: limits); return true } }
        func pause(_ on: Bool) { lock.withLock { paused = on } }
        func progress() -> ShowProgress { lock.withLock { ShowProgress(status: tape.status, end: gone ? .away : nil) } }
        func leave() { lock.withLock { gone = true } }
        func stop() -> [ShownAction] { lock.withLock { let out = tape.actions; tape = ShowTape(); return out } }
    }

    /// A core that goes through the stages, and can be told to fail once.
    private final class FakeCore: @unchecked Sendable {
        private let lock = NSLock()
        private var seen: [ShowRequest] = []
        private var fails = false
        private var lines: [Int] = [], plan: String?, practice = "none", learned = false, revision = 0

        var requests: [ShowRequest] { lock.withLock { seen } }
        func failNext() { lock.withLock { fails = true } }
        /// Another screen took out a line.
        func change() { lock.withLock { lines.removeLast(); revision += 1 } }
        private func check(_ seen: String?) throws {
            guard seen == "v\(revision)" else { throw CoreError.failed("The recording has changed since you looked at it. Check it again.") }
            revision += 1
        }

        func answer(_ request: ShowRequest) throws -> Data {
            try lock.withLock {
                seen.append(request)
                if fails { fails = false; throw CoreError.failed("No room.") }
                switch request {
                case .state: break
                case let .record(_, actions): lines = Array(1...max(actions.count, 1)); plan = nil; practice = "none"; revision += 1
                case let .discard(seen): try check(seen); lines = []; plan = nil
                case let .steps(keep, seen): try check(seen); lines = keep; plan = #"{"steps":[{"text":"Save [[file]]","how":"files","asks":false}],"inputs":[{"name":"file","value":"bill.pdf","changes":true}],"rules":""}"#
                case let .practise(sent, seen):
                    try check(seen)
                    plan = #"{"steps":[{"text":"\#(sent.steps[0].text)","how":"files","asks":false}],"inputs":[{"name":"file","value":"bill.pdf","changes":true}],"rules":""}"#
                    practice = "done"
                    return Data(#"{"session_id":"s1","run_id":"r"}"#.utf8)
                case let .save(seen): try check(seen); lines = []; plan = nil; learned = true
                case .run: return Data(#"{"session_id":"s2","run_id":"r"}"#.utf8)
                case .forget: learned = false
                }
                let shown = lines.map { #"{"n":\#($0),"app":"Mail","window":"Inbox","text":"Clicked","private":false}"# }.joined(separator: ",")
                let recording = lines.isEmpty ? "null" : #"{"id":"r1","revision":"v\#(revision)","name":"Bill","at":1,"until":2,"lines":[\#(shown)],"plan":\#(plan ?? "null"),"practice":"\#(practice)","practice_session":\#(practice == "none" ? "null" : "\"s1\"")}"#
                let tasks = learned ? #"{"skill":"bill","name":"Bill","at":1,"steps":1,"changes":["file"]}"# : ""
                return Data(#"{"recording":\#(recording),"learned":[\#(tasks)],"max_minutes":10}"#.utf8)
            }
        }
    }

    private func makeStore() -> (ShowStore, FakeProbe, FakeCore) {
        let core = FakeCore(), probe = FakeProbe(), client = PreviewCoreClient()
        client.interceptShow { try core.answer($0) }
        return (ShowStore(client: client, probe: probe), probe, core)
    }

    func testStepPickerNamesOnlyTheAssistantAsTheChosenBot() {
        XCTAssertEqual(ShowStore.title(.heron, agentName: "Pip"), "Pip")
        XCTAssertEqual(ShowStore.title(.browser, agentName: "Pip"), "Heron's browser")
        XCTAssertEqual(ShowStore.title(.you, agentName: "Pip"), "You")
    }

    func testShowingStillSkipsExcludedAppsAfterForgettingEarlierVisits() async {
        let client = PreviewCoreClient(), probe = FakeProbe(), core = FakeCore()
        client.interceptShow { try core.answer($0) }
        let watch = WatchStore(client: client)
        await watch.setExcluded(["com.apple.mail"])
        await watch.forget()

        let store = ShowStore(client: client, probe: probe)
        store.name = "Example"
        await store.start()
        XCTAssertTrue(store.isShowing)
        probe.click("Save")
        await store.stop()
        guard case .record(_, let actions)? = core.requests.first else { return XCTFail("Expected a hidden step") }
        XCTAssertEqual(actions.map(\.did), [.hidden])
        XCTAssertEqual(actions.first?.app, "")
        XCTAssertEqual(actions.first?.bundle, "")
        XCTAssertEqual(actions.first?.window, "")
        XCTAssertEqual(actions.first?.target, "")
    }

    func test_nothingIsRecordedWithoutANameOrThePermissions() async {
        let (store, probe, _) = makeStore()
        await store.start()
        XCTAssertFalse(store.isShowing)
        XCTAssertNotNil(store.error)
        store.name = "Bill"
        probe.allow(false)
        await store.start()
        XCTAssertFalse(store.isShowing)
        XCTAssertTrue(store.missingSight)
        XCTAssertEqual(probe.prompts, 1)
        probe.allow(true)
        await store.start()
        XCTAssertEqual(store.phase, .recording)
        XCTAssertEqual(store.statusText, "Recording task")
        await store.discard()
    }

    func test_aShowingStopsByItselfAndNotWhilePaused() async {
        let (store, probe, core) = makeStore()
        store.name = "Bill"
        await store.start()
        probe.click("Save")
        await store.tick()
        store.togglePause()
        XCTAssertTrue(probe.isPaused)
        XCTAssertEqual(store.statusText, "Paused")
        let before = store.elapsed
        await store.tick()
        XCTAssertEqual(store.elapsed, before, "a pause doesn't count")
        store.togglePause()
        while store.isShowing { await store.tick() }
        XCTAssertGreaterThanOrEqual(store.elapsed, 600)
        XCTAssertTrue(store.note?.contains("10 minutes") ?? false)
        XCTAssertEqual(store.recording?.lines.count, 1)
        guard case .record("Bill", let actions)? = core.requests.first else { return XCTFail("the tape was sent once") }
        XCTAssertEqual(actions.map(\.target), ["Save"])
    }

    func test_aShowingStopsWhenTheScreenLocks() async {
        let (store, probe, _) = makeStore()
        store.name = "Bill"
        await store.start()
        probe.click("Save")
        probe.leave()
        await store.tick()
        XCTAssertFalse(store.isShowing)
        XCTAssertTrue(store.note?.contains("locked") ?? false)
    }

    func test_aTapeTheCoreDidNotTakeCanBeSentAgainAndAnEmptyOneIsNotSent() async {
        let (store, probe, core) = makeStore()
        store.name = "Bill"
        await store.start()
        await store.stop()
        XCTAssertTrue(core.requests.isEmpty)
        XCTAssertNotNil(store.note)
        await store.start()
        probe.click("Save")
        core.failNext()
        await store.stop()
        XCTAssertEqual(store.error, "No room.")
        XCTAssertNotNil(store.unsent)
        await store.send()
        XCTAssertNil(store.unsent)
        XCTAssertNotNil(store.recording)
    }

    func test_onlyKeptLinesAreSentAndAnEditNeedsANewPracticeRun() async {
        let (store, probe, core) = makeStore()
        store.name = "Bill"
        await store.start()
        for name in ["Save", "Wrong", "Close"] { probe.click(name) }
        await store.stop()
        store.toggle(store.recording!.lines[1])
        await store.writeSteps()
        XCTAssertTrue(core.requests.contains(.steps(keep: [1, 3], revision: "v1")))
        XCTAssertEqual(store.usedInputs.map(\.name), ["file"])
        XCTAssertFalse(store.canSave)
        let session = await store.practise()
        XCTAssertEqual(session, "s1")
        XCTAssertTrue(store.canSave)
        store.plan?.steps[0].text = "Rename [[file]]"
        XCTAssertFalse(store.canSave, "these steps were never tried")
        await store.load()
        XCTAssertEqual(store.plan?.steps[0].text, "Rename [[file]]", "looking again keeps the edit")
        _ = await store.practise()
        XCTAssertTrue(store.canSave)
        let saved = await store.save()
        XCTAssertTrue(saved)
        XCTAssertEqual(store.learned.map(\.name), ["Bill"])
        let again = await store.run(store.learned[0], values: ["file": "may.pdf"])
        XCTAssertEqual(again, "s2")
        await store.forget(store.learned[0])
        XCTAssertTrue(store.learned.isEmpty)
    }

    func test_nothingIsDecidedAboutARecordingThatChanged() async {
        let (store, probe, core) = makeStore()
        store.name = "Bill"
        await store.start()
        for name in ["Save", "Wrong", "Close"] { probe.click(name) }
        await store.stop()
        core.change()
        await store.discard()
        XCTAssertEqual(store.error, "The recording has changed since you looked at it. Check it again.")
        XCTAssertEqual(store.recording?.lines.count, 2, "what it is now is shown")
        core.change()
        await store.writeSteps()
        XCTAssertNotNil(store.error)
        XCTAssertNil(store.plan)
        XCTAssertEqual(store.recording?.lines.count, 1)
        await store.discard()
        XCTAssertNil(store.error)
        XCTAssertNil(store.recording)
    }

    func test_thePageIsInTheSidebarWithoutAShortcutAndTheMenuBarShowsARecording() {
        XCTAssertTrue(Destination.behindTheScenes.contains(.shown))
        XCTAssertEqual(Destination.shown.title, "Show Heron")
        XCTAssertNil(Destination.shown.shortcutDigit)
        XCTAssertEqual(MenuBarIcon.image(waiting: false, showing: true).accessibilityDescription, "Heron, recording the task you show")
    }
}
