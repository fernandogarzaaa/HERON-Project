import XCTest
import HeronCore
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
        await store.discover()
        XCTAssertEqual(store.sessions.map(\.key), ["work:21"])
        XCTAssertEqual(store.sessions.first?.title, match.title)
        XCTAssertFalse(store.showsFinished)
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
