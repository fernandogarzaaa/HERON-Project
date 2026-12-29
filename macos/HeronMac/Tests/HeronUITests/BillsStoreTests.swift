import XCTest
@testable import HeronCore
@testable import HeronUI

@MainActor
final class BillsStoreTests: XCTestCase {
    private func makeStore(_ hook: @escaping @Sendable (BillRequest) async throws -> Data?) -> BillsStore {
        let client = PreviewCoreClient(endpoint: CoreEndpoint(port: 1, token: "t", backgroundOwner: true, version: "test"), now: Date(timeIntervalSince1970: 1_795_003_200))
        client.interceptBills(hook)
        return BillsStore(client: client)
    }

    private nonisolated static func row(_ name: String, sub: Bool = true, new: Bool = false, ended: String = "null", events: String = "") -> String {
        #"{"id":"\#(name)","name":"\#(name)","address":"billing@x.test","write_to":"billing@x.test","subscription":\#(sub),"amount":{"cents":1299,"currency":"USD"},"every":"month","last_paid":"2026-12-05","next":null,"events":[\#(events)],"is_new":\#(new),"asked_to_cancel":null,"ended":\#(ended),"draft":"Please cancel.","quote":"Total $12.99 a month","subject":"Receipt","at":1,"where_to_cancel":null}"#
    }
    private nonisolated static func event(_ what: String, _ day: String) -> String {
        #"{"what":"\#(what)","day":"\#(day)","amount":{"cents":1499,"currency":"USD"},"before":{"cents":1299,"currency":"USD"},"guessed":true}"#
    }
    private nonisolated static var list: Data {
        let rows = [row("zeta"), row("Alpha"), row("power", sub: false), row("later", events: event("renews", "2027-01-20")), row("soon", events: event("dearer", "2026-12-28")), row("who", new: true, events: event("due", "2026-12-25")), row("gone", ended: "5")]
        return Data(#"{"bills":[\#(rows.joined(separator: ","))],"a_month":[{"cents":2598,"currency":"USD"}],"on":true,"days":3,"can_read_mail":true,"looked_at":1,"note":""}"#.utf8)
    }

    func test_eachRequestNamesItsRouteAndBody() {
        XCTAssertEqual(BillRequest.mark("a/b", .notMine).wire.path, "/bills/a%2Fb/mark")
        XCTAssertEqual(BillRequest.mark("a", .askedToCancel).wire.body, .object(["said": .string("asked_to_cancel")]))
        XCTAssertEqual(BillRequest.settings(on: true, days: nil).wire.body, .object(["on": .bool(true)]), "only what changed is sent")
        XCTAssertEqual(Destination.bills.title, "Bills")
        XCTAssertNil(Destination.bills.shortcutDigit)
    }

    func test_whatNeedsALookComesFirstAndAnUnknownSenderStandsApart() async {
        let store = makeStore { _ in Self.list }
        await store.load()
        XCTAssertNil(store.loadError)
        XCTAssertEqual(store.near.map(\.id), ["soon", "later"])
        XCTAssertEqual(store.unknown.map(\.id), ["who"])
        XCTAssertEqual(store.subscriptions.map(\.id), ["Alpha", "zeta"])
        XCTAssertEqual(store.bills.map(\.id), ["power"])
        XCTAssertEqual(store.ended.map(\.id), ["gone"])
    }

    func test_anEventSaysWhetherItHasHappened() async throws {
        let store = makeStore { _ in Self.list }
        await store.load()
        let dearer = try XCTUnwrap(store.near.first?.events.first)
        XCTAssertTrue(dearer.text(now: try XCTUnwrap(BillDay.date("2026-12-24"))).hasPrefix("Goes from"))
        XCTAssertTrue(dearer.text(now: try XCTUnwrap(BillDay.date("2026-12-30"))).hasPrefix("Went from"))
        let question = BillEvent(what: "says_cancelled", day: "2026-12-20", amount: nil, before: nil, guessed: false)
        XCTAssertTrue(question.text().hasSuffix("Is it?"))
    }

    func test_aMailLinkCannotCarryMoreThanItSays() async throws {
        let store = makeStore { _ in Self.list }
        await store.load()
        var bill = store.subscriptions[0]
        bill.writeTo = "billing@x.test?bcc=y@evil.test"
        bill.name = "A&bcc=z@evil.test"
        let link = try XCTUnwrap(bill.mailLink(text: "Hi\n&cc=q@evil.test"))
        XCTAssertEqual(URLComponents(url: link, resolvingAgainstBaseURL: false)?.queryItems?.map(\.name), ["subject", "body"])
        bill.writeTo = ""
        XCTAssertNil(bill.mailLink(text: "Hi"))
    }

    func testSavingMailSettingsWinsOverAnOlderRefresh() async {
        let client = PreviewCoreClient(endpoint: CoreEndpoint(port: 1, token: "t", backgroundOwner: true, version: "test"), now: Date(timeIntervalSince1970: 1_795_003_200))
        let store = BillsStore(client: client)
        client.interceptBills { request in
            if request == .list {
                await store.setOn(false)
                return Self.list
            }
            return Data(#"{"bills":[],"a_month":[],"on":false,"days":3,"can_read_mail":true,"looked_at":0,"note":""}"#.utf8)
        }
        defer { client.interceptBills(nil) }
        await store.load()
        XCTAssertTrue(store.hasLoaded)
        XCTAssertFalse(store.list.on)
        XCTAssertNil(store.settingsError)
    }

    func testANewerDraftEditSurvivesALateReply() async throws {
        let client = PreviewCoreClient(endpoint: CoreEndpoint(port: 1, token: "t", backgroundOwner: true, version: "test"), now: Date(timeIntervalSince1970: 1_795_003_200))
        let store = BillsStore(client: client)
        client.interceptBills { _ in Self.list }
        await store.load()
        let item = try XCTUnwrap(store.subscriptions.first)
        store.typed[item.id] = "Keep this version"
        client.interceptBills { request in
            if case .draft = request {
                await MainActor.run { store.typed[item.id] = "Changed while writing" }
            }
            return Self.list
        }
        defer { client.interceptBills(nil) }
        await store.writeCancellation(item)
        XCTAssertEqual(store.draft(for: item), "Changed while writing")
    }

    func testTypedDraftSurvivesAFailedRefreshAfterWriting() async throws {
        let client = PreviewCoreClient(endpoint: CoreEndpoint(port: 1, token: "t", backgroundOwner: true, version: "test"), now: Date(timeIntervalSince1970: 1_795_003_200))
        let store = BillsStore(client: client)
        client.interceptBills { _ in Self.list }
        await store.load()
        let item = try XCTUnwrap(store.subscriptions.first)
        store.typed[item.id] = "Keep this version"
        client.interceptBills { request in
            if request == .list { throw CoreError.failed("Offline") }
            return Self.list
        }
        await store.writeCancellation(item)
        XCTAssertNotNil(store.loadError)
        XCTAssertEqual(store.draft(for: item), "Keep this version")
        client.interceptBills { _ in Self.list }
        await store.load()
        XCTAssertNil(store.loadError)
        XCTAssertEqual(store.draft(for: item), "Keep this version")
    }

    func test_whatTheOwnerTypedStaysUntilAnotherIsWritten() async {
        let sent = BillsSent()
        let store = makeStore { request in
            await sent.add(request)
            if case .mark = request { throw CoreError.failed("Not now.") }
            return Self.list
        }
        await store.load()
        let bill = store.subscriptions[0]
        store.typed[bill.id] = "Cancel it, please."
        await store.mark(bill, .askedToCancel)
        XCTAssertNotNil(store.problems[bill.id])
        XCTAssertEqual(store.draft(for: bill), "Cancel it, please.")
        await store.writeCancellation(bill)
        XCTAssertEqual(store.draft(for: bill), "Please cancel.")
        let requests = await sent.all
        XCTAssertEqual(requests, [.list, .mark("Alpha", .askedToCancel), .list, .draft("Alpha"), .list])
    }
}

private actor BillsSent {
    private(set) var all: [BillRequest] = []
    func add(_ request: BillRequest) { all.append(request) }
}
