import XCTest
import os
import HeronCore
@testable import HeronUI

private final class AwarenessReplies: URLProtocol, @unchecked Sendable {
    struct Script {
        var replies: [(Int, String)] = []
        var requests: [String] = []
        var resumeRevision: String?
    }

    static let script = OSAllocatedUnfairLock(initialState: Script())

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let reply: (Int, String) = Self.script.withLock { script in
            if request.url?.path == "/api/pause" {
                let stream = request.httpBodyStream ?? InputStream(data: request.httpBody ?? Data())
                stream.open()
                defer { stream.close() }
                let body = try? JSONSerialization.jsonObject(with: stream) as? [String: Any]
                if body?["paused"] as? Bool == false { script.resumeRevision = body?["expected_revision"] as? String }
            }
            script.requests.append("\(request.httpMethod ?? "") \(request.url?.path ?? "")")
            return script.replies.isEmpty ? (500, "{}") : script.replies.removeFirst()
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: reply.0, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(reply.1.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

@MainActor
final class AwarenessSettingsTests: XCTestCase {
    func settings(_ replies: [(Int, String)]) -> SettingsStore {
        SettingsStore(client: makeStatusClient(replies))
    }

    private func makeStatusClient(_ replies: [(Int, String)]) -> CoreClient {
        AwarenessReplies.script.withLock { $0 = .init(replies: replies) }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [AwarenessReplies.self]
        let session = URLSession(configuration: configuration)
        addTeardownBlock { session.invalidateAndCancel() }
        let endpoint = CoreEndpoint(port: 9, token: "fixture", backgroundOwner: true, version: "test")
        return CoreClient(endpoint: endpoint, session: session)
    }

    var requests: [String] { AwarenessReplies.script.withLock { $0.requests } }

    func status(enabled: Bool = true, age: Int = 0, cleared: Bool = false,
                reflection: Bool = false, revision: String = "reviewed", paused: Bool = false) -> (Int, String) {
        let now = Int(Date().timeIntervalSince1970) - age
        let files = cleared ? #"{"count":0,"last_at":null}"# : #"{"count":5,"last_at":\#(now - 30)}"#
        let scan = cleared ? #"{"result":"never","attempted_at":null,"recorded":null}"# :
            #"{"result":"success","attempted_at":\#(now - 10),"recorded":1}"#
        return (200, #"""
        {"enabled":\#(enabled),"settings_revision":"\#(revision)","evidence":{
          "as_of":\#(now),"paused":\#(paused),"background_owner":true,"background_eligible":\#(enabled && !paused),
          "files":\#(files),"chats":{"count":0,"last_at":null},"scan":\#(scan),
          "reflection_enabled":\#(reflection),"reflection_attempted_at":null,
          "pending_memories":{"count":0,"last_at":null},"confirmed_memories":0
        }}
        """#)
    }

    func testGlobalResumeChecksTheCurrentSharingChoiceBeforeWriting() async {
        let client = makeStatusClient([status(paused: true), status(reflection: true, revision: "new", paused: true)])
        let model = AppModel(client: client, preferences: DisplayPreferences(defaults: TestDefaults.make()))
        await model.settings.refreshAwareness()
        XCTAssertEqual(model.settings.awarenessStatus?.evidence?.reflectionEnabled, false)
        await model.setPaused(false)
        XCTAssertEqual(requests.filter { $0 == "GET /api/awareness" }.count, 2)
        XCTAssertFalse(requests.contains("POST /api/pause"))
    }

    func testGlobalResumeSubmitsOnlyTheRevisionAcceptedForSharing() async {
        let client = makeStatusClient([status(reflection: true, revision: "current", paused: true), (200, #"{"paused":false}"#)])
        let model = AppModel(client: client, preferences: DisplayPreferences(defaults: TestDefaults.make()))
        var confirmations = 0
        model.confirmResumeSharing = { confirmations += 1; return true }
        await model.setPaused(false)
        XCTAssertEqual(confirmations, 1)
        XCTAssertEqual(AwarenessReplies.script.withLock { $0.resumeRevision }, "current")
        XCTAssertEqual(requests.filter { $0 == "POST /api/pause" }.count, 1)
        XCTAssertNil(model.actionError)
    }

    func testGlobalResumeWillNotGuessAtUnavailableSharingSettings() async {
        for unavailable in [(503, #"{"error":"private.file"}"#), (200, #"{"enabled":true}"#),
                            status(age: 7200, paused: true), status(revision: "", paused: true)] {
            let client = makeStatusClient([unavailable])
            let model = AppModel(client: client, preferences: DisplayPreferences(defaults: TestDefaults.make()))
            await model.setPaused(false)
            XCTAssertFalse(requests.contains("POST /api/pause"))
            XCTAssertNotNil(model.actionError)
            XCTAssertFalse(model.actionError?.contains("private.file") ?? true)
        }
    }

    func testGlobalResumeWithoutSharingUsesTheReviewedSettingsRevision() async {
        for current in [status(paused: true), status(enabled: false, reflection: true, paused: true)] {
            let client = makeStatusClient([current, (200, #"{"paused":false}"#)])
            let model = AppModel(client: client, preferences: DisplayPreferences(defaults: TestDefaults.make()))
            await model.setPaused(false)
            XCTAssertEqual(AwarenessReplies.script.withLock { $0.resumeRevision }, "reviewed")
            XCTAssertEqual(requests.filter { $0 == "POST /api/pause" }.count, 1)
            XCTAssertNil(model.actionError)
        }
    }

    func testGlobalResumeReportsAConcurrentSettingsChangeWithoutRetrying() async {
        let client = makeStatusClient([status(paused: true), (409, #"{"error":"private.file"}"#)])
        let model = AppModel(client: client, preferences: DisplayPreferences(defaults: TestDefaults.make()))
        await model.setPaused(false)
        XCTAssertEqual(requests.filter { $0 == "POST /api/pause" }.count, 1)
        XCTAssertNotNil(model.actionError)
        XCTAssertFalse(model.actionError?.contains("private.file") ?? true)
    }

    func testAwarenessReadFailureIsUnknownAndRetryPreservesTheLastSnapshot() async {
        let failure = (503, #"{"error":"private file name"}"#)
        let store = settings([failure, status(), failure, status(enabled: false)])
        await store.refreshAwareness()
        XCTAssertNil(store.awarenessStatus)
        XCTAssertNotNil(store.awarenessIssue)
        XCTAssertFalse(store.awarenessIssue?.contains("private") ?? true)
        await store.refreshAwareness()
        XCTAssertNil(store.awarenessIssue)
        XCTAssertEqual(store.awarenessStatus?.enabled, true)
        XCTAssertFalse(store.awarenessIsStale(at: Date()))
        XCTAssertTrue(store.awarenessIsStale(at: Date().addingTimeInterval(120)))
        await store.refreshAwareness()
        XCTAssertTrue(store.awarenessIsStale(at: Date()))
        XCTAssertEqual(store.awarenessStatus?.evidence?.files.count, 5)
        await store.clearAwareness()
        await store.refreshAwareness()
        XCTAssertEqual(store.awarenessStatus?.enabled, false)
        XCTAssertNil(store.awarenessIssue)
        XCTAssertNil(store.settings)
        XCTAssertEqual(requests, Array(repeating: "GET /api/awareness", count: 4))
    }

    func testAwarenessClearsOnlyFreshSupportedEvidenceAndReadsBackAfterRetry() async {
        let legacy = (200, #"{"enabled":true}"#)
        let store = settings([legacy, status(age: 7200), status(), (500, "{}"), status(),
                              (200, #"{"removed":5,"memories_removed":0}"#), status(cleared: true)])
        await store.clearAwareness()
        await store.refreshAwareness()
        XCTAssertTrue(store.awarenessStatus?.enabled == true)
        XCTAssertNil(store.awarenessStatus?.evidence)
        await store.clearAwareness()
        await store.refreshAwareness()
        XCTAssertTrue(store.awarenessIsStale(at: Date()))
        await store.clearAwareness()
        XCTAssertEqual(requests, ["GET /api/awareness", "GET /api/awareness"])
        await store.refreshAwareness()
        await store.clearAwareness()
        XCTAssertFalse(store.awarenessCleared)
        XCTAssertNotNil(store.awarenessIssue)
        await store.refreshAwareness()
        await store.clearAwareness()
        XCTAssertTrue(store.awarenessCleared)
        XCTAssertNil(store.awarenessIssue)
        XCTAssertEqual(store.awarenessStatus?.enabled, true)
        XCTAssertEqual(store.awarenessStatus?.evidence?.files.count, 0)
        XCTAssertEqual(Array(requests.suffix(4)), ["DELETE /api/awareness", "GET /api/awareness", "DELETE /api/awareness", "GET /api/awareness"])
    }

    func testAwarenessToggleNeedsAReadbackAndDoesNotAssumeAPostSucceeded() async {
        let store = settings([status(), (200, "{}"), status(), status(), (200, "{}"), status(enabled: false)])
        await store.refreshAwareness()
        await store.setAwareness(false)
        XCTAssertNotNil(store.awarenessIssue)
        XCTAssertEqual(store.awarenessStatus?.enabled, true)
        await store.refreshAwareness()
        await store.setAwareness(false)
        XCTAssertNil(store.awarenessIssue)
        XCTAssertEqual(store.awarenessStatus?.enabled, false)
        XCTAssertEqual(requests, Array(repeating: ["GET /api/awareness", "POST /api/awareness", "GET /api/awareness"], count: 2).flatMap { $0 })
    }

    func testResumingAwarenessWithReflectionWaitsForConsent() async {
        let store = settings([status(enabled: false, reflection: true), (200, "{}"), status(reflection: true)])
        await store.refreshAwareness()
        XCTAssertEqual(store.awarenessStatus?.evidence?.reflectionEnabled, true)
        await store.setAwareness(true)
        XCTAssertEqual(requests, ["GET /api/awareness"])
        XCTAssertEqual(store.awarenessStatus?.enabled, false)
    }

    func testTurningOnAwarenessChecksForReflectionBeforeWriting() async {
        let store = settings([status(enabled: false, reflection: true)])
        await store.setAwareness(true)
        XCTAssertEqual(requests, ["GET /api/awareness"])
        XCTAssertEqual(store.awarenessStatus?.enabled, false)
    }

    func testUnknownReflectionCannotAuthorizeResumingAwareness() async {
        let store = settings([(200, #"{"enabled":false}"#)])
        await store.refreshAwareness()
        await store.setAwareness(true)
        XCTAssertEqual(requests, ["GET /api/awareness"])
        XCTAssertEqual(store.awarenessStatus?.enabled, false)
    }

    func testFailedActivityCheckCannotAuthorizeAToggle() async {
        let store = settings([(503, "{}")])
        await store.refreshAwareness()
        await store.setAwareness(true)
        XCTAssertEqual(requests, ["GET /api/awareness"])
        XCTAssertNotNil(store.awarenessIssue)
    }

    func testAwarenessToggleRejectsAnOutdatedReadback() async {
        let store = settings([status(), (200, "{}"), status(enabled: false, age: 7200)])
        await store.refreshAwareness()
        await store.setAwareness(false)
        XCTAssertNotNil(store.awarenessIssue)
        XCTAssertTrue(store.awarenessIsStale(at: Date()))
        XCTAssertEqual(requests, ["GET /api/awareness", "POST /api/awareness", "GET /api/awareness"])
    }

    func testClearChecksHistoryAndSwitchInsteadOfOnlyTheCounters() async {
        let cleared = status(cleared: true)
        let attempted = cleared.1.replacingOccurrences(of: #""reflection_attempted_at":null"#, with: #""reflection_attempted_at":1"#)
        for readback in [(200, attempted), status(enabled: false, cleared: true)] {
            let store = settings([status(), (200, #"{"removed":5,"memories_removed":0}"#), readback])
            await store.refreshAwareness()
            await store.clearAwareness()
            XCTAssertNotNil(store.awarenessStatus?.evidence)
            XCTAssertFalse(store.awarenessCleared)
            XCTAssertNotNil(store.awarenessIssue)
            XCTAssertEqual(requests, ["GET /api/awareness", "DELETE /api/awareness", "GET /api/awareness"])
        }
    }

    func testAwarenessDoesNotClaimHistoryIsEmptyWhenTheReadbackStillHasRecords() async {
        let store = settings([status(), (200, #"{"removed":5,"memories_removed":0}"#), status()])
        await store.refreshAwareness()
        await store.clearAwareness()
        XCTAssertFalse(store.awarenessCleared)
        XCTAssertEqual(store.awarenessStatus?.evidence?.files.count, 5)
        XCTAssertNotNil(store.awarenessIssue)
        XCTAssertEqual(requests, ["GET /api/awareness", "DELETE /api/awareness", "GET /api/awareness"])
    }
}
