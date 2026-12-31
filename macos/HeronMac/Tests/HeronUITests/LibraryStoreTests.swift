import XCTest
import HeronCore
@testable import HeronUI

@MainActor
final class LibraryStoreTests: XCTestCase {
    override func tearDown() {
        TestDefaults.removeAll()
        super.tearDown()
    }

    private func enabled(_ client: PreviewCoreClient) async throws -> LibraryStore {
        _ = try await client.library(.change(.enable))
        let store = LibraryStore(client: client)
        await store.load()
        XCTAssertEqual(store.status?.enabled, true)
        return store
    }

    func testRefreshWhilePausedDoesNotClearThePreviousScanOrIssueAnotherCommand() async throws {
        let status = try CoreWire.libraryStatus(Data(#"""
        {"enabled":true,"background_paused":true,"state":"complete","scope_revision":"held","files":32,"folders":3,
        "content":7,"unreadable":0,"omitted":0,"cloud_only":0,"roots":1,"sources":[]}
        """#.utf8))
        var changes = 0
        let store = LibraryStore { request in
            if case .change = request { changes += 1 }
            return .status(status)
        }
        await store.load()
        store.query = "inventory"
        store.refresh()
        await store.operation?.value
        XCTAssertEqual(changes, 0)
        XCTAssertEqual(store.status?.files, 32)
        XCTAssertEqual(store.query, "inventory")
    }

    func testOpeningAndCancellingNeverStartAScanAndConfirmationIsSingleUse() async {
        let client = PreviewCoreClient()
        let store = LibraryStore(client: client)
        store.requestToggle(true)
        store.confirm(.enable)
        XCTAssertNil(store.review)
        await store.load()
        store.requestToggle(true)
        XCTAssertEqual(store.review, .enable)
        store.confirm(.disable)
        store.cancelReview()
        store.confirm(.enable)
        store.refresh()
        store.stop()
        store.query = "Budget"
        store.search()
        XCTAssertEqual(client.filesRequests, [.library(.status)])
        store.requestToggle(true)
        store.confirm(.enable)
        store.confirm(.enable)
        store.refresh()
        XCTAssertEqual(store.phase, .changing(.enable))
        await store.operation?.value
        XCTAssertEqual(store.status?.state, .scanning)
        XCTAssertEqual(client.filesRequests, [.library(.status), .library(.change(.enable))])
        store.stop()
        await store.operation?.value
        XCTAssertEqual(store.status?.state, .stopped)
        XCTAssertTrue(store.status?.enabled == true)
        store.refresh()
        await store.operation?.value
        XCTAssertEqual(store.status?.state, .scanning)
        await store.watchScan(interval: .milliseconds(1))
        XCTAssertEqual(store.status?.state, .partial)
        XCTAssertEqual(client.filesRequests.suffix(3), [.library(.change(.stop)), .library(.change(.refresh)), .library(.status)])
    }

    func testQueryAndFilterEditsClearMatchesWithoutSearchingAgain() async throws {
        let client = PreviewCoreClient()
        let store = try await enabled(client)
        let reads = client.filesRequests
        store.query = "??"
        store.search()
        store.query = "  budget "
        store.source = .mac
        XCTAssertEqual(client.filesRequests, reads)
        store.search()
        await store.searchTask?.value
        guard case let .found(page) = store.results else { return XCTFail("Expected results") }
        XCTAssertEqual(page.matches.map(\.kind), [.file])
        let query = try XCTUnwrap(LibraryQuery("budget", scopeRevision: try XCTUnwrap(store.status?.scopeRevision)))
        XCTAssertEqual(client.filesRequests.suffix(2), [.library(.search(query: query, source: .mac)), .library(.status)])
        store.source = .all
        XCTAssertEqual(store.results, .idle)
        store.search()
        await store.searchTask?.value
        guard case let .found(all) = store.results else { return XCTFail("Expected local results") }
        XCTAssertEqual(all.matches.map(\.kind), [.file, .chat])
        XCTAssertFalse(all.issues.isEmpty)
        store.query = "No such file"
        XCTAssertEqual(store.results, .idle)
        store.search()
        await store.searchTask?.value
        guard case let .found(empty) = store.results else { return XCTFail("Expected an empty result") }
        XCTAssertTrue(empty.matches.isEmpty)
        XCTAssertFalse(empty.issues.isEmpty)
        XCTAssertTrue(client.sentMessages.isEmpty)
    }

    func testEarlySearchExpiresAfterTheMacScanWithoutAutomaticallySearchingAgain() async throws {
        let scanning = try CoreWire.libraryStatus(Data(#"""
        {"enabled":true,"scope_revision":"local","state":"scanning","files":0,"folders":0,"content":0,
        "unreadable":0,"omitted":0,"cloud_only":0,"roots":1,"sources":[]}
        """#.utf8))
        let finished = try CoreWire.libraryStatus(Data(#"""
        {"enabled":true,"scope_revision":"local","state":"complete","files":57,"folders":3,"content":11,
        "unreadable":0,"omitted":0,"cloud_only":0,"roots":1,"sources":[]}
        """#.utf8))
        let early = try CoreWire.libraryResults(Data(#"""
        {"scope_revision":"local","matches":[],"mac_scan_in_progress":true,"issues":["Indexing"],"limited":false}
        """#.utf8))
        let current = try CoreWire.libraryResults(Data(#"""
        {"scope_revision":"local","matches":[{"kind":"file","title":"Agenda","location":"Projects","excerpt":"Budget"}],
        "mac_scan_in_progress":false,"issues":[],"limited":false}
        """#.utf8))
        for finishDuringRequest in [false, true] {
            var progress = scanning
            var searches = 0
            let store = LibraryStore { request in
                if request == .status { return .status(progress) }
                guard case .search = request else { throw CoreError.notFound }
                searches += 1
                if searches == 1 {
                    if finishDuringRequest { progress = finished }
                    return .results(early)
                }
                return .results(current)
            }
            await store.load()
            store.source = finishDuringRequest ? .mac : .all
            store.query = "budget"
            store.search()
            await store.searchTask?.value
            if !finishDuringRequest {
                XCTAssertEqual(store.results, .found(early))
                progress = finished
                await store.load()
            }
            XCTAssertEqual(store.status?.state, .complete)
            if case .found = store.results { XCTFail("First batch still shown after the scan finished") }
            XCTAssertEqual(store.query, "budget")
            XCTAssertEqual(store.source, finishDuringRequest ? .mac : .all)
            XCTAssertTrue(store.canSearch)
            XCTAssertEqual(searches, 1)
            store.search()
            await store.searchTask?.value
            XCTAssertEqual(store.results, .found(current))
            XCTAssertEqual(searches, 2)
        }
    }

    func testScanTickJoiningASuspendedSearchCheckKeepsValidResults() async throws {
        let client = PreviewCoreClient()
        let scanning = try await client.library(.change(.enable))
        var reads = 0
        var pending: CheckedContinuation<LibraryResponse, Never>?
        let store = LibraryStore { request in
            if request == .status {
                reads += 1
                if reads == 1 { return scanning }
                if reads == 2 { return await withCheckedContinuation { pending = $0 } }
            }
            return try await client.library(request)
        }
        await store.load()
        let initialCount = store.status?.files
        store.query = "budget"
        store.search()
        let search = store.searchTask
        for _ in 0..<2000 where pending == nil { await Task.yield() }
        var started = false
        let tick = Task {
            started = true
            return await store.load()
        }
        for _ in 0..<2000 where !started { await Task.yield() }
        XCTAssertTrue(started)
        XCTAssertEqual(store.results, .searching)
        let progress = try await client.library(.status)
        try XCTUnwrap(pending).resume(returning: progress)
        let tickAccepted = await tick.value
        await search?.value
        XCTAssertTrue(tickAccepted)
        XCTAssertEqual(reads, 2)
        XCTAssertEqual(store.status?.state, .partial)
        XCTAssertNotEqual(store.status?.files, initialCount)
        guard case let .found(page) = store.results else { return XCTFail("The poll discarded a valid page") }
        XCTAssertEqual(page.matches.map(\.kind), [.file, .chat])
    }

    func testAPollStartedBeforeTheSearchCannotVerifyAPageAfterAccessWasRemoved() async throws {
        let client = PreviewCoreClient()
        let scanning = try await client.library(.change(.enable))
        var reads = 0
        var returned = false
        var pending: CheckedContinuation<LibraryResponse, Never>?
        let store = LibraryStore { request in
            if request == .status {
                reads += 1
                if reads == 1 { return scanning }
                if reads == 2 { return await withCheckedContinuation { pending = $0 } }
            }
            let reply = try await client.library(request)
            if case .search = request {
                _ = try await client.library(.change(.disable))
                returned = true
            }
            return reply
        }
        await store.load()
        let poll = Task { _ = await store.load() }
        for _ in 0..<2000 where pending == nil { await Task.yield() }
        store.query = "budget"
        store.search()
        let search = store.searchTask
        for _ in 0..<2000 where !returned { await Task.yield() }
        XCTAssertTrue(returned)
        XCTAssertEqual(store.results, .searching)
        try XCTUnwrap(pending).resume(returning: scanning)
        await poll.value
        await search?.value
        XCTAssertEqual(reads, 3)
        XCTAssertEqual(store.status?.state, .off)
        XCTAssertEqual(store.results, .idle)
        XCTAssertTrue(store.query.isEmpty)
    }

    func testAPageFromADifferentRevisionIsHiddenEvenIfTheDisplayedStatusDidNotChange() async throws {
        let client = PreviewCoreClient()
        let other = PreviewCoreClient()
        _ = try await client.library(.change(.enable))
        _ = try await other.library(.change(.enable))
        _ = try await other.library(.change(.refresh))
        let query = try XCTUnwrap(LibraryQuery("budget"))
        let reply = try await other.library(.search(query: query, source: .all))
        guard case let .results(page) = reply else { return XCTFail("Expected a search page") }
        XCTAssertFalse(page.matches.isEmpty)
        let store = LibraryStore { request in
            if case .search = request { return reply }
            return try await client.library(request)
        }
        await store.load()
        XCTAssertNotEqual(store.status?.scopeRevision, page.scopeRevision)
        store.query = query.text
        store.search()
        await store.searchTask?.value
        guard case .unknown = store.phase else { return XCTFail("Expected an access check") }
        XCTAssertEqual(store.results, .idle)
        XCTAssertTrue(store.query.isEmpty)
    }

    func testRejectedSearchReloadsTheRevisionAndDropsTheSupersededQuery() async throws {
        let client = PreviewCoreClient()
        _ = try await client.library(.change(.enable))
        let store = LibraryStore { try await client.library($0) }
        await store.load()
        let previous = try XCTUnwrap(store.status?.scopeRevision)
        store.query = "budget"
        _ = try await client.library(.change(.refresh))
        store.search()
        await store.searchTask?.value
        let current = try XCTUnwrap(store.status?.scopeRevision)
        XCTAssertNotEqual(previous, current)
        XCTAssertEqual(store.results, .idle)
        XCTAssertTrue(store.query.isEmpty)
    }

    func testUnknownAccessDuringASharedReadHidesThePageAndAbortsTheDraft() async throws {
        let client = PreviewCoreClient()
        _ = try await client.library(.change(.enable))
        var fail = false
        var checks = 0
        var pending: CheckedContinuation<Void, Never>?
        let store = LibraryStore { request in
            if request == .status && fail {
                checks += 1
                if checks == 1 { await withCheckedContinuation { pending = $0 } }
                throw CoreError.failed("Sensitive access detail")
            }
            return try await client.library(request)
        }
        await store.load()
        let app = try XCTUnwrap(store.status?.sources.first { $0.id == "app:gitlab" })
        fail = true
        store.query = "budget"
        store.search()
        let search = store.searchTask
        for _ in 0..<2000 where pending == nil { await Task.yield() }
        store.prepareDraft(for: app) { _ in XCTFail("An uncertain read cannot authorize a draft"); return true }
        let draft = store.draftTask
        XCTAssertEqual(store.drafting, app.id)
        await Task.yield()
        try XCTUnwrap(pending).resume()
        await search?.value
        await draft?.value
        guard case let .unknown(problem) = store.phase else { return XCTFail("Expected unconfirmed access") }
        XCTAssertFalse(problem.contains("Sensitive"))
        XCTAssertEqual(checks, 1)
        XCTAssertEqual(store.results, .idle)
        XCTAssertEqual(store.query, "budget")
        XCTAssertFalse(store.canSearch)
        XCTAssertNil(store.drafting)
    }

    func testDismissalAndQueryChangesCancelAnUnfinishedDraftCheck() async throws {
        for dismiss in [false, true] {
            let client = PreviewCoreClient()
            _ = try await client.library(.change(.enable))
            var delay = false
            var pending: CheckedContinuation<Void, Never>?
            let store = LibraryStore { request in
                if request == .status && delay { await withCheckedContinuation { pending = $0 } }
                return try await client.library(request)
            }
            await store.load()
            let app = try XCTUnwrap(store.status?.sources.first { $0.id == "app:gitlab" })
            delay = true
            store.query = "budget"
            store.prepareDraft(for: app) { _ in XCTFail("A superseded draft opened"); return true }
            let draft = store.draftTask
            for _ in 0..<2000 where pending == nil { await Task.yield() }
            if dismiss { store.leave() } else { store.query = "revised" }
            try XCTUnwrap(pending).resume()
            await draft?.value
            XCTAssertNil(store.drafting)
            XCTAssertEqual(store.query, dismiss ? "" : "revised")
            if dismiss { XCTAssertNil(store.status) }
        }
    }

    func testSyncedEmailIsASeparateLocalSourceAndSelectingItDoesNotSearch() async throws {
        let client = PreviewCoreClient()
        let store = try await enabled(client)
        let before = client.filesRequests
        store.query = "budget"
        store.source = .email
        XCTAssertEqual(store.source.label, "Synced email")
        XCTAssertEqual(client.filesRequests, before)
        store.search()
        await store.searchTask?.value
        let query = try XCTUnwrap(LibraryQuery("budget", scopeRevision: try XCTUnwrap(store.status?.scopeRevision)))
        XCTAssertEqual(client.filesRequests, before + [.library(.search(query: query, source: .email)), .library(.status)])
        guard case let .found(page) = store.results else { return XCTFail("Missing local search report") }
        XCTAssertTrue(page.matches.isEmpty)
        XCTAssertEqual(page.issues, ["Email needs sign-in."])
        XCTAssertTrue(client.sentMessages.isEmpty)
    }

    func testAReadStartedBeforeDisableCannotRestoreEnabledState() async throws {
        let client = PreviewCoreClient()
        let previous = try await client.library(.change(.enable))
        var delayed = false
        var pending: CheckedContinuation<LibraryResponse, Never>?
        let store = LibraryStore { request in
            if request == .status && delayed { return await withCheckedContinuation { pending = $0 } }
            return try await client.library(request)
        }
        await store.load()
        store.query = "budget"
        store.search()
        await store.searchTask?.value
        delayed = true
        let read = Task { _ = await store.load() }
        for _ in 0..<2000 where pending == nil { await Task.yield() }
        store.requestToggle(false)
        XCTAssertEqual(store.review, .disable)
        store.confirm(.disable)
        XCTAssertEqual(store.results, .idle)
        XCTAssertTrue(store.query.isEmpty)
        await store.operation?.value
        try XCTUnwrap(pending).resume(returning: previous)
        await read.value
        XCTAssertEqual(store.status?.state, .off)
        XCTAssertEqual(store.results, .idle)
        XCTAssertFalse(store.canSearch)
    }

    func testLateSearchCannotWinAfterEditingBackChangingSourceRevokingAccessOrClosing() async throws {
        for change in ["edit", "filter", "revoke", "close", "disable"] {
            let client = PreviewCoreClient()
            _ = try await client.library(.change(.enable))
            let query = try XCTUnwrap(LibraryQuery("budget"))
            let previous = try await client.library(.search(query: query, source: .all))
            var pending: CheckedContinuation<LibraryResponse, Never>?
            let store = LibraryStore { request in
                if case .search = request { return await withCheckedContinuation { pending = $0 } }
                return try await client.library(request)
            }
            await store.load()
            store.query = query.text
            store.search()
            let search = store.searchTask
            for _ in 0..<2000 where pending == nil { await Task.yield() }
            switch change {
            case "edit":
                store.query = "other"
                store.query = query.text
            case "filter":
                store.source = .history
            case "revoke":
                _ = try await client.library(.change(.disable))
                await store.load()
            case "close":
                store.leave()
            default:
                store.requestToggle(false)
                store.confirm(.disable)
                await store.operation?.value
            }
            try XCTUnwrap(pending).resume(returning: previous)
            await search?.value
            XCTAssertEqual(store.results, .idle, change)
            if change != "edit" && change != "filter" { XCTAssertTrue(store.query.isEmpty, change) }
        }
    }

    func testFailedStatusAndRefreshClearPrivateDataAndRequireAConfirmedState() async throws {
        for failure in [LibraryRequest.status, .change(.refresh)] {
            let client = PreviewCoreClient()
            _ = try await client.library(.change(.enable))
            var failing = false
            let store = LibraryStore { request in
                if failing && request == failure { throw CoreError.failed("untrusted private detail") }
                return try await client.library(request)
            }
            await store.load()
            store.query = "budget"
            store.source = .history
            store.search()
            await store.searchTask?.value
            failing = true
            if failure == .status { await store.load() } else {
                store.refresh()
                await store.operation?.value
            }
            guard case let .unknown(problem) = store.phase else { return XCTFail("Expected unknown access") }
            XCTAssertFalse(problem.contains("private"))
            XCTAssertNil(store.status)
            XCTAssertEqual(store.results, .idle)
            let typed = failure == .status ? "budget" : ""
            XCTAssertEqual(store.query, typed)
            XCTAssertFalse(store.canSearch)
            store.requestToggle(true)
            XCTAssertNil(store.review)
            failing = false
            await store.load()
            XCTAssertEqual(store.status?.enabled, true)
            XCTAssertEqual(store.results, .idle)
            XCTAssertEqual(store.query, typed)
            XCTAssertEqual(store.source, failure == .status ? .history : .all)
            XCTAssertEqual(store.canSearch, failure == .status)
        }
    }

    func testAccessThatChangedDuringAFailureStillDropsTheSearch() async throws {
        let client = PreviewCoreClient()
        _ = try await client.library(.change(.enable))
        var failing = false
        let store = LibraryStore { request in
            if failing { throw CoreError.failed("Offline") }
            return try await client.library(request)
        }
        await store.load()
        store.query = "budget"
        failing = true
        await store.load()
        XCTAssertEqual(store.query, "budget")
        _ = try await client.library(.change(.refresh))
        failing = false
        await store.load()
        XCTAssertTrue(store.query.isEmpty)
    }

    func testARevocationOutsideSettingsWhileSearchingPreventsPublishingMatches() async throws {
        let client = PreviewCoreClient()
        _ = try await client.library(.change(.enable))
        let store = LibraryStore { request in
            let reply = try await client.library(request)
            if case .search = request { _ = try await client.library(.change(.disable)) }
            return reply
        }
        await store.load()
        store.query = "budget"
        store.search()
        await store.searchTask?.value
        XCTAssertEqual(store.status?.state, .off)
        XCTAssertEqual(store.results, .idle)
        XCTAssertTrue(store.query.isEmpty)
    }

    func testAChangedSourceClearsResultsWhileMacSearchRemainsEnabled() async throws {
        let client = PreviewCoreClient()
        let selected = "/sample/Travel"
        _ = try await client.fileFolders(.add(path: selected))
        let store = try await enabled(client)
        store.query = "budget"
        store.search()
        await store.searchTask?.value
        guard case .found = store.results else { return XCTFail("Expected results") }
        _ = try await client.fileFolders(.remove(path: selected))
        await store.load()
        XCTAssertEqual(store.status?.enabled, true)
        XCTAssertTrue(store.query.isEmpty)
        XCTAssertEqual(store.results, .idle)
    }

    func testDisconnectingSelectedFoldersExplainsTheIndependentMacIndex() {
        let row = ConnectionInfo(id: "documents", name: "Your files", connected: true, detail: "1 folder")
        let text = SourceCopy.forgetSentence(row)
        XCTAssertTrue(text.contains("Mac-wide search"))
        XCTAssertTrue(text.contains("turn off"))
        XCTAssertTrue(text.contains("Search across this Mac and connected accounts"))
        XCTAssertFalse(text.contains("stop reading your folders"))
    }

    func testSettingsReloadRechecksReplacedFoldersWithTheSameCounts() async throws {
        let client = PreviewCoreClient()
        let settings = SettingsStore(client: client)
        let library = settings.library
        let before = try await client.fileFolders(.add(path: "/sample/Before"))
        _ = try await client.library(.change(.enable))
        await library.load()
        let original = try XCTUnwrap(library.status?.scopeRevision)
        library.query = "budget"
        library.search()
        await library.searchTask?.value
        guard case let .found(page) = library.results, !page.matches.isEmpty else { return XCTFail("Expected results") }
        _ = try await client.fileFolders(.remove(path: "/sample/Before"))
        let after = try await client.fileFolders(.add(path: "/sample/After"))
        XCTAssertEqual(before.folders.count, after.folders.count)
        XCTAssertEqual(before.files, after.files)
        let count = client.filesRequests.count
        await settings.load()
        XCTAssertEqual(library.status?.enabled, true)
        XCTAssertNotEqual(library.status?.scopeRevision, original)
        XCTAssertTrue(library.query.isEmpty)
        XCTAssertEqual(library.results, .idle)
        XCTAssertEqual(Array(client.filesRequests.dropFirst(count)), [.library(.status)])
        XCTAssertTrue(client.sentMessages.isEmpty)
    }

    func testSettingsReloadLeavesAnInactiveSearchClosed() async throws {
        let client = PreviewCoreClient()
        let settings = SettingsStore(client: client)
        await settings.load()
        XCTAssertTrue(client.filesRequests.isEmpty)
        _ = try await client.library(.change(.enable))
        await settings.library.load()
        settings.library.leave()
        let reads = client.filesRequests
        await settings.load()
        XCTAssertNil(settings.library.status)
        XCTAssertEqual(client.filesRequests, reads)
    }

    func testFailedSearchCannotKeepThePreviousPageOrExposeTransportDetails() async throws {
        let client = PreviewCoreClient()
        _ = try await client.library(.change(.enable))
        var failing = false
        let store = LibraryStore { request in
            if case .search = request, failing { throw CoreError.failed("Private server details") }
            return try await client.library(request)
        }
        await store.load()
        store.query = "budget"
        store.search()
        await store.searchTask?.value
        guard case .found = store.results else { return XCTFail("Expected a page") }
        failing = true
        store.search()
        XCTAssertEqual(store.results, .searching)
        await store.searchTask?.value
        XCTAssertEqual(store.results, .failed)
        XCTAssertTrue(store.canSearch)
        XCTAssertTrue(client.sentMessages.isEmpty)
    }

    func testAnExternalToggleInvalidatesAnOpenConfirmation() async throws {
        let client = PreviewCoreClient()
        let store = LibraryStore(client: client)
        await store.load()
        store.requestToggle(true)
        _ = try await client.library(.change(.enable))
        await store.load()
        XCTAssertNil(store.review)
        let reads = client.filesRequests
        store.confirm(.enable)
        XCTAssertEqual(client.filesRequests, reads)
    }

    func testReopeningDuringAChangeWaitsForTheCommandBeforeReadingBack() async throws {
        let client = PreviewCoreClient()
        var pending: CheckedContinuation<Void, Never>?
        let store = LibraryStore { request in
            if request == .change(.enable) { await withCheckedContinuation { pending = $0 } }
            return try await client.library(request)
        }
        await store.load()
        store.requestToggle(true)
        store.confirm(.enable)
        for _ in 0..<2000 where pending == nil { await Task.yield() }
        store.leave()
        let reopen = Task { await store.reconnect() }
        await Task.yield()
        XCTAssertEqual(client.filesRequests, [.library(.status)])
        try XCTUnwrap(pending).resume()
        await reopen.value
        XCTAssertEqual(client.filesRequests, [.library(.status), .library(.change(.enable)), .library(.status)])
        XCTAssertEqual(store.status?.state, .partial)
    }

    func testAppHandoffUsesOnlyTheTypedQueryAndCurrentAppAndNeverSends() async throws {
        let client = PreviewCoreClient()
        let store = try await enabled(client)
        let model = AppModel(client: client, preferences: DisplayPreferences(defaults: TestDefaults.make()), userFirstName: "Sam")
        try await client.acceptRiskNotice(version: 3)
        await model.finishFirstRun(opening: .inbox)
        client.seedSession(id: "existing", title: "Existing conversation", origin: SessionSummary.typedOrigin)
        await model.chat.open(id: "existing")
        XCTAssertEqual(model.chat.currentSessionID, "existing")
        let app = try XCTUnwrap(store.status?.sources.first { $0.id == "app:gitlab" })
        let email = try XCTUnwrap(store.status?.sources.first { $0.id == "email" })
        let draft = { (text: String) in model.prepareLibraryDraft(text) }
        store.prepareDraft(for: app, using: draft)
        await store.draftTask?.value
        XCTAssertTrue(model.chat.composer.isEmpty)
        store.query = "budget"
        store.search()
        await store.searchTask?.value
        store.prepareDraft(for: email, using: draft)
        await store.draftTask?.value
        XCTAssertTrue(model.chat.composer.isEmpty)
        model.chat.composer = "Keep my draft"
        store.prepareDraft(for: app, using: draft)
        await store.draftTask?.value
        XCTAssertEqual(model.chat.composer, "Keep my draft")
        XCTAssertEqual(model.chat.currentSessionID, "existing")
        XCTAssertNotNil(store.draftProblem)
        model.chat.composer = ""
        let attachment = SharedItem(kind: .document, name: "notes.txt", text: "Keep me")
        model.chat.share([attachment])
        store.prepareDraft(for: app, using: draft)
        await store.draftTask?.value
        XCTAssertEqual(model.chat.attachments, [attachment])
        XCTAssertTrue(model.chat.composer.isEmpty)
        XCTAssertEqual(model.chat.currentSessionID, "existing")
        model.chat.share([])
        store.prepareDraft(for: app, using: draft)
        await store.draftTask?.value
        XCTAssertEqual(model.selection, .chat)
        XCTAssertNil(model.chat.currentSessionID)
        XCTAssertTrue(model.chat.composer.contains("GitLab"))
        XCTAssertTrue(model.chat.composer.contains("budget"))
        XCTAssertFalse(model.chat.composer.contains("Budget notes.txt"))
        XCTAssertFalse(model.chat.composer.contains("app:gitlab"))
        XCTAssertTrue(client.sentMessages.isEmpty)
        XCTAssertNil(store.draftProblem)
        store.leave()
        store.prepareDraft(for: app) { _ in XCTFail("Stale app"); return true }
        await store.draftTask?.value
    }

    func testAChangedRevisionPreventsDraftingEvenWithTheSameAppAndScanTime() async throws {
        let client = PreviewCoreClient()
        let store = try await enabled(client)
        let app = try XCTUnwrap(store.status?.sources.first { $0.id == "app:gitlab" })
        let before = try XCTUnwrap(store.status)
        store.query = "budget"
        _ = try await client.library(.change(.disable))
        _ = try await client.library(.change(.enable))
        store.prepareDraft(for: app) { _ in XCTFail("Access changed before draft"); return true }
        await store.draftTask?.value
        XCTAssertNotEqual(store.status?.scopeRevision, before.scopeRevision)
        XCTAssertEqual(store.status?.startedAt, before.startedAt)
        XCTAssertEqual(store.status?.sources, before.sources)
        XCTAssertTrue(store.query.isEmpty)
        XCTAssertTrue(client.sentMessages.isEmpty)
    }

    func testDismissDuringAReadCannotReopenOrStartAPassivePoll() async throws {
        let client = PreviewCoreClient()
        let scanning = try await client.library(.change(.enable))
        var reads = 0
        var pending: CheckedContinuation<LibraryResponse, Never>?
        let store = LibraryStore { request in
            if request == .status {
                reads += 1
                if reads == 2 { return await withCheckedContinuation { pending = $0 } }
            }
            return scanning
        }
        await store.load()
        store.query = "budget"
        store.requestToggle(false)
        let poll = Task { await store.load() }
        for _ in 0..<2000 where pending == nil { await Task.yield() }
        store.leave()
        try XCTUnwrap(pending).resume(returning: scanning)
        let accepted = await poll.value
        XCTAssertFalse(accepted)
        await store.load()
        XCTAssertNil(store.status)
        XCTAssertTrue(store.query.isEmpty)
        XCTAssertNil(store.review)
        XCTAssertEqual(reads, 2)
        await store.reconnect()
        XCTAssertEqual(store.status?.state, .scanning)
    }

    func testIdleAndCancelledScanWatchesDoNotReadAgain() async {
        let client = PreviewCoreClient()
        let store = LibraryStore(client: client)
        await store.load()
        await store.watchScan(interval: .milliseconds(1))
        XCTAssertEqual(client.filesRequests, [.library(.status)])
        store.requestToggle(true)
        store.confirm(.enable)
        await store.operation?.value
        let reads = client.filesRequests
        let watch = Task { await store.watchScan(interval: .seconds(60)) }
        watch.cancel()
        await watch.value
        XCTAssertEqual(client.filesRequests, reads)
        await store.load()
        XCTAssertEqual(store.status?.state, .partial)
        await store.watchScan(interval: .milliseconds(1))
        XCTAssertEqual(client.filesRequests, reads + [.library(.status)])
    }

    func testHandoffLeavesAnAttachmentThatIsStillBeingReadAlone() async throws {
        let client = PreviewCoreClient()
        let model = AppModel(client: client, preferences: DisplayPreferences(defaults: TestDefaults.make()), userFirstName: "Sam")
        try await client.acceptRiskNotice(version: 3)
        await model.finishFirstRun(opening: .inbox)
        model.chat.readAttachment = { [weak model] url in
            let accepted = await model?.prepareLibraryDraft("Search GitLab for budget")
            XCTAssertEqual(accepted, false)
            return SharedItem(kind: .document, name: url.lastPathComponent, text: "Keep this")
        }
        await model.chat.attach([URL(fileURLWithPath: "/sample/Notes.txt")])
        XCTAssertEqual(model.chat.attachments.map(\.name), ["Notes.txt"])
        XCTAssertTrue(model.chat.composer.isEmpty)
        XCTAssertTrue(client.sentMessages.isEmpty)
    }
}
