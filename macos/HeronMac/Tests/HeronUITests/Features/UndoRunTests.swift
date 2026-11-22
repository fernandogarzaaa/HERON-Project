import XCTest
import HeronCore
@testable import HeronUI

@MainActor
final class UndoRunTests: XCTestCase {
    private func defaults() -> UserDefaults { UserDefaults(suiteName: "heron.tests.\(UUID().uuidString)")! }

    private func makeRun(_ id: String = "r1", status: String = "done", ended: Bool = true) -> RunRecord {
        RunRecord(runID: id, sessionID: "s-\(id)", title: "Tidy my notes", origin: "user", status: status,
                  started: Date(timeIntervalSince1970: 1_000), ended: ended ? Date(timeIntervalSince1970: 1_060) : nil, toolCalls: 3)
    }

    private func change(_ id: Int, _ tool: String, _ summary: String = "…") -> RunChange {
        RunChange(auditID: id, tool: tool, summary: summary, ts: Date(timeIntervalSince1970: 1_795_000_000))
    }

    private func makeStore(_ client: PreviewUndoRunClient = PreviewUndoRunClient(), defaults: UserDefaults? = nil) -> (UndoRunStore, PreviewUndoRunClient) {
        (UndoRunStore(client: client, defaults: defaults ?? self.defaults()), client)
    }

    // MARK: The wire

    func test_wireDecodesTheRoutesFixture() throws {
        let json = """
        {"also_changed": [{"audit_id": 2, "summary": "The user plays the cello", "tool": "remember", "ts": 1795340998}],
         "cannot_undo": [{"audit_id": 3, "summary": "sed -i s/a/b/ notes.md", "tool": "shell", "ts": 1795340998}],
         "conflict": {"confirm": "0123456789abcdef", "path": "plan.md", "why": "changed after this run"},
         "skipped": [{"path": "old.md", "why": "already undone or replaced"}],
         "undone": ["extra.txt"]}
        """
        let result = try UndoRunWire.result(Data(json.utf8))
        XCTAssertEqual(result.undone, ["extra.txt"])
        XCTAssertEqual(result.skipped, [UndoSkipped(path: "old.md", why: "already undone or replaced")])
        XCTAssertEqual(result.conflict, UndoConflict(path: "plan.md", why: "changed after this run", confirm: "0123456789abcdef"))
        XCTAssertEqual(result.alsoChanged, [RunChange(auditID: 2, tool: "remember", summary: "The user plays the cello", ts: Date(timeIntervalSince1970: 1_795_340_998))])
        XCTAssertEqual(result.cannotUndo.map(\.tool), ["shell"])
        XCTAssertEqual(result.cannotUndo.first?.auditID, 3)
    }

    func test_wireTakesANullConflictAsNone() throws {
        let json = #"{"undone": [], "skipped": [], "conflict": null, "also_changed": [], "cannot_undo": []}"#
        XCTAssertNil(try UndoRunWire.result(Data(json.utf8)).conflict)
    }

    func test_wireThrowsWhenAListIsMissing() {
        let json = #"{"undone": [], "skipped": [], "conflict": null, "also_changed": []}"#
        XCTAssertThrowsError(try UndoRunWire.result(Data(json.utf8)))
    }

    // MARK: Each tool maps to its screen

    func test_eachAlsoChangedToolMapsToItsScreen() {
        let expected: [String: UndoRunTarget] = [
            "remember": .screen(.memory), "forget": .screen(.memory),
            "task_add": .screen(.tasks), "task_update": .screen(.tasks),
            "schedule_add": .screen(.schedules), "schedule_remove": .screen(.schedules), "save_automation": .screen(.schedules),
            "update_persona": .settings(.heron),
        ]
        for (tool, target) in expected { XCTAssertEqual(UndoRunStore.target(forTool: tool), target, tool) }
    }

    func test_aSavedSkillAndTheCannotUndoToolsHaveNoScreen() {
        for tool in ["save_skill", "shell", "browser_click", "browser_type", "mcp__files__write", "run_shortcut", "draft_email", "write_file"] {
            XCTAssertNil(UndoRunStore.target(forTool: tool), tool)
        }
    }

    func test_targetTitlesNameTheScreen() {
        XCTAssertEqual(UndoRunStore.target(forTool: "remember")?.title, "Open Memory")
        XCTAssertEqual(UndoRunStore.target(forTool: "task_add")?.title, "Open Tasks")
        XCTAssertEqual(UndoRunStore.target(forTool: "schedule_add")?.title, "Open Schedules")
        XCTAssertEqual(UndoRunStore.target(forTool: "update_persona")?.title, "Open Settings › Heron")
    }

    func test_everyListedToolHasPlainWords() {
        for tool in ["remember", "forget", "task_add", "task_update", "schedule_add", "schedule_remove", "save_automation",
                     "save_skill", "update_persona", "shell", "browser_click", "browser_type", "run_shortcut", "draft_email"] {
            let words = UndoRunStore.toolPhrase(tool)
            XCTAssertFalse(words.contains("_"), "\(tool) → \(words)")
        }
        XCTAssertEqual(UndoRunStore.toolPhrase("mcp__github__create_issue"), "Used a connected tool")
    }

    // MARK: The button

    func test_theButtonShowsOnAFinishedRunOnly() {
        let (store, _) = makeStore()
        XCTAssertTrue(store.canUndo(makeRun(status: "done")))
        XCTAssertTrue(store.canUndo(makeRun(status: "error")))
        XCTAssertTrue(store.canUndo(makeRun(status: "cancelled")))
        XCTAssertFalse(store.canUndo(makeRun(status: "running", ended: false)))
        XCTAssertFalse(store.canUndo(makeRun(status: "waiting", ended: false)))
    }

    func test_theButtonIsGoneWhileTheSwitchIsOff() async {
        let d = defaults()
        d.set(false, forKey: UndoRunSetting.defaultsKey)
        let (store, client) = makeStore(defaults: d)
        XCTAssertFalse(store.enabled)
        XCTAssertFalse(store.canUndo(makeRun()))
        await store.undo(makeRun())
        XCTAssertTrue(client.calls.isEmpty, "a switched-off undo asks the core nothing")
    }

    func test_theSwitchIsOnByDefaultAndFollowsTheDefaults() {
        let d = defaults()
        let (store, _) = makeStore(defaults: d)
        XCTAssertTrue(store.enabled)
        d.set(false, forKey: UndoRunSetting.defaultsKey)
        XCTAssertTrue(store.refreshEnabled())
        XCTAssertFalse(store.enabled)
        XCTAssertFalse(store.refreshEnabled(), "no change, no report")
    }

    // MARK: Undo

    func test_undoSendsAnEmptyRequestAndKeepsTheLists() async {
        let result = UndoRunResult(undone: ["notes/a.md", "notes/b.md"], skipped: [UndoSkipped(path: "old.md", why: "already undone or replaced")],
                                   conflict: nil, alsoChanged: [change(2, "remember")], cannotUndo: [change(3, "shell", "sed -i …")])
        let (store, client) = makeStore(PreviewUndoRunClient(results: [.success(result)]))
        let run = makeRun()
        await store.undo(run)
        XCTAssertEqual(client.calls, [PreviewUndoRunClient.Call(runID: "r1", restoreAnyway: nil)])
        let state = store.state(for: run)
        XCTAssertEqual(state.undone, ["notes/a.md", "notes/b.md"])
        XCTAssertEqual(state.alsoChanged.map(\.tool), ["remember"])
        XCTAssertEqual(state.cannotUndo.map(\.tool), ["shell"])
        XCTAssertTrue(state.hasResult)
        XCTAssertFalse(state.isWorking)
        XCTAssertNil(store.confirmingRunID)
        XCTAssertEqual(UndoRunStore.summary(state), "Restored 2 files.")
    }

    func test_undoOfARunStillGoingAsksNothing() async {
        let (store, client) = makeStore()
        await store.undo(makeRun(status: "running", ended: false))
        XCTAssertTrue(client.calls.isEmpty)
    }

    func test_aFailureIsShownAndTheButtonCanBeUsedAgain() async {
        let (store, client) = makeStore(PreviewUndoRunClient(results: [.failure(.failed("This run is still going.")), .success(UndoRunResult(undone: ["a.md"]))]))
        let run = makeRun()
        await store.undo(run)
        XCTAssertEqual(store.state(for: run).errorMessage, "This run is still going.")
        XCTAssertFalse(store.state(for: run).isWorking)
        XCTAssertFalse(store.state(for: run).hasResult)
        await store.undo(run)
        XCTAssertNil(store.state(for: run).errorMessage)
        XCTAssertEqual(store.state(for: run).undone, ["a.md"])
        XCTAssertEqual(client.calls.count, 2)
    }

    func test_anUnknownRunIsPutInPlainWords() async {
        let (store, _) = makeStore(PreviewUndoRunClient(results: [.failure(.notFound)]))
        let run = makeRun()
        await store.undo(run)
        XCTAssertEqual(store.state(for: run).errorMessage, "That item no longer exists.")
    }

    func test_eachRunKeepsItsOwnState() async {
        let (store, _) = makeStore(PreviewUndoRunClient(results: [.success(UndoRunResult(undone: ["a.md"]))]))
        let a = makeRun("r1"), b = makeRun("r2")
        await store.undo(a)
        XCTAssertEqual(store.state(for: a).undone, ["a.md"])
        XCTAssertEqual(store.state(for: b), UndoRunState())
    }

    // MARK: The conflict confirmation

    private var conflicted: UndoRunResult {
        UndoRunResult(undone: ["b.md"], conflict: UndoConflict(path: "c.md", why: "changed after this run", confirm: "abc123"),
                      alsoChanged: [change(2, "task_add")], cannotUndo: [])
    }

    func test_aConflictAsksBeforeRestoringAnything() async {
        let (store, client) = makeStore(PreviewUndoRunClient(results: [.success(conflicted)]))
        let run = makeRun()
        await store.undo(run)
        XCTAssertEqual(store.confirmingRunID, "r1")
        XCTAssertEqual(store.state(for: run).conflict?.path, "c.md")
        XCTAssertEqual(client.calls.count, 1, "the file is not restored until the owner says so")
        XCTAssertTrue(UndoRunStore.summary(store.state(for: run)).contains("Stopped at c.md"))
    }

    func test_restoreAnywaySendsTheConfirmationTheConflictReturned() async {
        let after = UndoRunResult(undone: ["c.md", "a.md"], skipped: [UndoSkipped(path: "b.md", why: "already undone or replaced")],
                                  conflict: nil, alsoChanged: [change(2, "task_add")], cannotUndo: [change(3, "shell")])
        let (store, client) = makeStore(PreviewUndoRunClient(results: [.success(conflicted), .success(after)]))
        let run = makeRun()
        await store.undo(run)
        await store.restoreAnyway(run)
        XCTAssertEqual(client.calls.last, PreviewUndoRunClient.Call(runID: "r1", restoreAnyway: "abc123"))
        XCTAssertNil(store.confirmingRunID)
        let state = store.state(for: run)
        XCTAssertNil(state.conflict)
        XCTAssertEqual(state.undone, ["b.md", "c.md", "a.md"], "what the first call restored stays restored")
        XCTAssertTrue(state.skipped.isEmpty, "b.md was restored by the first call, so it is not 'left as it is'")
        XCTAssertEqual(state.cannotUndo.map(\.tool), ["shell"])
        XCTAssertEqual(UndoRunStore.summary(state), "Restored 3 files.")
    }

    func test_decliningKeepsTheFileAndTheConflictStaysListed() async {
        let (store, client) = makeStore(PreviewUndoRunClient(results: [.success(conflicted)]))
        let run = makeRun()
        await store.undo(run)
        store.keepConflictingFile(run)
        XCTAssertNil(store.confirmingRunID)
        XCTAssertEqual(store.state(for: run).conflict?.path, "c.md")
        XCTAssertEqual(client.calls.count, 1)
        store.reconsider(run)
        XCTAssertEqual(store.confirmingRunID, "r1")
    }

    func test_restoreAnywayWithoutAConflictAsksNothing() async {
        let (store, client) = makeStore()
        await store.restoreAnyway(makeRun())
        XCTAssertTrue(client.calls.isEmpty)
    }

    func test_aSecondConflictAsksAgain() async {
        let second = UndoRunResult(undone: ["c.md"], conflict: UndoConflict(path: "a.md", why: "changed after this run", confirm: "def456"))
        let (store, client) = makeStore(PreviewUndoRunClient(results: [.success(conflicted), .success(second)]))
        let run = makeRun()
        await store.undo(run)
        await store.restoreAnyway(run)
        XCTAssertEqual(store.confirmingRunID, "r1")
        XCTAssertEqual(store.state(for: run).conflict?.confirm, "def456")
        await store.restoreAnyway(run)
        XCTAssertEqual(client.calls.last?.restoreAnyway, "def456", "each file is confirmed with its own string")
    }

    func test_returnKeepsTheOwnersVersion() {
        // Return is the default action. Exactly one button carries it, and it is "Keep my version", not the restore.
        let withReturn = UndoConflictChoice.allCases.filter { $0.shortcut == .defaultAction }
        XCTAssertEqual(withReturn, [.keepMine])
        XCTAssertEqual(UndoConflictChoice.keepMine.title, "Keep my version")
        XCTAssertEqual(UndoConflictChoice.keepMine.role, .cancel)
        // "Restore anyway" is destructive and has no keyboard shortcut at all.
        XCTAssertEqual(UndoConflictChoice.restoreAnyway.title, "Restore anyway")
        XCTAssertEqual(UndoConflictChoice.restoreAnyway.role, .destructive)
        XCTAssertNil(UndoConflictChoice.restoreAnyway.shortcut)
    }

    // MARK: Words

    func test_summaryNamesWhatHappened() {
        var state = UndoRunState()
        XCTAssertEqual(UndoRunStore.summary(state), "This run saved no files that can be restored.")
        state.skipped = [UndoSkipped(path: "x.md", why: "already undone or replaced")]
        XCTAssertEqual(UndoRunStore.summary(state), "Nothing to restore: the files were already undone or replaced.")
        state.undone = ["a.md"]
        XCTAssertEqual(UndoRunStore.summary(state), "Restored 1 file.")
        state.undone = ["a.md", "b.md"]
        XCTAssertEqual(UndoRunStore.summary(state), "Restored 2 files.")
    }

    // MARK: F4's row

    func test_featureRowsIncludeTheUndoSwitchOnByDefault() throws {
        let row = try XCTUnwrap(FeatureRows.all.first { $0.key == "undo_files" })
        XCTAssertEqual(row.title, "Undo a run's file edits")
        XCTAssertEqual(row.kind, .app(defaultsKey: UndoRunSetting.defaultsKey))
        XCTAssertNil(row.permission, "undo needs no macOS permission")
        XCTAssertEqual(FeatureRows.all.map(\.key).filter { $0 == "undo_files" }.count, 1)
    }

    func test_appModelWiresTheStoreToTheSameSwitch() {
        let d = defaults()
        let model = AppModel(client: PreviewCoreClient(), defaults: d)
        XCTAssertTrue(model.undoRun.enabled)
        XCTAssertTrue(d.bool(forKey: UndoRunSetting.defaultsKey), "the default is registered, so Settings shows the row on")
        d.set(false, forKey: UndoRunSetting.defaultsKey)
        XCTAssertTrue(model.undoRun.refreshEnabled())
        XCTAssertFalse(model.undoRun.canUndo(makeRun()))
    }
}
