import XCTest
import HeronCore
@testable import HeronUI

@MainActor
final class InheritStoreTests: XCTestCase {
    override func tearDown() {
        TestDefaults.removeAll()
        super.tearDown()
    }

    /// A core that remembers its switches and has one session at its limit.
    private final class FakeCore: @unchecked Sendable {
        private let lock = NSLock()
        private var enabled = false, onLimit = "auto"
        private var seen: [InheritRequest] = []
        private var refusal: String?

        var requests: [InheritRequest] { lock.withLock { seen } }
        func refuse(_ why: String?) { lock.withLock { refusal = why } }

        func answer(_ request: InheritRequest) throws -> Data {
            try lock.withLock {
                seen.append(request)
                switch request {
                case .sessions: break
                case let .set(on, limit):
                    if let on { enabled = on }
                    if let limit { onLimit = limit.rawValue }
                case .resume:
                    if let refusal { throw CoreError.failed(refusal) }
                    return Data(#"{"session_id":"s-new","run_id":"r","account":"ChatGPT"}"#.utf8)
                }
                let session = #"{"key":"claude:1","tool":"Claude Code","provider":"claude-cli","title":"Fix the login","folder":"/Users/sam/site","branch":"login","model":"opus","stop":{"why":"limited","resets_at":1795003200,"detail":""},"last_activity":1795000000}"#
                return Data(#"{"enabled":\#(enabled),"days":14,"on_limit":"\#(onLimit)","tools":[{"id":"claude","name":"Claude Code","present":true,"readable":true},{"id":"cline","name":"Cline","present":true,"readable":false},{"id":"codex","name":"Codex","present":false,"readable":true}],"sessions":[\#(enabled ? session : "")]}"#.utf8)
            }
        }
    }

    private func makeStore() -> (InheritStore, FakeCore) {
        let core = FakeCore(), client = PreviewCoreClient()
        client.interceptInherit { try core.answer($0) }
        return (InheritStore(client: client), core)
    }

    func test_nothingIsTurnedOnBeforeTheOwnerAgrees() async {
        let (store, core) = makeStore()
        await store.load()
        XCTAssertFalse(store.isOn)
        XCTAssertEqual(store.readableTools, ["Claude Code"])
        XCTAssertEqual(store.unreadableTools, ["Cline"])
        await store.setOn(true)
        XCTAssertTrue(store.isAsking)
        XCTAssertEqual(core.requests, [.sessions()], "asking changes nothing")
        await store.confirm()
        XCTAssertFalse(store.isAsking)
        XCTAssertTrue(store.isOn)
        XCTAssertEqual(store.sessions.map(\.title), ["Fix the login"])
        await store.setOn(false)
        XCTAssertFalse(store.isOn)
        XCTAssertTrue(store.sessions.isEmpty)
    }

    func test_askingFirstLeavesTheOtherSwitchAlone() async {
        let (store, core) = makeStore()
        await store.confirm()
        await store.setAsksFirst(true)
        XCTAssertEqual(store.found?.onLimit, .ask)
        XCTAssertTrue(store.isOn)
        XCTAssertTrue(core.requests.contains(.set(enabled: nil, onLimit: .ask)))
    }

    func test_continueUsesTheChosenAccountAndSaysWhyItCouldNot() async throws {
        let (store, core) = makeStore()
        await store.confirm()
        let session = try XCTUnwrap(store.sessions.first)
        core.refuse("No other model account can take over now.")
        let refused = await store.resume(session)
        XCTAssertNil(refused)
        XCTAssertEqual(store.error, "No other model account can take over now.")
        XCTAssertNil(store.continuing)
        core.refuse(nil)
        let begun = await store.resume(session, account: "a")
        XCTAssertEqual(begun, "s-new")
        XCTAssertNil(store.error)
        XCTAssertEqual(core.requests.last, .resume(key: "claude:1", account: "a"))
    }

    func test_continueOpensTheNewConversationAndAFailureStaysOnThePage() async throws {
        let core = FakeCore(), client = PreviewCoreClient()
        client.interceptInherit { try core.answer($0) }
        let model = AppModel(client: client, preferences: DisplayPreferences(defaults: TestDefaults.make()), userFirstName: "Sam")
        model.selection = .sessions
        await model.inherit.confirm()
        let session = try XCTUnwrap(model.inherit.sessions.first)
        core.refuse("Gone.")
        await model.continueInherited(session)
        XCTAssertEqual(model.selection, .sessions)
        core.refuse(nil)
        await model.continueInherited(session)
        XCTAssertEqual(model.selection, .chat)
    }

    func test_finishedSessionsAreAskedForAndContinuedInACopy() async throws {
        let (store, core) = makeStore()
        await store.confirm()
        await store.setShowsFinished(true)
        XCTAssertEqual(core.requests.last, .sessions(all: true))
        var session = try XCTUnwrap(store.sessions.first)
        _ = await store.resume(session, copy: true)
        XCTAssertEqual(core.requests.last, .resume(key: "claude:1", account: nil, copy: true))
        session.stop.why = "finished"
        XCTAssertTrue(session.canContinue)
        XCTAssertEqual(InheritStore.reason(session), "Finished its last request")
        session.stop.why = "running"
        XCTAssertFalse(session.canContinue)
    }

    func test_theReasonAndThePlaceReadAsWords() async throws {
        let (store, _) = makeStore()
        await store.confirm()
        var session = try XCTUnwrap(store.sessions.first)
        XCTAssertEqual(InheritStore.place(session), "site, login")
        XCTAssertTrue(InheritStore.reason(session, now: Date(timeIntervalSince1970: 1_795_000_000)).hasPrefix("Reached its usage limit, which resets "))
        XCTAssertEqual(InheritStore.reason(session, now: Date(timeIntervalSince1970: 1_795_003_300)), "Reached its usage limit, which has reset since")
        session.stop.resetsAt = nil
        XCTAssertEqual(InheritStore.reason(session), "Reached its usage limit")
        session.stop.why = "failed"
        XCTAssertEqual(InheritStore.reason(session), "Stopped on an error")
        session.stop.why = "interrupted"
        XCTAssertEqual(InheritStore.reason(session), "Stopped in the middle")
    }

    func test_thePageIsInTheSidebarAndTakesNoDigit() {
        XCTAssertTrue(Destination.behindTheScenes.contains(.sessions))
        XCTAssertNil(Destination.sessions.shortcutDigit)
        XCTAssertEqual(Destination.agents.shortcutDigit, 8)
        XCTAssertEqual(Destination.runs.shortcutDigit, 9)
    }

    func test_discoverCountsEachSourceAndImportReportsWhatItTook() async {
        let (store, core) = makeStore()
        await store.confirm()
        await store.discover()
        XCTAssertEqual(core.requests.last, .sessions(all: true))
        XCTAssertEqual(store.sources.map(\.name), ["Claude Code", "Cline"])
        XCTAssertEqual(store.sources.first?.count, 1)
        XCTAssertEqual(store.sources.first?.preview?.title, "Fix the login")
        await store.importSessions(from: "Claude Code")
        let imported = store.summary?.imported
        let skipped = store.summary?.skipped
        XCTAssertEqual(imported, 1)
        XCTAssertEqual(skipped, 0)
        XCTAssertNil(store.error)
        XCTAssertTrue(core.requests.contains(.resume(key: "claude:1", account: nil)))
    }

    func test_anImportFailureStaysOnThePageAndCanBeTriedAgain() async {
        let (store, core) = makeStore()
        await store.confirm()
        await store.discover()
        core.refuse("No other model account can take over now.")
        await store.importSessions()
        XCTAssertEqual(store.error, "No other model account can take over now.")
        let skipped = store.summary?.skipped
        XCTAssertEqual(skipped, 1)
        core.refuse(nil)
        await store.importSessions()
        XCTAssertNil(store.error)
        let imported = store.summary?.imported
        XCTAssertEqual(imported, 1)
    }

    func test_discoverKeepsTheReasonWhenTheCoreDoesNotAnswer() async {
        let client = PreviewCoreClient()
        client.interceptInherit { _ in throw CoreError.failed("The core is not running.") }
        let store = InheritStore(client: client)
        await store.discover()
        XCTAssertEqual(store.error, "The core is not running.")
        XCTAssertTrue(store.sources.isEmpty)
    }
}
