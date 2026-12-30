import XCTest
import os
import HeronCore
@testable import HeronUI

private final class HabitInboxFixture: URLProtocol, @unchecked Sendable {
    static let proposed = #"{"id":"h7-2","title":"You asked this 3 times","prompt":"Plan my week","count":3,"status":"proposed","schedule_id":null}"#
    static let saved = #"{"id":"h7-2","title":"You asked this 3 times","prompt":"Plan my week","count":3,"status":"confirmed","schedule_id":42}"#
    static let dismissed = #"{"id":"h7-2","title":"You asked this 3 times","prompt":"Plan my week","count":3,"status":"dismissed","schedule_id":null}"#

    struct Replies {
        var open = HabitInboxFixture.proposed
        var listStatus = 200
        var suggestions = "[]"
        var answerStatus = 200
        var answer: String?
        var writes = [String]()
        var started: XCTestExpectation?
        var held: HabitInboxFixture?
    }

    static let replies = OSAllocatedUnfairLock(initialState: Replies())

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let reply: (Int, String)? = Self.replies.withLock { state in
            let path = request.url?.path ?? ""
            if request.httpMethod != "GET" { state.writes.append("\(request.httpMethod ?? "") \(path)") }
            switch (request.httpMethod, path) {
            case ("GET", "/api/approvals"), ("GET", "/api/inbox"): return (200, "[]")
            case ("GET", "/api/suggestions"): return (200, state.suggestions)
            case ("GET", "/api/habits"):
                let history = Self.dismissed.replacingOccurrences(of: "h7-2", with: "h9")
                let all = state.open.isEmpty ? history : "\(history),\(state.open)"
                return (state.listStatus, #"{"open":[\#(state.open)],"all":[\#(all)]}"#)
            case ("GET", "/api/schedules"):
                return (200, #"[{"id":42,"name":"Plan my week","cron":"0 9 * * *","prompt":"Plan my week","enabled":false,"allow":"","last_tokens":0}]"#)
            case ("POST", "/api/habits/h7-2/confirm"), ("POST", "/api/habits/h7-2/dismiss"):
                if let started = state.started {
                    state.started = nil
                    state.held = self
                    started.fulfill()
                    return nil
                }
                if state.answerStatus == 200 { state.open = "" }
                return (state.answerStatus, state.answer ?? (path.hasSuffix("/confirm") ? Self.saved : Self.dismissed))
            default: return (404, "{}")
            }
        }
        if let reply { finish(reply.0, reply.1) }
    }

    func finish(_ status: Int, _ text: String) {
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(text.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

@MainActor
final class HabitInboxTests: XCTestCase {
    private func inbox(_ replies: HabitInboxFixture.Replies = .init()) -> InboxStore {
        HabitInboxFixture.replies.withLock { $0 = replies }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [HabitInboxFixture.self]
        let session = URLSession(configuration: configuration)
        addTeardownBlock { session.invalidateAndCancel() }
        let endpoint = CoreEndpoint(port: 9, token: "fixture", backgroundOwner: true, version: "test")
        let client = CoreClient(endpoint: endpoint, session: session)
        return InboxStore(client: client, approvals: ApprovalsStore(client: client))
    }

    private var writes: [String] { HabitInboxFixture.replies.withLock { $0.writes } }

    func testOpenProposalIsADecisionEvenWithoutItsDeliveredNote() async {
        let store = inbox()
        await store.load()
        XCTAssertFalse(store.isEmpty)
        XCTAssertEqual(store.unreadCount, 0)
        XCTAssertEqual(store.approvals.waitingCount, 0)
        store.byDecision = true
        XCTAssertEqual(store.decisionSections(followUps: []).map(\.decision), [.decide])
        store.filter = .waiting
        XCTAssertTrue(store.decisionSections(followUps: []).isEmpty)
        store.filter = .delivered
        XCTAssertEqual(store.decisionSections(followUps: []).first?.entries.count, 1)
        XCTAssertTrue(writes.isEmpty)
    }
}
