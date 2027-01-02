import XCTest
@testable import HeronCore
@testable import HeronUI

@MainActor
final class FollowUpsStoreTests: XCTestCase {
    private func makeClient() -> PreviewCoreClient {
        PreviewCoreClient(endpoint: CoreEndpoint(port: 1, token: "t", backgroundOwner: true, version: "test"), now: Date(timeIntervalSince1970: 1_795_003_200))
    }

    private nonisolated static func row(_ id: String, _ side: String, at: Int, due: Bool, call: String = "null") -> String {
        #"{"id":"\#(id)","side":"\#(side)","maybe_me":false,"kind":"promise","who":"Sam","address":"sam@example.com","what":"the price list","quote":"I will send the price list","due":"2026-12-31","place":"Prices & plans","call":\#(call),"at":\#(at),"state":"open","is_due":\#(due),"quiet_until":null,"draft":"Hi Sam?","session_id":null}"#
    }
    private nonisolated static var list: Data {
        let rows = [row("new", "theirs", at: 30, due: false), row("old", "theirs", at: 10, due: false, call: "\"c1\""), row("late", "theirs", at: 20, due: true), row("mine", "mine", at: 5, due: false, call: "\"c1\"")]
        return Data(#"{"open":[\#(rows.joined(separator: ","))],"closed":[],"me":["Ana"],"mail":true,"wait_days":5,"can_read_mail":true,"has_mail":true,"looked_at":1,"note":""}"#.utf8)
    }

    func test_eachRequestNamesItsRouteAndBody() {
        XCTAssertEqual(FollowUpRequest.close("a/b", state: "done").wire.path, "/follow-ups/a%2Fb/close")
        XCTAssertEqual(FollowUpRequest.settings(mail: true, waitDays: nil).wire.body, .object(["mail": .bool(true)]), "only what changed is sent")
        XCTAssertEqual(FollowUpRequest.me(call: "c1", name: "Sam", false).wire.body, .object(["call": .string("c1"), "name": .string("Sam"), "me": .bool(false)]))
        XCTAssertEqual(Destination.followUps.title, "Waiting on others")
        XCTAssertEqual(Destination.followUps.parent, .today)
    }

    func test_dueComesFirstAndACallShowsItsOwnRows() async {
        let client = makeClient()
        client.interceptFollowUps { _ in Self.list }
        let store = FollowUpsStore(client: client)
        await store.load()
        XCTAssertNil(store.loadError)
        XCTAssertEqual(store.theirs.map(\.id), ["late", "old", "new"])
        XCTAssertEqual(store.mine.map(\.id), ["mine"])
        XCTAssertEqual(store.from(call: "c1").map(\.id), ["old", "mine"])
        XCTAssertNotNil(store.mine[0].dueText)
    }

    func test_aMailLinkCannotCarryMoreThanItSays() async throws {
        let client = makeClient()
        client.interceptFollowUps { _ in Self.list }
        let store = FollowUpsStore(client: client)
        await store.load()
        var item = store.theirs[0]
        item.address = "sam@example.com?bcc=x@evil.test"
        item.place = "Re: a&bcc=y@evil.test"
        let link = try XCTUnwrap(item.mailLink(text: "Hi\n&cc=z@evil.test"))
        let names = URLComponents(url: link, resolvingAgainstBaseURL: false)?.queryItems?.map(\.name)
        XCTAssertEqual(names, ["subject", "body"])
        item.address = ""
        XCTAssertNil(item.mailLink(text: "Hi"))
    }

    func testSavingMailSettingsWinsOverAnOlderRefresh() async {
        let client = makeClient()
        let store = FollowUpsStore(client: client)
        client.interceptFollowUps { request in
            if request == .list {
                await store.setMail(false)
                return Self.list
            }
            return Data(#"{"open":[],"closed":[],"me":[],"mail":false,"wait_days":3,"can_read_mail":true,"has_mail":false,"looked_at":0,"note":""}"#.utf8)
        }
        defer { client.interceptFollowUps(nil) }
        await store.load()
        XCTAssertTrue(store.hasLoaded)
        XCTAssertFalse(store.list.mail)
        XCTAssertNil(store.settingsError)
    }

    func testANewerDraftEditSurvivesALateReply() async throws {
        let client = makeClient()
        let store = FollowUpsStore(client: client)
        client.interceptFollowUps { _ in Self.list }
        await store.load()
        let item = try XCTUnwrap(store.theirs.first)
        store.typed[item.id] = "Keep this version"
        client.interceptFollowUps { request in
            if case .draft = request {
                await MainActor.run { store.typed[item.id] = "Changed while writing" }
            }
            return Self.list
        }
        defer { client.interceptFollowUps(nil) }
        await store.writeNudge(item)
        XCTAssertEqual(store.draft(for: item), "Changed while writing")
    }

    func testTypedDraftSurvivesAFailedRefreshAfterWriting() async throws {
        let client = makeClient()
        let store = FollowUpsStore(client: client)
        client.interceptFollowUps { _ in Self.list }
        await store.load()
        let item = try XCTUnwrap(store.theirs.first)
        store.typed[item.id] = "Keep this version"
        client.interceptFollowUps { request in
            if request == .list { throw CoreError.failed("Offline") }
            return Self.list
        }
        await store.writeNudge(item)
        XCTAssertNotNil(store.loadError)
        XCTAssertEqual(store.draft(for: item), "Keep this version")
        client.interceptFollowUps { _ in Self.list }
        await store.load()
        XCTAssertNil(store.loadError)
        XCTAssertEqual(store.draft(for: item), "Keep this version")
    }

    func test_whatTheOwnerTypedStaysUntilAnotherIsWritten() async {
        let client = makeClient()
        let sent = FollowUpsSent()
        client.interceptFollowUps { request in
            await sent.add(request)
            if case .start = request { throw CoreError.failed("Not now.") }
            return Self.list
        }
        let store = FollowUpsStore(client: client)
        await store.load()
        let late = store.theirs[0]
        XCTAssertEqual(store.draft(for: late), "Hi Sam?")
        store.typed[late.id] = "Hello Sam"
        await store.nudged(late)
        XCTAssertEqual(store.draft(for: late), "Hello Sam")
        await store.writeNudge(late)
        XCTAssertEqual(store.draft(for: late), "Hi Sam?")
        let started = await store.start(store.mine[0])
        XCTAssertNil(started)
        XCTAssertNotNil(store.problems["mine"])
        let requests = await sent.all
        XCTAssertEqual(requests, [.list, .later("late", days: 5), .list, .draft("late"), .list, .start("mine"), .list])
    }
}

private actor FollowUpsSent {
    private(set) var all: [FollowUpRequest] = []
    func add(_ request: FollowUpRequest) { all.append(request) }
}
