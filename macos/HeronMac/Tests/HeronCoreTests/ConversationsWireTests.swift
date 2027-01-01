import XCTest
@testable import HeronCore

/// The routes the conversation sidebar, Schedules › History and the expiry setting use.
final class ConversationsWireTests: XCTestCase {
    private func makeClient(_ handler: @escaping @Sendable (StubProtocol.Seen) -> StubProtocol.Reply) -> CoreClient {
        StubProtocol.reset(handler)
        return CoreClient(endpoint: CoreEndpoint(port: 7777, token: "tok", backgroundOwner: true, version: "test"), session: StubProtocol.session())
    }

    func test_scheduleHistoryDecodes() async throws {
        let rows = #"""
        [{"source":"job","ts":1795003200,"finished_at":1795003260,"status":"failed","note":"Model down","tokens":0,"record":{},"session_id":"s-a"},
         {"source":"automation","ts":1795000000,"finished_at":1795000000,"status":"ok","note":"","tokens":420,"record":{"steps":2},"session_id":null},
         {"source":"job","ts":1794990000,"finished_at":null,"status":"running","note":"","tokens":0,"record":{}}]
        """#
        let client = makeClient { _ in .init(200, json: rows) }
        let runs = try await client.scheduleRuns(id: 3, limit: 5)
        XCTAssertEqual(StubProtocol.seen.first?.method, "GET")
        XCTAssertEqual(StubProtocol.seen.first?.path, "/api/schedules/3/runs")
        XCTAssertEqual(StubProtocol.seen.first?.query, "limit=5")
        XCTAssertEqual(runs.map(\.sessionID), ["s-a", nil, nil])
        XCTAssertEqual(runs.map(\.source), [.job, .automation, .job])
        XCTAssertEqual(runs[0].status, "failed")
        XCTAssertEqual(runs[0].note, "Model down")
        XCTAssertEqual(runs[0].startedAt, Date(timeIntervalSince1970: 1_795_003_200))
        XCTAssertEqual(runs[0].finishedAt, Date(timeIntervalSince1970: 1_795_003_260))
        XCTAssertEqual(runs[1].tokens, 420)
        XCTAssertNil(runs[2].finishedAt, "a run still going has no end")
    }

    func test_scheduleDryRunDecodes() async throws {
        let body = #"""
        {"steps":[{"id":"save","depth":0,"kind":"tool","what":"Would wait","input":"{}","check":{"decision":"asks","summary":"a.md","effect":"write","reason":null},"only_if":null,"reached":true},
                  {"id":"tell","depth":1,"kind":"notify","what":"Would tell you this.","input":"Hi","check":null,"only_if":"\"check\" is yes","reached":false}],
         "ends_at":"save","ends":"Waits.","would_ask":1,"would_refuse":0,"uses_model":false}
        """#
        let client = makeClient { _ in .init(200, json: body) }
        let r = try await client.dryRunSchedule(id: 3)
        XCTAssertEqual(StubProtocol.seen.first?.method, "GET")
        XCTAssertEqual(StubProtocol.seen.first?.path, "/api/schedules/3/dry-run")
        XCTAssertEqual(r.steps.map(\.decision), [.asks, nil])
        XCTAssertEqual(r.steps.map(\.reached), [true, false])
        XCTAssertEqual(r.steps[1].onlyIf, "\"check\" is yes")
        XCTAssertEqual(r.endsAt, "save")
        XCTAssertEqual(r.wouldAsk, 1)
    }

    func test_sessionsAskForScheduledRunsOnlyWhenToldTo() async throws {
        let client = makeClient { _ in .init(200, json: "[]") }
        _ = try await client.sessions()
        XCTAssertNil(StubProtocol.seen.last?.query, "the default list leaves scheduled runs out")
        _ = try await client.sessions(includeScheduled: true)
        XCTAssertEqual(StubProtocol.seen.last?.query, "include_scheduled=true")
    }

    func test_deleteOfARunningConversationIsReportedAsBusy() async throws {
        let client = makeClient { _ in .init(409, json: #"{"error":"Stop the running reply before deleting this conversation."}"#) }
        do { try await client.deleteSession(id: "s1"); XCTFail("a 409 must throw") } catch {
            XCTAssertEqual(error as? CoreError, .sessionBusy)
        }
    }

    func test_expirySettingPostsDays() async throws {
        let client = makeClient { _ in .init(200, json: #"{"conversations_expire_after_days":30}"#) }
        try await client.setConversationsExpireAfterDays(30)
        let seen = try XCTUnwrap(StubProtocol.seen.last)
        XCTAssertEqual(seen.method, "POST")
        XCTAssertEqual(seen.path, "/api/settings")
        let body = try XCTUnwrap(seen.body.flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] })
        XCTAssertEqual(body["conversations_expire_after_days"] as? Int, 30)
        XCTAssertEqual(body.count, 1, "only the one key changes")
    }

    func test_settingsDecoderToleratesTheExpiryKey() throws {
        let base = #""workspace":"~/Work","mode":"ask","rule_notices":[],"allow_unattended_subscription":false"#
        let with = try CoreWire.settings(Data(("{" + base + #","conversations_expire_after_days":90}"#).utf8))
        XCTAssertEqual(with.conversationsExpireAfterDays, 90)
        let without = try CoreWire.settings(Data(("{" + base + "}").utf8))
        XCTAssertEqual(without.conversationsExpireAfterDays, 0, "a core from before expiry means never")
    }
}
