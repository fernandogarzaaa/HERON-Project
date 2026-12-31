import XCTest
@testable import HeronCore
@testable import HeronUI

@MainActor
final class InheritRecoveryTests: XCTestCase {
    private let client = PreviewCoreClient()
    private lazy var store = InheritStore(client: client)
    private let list = Data(#"""
    {"enabled":true,"days":14,"on_limit":"ask","tools":[
        {"id":"work","name":"Codex","present":true,"readable":true},
        {"id":"home","name":"Codex","present":true,"readable":true}
    ],"sessions":[
        {"key":"work:1","tool":"Codex","title":"Work","folder":"","branch":"","model":"","stop":{"why":"interrupted"},"last_activity":3},
        {"key":"home:1","tool":"Codex","title":"Home","folder":"","branch":"","model":"","stop":{"why":"finished"},"last_activity":2},
        {"key":"work:2","tool":"Codex","title":"Busy","folder":"","branch":"","model":"","stop":{"why":"running"},"last_activity":1}
    ]}
    """#.utf8)

    func testSeveralSessionsAreImportedOnlyAfterTheOwnerSaidYes() async {
        client.interceptInherit { [list] request in
            if case .resume = request { return Data(#"{"session_id":"new","account":"Example"}"#.utf8) }
            return list
        }
        await store.discover()
        await store.startImport()
        XCTAssertEqual(store.importAsk, .init(source: nil, count: 2))
        XCTAssertNil(store.summary)
        store.importAsk = nil
        await store.startImport(from: "home")
        XCTAssertNil(store.importAsk, "one session needs no second question")
        XCTAssertEqual(store.summary?.imported, 1)
    }

    func testAnImportThatIsStoppedStartsNoMoreSessions() async {
        client.interceptInherit { [store, list] request in
            guard case .resume = request else { return list }
            await store.stopImport()
            return Data(#"{"session_id":"new","account":"Example"}"#.utf8)
        }
        await store.discover()
        await store.importSessions()
        XCTAssertEqual(store.summary, .init(imported: 1, skipped: 2, source: nil))
        XCTAssertFalse(store.busy)
        XCTAssertFalse(store.stopsImport)
    }

    func testLibraryResultKeepsOneExactSessionWhenLabelsAndTimestampsCollide() async throws {
        let page = try CoreWire.libraryResults(Data(#"""
        {"scope_revision":"current","matches":[{"kind":"history","title":"Plan","location":"Codex","excerpt":"May delivery","updated_at":2,"session_ref":"selected"}],"issues":[],"limited":false}
        """#.utf8))
        let match = try XCTUnwrap(page.matches.first)
        let available = Data(#"""
        {"enabled":true,"days":14,"on_limit":"ask","tools":[],"sessions":[
            {"key":"work:1","tool":"Codex","title":"Plan","folder":"","branch":"","model":"","stop":{"why":"finished"},"last_activity":2,"session_ref":"other"},
            {"key":"home:1","tool":"Codex","title":"Plan","folder":"","branch":"","model":"","stop":{"why":"finished"},"last_activity":2,"session_ref":"selected"}
        ]}
        """#.utf8)
        client.interceptInherit { request in
            if case .resume = request {
                XCTAssertEqual(request.wire.body, .object(["key": .string("home:1"), "session_ref": .string("selected")]))
                return Data(#"{"session_id":"new","account":"Example"}"#.utf8)
            }
            return available
        }
        store.focusLibraryResult(match)
        await store.load()
        XCTAssertEqual(store.sessions.map(\.key), ["home:1"])
        let selected = try XCTUnwrap(store.sessions.first { $0.key == "home:1" })
        let resumed = await store.resume(selected)
        XCTAssertEqual(resumed, "new")

        client.interceptInherit { request in
            XCTAssertEqual(request, .sessions(all: true))
            return Data(#"""
            {"enabled":true,"days":14,"on_limit":"ask","tools":[],"sessions":[
                {"key":"work:1","tool":"Codex","title":"Plan","folder":"","branch":"","model":"","stop":{"why":"finished"},"last_activity":2,"session_ref":"other"}
            ]}
            """#.utf8)
        }
        store.focusLibraryResult(match)
        await store.load()
        XCTAssertTrue(store.sessions.isEmpty)
        XCTAssertTrue(store.showingLibraryResult)
        let stale = await store.resume(selected)
        XCTAssertNil(stale)
    }

    func testDiscoveryFailureRetiresEarlierImportAndContinueChoicesUntilRetry() async throws {
        client.interceptInherit { [list] _ in list }
        await store.discover()
        let prior = try XCTUnwrap(store.sessions.first)
        XCTAssertEqual(store.importable(from: "work").count, 1)
        client.interceptInherit { request in
            XCTAssertEqual(request, .sessions(all: true))
            throw CoreError.failed("Unavailable")
        }
        await store.discover()
        XCTAssertNil(store.discovered)
        XCTAssertTrue(store.sessions.isEmpty)
        XCTAssertTrue(store.importable(from: "work").isEmpty)
        XCTAssertTrue(store.importable(from: nil).isEmpty)
        XCTAssertTrue(store.isOn)
        XCTAssertEqual(store.error, "Unavailable")
        let stale = await store.resume(prior)
        XCTAssertNil(stale)
        await store.importSessions()
        XCTAssertNil(store.summary)
        client.interceptInherit { [list] _ in list }
        await store.discover()
        XCTAssertNil(store.error)
        XCTAssertEqual(store.sessions.map(\.key), ["work:1"])
        XCTAssertEqual(store.importable(from: "home").map(\.key), ["home:1"])
    }

    func testRefreshingUnavailableSourcesDoesNotImportTheNewListWithoutReview() async {
        client.interceptInherit { [list] _ in list }
        await store.discover()
        client.interceptInherit { _ in throw CoreError.failed("Refresh unavailable") }
        await store.discover()
        XCTAssertNil(store.discovered)
        client.interceptInherit { [list] request in
            if case .resume = request { XCTFail("A recovered list needs a new selection") }
            return list
        }
        await store.importSessions(from: "work")
        XCTAssertNil(store.error)
        XCTAssertNotNil(store.discovered)
        XCTAssertNil(store.summary)
        XCTAssertEqual(store.importable(from: "work").count, 1)
    }

    func testImportSendsEachSelectedSessionRevision() async {
        client.interceptInherit { request in
            if case .resume = request {
                XCTAssertEqual(request.wire.body, .object(["key": .string("work:1"), "session_ref": .string("current")]))
                return Data(#"{"session_id":"new","account":"Example"}"#.utf8)
            }
            return Data(#"""
            {"enabled":true,"days":14,"on_limit":"ask","tools":[{"id":"work","name":"Codex","present":true,"readable":true}],"sessions":[
                {"key":"work:1","tool":"Codex","title":"Plan","folder":"","branch":"","model":"","stop":{"why":"finished"},"last_activity":2,"session_ref":"current"}
            ]}
            """#.utf8)
        }
        await store.discover()
        await store.importSessions(from: "work")
        XCTAssertEqual(store.summary?.imported, 1)
    }

    func testLibraryResultRevealsTheFinishedSessionBelowTheShortListWithoutContinuing() async throws {
        let page = try CoreWire.libraryResults(Data(#"""
        {"scope_revision":"current","matches":[{"kind":"history","title":"Plan","location":"Codex · shop","excerpt":"Receipt","updated_at":2}],"issues":[],"limited":false}
        """#.utf8))
        let match = try XCTUnwrap(page.matches.first)
        let rows = (0...21).map { index in
            let folder = index == 20 ? "other" : "shop"
            let date = index >= 20 ? 2 : 100 - index
            return #"{"key":"work:\#(index)","tool":"Codex","title":"Plan","folder":"/work/\#(folder)","branch":"","model":"","stop":{"why":"finished"},"last_activity":\#(date)}"#
        }.joined(separator: ",")
        client.interceptInherit { request in
            XCTAssertEqual(request, .sessions(all: true))
            return Data(#"{"enabled":true,"days":14,"on_limit":"ask","tools":[],"sessions":[\#(rows)]}"#.utf8)
        }
        store.focusLibraryResult(match)
        await store.discover()
        XCTAssertEqual(store.sessions.map(\.key), ["work:21"])
        XCTAssertEqual(store.sessions.first?.title, match.title)
        XCTAssertFalse(store.showsFinished)
        store.focusLibraryResult(nil)
        XCTAssertTrue(store.sessions.isEmpty)
    }

    func testLibraryResultDoesNotChooseBetweenDuplicatesOrRestoreAStaleSession() async throws {
        let page = try CoreWire.libraryResults(Data(#"""
        {"scope_revision":"current","matches":[{"kind":"history","title":"Home","location":"Codex","excerpt":"","updated_at":2}],"issues":[],"limited":false}
        """#.utf8))
        let match = try XCTUnwrap(page.matches.first)
        let duplicates = String(decoding: list, as: UTF8.self)
            .replacingOccurrences(of: #""Work""#, with: #""Home""#)
            .replacingOccurrences(of: #""last_activity":3"#, with: #""last_activity":2"#)
        client.interceptInherit { request in
            XCTAssertEqual(request, .sessions(all: true))
            return Data(duplicates.utf8)
        }
        store.focusLibraryResult(match)
        await store.load()
        XCTAssertEqual(store.sessions.map(\.key), ["work:1", "home:1"])
        client.interceptInherit { [list] request in
            XCTAssertEqual(request, .sessions(all: true))
            return Data(String(decoding: list, as: UTF8.self).replacingOccurrences(of: #""Home""#, with: #""Updated""#).utf8)
        }
        await store.discover()
        XCTAssertTrue(store.sessions.isEmpty)
        XCTAssertTrue(store.showingLibraryResult)
        store.focusLibraryResult(nil)
        XCTAssertEqual(store.sessions.map(\.key), ["work:1"])
    }

    func testLibraryResultHonorsARefreshFailureAndDiscoveryTurningOff() async throws {
        let page = try CoreWire.libraryResults(Data(#"""
        {"scope_revision":"current","matches":[{"kind":"history","title":"Home","location":"Codex","excerpt":"","updated_at":2}],"issues":[],"limited":false}
        """#.utf8))
        let match = try XCTUnwrap(page.matches.first)
        client.interceptInherit { [list] _ in list }
        await store.discover()
        store.focusLibraryResult(match)
        XCTAssertTrue(store.sessions.isEmpty)
        client.interceptInherit { request in
            XCTAssertEqual(request, .sessions(all: true))
            throw CoreError.failed("Unavailable")
        }
        await store.load()
        XCTAssertTrue(store.sessions.isEmpty)
        XCTAssertEqual(store.error, "Unavailable")
        client.interceptInherit { request in
            XCTAssertEqual(request, .sessions(all: true))
            return Data(#"{"enabled":false,"days":14,"on_limit":"ask","tools":[],"sessions":[]}"#.utf8)
        }
        await store.discover()
        XCTAssertFalse(store.isOn)
        XCTAssertFalse(store.showingLibraryResult)
        XCTAssertTrue(store.sessions.isEmpty)
        XCTAssertFalse(store.isAsking)
    }

    func testLibraryResultFindsAMaskedJournalTitleAndNormalizedFolderName() async throws {
        let page = try CoreWire.libraryResults(Data(#"""
        {"scope_revision":"current","matches":[{"kind":"history","title":"Journal","location":"Axiom · Road map","excerpt":"","updated_at":4}],"issues":[],"limited":false}
        """#.utf8))
        client.interceptInherit { request in
            XCTAssertEqual(request, .sessions(all: true))
            return Data(#"""
            {"enabled":true,"days":14,"on_limit":"ask","tools":[],"sessions":[
              {"key":"axiom:one","tool":"Axiom","title":"Journal one","folder":"/work/Road  map","branch":"","model":"","stop":{"why":"finished"},"last_activity":4},
              {"key":"axiom:two","tool":"Axiom","title":"Journal two","folder":"/work/other","branch":"","model":"","stop":{"why":"finished"},"last_activity":4}
            ]}
            """#.utf8)
        }
        store.focusLibraryResult(try XCTUnwrap(page.matches.first))
        await store.load()
        XCTAssertEqual(store.sessions.map(\.key), ["axiom:one"])
    }

    func testASourceThatCouldNotBeCheckedStillAppearsWithAnIncompleteScan() async {
        client.interceptInherit { _ in
            Data(#"""
            {"enabled":true,"days":14,"on_limit":"ask","tools":[
              {"id":"editor","name":"Orbit","present":false,"readable":true,"partial":true},
              {"id":"absent","name":"Paper","present":false,"readable":true}
            ],"sessions":[]}
            """#.utf8)
        }
        await store.discover()
        XCTAssertEqual(store.sources.map(\.id), ["editor"])
        XCTAssertTrue(store.toolsLine(agentName: "Mango").contains("Orbit"))
        XCTAssertEqual(store.emptySessionsLine, "The scan was incomplete. Some sessions may be missing.")
        XCTAssertTrue(store.importable(from: "editor").isEmpty)
    }

    func testUnavailableSourcesNeverCountAsZeroSessions() async {
        client.interceptInherit { _ in
            Data(#"""
            {"enabled":true,"days":14,"on_limit":"ask","tools":[
              {"id":"editor","name":"Orbit","present":true,"readable":false},
              {"id":"absent","name":"Paper","present":false,"readable":true}
            ],"sessions":[]}
            """#.utf8)
        }
        await store.discover()
        XCTAssertEqual(store.toolsLine(agentName: "Mango"), "Mango found Orbit but can’t read its sessions yet.")
        XCTAssertTrue(store.importable(from: "editor").isEmpty)
        XCTAssertEqual(store.emptySessionsLine, "Session counts are unavailable.")
        client.interceptInherit { _ in
            Data(#"""
            {"enabled":true,"days":14,"on_limit":"ask","tools":[
              {"id":"editor","name":"Orbit","present":true,"readable":false},
              {"id":"work","name":"Codex","present":true,"readable":true}
            ],"sessions":[]}
            """#.utf8)
        }
        await store.discover()
        XCTAssertEqual(store.toolsLine(agentName: "Mango"), "Mango can read sessions from Codex. Mango found Orbit but can’t read its sessions yet.")
        XCTAssertEqual(store.emptySessionsLine, "No unfinished sessions found in readable sources in the last 14 days.")
        await store.setShowsFinished(true)
        XCTAssertEqual(store.emptySessionsLine, "No sessions found in readable sources in the last 14 days.")
    }

    func testAbsentToolsAreDifferentFromUnreadableTools() async {
        client.interceptInherit { _ in
            Data(#"{"enabled":false,"days":14,"on_limit":"ask","tools":[],"sessions":[]}"#.utf8)
        }
        await store.discover()
        XCTAssertEqual(store.toolsLine(agentName: "Mango"), "No other AI tools detected on this Mac.")
    }

    func testOneSourceImportsOnlyItsOwnSessionsEvenWhenNamesMatch() async {
        client.interceptInherit { [list] request in
            if case .resume = request {
                XCTAssertEqual(request, .resume(key: "work:1", account: nil))
                return Data(#"{"session_id":"new","account":"Example"}"#.utf8)
            }
            return list
        }
        await store.discover()
        XCTAssertEqual(store.sessions.map(\.key), ["work:1"])
        XCTAssertEqual(store.sources.map(\.count), [2, 1])
        XCTAssertEqual(store.sources.compactMap(\.preview?.title), ["Work", "Home"])
        XCTAssertTrue(store.importable(from: "Codex").isEmpty)
        await store.importSessions(from: "work")
        XCTAssertEqual(store.summary?.imported, 1)
        XCTAssertEqual(store.summary?.skipped, 1)
        XCTAssertNil(store.error)
    }

    func testDiscoveryFailureNeverImportsAPartialListAndRetryClearsTheError() async {
        client.interceptInherit { [list] request in
            if request == .sessions(all: true) { throw CoreError.failed("Try again later.") }
            if case .resume = request { XCTFail("The full source list was unavailable") }
            return list
        }
        await store.load()
        await store.importSessions()
        XCTAssertNil(store.summary)
        XCTAssertEqual(store.error, "Try again later.")
        client.interceptInherit { [list] _ in list }
        await store.discover()
        XCTAssertNil(store.error)
        XCTAssertEqual(store.loadState, .loaded)
    }

    func testARefreshFailureDoesNotReplaceTheReasonTheImportFailed() async {
        client.interceptInherit { [list] _ in list }
        await store.discover()
        client.interceptInherit { request in
            if case .resume = request { throw CoreError.failed("Choose a different account.") }
            throw CoreError.failed("The computer is busy.")
        }
        await store.importSessions()
        XCTAssertEqual(store.error, "Choose a different account.")
        XCTAssertEqual(store.summary?.skipped, 3)
        client.interceptInherit { [list] _ in list }
        await store.load()
        XCTAssertNil(store.error)
    }

    func testTurningOffClearsTheOldListEvenWhenReloadFails() async {
        client.interceptInherit { [list] _ in list }
        await store.discover()
        client.interceptInherit { request in
            if request == .set(enabled: false, onLimit: nil) { return Data(#"{"enabled":false,"on_limit":"ask"}"#.utf8) }
            throw CoreError.failed("Try again later.")
        }
        await store.setOn(false)
        XCTAssertFalse(store.isOn)
        XCTAssertTrue(store.sessions.isEmpty)
        XCTAssertTrue(store.importable(from: nil).isEmpty)
        XCTAssertEqual(store.error, "Try again later.")
    }

    func testSearchSelectionKeepsOnlyTheLatestDiscoveryInEitherOrder() async throws {
        let results = try CoreWire.libraryResults(Data(#"""
        {"scope_revision":"sample","matches":[{"kind":"history","title":"Plan","location":"Codex","excerpt":"","updated_at":2,"session_ref":"selected"}],"issues":[],"limited":false}
        """#.utf8))
        let match = try XCTUnwrap(results.matches.first)
        func page(_ name: String) -> Data {
            Data(#"""
            {"enabled":true,"days":14,"on_limit":"ask","tools":[],"sessions":[
                {"key":"work:1","tool":"Codex","title":"Plan","folder":"/Projects/\#(name)/Forecast","branch":"","model":"","stop":{"why":"finished"},"last_activity":2,"session_ref":"selected"}
            ]}
            """#.utf8)
        }
        let north = page("North")
        let south = page("South")
        for oldFirst in [true, false] {
            let client = PreviewCoreClient()
            let store = InheritStore(client: client)
            store.focusLibraryResult(match)
            let loading = expectation(description: "Initial search request sent")
            let discovering = expectation(description: "View discovery sent")
            let first = AsyncStream<Void>.makeStream()
            let second = AsyncStream<Void>.makeStream()
            client.interceptInherit { request in
                XCTAssertEqual(request, .sessions(all: true))
                loading.fulfill()
                for await _ in first.stream {}
                return north
            }
            let initial = Task { await store.load() }
            await fulfillment(of: [loading], timeout: 5)
            client.interceptInherit { request in
                XCTAssertEqual(request, .sessions(all: true))
                discovering.fulfill()
                for await _ in second.stream {}
                return south
            }
            let refresh = Task { await store.discover() }
            await fulfillment(of: [discovering], timeout: 5)
            if oldFirst {
                first.continuation.finish()
                await initial.value
                XCTAssertNil(store.discovered)
                XCTAssertTrue(store.sessions.isEmpty)
            }
            second.continuation.finish()
            await refresh.value
            XCTAssertEqual(store.sessions.map(\.folder), ["/Projects/South/Forecast"])
            if !oldFirst {
                first.continuation.finish()
                await initial.value
            }
            XCTAssertEqual(store.sessions.map(\.folder), ["/Projects/South/Forecast"])
            XCTAssertTrue(store.showingLibraryResult)
        }
    }

    func testAnOverlappingSettingsReadCannotDropSourcePreviews() async {
        client.interceptInherit { [store, client, list] _ in
            client.interceptInherit { request in
                if request == .sessions(all: true) { return list }
                return Data(#"{"enabled":true,"days":14,"on_limit":"ask","tools":[],"sessions":[]}"#.utf8)
            }
            await store.load()
            return list
        }
        await store.discover()
        XCTAssertEqual(store.sessions.map(\.key), ["work:1"])
        XCTAssertEqual(store.sources.map(\.count), [2, 1])
        XCTAssertEqual(store.importable(from: "home").map(\.key), ["home:1"])
    }

    func testAnOlderReadCannotRestoreSessionsAfterTurningOff() async {
        client.interceptInherit { [list] _ in list }
        await store.discover()
        client.interceptInherit { [store, client, list] _ in
            client.interceptInherit { _ in Data(#"{"enabled":false,"days":14,"on_limit":"ask","tools":[],"sessions":[]}"#.utf8) }
            await store.setOn(false)
            return list
        }
        await store.discover()
        XCTAssertFalse(store.isOn)
        XCTAssertTrue(store.sources.isEmpty)
        XCTAssertTrue(store.sessions.isEmpty)
        XCTAssertTrue(store.importable(from: nil).isEmpty)
    }
}
