import XCTest
@testable import HeronCore

final class MemoryControlsTests: XCTestCase {
    private func client(_ handler: @escaping @Sendable (StubProtocol.Seen) -> StubProtocol.Reply) -> CoreClient {
        StubProtocol.reset(handler)
        let endpoint = CoreEndpoint(port: 4242, token: "local", backgroundOwner: true, version: "test")
        return CoreClient(endpoint: endpoint, session: StubProtocol.session())
    }

    private func body(of seen: StubProtocol.Seen) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(try XCTUnwrap(seen.body).utf8)) as? [String: Any])
    }

    func testMemoryChangesRequireTheMatchingAcknowledgement() async throws {
        for reply in [#"{"confirmed":false}"#, #"{"deleted":true}"#, #"{"confirmed":1}"#, "{}"] {
            let api = client { _ in .init(json: reply) }
            do {
                try await api.confirmMemory(id: 7, content: "Sam prefers morning meetings")
                XCTFail("A rejected confirmation must not count as a review.")
            } catch {}
        }
        let rejected = client { _ in .init(json: #"{"deleted":false,"id":9}"#) }
        do {
            try await rejected.deleteMemory(id: 7)
            XCTFail("A rejected deletion cannot offer undo.")
        } catch {}
        do {
            try await rejected.restoreMemory(id: 7)
            XCTFail("Undo must restore the selected memory.")
        } catch {}

        let accepted = client { request in
            switch (request.method, request.path) {
            case ("POST", "/api/memories/7/confirm"): return .init(json: #"{"confirmed":true}"#)
            case ("DELETE", "/api/memories/7"): return .init(json: #"{"deleted":true}"#)
            case ("POST", "/api/memories/7/restore"): return .init(json: #"{"id":7}"#)
            default: return .init(404)
            }
        }
        try await accepted.confirmMemory(id: 7, content: "Sam prefers morning meetings")
        try await accepted.deleteMemory(id: 7)
        try await accepted.restoreMemory(id: 7)
    }

    func testAnExpiredFactCanOnlyChangeThroughItsCheckedPreview() async throws {
        let api = client { call in
            switch (call.method, call.path) {
            case ("GET", "/api/memories/expired"):
                return .init(json: #"[{"id":9,"kind":"profile","content":"In Lisbon","source":"user","confirmed":true,"uses":1,"created_at":10,"valid_until":21}]"#)
            case ("GET", "/api/memories/9/impact"):
                return .init(json: #"{"id":9,"revision":"snapshot","content":"In Lisbon","source":"user","confirmed":true,"expired":true,"valid_until":21,"history":[{"id":7,"source":"user"}],"independent":[{"id":8,"source":"mail"}],"proposals":[{"id":"pair","kind":"duplicate","status":"pending","members":[8,9]}],"corrections":[14],"answer_references":1,"signal_references":0}"#)
            case ("POST", "/api/memories/9/impact"):
                return .init(json: #"{"id":9,"valid_until":1893456000}"#)
            default: return .init(404)
            }
        }
        let expired = try await api.expiredMemories()
        var fact = try XCTUnwrap(expired.first)
        XCTAssertEqual(fact.validUntil, Date(timeIntervalSince1970: 21))
        let preview = try await api.impact(of: fact)
        XCTAssertEqual(preview.validThrough, Date(timeIntervalSince1970: 20))
        XCTAssertEqual(preview.history.map(\.id), [7])
        XCTAssertEqual(preview.independent.map(\.id), [8])
        XCTAssertEqual(preview.proposals.first?.members, [8, 9])
        XCTAssertEqual(preview.corrections, [14])
        XCTAssertEqual(preview.answerReferences, 1)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let day = try XCTUnwrap(calendar.date(from: DateComponents(year: 2029, month: 12, day: 31, hour: 23, minute: 59)))
        try await api.apply(.validThrough(day), to: preview)
        let posted = try body(of: XCTUnwrap(StubProtocol.seen.last))
        XCTAssertEqual(posted["date"] as? String, "2029-12-31")
        XCTAssertEqual(posted["action"] as? String, "valid_through")
        XCTAssertEqual(posted["revision"] as? String, "snapshot")
        fact.content = "Moved again"
        do {
            _ = try await api.impact(of: fact)
            XCTFail("A response for an older memory must be refused.")
        } catch CoreError.failed {}
        XCTAssertEqual(StubProtocol.seen.filter { $0.method == "POST" }.count, 1)
    }

    func testOmittingSendsTheSelectedIDAndOneTicketWithNoChatReplay() async throws {
        let api = client { request in
            guard request.path == "/api/sessions/chat/answer-context", request.method == "POST" else { return .init(404) }
            if request.body?.contains("inspect") == true {
                return .init(json: #"{"supplied":[{"id":41,"snippet":"Rides a bicycle","valid_until":null}],"ticket":"single-use"}"#)
            }
            return .init(json: #"{"answer":"Take the train.","omitted":41}"#)
        }
        let context = try await api.answerContext(session: "chat", position: 3, answer: "Cycle there.")
        XCTAssertEqual(context.supplied.first?.snippet, "Rides a bicycle")
        do {
            _ = try await api.alternateAnswer(session: "chat", context: context, omitting: 99)
            XCTFail("A missing fact cannot be omitted.")
        } catch CoreError.failed {}
        let result = try await api.alternateAnswer(session: "chat", context: context, omitting: 41)
        XCTAssertEqual(result, "Take the train.")
        let seen = StubProtocol.seen
        XCTAssertEqual(seen.count, 2)
        let request = try body(of: XCTUnwrap(seen.last))
        XCTAssertEqual(Set(request.keys), ["action", "ticket", "memory_id"])
        XCTAssertEqual(request["ticket"] as? String, "single-use")
        XCTAssertEqual(request["memory_id"] as? Int, 41)
        XCTAssertEqual(request["action"] as? String, "omit")
        XCTAssertTrue(seen.allSatisfy { $0.query == nil })
    }

    func testExpiredContextCannotBeSentToTheModel() async throws {
        let api = client { _ in
            .init(json: #"{"supplied":[{"id":1,"snippet":"Trip","valid_until":1}],"ticket":"unused"}"#)
        }
        let context = try await api.answerContext(session: "chat", position: nil, answer: "Use the tram.")
        do {
            _ = try await api.alternateAnswer(session: "chat", context: context, omitting: 1)
            XCTFail("Expired context must be refreshed first.")
        } catch CoreError.failed {}
        XCTAssertEqual(StubProtocol.seen.count, 1)
    }
}
