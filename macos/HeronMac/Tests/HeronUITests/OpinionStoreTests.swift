import XCTest
@testable import HeronCore
@testable import HeronUI

@MainActor
final class OpinionStoreTests: XCTestCase {
    private func makeClient() -> PreviewCoreClient {
        PreviewCoreClient(endpoint: CoreEndpoint(port: 1, token: "t", backgroundOwner: true, version: "test"), now: Date(timeIntervalSince1970: 1_795_003_200))
    }

    private nonisolated static func plan(blocked: String = "null") -> Data {
        Data(#"{"question":"Is it safe?","voices":[{"name":"Heron","agent":null,"account":"settings","model":"h","given":true},{"name":"ChatGPT","agent":null,"account":"a","model":"gpt","given":false},{"name":"Mango","agent":"mango","account":"b","model":"gem","given":false}],"rounds":1,"forecast":{"calls":6,"likely":0.12,"most":0.4,"paid_calls":4,"unpriced":[],"blocked":\#(blocked)},"same_model":null}"#.utf8)
    }

    private nonisolated static func opinion(_ stage: String, comparison: String = "null") -> Data {
        Data(#"{"id":"o1","at":1795003200,"question":"Is it safe?","session":"s1","chat":"s1","rounds":1,"voices":[{"name":"ChatGPT","agent":null,"account":"a","model":"gpt","said":[{"text":"Yes.","changed":""},{"text":"Mostly.","changed":"Added a condition."}],"given":false,"left":null}],"stage":"\#(stage)","comparison":\#(comparison),"notes":[],"error":null,"cost":0.1}"#.utf8)
    }

    private nonisolated static let comparison = #"{"answer":"Mostly.","agree":["It works."],"differ":[{"about":"The risk","sides":[{"who":["ChatGPT"],"says":"Low"},{"who":["Heron"],"says":"High"}],"settle":"A test."}],"by":"ChatGPT"}"#

    func test_theFormStartsFromWhatHeronSuggestsAndShowsThePrice() async {
        let client = makeClient()
        client.interceptTeams { request in
            switch request {
            case .opinion(.plan): Self.plan()
            case .opinion(.start(let ask)): ask.session == "s1" && ask.rounds == 2 ? Self.opinion("answering") : nil
            default: nil
            }
        }
        let store = OpinionStore(client: client)
        await store.ask(about: "s1")
        XCTAssertEqual(store.picks, [.account("a"), .agent("mango")], "the one that answered takes part already")
        XCTAssertEqual(store.given, .heron)
        XCTAssertEqual(store.question, "Is it safe?")
        XCTAssertTrue(store.plan?.price.hasPrefix("About ") ?? false)
        await store.keepPicks(among: [.init(pick: .account("a"), name: "ChatGPT", note: "")])
        XCTAssertEqual(store.picks, [.account("a")], "nobody is asked whom the form doesn't list")
        await store.setPicked(.account("a"), false)
        await store.setPicked(.agent("mango"), false)
        XCTAssertFalse(store.canStart, "nobody is asked")
        await store.setPicked(.account("a"), true)
        await store.setRounds(2)
        XCTAssertTrue(store.canStart)
        await store.start()
        XCTAssertEqual(store.step, .showing("o1"))
    }

    func test_aSpendingLimitStopsItBeforeItStarts() async {
        let client = makeClient()
        client.interceptTeams { request in
            if case .opinion(.plan) = request { Self.plan(blocked: #""Over your limit.""#) } else { nil }
        }
        let store = OpinionStore(client: client)
        await store.ask(about: "s1")
        XCTAssertEqual(store.plan?.forecast.blocked, "Over your limit.")
        XCTAssertFalse(store.canStart)
    }

    func test_itIsFollowedToItsEndAndTakenToTheChat() async {
        let client = makeClient()
        client.interceptTeams { request in
            switch request {
            case .opinion(.one("o1")): Self.opinion("done", comparison: Self.comparison)
            case .opinion(.toChat("o1")): Data(#"{"session_id":"s1"}"#.utf8)
            default: nil
            }
        }
        let store = OpinionStore(client: client, pause: .milliseconds(1))
        store.show("o1")
        await store.follow("o1")
        XCTAssertEqual(store.opinion?.comparison?.differ.first?.sides.map(\.who), [["ChatGPT"], ["Heron"]])
        XCTAssertEqual(store.opinion?.changes, ["ChatGPT: Added a condition."])
        let chat = await store.toChat()
        XCTAssertEqual(chat, "s1")
        XCTAssertNil(store.step, "the sheet closes")
    }

    func test_theRequestsNameTheirRoutes() {
        XCTAssertEqual(TeamRequest.opinion(.stop("a/b")).wire.path, "/opinions/a%2Fb/stop")
        guard case .object(let body)? = TeamRequest.opinion(.start(OpinionAsk(question: "Q", members: [.heron], session: "s", rounds: 0))).wire.body else { return XCTFail("a start is an object") }
        XCTAssertEqual(body["session_id"], .string("s"))
        XCTAssertEqual(body["rounds"], .number(0))
    }
}
