import XCTest
@testable import HeronCore
@testable import HeronUI

@MainActor
final class CallsStoreTests: XCTestCase {
    private func makeClient() -> PreviewCoreClient {
        PreviewCoreClient(endpoint: CoreEndpoint(port: 1, token: "t", backgroundOwner: true, version: "test"), now: Date(timeIntervalSince1970: 1_795_003_200))
    }

    private nonisolated static let live = #"{"id":"c1","agent_id":"nova","agent_name":"Nova","shown_name":"Nova (AI, listening)","place":"Google Meet","phase":"listening","note":"","started_at":1795003200,"ended_at":null,"meeting_id":null,"notes":"","suggestions":[],"server_copy_deleted":false,"line_count":2,"lines":[{"speaker":"Sam","text":"Hello","how":"said","own":false},{"speaker":"Nova","text":"Hi","how":"written","own":true}]}"#
    private nonisolated static let past = #"{"id":"c0","agent_id":"heron","agent_name":"Heron","shown_name":"Heron (AI, listening)","place":"Zoom","phase":"done","note":"","started_at":1795000000,"ended_at":1795003000,"meeting_id":"m1","notes":"About bikes.","suggestions":[{"text":"Send the invoice","task":null},{"text":"Call Ana","task":7}],"server_copy_deleted":true,"line_count":4}"#

    func test_eachRequestNamesItsRouteAndBody() {
        let join = CallRequest.join(link: "https://zoom.us/j/1", agent: "nova", brief: "b").wire
        XCTAssertEqual(join.method, "POST")
        XCTAssertEqual(join.path, "/calls")
        XCTAssertEqual(join.body, .object(["link": .string("https://zoom.us/j/1"), "agent_id": .string("nova"), "brief": .string("b")]))
        XCTAssertEqual(CallRequest.addTask("a/b", 2).wire.path, "/calls/a%2Fb/tasks/2")
        XCTAssertEqual(CallRequest.server(address: "x", key: nil).wire.body, .object(["address": .string("x")]), "no key typed, so none is sent")
    }

    func test_theScreenFollowsACallAndWhatCameOfOthers() async {
        let client = makeClient()
        client.interceptCalls { request in
            switch request {
            case .calls: Data(#"{"server":{"address":"http://localhost:8000","has_key":true},"calls":[\#(Self.live),\#(Self.past)]}"#.utf8)
            case .call: Data(Self.live.utf8)
            case .say: throw CoreError.failed("Nova is not in the call.")
            default: nil
            }
        }
        let store = CallsStore(client: client)
        await store.load()
        XCTAssertNil(store.loadError)
        XCTAssertEqual(store.live.map(\.id), ["c1"])
        XCTAssertEqual(store.live[0].lines?.map(\.label), ["Sam", "Nova (chat)"])
        XCTAssertEqual(store.past[0].suggestions.map(\.task), [nil, 7])
        XCTAssertEqual(store.address, "http://localhost:8000")

        store.words["c1"] = "  "
        await store.say(in: store.live[0])
        XCTAssertNil(store.problems["c1"], "nothing typed, nothing sent")
        store.words["c1"] = "One moment"
        await store.say(in: store.live[0])
        XCTAssertNotNil(store.problems["c1"])
        XCTAssertEqual(store.words["c1"], "One moment", "what was not said stays to try again")
        await store.showTranscript(of: store.past[0])
        XCTAssertEqual(store.transcripts["c0"]?.count, 2)
    }

    func test_deletingACallSaysWhenTheServerMayStillHaveIt() async {
        let client = makeClient()
        let sent = Sent()
        client.interceptCalls { request in
            await sent.add(request)
            switch request {
            case .calls:
                let gone = await sent.all.contains(.delete("c0"))
                return Data(#"{"server":{"address":"http://localhost:8000","has_key":true},"calls":[\#(gone ? "" : Self.past)]}"#.utf8)
            case .delete: return Data(#"{"deleted":true,"server_copy_deleted":false}"#.utf8)
            default: return nil
            }
        }
        XCTAssertEqual(CallRequest.delete("a/b").wire.method, "DELETE")
        XCTAssertEqual(CallRequest.delete("a/b").wire.path, "/calls/a%2Fb")
        let store = CallsStore(client: client)
        await store.load()
        await store.delete(store.past[0])
        XCTAssertTrue(store.past.isEmpty)
        XCTAssertNil(store.problems["c0"])
        XCTAssertEqual(store.deleteNote, "Deleted here. Your meeting server may still have its own copy.")
    }

    func test_connectingTakesWhatTheScriptLeftOrWhatIsTyped() async {
        let client = makeClient()
        let sent = Sent()
        client.interceptCalls { request in
            await sent.add(request)
            switch request {
            case .checkServer: return Data(#"{"ready":false,"note":"Is it running?","server":{"address":"http://localhost:8000","has_key":false}}"#.utf8)
            case .server: return Data(#"{"address":"https://calls.example.com","has_key":true}"#.utf8)
            case .setupCommand: return Data(#"{"command":"bash 'setup.sh'"}"#.utf8)
            default: return nil
            }
        }
        let store = CallsStore(client: client)
        await store.showSetupCommand()
        XCTAssertEqual(store.setupCommand, "bash 'setup.sh'")
        await store.connect()
        XCTAssertEqual(store.serverError, "Is it running?")
        store.usesAnotherComputer = true
        store.address = "https://calls.example.com "
        store.key = "k"
        await store.connect()
        XCTAssertEqual(store.key, "", "a key does not stay on the screen")
        let requests = await sent.all
        XCTAssertEqual(requests, [.setupCommand, .checkServer, .calls, .server(address: "https://calls.example.com", key: "k"), .checkServer, .calls])
    }

    func test_aServerThatDoesNotAnswerIsNotConnected() async {
        let client = makeClient()
        let ready = Sent()
        client.interceptCalls { request in
            switch request {
            case .calls: return Data(#"{"server":{"address":"http://localhost:8000","has_key":true},"calls":[]}"#.utf8)
            case .checkServer:
                let first = await ready.all.isEmpty
                await ready.add(request)
                return Data(#"{"ready":\#(first),"note":"Is it running?","server":{"address":"http://localhost:8000","has_key":true}}"#.utf8)
            default: return nil
            }
        }
        let store = CallsStore(client: client)
        await store.load()
        XCTAssertEqual(store.serverLine, "Set up at http://localhost:8000. Press Connect to check that it answers.")
        await store.connect()
        XCTAssertEqual(store.serverLine, "Connected to http://localhost:8000. It answers.")
        await store.connect()
        XCTAssertFalse(store.serverLine.contains("Connected"))
        XCTAssertEqual(store.serverError, "Is it running?")
    }
}

private actor Sent {
    private(set) var all: [CallRequest] = []
    func add(_ request: CallRequest) { all.append(request) }
}
