import XCTest
@testable import HeronCore

final class AwarenessClientTests: XCTestCase {
    private let payload = #"""
    {"enabled":true,"evidence":{
      "as_of":1795000500,"paused":true,"background_owner":true,"background_eligible":false,
      "files":{"count":81,"last_at":1795000100},"chats":{"count":0,"last_at":null},
      "scan":{"result":"partial","attempted_at":1795000400,"recorded":11},
      "reflection_enabled":true,"reflection_attempted_at":1795000300,
      "pending_memories":{"count":25,"last_at":1795000200},"confirmed_memories":2
    }}
    """#

    func testAwarenessUsesThePrivateProjectionAndRequiresVerifiedDeletion() async throws {
        let json = payload
        StubProtocol.reset { seen in
            .init(json: seen.method == "DELETE" ? #"{"removed":81,"memories_removed":27}"# : json)
        }
        let endpoint = CoreEndpoint(port: 9, token: "fixture", backgroundOwner: true, version: "test")
        let client: any CoreClientProtocol = CoreClient(endpoint: endpoint, session: StubProtocol.session())
        let status = try await client.awarenessStatus()
        let evidence = try XCTUnwrap(status.evidence)
        XCTAssertTrue(status.enabled)
        XCTAssertTrue(evidence.paused)
        XCTAssertFalse(evidence.backgroundEligible)
        XCTAssertEqual(evidence.files.count, 81)
        XCTAssertEqual(evidence.files.lastAt, 1795000100)
        XCTAssertNil(evidence.chats.lastAt)
        XCTAssertEqual(evidence.scan.result, .partial)
        XCTAssertEqual(evidence.scan.recorded, 11)
        XCTAssertEqual(evidence.reflectionAttemptedAt, 1795000300)
        XCTAssertEqual(evidence.pendingMemories.count, 25)
        XCTAssertEqual(evidence.pendingMemories.lastAt, 1795000200)
        XCTAssertEqual(evidence.confirmedMemories, 2)
        try await client.clearAwareness()
        let seen = StubProtocol.seen
        XCTAssertEqual(seen.map(\.method), ["GET", "DELETE"])
        XCTAssertEqual(seen.map(\.path), ["/api/awareness", "/api/awareness"])
        XCTAssertEqual(seen.first?.query, "evidence=true")
        XCTAssertTrue(seen.allSatisfy { $0.body == nil && $0.token == "fixture" })
        StubProtocol.reset { _ in .init(json: #"{"removed":81}"#) }
        do {
            try await client.clearAwareness()
            XCTFail("An old core cannot verify that it removed all the memories.")
        } catch {}
    }

    func testReflectionWritesOnlyTheReviewedChoiceAndRevision() async throws {
        StubProtocol.reset { _ in .init() }
        let endpoint = CoreEndpoint(port: 9, token: "fixture", backgroundOwner: true, version: "test")
        let client: any CoreClientProtocol = CoreClient(endpoint: endpoint, session: StubProtocol.session())
        for enabled in [true, false] {
            try await client.setReflection(enabled, expectedRevision: "reviewed")
            let request = try XCTUnwrap(StubProtocol.seen.last)
            XCTAssertEqual(request.method, "POST")
            XCTAssertEqual(request.path, "/api/awareness")
            XCTAssertEqual(request.query, "evidence=true")
            let body = try XCTUnwrap(request.body)
            let sent = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(body.utf8)) as? NSDictionary)
            XCTAssertEqual(sent, ["reflect": enabled, "expected_revision": "reviewed"] as NSDictionary)
        }
        XCTAssertEqual(StubProtocol.seen.count, 2)
    }

    func testAwarenessKeepsLegacyEnabledButRejectsMissingOrContradictoryEvidence() throws {
        let legacy = try CoreWire.awarenessStatus(Data(#"{"enabled":true,"journal":[{"path":"private"}]}"#.utf8))
        XCTAssertTrue(legacy.enabled)
        XCTAssertNil(legacy.evidence)
        for broken in [
            "{}", #"{"enabled":false,"evidence":{}}"#,
            payload.replacingOccurrences(of: #""count":81"#, with: #""count":-1"#),
            payload.replacingOccurrences(of: #""count":81"#, with: #""count":0"#),
            payload.replacingOccurrences(of: #""last_at":1795000100"#, with: #""last_at":null"#),
            payload.replacingOccurrences(of: #","last_at":null"#, with: ""),
            payload.replacingOccurrences(of: #","reflection_attempted_at":1795000300"#, with: ""),
            payload.replacingOccurrences(of: #""recorded":11"#, with: #""recorded":-1"#),
            payload.replacingOccurrences(of: "partial", with: "never"),
            payload.replacingOccurrences(of: "partial", with: "unexpected"),
            payload.replacingOccurrences(of: #""background_eligible":false"#, with: #""background_eligible":true"#),
        ] {
            XCTAssertThrowsError(try CoreWire.awarenessStatus(Data(broken.utf8)))
        }
    }

    func testAwarenessDistinguishesNeverFailedAndLegacyUnknownScans() throws {
        let scan = #""result":"partial","attempted_at":1795000400,"recorded":11"#
        for result in ["never", "error", "unknown"] {
            let attempt = result == "never" ? "null" : "1795000400"
            let replacement = #""result":"\#(result)","attempted_at":\#(attempt),"recorded":null"#
            let raw = payload.replacingOccurrences(of: scan, with: replacement)
            let status = try CoreWire.awarenessStatus(Data(raw.utf8))
            let observed = try XCTUnwrap(status.evidence?.scan)
            XCTAssertEqual(observed.result.rawValue, result)
            XCTAssertNil(observed.recorded)
            XCTAssertEqual(observed.attemptedAt == nil, result == "never")
        }
    }
}
