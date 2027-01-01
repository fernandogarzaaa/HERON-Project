import XCTest
import Foundation
import JavaScriptCore
import HeronCore
@testable import HeronUI

@MainActor
final class MailHistorySearchTests: XCTestCase {
    private actor Mail: MailHistoryReading {
        let running: Bool
        let answer: @Sendable () async throws -> MailHistoryResults
        private(set) var queries: [String] = []
        private(set) var refreshes = 0

        init(running: Bool = true, answer: @escaping @Sendable () async throws -> MailHistoryResults) {
            self.running = running
            self.answer = answer
        }

        nonisolated func isMailRunning() -> Bool { running }
        func messages() async throws -> [LocalMailMessage] {
            refreshes += 1
            return []
        }

        func searchHistory(_ query: MailHistoryQuery) async throws -> MailHistoryResults {
            queries.append(query.text)
            return try await answer()
        }
    }

    private let archived = MailHistoryResults(
        matches: [.init(account: "Work", mailbox: "Archive", sender: "Dana", subject: "Invoice", received: 946684800)],
        mailboxes: 2, skipped: 0, stop: .finished
    )

    private func makeStore(_ client: PreviewCoreClient, _ reader: any LocalMailAccess) async -> SettingsStore {
        let store = SettingsStore(client: client, localCalendar: FakeCalendar(), localMail: reader)
        await store.reloadConnections()
        return store
    }

    func testOnlyReviewedQueryRunsOnceAndNeverEntersSync() async throws {
        let mail = Mail { [archived] in archived }
        let client = PreviewCoreClient()
        let store = await makeStore(client, mail)
        let search = MailHistorySearch()
        XCTAssertFalse(store.canSearchMailHistory)
        search.draft = "invoice"
        search.review()
        search.confirm(in: store)
        XCTAssertEqual(search.phase, .failed(.disconnected))
        let connected = await store.connectLocalMail()
        XCTAssertTrue(connected)
        XCTAssertTrue(store.canSearchMailHistory)
        await store.refreshLocalMailIfConnected()
        let before = client.sourceRequests
        let refreshes = await mail.refreshes
        XCTAssertEqual(refreshes, 2)

        search.review()
        search.draft = "  Dana "
        search.confirm(in: store)
        XCTAssertEqual(search.phase, .editing)
        XCTAssertNil(search.operation)
        let unapproved = await mail.queries
        XCTAssertEqual(unapproved, [])
        search.review()
        XCTAssertEqual(search.phase, .review(try XCTUnwrap(MailHistoryQuery("Dana"))))
        search.confirm(in: store)
        search.confirm(in: store)
        let task = try XCTUnwrap(search.operation)
        await task.value
        XCTAssertEqual(search.phase, .results(archived))
        search.confirm(in: store)
        XCTAssertNil(search.operation)
        let queries = await mail.queries
        XCTAssertEqual(queries, ["Dana"])
        XCTAssertEqual(client.sourceRequests, before)
        search.close()
        XCTAssertEqual(search.draft, "")
        XCTAssertEqual(search.phase, .editing)
    }

    func testNoBlankMultilineOrOverlongSearchAndNoFallbackToRefresh() async throws {
        let search = MailHistorySearch()
        for invalid in ["", " \n ", "a\nb", "a\u{0}b", String(repeating: "X", count: 161)] {
            search.draft = invalid
            search.review()
            XCTAssertEqual(search.phase, .editing)
        }
        let client = PreviewCoreClient()
        try await client.connectSource(.localMail(messages: []))
        let mail = FakeMail(result: .success([]))
        let store = await makeStore(client, mail)
        XCTAssertFalse(store.canSearchMailHistory)
        search.draft = "expense"
        search.review()
        search.confirm(in: store)
        XCTAssertEqual(search.phase, .failed(.disconnected))
        XCTAssertEqual(mail.calls, 0)
    }

    func testClosedMailAndStaleOrUnavailableConnectionCannotStartARead() async throws {
        let client = PreviewCoreClient()
        try await client.connectSource(.localMail(messages: []))
        let mail = Mail(running: false) { [archived] in archived }
        let store = await makeStore(client, mail)
        let search = MailHistorySearch()
        search.draft = "invoice"
        for expected in [MailHistoryIssue.notRunning, .disconnected, .disconnected] {
            search.review()
            search.confirm(in: store)
            let task = try XCTUnwrap(search.operation)
            await task.value
            XCTAssertEqual(search.phase, .failed(expected))
            if expected == .notRunning {
                client.failNextSettingsRead(with: .notFound)
            } else {
                try await client.disconnectSource(id: "mail_local")
            }
        }
        let queries = await mail.queries
        XCTAssertEqual(queries, [])
    }

    func testRevocationDuringReadDiscardsResults() async throws {
        let client = PreviewCoreClient()
        try await client.connectSource(.localMail(messages: []))
        let mail = Mail { [archived] in
            try await client.disconnectSource(id: "mail_local")
            return archived
        }
        let store = await makeStore(client, mail)
        let search = MailHistorySearch()
        search.draft = "invoice"
        search.review()
        search.confirm(in: store)
        let task = try XCTUnwrap(search.operation)
        await task.value
        XCTAssertEqual(search.phase, .failed(.disconnected))
    }

    func testClosingDuringAnUncooperativeReadCannotRestorePrivateResults() async throws {
        let search = MailHistorySearch()
        let client = PreviewCoreClient()
        try await client.connectSource(.localMail(messages: []))
        let mail = Mail { [archived] in
            await search.close()
            return archived
        }
        let store = await makeStore(client, mail)
        search.draft = "invoice"
        search.review()
        search.confirm(in: store)
        let task = try XCTUnwrap(search.operation)
        await task.value
        XCTAssertTrue(task.isCancelled)
        XCTAssertEqual(search.phase, .editing)
        XCTAssertEqual(search.draft, "")
    }

    func testStaticMailFilterSearchesNestedMailboxesAtAnyAgeWithoutReadingBodies() throws {
        let query = try XCTUnwrap(MailHistoryQuery(#"Dana "Q4" \ Ω"#))
        let data = try MailHistoryBridge.input(query, pid: 42)
        XCTAssertFalse(MailHistoryBridge.script.contains(query.text))
        let context = try XCTUnwrap(JSContext())
        context.setObject(String(decoding: data, as: UTF8.self), forKeyedSubscript: "input" as NSString)
        context.evaluateScript(MailHistoryBridge.script)
        context.evaluateScript(#"""
        const request = JSON.parse(input)
        const old = new Date(946684800000)
        function message(from, title) {
            return {sender: () => from, subject: () => title, dateReceived: () => old,
                    content: () => { throw {errorNumber: -1743} }}
        }
        function mailbox(label, children, entries) {
            return {name: () => label, mailboxes: () => children,
                    messages: {whose: condition => () => entries.filter(row =>
                        row.subject().includes(condition._or[0].subject._contains) ||
                        row.sender().includes(condition._or[1].sender._contains))}}
        }
        const nested = mailbox("Archive", [], [message("Pat", request.query), message(request.query, "Invoice"), message("Other", "Hi")])
        const inbox = mailbox("Inbox", [nested], [])
        const bad = {name: () => "Unavailable", mailboxes: () => [], messages: {whose: () => { throw {errorNumber: -1728} }}}
        const active = {enabled: () => true, name: () => "Work", mailboxes: () => [inbox, bad]}
        const disabled = {enabled: () => false, mailboxes: () => { throw {errorNumber: -1743} }}
        const accounts = [active, disabled]
        function deniedAfterMatches() {
            const restricted = {name: () => "Private", mailboxes: () => [], messages: {whose: () => { throw {errorNumber: -1743} }}}
            const account = {enabled: () => true, name: () => "Work", mailboxes: () => [nested, restricted]}
            try { return searchMail([account], request) } catch (error) { return problem(error) }
        }
        """#)
        XCTAssertNil(context.exception)
        let response = try XCTUnwrap(context.evaluateScript("JSON.stringify(searchMail(accounts, request))")?.toString())
        let page = try MailHistoryBridge.parse(Data(response.utf8))
        XCTAssertEqual(page.mailboxes, 2)
        XCTAssertEqual(page.skipped, 1)
        XCTAssertTrue(page.partial)
        XCTAssertEqual(page.matches.map(\.mailbox), ["Inbox / Archive", "Inbox / Archive"])
        XCTAssertEqual(page.matches.map(\.sender), ["Pat", query.text])
        XCTAssertEqual(page.matches.map(\.subject), [query.text, "Invoice"])
        XCTAssertEqual(page.matches.first?.received, 946684800)
        let old = LocalMailMessage(id: "m", subject: query.text, date: 946684800)
        XCTAssertEqual(LocalMailPolicy.prepare([old], now: Date(timeIntervalSince1970: 1_800_000_000)), [])

        XCTAssertEqual(context.evaluateScript("deniedAfterMatches()")?.toString(), "denied")
        let limited = try XCTUnwrap(context.evaluateScript("request.limit = 1; JSON.stringify(searchMail(accounts, request))")?.toString())
        let subset = try MailHistoryBridge.parse(Data(limited.utf8))
        XCTAssertEqual(subset.matches.count, 1)
        XCTAssertEqual(subset.stop, .limit)
        XCTAssertTrue(subset.partial)
        XCTAssertEqual(context.evaluateScript("searchMail([disabled], request)")?.toString(), "noAccounts")
        XCTAssertEqual(context.evaluateScript("request.seconds = 0; searchMail(accounts, request)")?.toString(), "timeout")
        XCTAssertNil(context.exception)
    }

    func testFailedReadsCannotLookLikeEmptyResults() throws {
        for code in [MailHistoryIssue.denied, .noAccounts, .timeout, .notRunning, .unreadable] {
            XCTAssertThrowsError(try MailHistoryBridge.parse(JSONEncoder().encode(code.rawValue))) {
                XCTAssertEqual($0 as? MailHistoryIssue, code)
            }
        }
        for invalid in ["", "{}", #"{"matches":[],"stop":"finished","mailboxes":0,"skipped":1}"#] {
            XCTAssertThrowsError(try MailHistoryBridge.parse(Data(invalid.utf8))) {
                XCTAssertEqual($0 as? MailHistoryIssue, .unreadable)
            }
        }
        let empty = try MailHistoryBridge.parse(Data(#"{"matches":[],"stop":"finished","mailboxes":2,"skipped":0}"#.utf8))
        XCTAssertTrue(empty.matches.isEmpty)
        XCTAssertFalse(empty.partial)
    }
}
