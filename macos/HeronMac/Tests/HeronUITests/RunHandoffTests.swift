import XCTest
import os
@testable import HeronCore
@testable import HeronInspector
@testable import HeronUI

private final class ResumeOnApproval: URLProtocol, @unchecked Sendable {
    struct Replies {
        var original = Data()
        var resumed = Data()
        var checkedLive = false
        var parked = Data("[]".utf8)
        var later: Data?
        var repository: Data?
        var refreshedRepository: Data?
        var live = Data("[]".utf8)
        var afterRepository: (run: Data, parked: Data, live: Data)?
        var afterSecondLive: Data?
    }

    static let replies = OSAllocatedUnfairLock(initialState: Replies())

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, request.httpMethod == "GET" else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let data: Data? = Self.replies.withLock { replies in
            switch url.path {
            case "/api/debug/runs/private-run":
                return replies.checkedLive ? replies.resumed : replies.original
            case "/api/copies/private-session/evidence":
                guard replies.checkedLive else { return replies.repository }
                if let update = replies.afterRepository {
                    replies.resumed = update.run
                    replies.later = update.parked
                    replies.live = update.live
                }
                return replies.refreshedRepository
            case "/api/approvals/live":
                if replies.checkedLive, let changed = replies.afterSecondLive {
                    replies.refreshedRepository = changed
                }
                replies.checkedLive = true
                return replies.live
            case "/api/approvals":
                return replies.checkedLive ? (replies.later ?? replies.parked) : replies.parked
            default:
                return nil
            }
        }
        guard let data, let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil) else {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

final class RunHandoffTests: XCTestCase {
    private func sample(head: String = "a", linked: Bool = true, local: String? = nil,
                        complete: Bool = true) -> RunHandoff {
        let old = String(repeating: "a", count: 40)
        let sha = String(repeating: head, count: 40)
        let checks = [PullEvidence.Check(name: "private-build", state: .passed, head: old, runId: 1),
                      PullEvidence.Check(name: "private-lint", state: .skipped, head: sha, runId: 2)]
        let pull = PullEvidence(url: "private-url", head: sha, base: old, expectedFiles: 0,
                                filesComplete: false, files: [], expectedChecks: complete ? 2 : 3, checksComplete: complete, checks: checks)
        let steps = ["tool_result", "llm_response", "run_finished"].enumerated().map { index, kind in
            DebuggerStep(id: "private-\(index)", seq: UInt64(index), kind: kind, name: "private-tool",
                         startedMs: 1, endedMs: 2, latencyMs: 1, status: index == 0 ? "ok" : "error",
                         tainted: true, decision: nil, model: nil, provider: nil, usage: nil,
                         input: .string("raw text"), output: .string("secret"), spanId: nil, error: nil)
        }
        let trace = DebuggerRunTrace(id: "private-run", otelTraceId: "private-trace", sessionId: "private-session",
                                     title: "private-title", status: "error", startedMs: 1, endedMs: 2,
                                     inputTokens: 0, outputTokens: 0, spanCount: 0, stepCount: steps.count,
                                     verification: nil, spans: [], steps: steps)
        let repo = RepositoryEvidence(localHead: local, pull: linked ? pull : nil)
        return RunHandoff(run: trace, repository: repo, parked: ["private-action"], limited: true, live: nil)
    }

    private func recording(approvalSession: String?) throws -> Data {
        let encoded = try JSONEncoder().encode(sample().run)
        var trace = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        trace["approval_session_id"] = approvalSession
        return try JSONSerialization.data(withJSONObject: trace)
    }

    func testTeamHandoffUsesOnlyTheOwningChatsApprovals() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ResumeOnApproval.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let endpoint = CoreEndpoint(port: 9, token: "fixture", backgroundOwner: true, version: "preview")
        let client = CoreClient(endpoint: endpoint, session: session)
        let parked = Data(#"""
        [{"id":1,"ts":100,"session_id":"chat","tool":"publish","summary":"","detail":"","risk":"low","tainted":false,"origin":"user","status":"new","card":"first"},
         {"id":2,"ts":101,"session_id":"private-session","tool":"member","summary":"","detail":"","risk":"low","tainted":false,"origin":"user","status":"new","card":"second"},
         {"id":3,"ts":102,"session_id":"chat","tool":"finished","summary":"","detail":"","risk":"low","tainted":false,"origin":"user","status":"done","card":"third"}]
        """#.utf8)
        let live = Data(#"""
        [{"type":"approval","id":"a","session_id":"chat","tool":"write_file","summary":"Write","risk":"write"},
         {"type":"approval","id":"b","session_id":"other-chat","tool":"unrelated","summary":"Other","risk":"write"}]
        """#.utf8)
        let data = try recording(approvalSession: "chat")
        let run = try DebuggerWire.run(data)
        let head = String(repeating: "a", count: 40)
        let repository = Data(#"{"local_head":"\#(head)"}"#.utf8)
        ResumeOnApproval.replies.withLock {
            $0 = .init(original: data, resumed: data, parked: parked, repository: repository, refreshedRepository: repository, live: live)
        }
        let handoff = try await RunHandoff.load(run, client: client)
        XCTAssertEqual(handoff.repository?.localHead, head)
        XCTAssertEqual(handoff.parked, ["publish"])
        XCTAssertEqual(handoff.live, ["write_file"])
        let shared = handoff.note(expected: "", decisions: "", redacted: true)
        XCTAssertTrue(shared.contains("Waiting now · 1") && shared.contains("Parked · 1"))
        XCTAssertFalse(shared.contains("publish") || shared.contains("write_file") || shared.contains("chat"))

        let switched = try recording(approvalSession: "other-chat")
        ResumeOnApproval.replies.withLock { $0 = .init(original: data, resumed: switched, parked: parked, live: live) }
        do {
            _ = try await RunHandoff.load(run, client: client)
            XCTFail("The approval owner changed during refresh.")
        } catch CoreError.failed(let message) {
            XCTAssertTrue(message.contains("run changed"))
        }

        for owner in [nil, "", "  "] as [String?] {
            let missing = try recording(approvalSession: owner)
            ResumeOnApproval.replies.withLock { $0 = .init(original: missing, resumed: missing, parked: parked, live: live) }
            let unknown = try await RunHandoff.load(DebuggerWire.run(missing), client: client)
            let note = unknown.note(expected: "", decisions: "", redacted: true)
            XCTAssertTrue(note.contains("Waiting now · unknown") && note.contains("Parked · unknown"))
        }
    }

    func testHandoffRejectsARunResumedWhileLoadingLiveApprovals() async throws {
        let original = sample().run
        var resumed = original
        resumed.status = "running"
        resumed.endedMs = nil
        let replies = try ResumeOnApproval.Replies(original: JSONEncoder().encode(original),
                                                   resumed: JSONEncoder().encode(resumed))
        ResumeOnApproval.replies.withLock { $0 = replies }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ResumeOnApproval.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let endpoint = CoreEndpoint(port: 9, token: "fixture", backgroundOwner: true, version: "preview")
        let client = CoreClient(endpoint: endpoint, session: session)
        do {
            _ = try await RunHandoff.load(original, client: client)
            XCTFail("A resumed run cannot be exported as a finished one.")
        } catch CoreError.failed(let message) {
            XCTAssertTrue(message.contains("run changed"))
        }
        XCTAssertTrue(ResumeOnApproval.replies.withLock { $0.checkedLive })
    }

    func testExportRechecksRepositoryWhileRefreshingApprovals() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ResumeOnApproval.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let endpoint = CoreEndpoint(port: 9, token: "fixture", backgroundOwner: true, version: "preview")
        let client = CoreClient(endpoint: endpoint, session: session)
        let run = sample().run
        let data = try JSONEncoder().encode(run)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }

        let old = String(repeating: "a", count: 40)
        let new = String(repeating: "b", count: 40)
        func evidence(_ local: String, _ head: String, _ id: Int) -> Data {
            Data(#"""
            {"local_head":"\#(local)","pull":{"url":"https://github.com/demo/example/pull/4","head":"\#(head)","base":"\#(old)",
             "files_complete":false,"files":[],"expected_checks":1,"checks_complete":true,
             "checks":[{"run_id":\#(id),"name":"private-test","head":"\#(head)","state":"passed"}]}}
            """#.utf8)
        }
        let original = evidence(old, old, 1)
        func stage(_ after: Data?) {
            ResumeOnApproval.replies.withLock {
                $0 = .init(original: data, resumed: data, repository: original, refreshedRepository: after)
            }
        }
        stage(original)
        let preview = try await RunHandoff.load(run, client: client)
        XCTAssertTrue(preview.note(expected: "", decisions: "", redacted: true).contains("Passed · 1"))
        for revision in [evidence(new, old, 1), evidence(old, new, 1), evidence(old, old, 2), nil, original] {
            try "existing note".write(to: url, atomically: true, encoding: .utf8)
            stage(revision)
            do {
                let fresh = try await RunHandoff.load(run, client: client)
                let result = try fresh.saveRedacted(matching: preview, expected: "", decisions: "", to: url)
                XCTAssertEqual(result, revision == original ? .saved : .changed)
            } catch CoreError.failed(let message) {
                XCTAssertTrue(revision != original && message.contains("repository"))
            }
            let saved = try String(contentsOf: url, encoding: .utf8)
            if revision == original {
                XCTAssertTrue(saved.contains("Passed · 1"))
                XCTAssertFalse(saved.contains("private-test"))
            } else {
                XCTAssertEqual(saved, "existing note")
            }
        }
    }

    func testExportRechecksRunAndApprovalsAfterRepositoryRefresh() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ResumeOnApproval.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let endpoint = CoreEndpoint(port: 9, token: "fixture", backgroundOwner: true, version: "preview")
        let client = CoreClient(endpoint: endpoint, session: session)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }

        let original = try recording(approvalSession: "private-session")
        let run = try DebuggerWire.run(original)
        var resumed = run
        resumed.status = "running"
        resumed.endedMs = nil
        let changed = try JSONEncoder().encode(resumed)
        let head = String(repeating: "a", count: 40)
        let repository = Data(#"{"local_head":"\#(head)"}"#.utf8)
        let initial = ResumeOnApproval.Replies(original: original, resumed: original,
                                               repository: repository, refreshedRepository: repository)
        ResumeOnApproval.replies.withLock { $0 = initial }
        let preview = try await RunHandoff.load(run, client: client)
        XCTAssertEqual(preview.repository?.localHead, head)
        XCTAssertEqual(preview.parked, [])
        XCTAssertEqual(preview.live, [])

        let none = Data("[]".utf8)
        let parked = Data(#"""
        [{"id":3,"ts":100,"session_id":"private-session","tool":"publish","summary":"sample","detail":"pending",
          "risk":"low","tainted":false,"origin":"manual","status":"new","card":"first"}]
        """#.utf8)
        let live = Data(#"""
        [{"type":"approval","id":"9f2c","tool":"write_file","summary":"Write","risk":"write","detail":"live.txt",
          "can_always":false,"can_session":false,"tainted":true,"session_id":"private-session","run_id":"private-run"}]
        """#.utf8)
        XCTAssertEqual(try CoreWire.parkedApprovals(parked).first?.sessionID, run.sessionId)
        XCTAssertEqual(try CoreWire.liveApprovals(live).first?.sessionID, run.sessionId)
        let cases: [(Data, Data, Data, String?)] = [
            (changed, none, none, "run changed"),
            (original, parked, none, "approvals changed"),
            (original, none, live, "approvals changed"),
            (original, none, none, "repository evidence changed"),
            (original, none, none, nil)
        ]
        for (trace, cards, requests, reason) in cases {
            try "existing note".write(to: url, atomically: true, encoding: .utf8)
            ResumeOnApproval.replies.withLock {
                $0 = initial
                $0.afterRepository = (trace, cards, requests)
                if reason == "repository evidence changed" {
                    let later = String(repeating: "b", count: 40)
                    $0.afterSecondLive = Data(#"{"local_head":"\#(later)"}"#.utf8)
                }
            }
            do {
                let fresh = try await RunHandoff.load(run, client: client)
                let result = try fresh.saveRedacted(matching: preview, expected: "", decisions: "", to: url)
                XCTAssertEqual(result, reason == nil ? .saved : .changed)
            } catch CoreError.failed(let message) {
                let expected = try XCTUnwrap(reason)
                XCTAssertTrue(message.contains(expected))
            }
            let saved = try String(contentsOf: url, encoding: .utf8)
            XCTAssertEqual(saved, reason == nil ? preview.note(expected: "", decisions: "", redacted: true) : "existing note")
        }
    }

    func testCancelledOrStaleExportLeavesTheDestinationUntouched() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        var preview = sample()
        preview.openApprovalIDs = ["parked:1"]
        let cancelled = try preview.saveRedacted(matching: preview, expected: "", decisions: "", to: nil)
        XCTAssertEqual(cancelled, .cancelled)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        try "existing document".write(to: url, atomically: true, encoding: .utf8)
        var replaced = preview
        replaced.openApprovalIDs = ["parked:2"]
        for fresh in [sample(head: "b"), sample(linked: false), replaced] {
            XCTAssertEqual(try fresh.saveRedacted(matching: preview, expected: "", decisions: "", to: url), .changed)
            XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "existing document")
        }
    }

    func testPassesRequireDistinctRunIDsEvenAtTheSameHead() throws {
        let sha = String(repeating: "a", count: 40)
        let pairs: [(Int?, Int?)] = [(nil, nil), (nil, 2), (0, 2), (1, 1)]
        for (first, second) in pairs {
            var build: [String: Any] = ["name": "build", "head": sha, "state": "passed"]
            var lint: [String: Any] = ["name": "lint", "head": sha, "state": "failed"]
            build["run_id"] = first
            lint["run_id"] = second
            let pull: [String: Any] = [
                "url": "https://github.com/demo/example/pull/4", "head": sha, "base": sha,
                "files_complete": false, "files": [], "expected_checks": 2,
                "checks_complete": true, "checks": [build, lint]
            ]
            let payload = try JSONSerialization.data(withJSONObject: ["local_head": sha, "pull": pull] as [String: Any])
            let repository = try CoreWire.decode(RepositoryEvidence.self, payload)
            let handoff = RunHandoff(run: sample().run, repository: repository, parked: [], limited: false, live: [])
            let note = handoff.note(expected: "build\nlint", decisions: "", redacted: false)
            XCTAssertFalse(note.contains("Passed ·"))
            XCTAssertTrue(note.contains("Failed · lint"))
            XCTAssertTrue(note.contains("Missing expected results · build"))
            XCTAssertTrue(note.contains("Passes are withheld."))
            XCTAssertFalse(handoff.note(expected: "build\nlint", decisions: "", redacted: true).contains("Passed ·"))
        }
    }

    func testReplacementCheckRunAtTheSameCommitRequiresAnotherPreview() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        func handoff(_ id: Int) throws -> RunHandoff {
            let sha = String(repeating: "a", count: 40)
            let payload = Data(#"""
                {"local_head":"\#(sha)","pull":{"url":"https://github.com/demo/example/pull/4","head":"\#(sha)","base":"\#(sha)",
                "files_complete":false,"files":[],"expected_checks":1,"checks_complete":true,
                "checks":[{"run_id":\#(id),"name":"private-test","head":"\#(sha)","state":"passed"}]}}
                """#.utf8)
            let repository = try CoreWire.decode(RepositoryEvidence.self, payload)
            return RunHandoff(run: sample().run, repository: repository, parked: [], limited: false, live: [])
        }
        let preview = try handoff(123456)
        let fresh = try handoff(123457)
        let note = preview.note(expected: "", decisions: "", redacted: true)
        XCTAssertEqual(note, fresh.note(expected: "", decisions: "", redacted: true))
        XCTAssertTrue(note.contains("Passed · 1"))
        XCTAssertFalse(try handoff(0).note(expected: "", decisions: "", redacted: true).contains("Passed"))
        XCTAssertFalse(note.contains("123456") || note.contains("private-test"))
        XCTAssertEqual(try fresh.saveRedacted(matching: preview, expected: "", decisions: "", to: url), .changed)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    func testARequestParkedDuringRefreshCannotProduceAnEmptyHandoff() async throws {
        let data = try recording(approvalSession: "private-session")
        let run = try DebuggerWire.run(data)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ResumeOnApproval.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let endpoint = CoreEndpoint(port: 9, token: "fixture", backgroundOwner: true, version: "preview")
        let client = CoreClient(endpoint: endpoint, session: session)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        try "old note".write(to: url, atomically: true, encoding: .utf8)
        func cards(_ owner: String, _ revision: String) throws -> Data {
            try JSONSerialization.data(withJSONObject: [
                ["id": 3, "ts": 100, "session_id": owner, "tool": "publish", "summary": "sample", "detail": "pending",
                 "risk": "low", "tainted": false, "origin": "manual", "status": "new", "card": revision]
            ] as [[String: Any]])
        }

        let none = Data("[]".utf8)
        let first = try cards(run.sessionId, "first")
        let updated = try cards(run.sessionId, "revised")
        let other = try cards("another-session", "other")
        for (before, after, changed) in [(none, first, true), (first, updated, true), (first, none, true),
                                         (none, other, false), (first, first, false)] {
            ResumeOnApproval.replies.withLock { $0 = .init(original: data, resumed: data, parked: before) }
            let preview = try await RunHandoff.load(run, client: client)
            XCTAssertEqual(preview.parked, before == none ? [] : ["publish"])
            ResumeOnApproval.replies.withLock { $0 = .init(original: data, resumed: data, parked: before, later: after) }
            do {
                let checked = try await RunHandoff.load(run, client: client)
                let result = try checked.saveRedacted(matching: preview, expected: "", decisions: "", to: url)
                XCTAssertEqual(result, changed ? .changed : .saved)
            } catch CoreError.failed(let message) {
                XCTAssertTrue(changed && message.contains("approvals changed"))
            }
            if changed { XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "old note") }
            else { XCTAssertTrue(try String(contentsOf: url, encoding: .utf8).contains("Run handoff")) }
        }
    }

    func testSamePendingIDWithARevisedCardCannotOverwriteThePreview() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        var card = ParkedApproval(id: 7, timestamp: Date(), sessionID: "private-session", tool: "private-action",
                                  summary: "First", detail: "A", risk: "low", tainted: false, origin: "manual",
                                  status: "new", card: "first-card")
        var preview = sample()
        preview.openApprovalIDs = [RunHandoff.approvalIdentity(card)]
        var refreshed = preview
        card.card = "second-card"
        refreshed.openApprovalIDs = [RunHandoff.approvalIdentity(card)]
        XCTAssertFalse(preview.note(expected: "", decisions: "", redacted: false).contains("first-card"))
        XCTAssertEqual(try refreshed.saveRedacted(matching: preview, expected: "", decisions: "", to: url), .changed)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    func testOnlyAnUnchangedRedactedNoteCanBeWrittenLocally() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        var handoff = sample()
        handoff.openApprovalIDs = ["live:private-id"]
        XCTAssertThrowsError(try handoff.saveRedacted(matching: handoff, expected: "", decisions: "",
                                                      to: URL(string: "https://example.org/remote")))
        let saved = try handoff.saveRedacted(matching: handoff, expected: "private-test", decisions: "private-choice", to: url)
        XCTAssertEqual(saved, .saved)
        let result = try String(contentsOf: url, encoding: .utf8)
        XCTAssertEqual(result, handoff.note(expected: "private-test", decisions: "private-choice", redacted: true))
        XCTAssertTrue(result.contains("Owner decisions still open · 1"))
        XCTAssertFalse(result.contains("private") || result.contains("secret") || result.contains("raw text"))
    }

    func testNewHeadInvalidatesOldPassAndPreservesSkipped() {
        let before = sample()
        let after = sample(head: "b")
        XCTAssertNotEqual(before, after)
        XCTAssertTrue(before.note(expected: "", decisions: "", redacted: false).contains("Passed · private-build"))
        let updated = after.note(expected: "private-build\nprivate-lint\nprivate-build", decisions: "", redacted: false)
        XCTAssertFalse(updated.contains("Passed"))
        XCTAssertTrue(updated.contains("Skipped · private-lint"))
        XCTAssertTrue(updated.contains("Missing expected results · private-build"))
        XCTAssertTrue(updated.contains("Suite evidence missing or incomplete"))
        XCTAssertTrue(updated.contains("Last successful step · #0 tool result"))
        XCTAssertTrue(updated.contains("Waiting now · unknown"))
        XCTAssertTrue(updated.contains("Parked · private-action"))
        XCTAssertTrue(updated.contains("More may be waiting"))
    }

    func testRefreshRejectsAReplacementRecordingWithTheSameRunAndSessionIDs() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ResumeOnApproval.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let endpoint = CoreEndpoint(port: 9, token: "fixture", backgroundOwner: true, version: "preview")
        let client = CoreClient(endpoint: endpoint, session: session)
        var selected = sample().run
        selected.steps[0].id = "\(selected.id):start"
        selected.steps[0].kind = "run_started"
        selected.steps[0].input = .object(["original_commit": .string(String(repeating: "a", count: 40))])
        var changedCommit = selected
        changedCommit.steps[0].input = .object(["original_commit": .string(String(repeating: "b", count: 40))])
        var changedStart = selected
        changedStart.startedMs += 1
        changedStart.steps[0].startedMs = changedStart.startedMs
        for replacement in [changedCommit, changedStart] {
            let data = try JSONEncoder().encode(replacement)
            ResumeOnApproval.replies.withLock { $0 = .init(original: data, resumed: data) }
            do {
                _ = try await RunHandoff.load(selected, client: client)
                XCTFail("A different recording replaced the run selected for handoff.")
            } catch CoreError.failed(let message) {
                XCTAssertTrue(message.contains("selected run changed"))
            }
        }
    }

    func testOriginalCopyCommitSurvivesLaterChangesAndIsShortenedForSharing() throws {
        let current = String(repeating: "a", count: 40)
        let source = sample(local: current)
        for original in [String(repeating: "b", count: 40), String(repeating: "c", count: 64)] {
            var run = source.run
            run.steps[0].kind = "run_started"
            run.steps[0].id = "\(run.id):start"
            run.steps[0].input = .object(["original_commit": .string(original)])
            let recorded = try DebuggerWire.run(JSONEncoder().encode(run))
            let handoff = RunHandoff(run: recorded, repository: source.repository, parked: [], limited: false, live: [])
            let local = handoff.note(expected: "private-build", decisions: "", redacted: false)
            XCTAssertTrue(local.contains("Original copy commit · \(original)"))
            XCTAssertTrue(local.contains("Current copy commit · \(current)"))
            XCTAssertTrue(local.contains("Current pull request head · \(current)"))
            XCTAssertFalse(local.contains("Passed ·") || local.contains("not recorded"))
            XCTAssertTrue(local.contains("Missing expected results · private-build"))
            let shared = handoff.note(expected: "private-build", decisions: "", redacted: true)
            XCTAssertTrue(shared.contains("Original copy commit · \(original.prefix(12))"))
            XCTAssertFalse(shared.contains(original) || shared.contains(current) || shared.contains("private"))
            let offline = RunHandoff(run: recorded, repository: nil, parked: nil, limited: false, live: nil)
            XCTAssertTrue(offline.note(expected: "", decisions: "", redacted: false).contains(original))
        }
    }

    func testOnlyTheMatchingRunStartCanSupplyAnOriginalCommit() {
        let current = String(repeating: "a", count: 40)
        let source = sample(local: current)
        var run = source.run
        run.steps[0].kind = "run_started"
        run.steps[0].id = "\(run.id):start"
        run.steps[1].kind = "run_resumed"
        run.steps[1].input = .object(["original_commit": .string(current)])
        func note(_ run: DebuggerRunTrace) -> String {
            RunHandoff(run: run, repository: source.repository, parked: [], limited: false, live: [])
                .note(expected: "", decisions: "", redacted: true)
        }
        for value in ["private-secret", String(repeating: "0", count: 40), "abc123", current + "\nprivate-secret"] {
            run.steps[0].input = .object(["original_commit": .string(value)])
            let text = note(run)
            XCTAssertTrue(text.contains("original commit was not recorded"))
            XCTAssertFalse(text.contains("private-secret") || text.contains("Original copy commit"))
        }
        run.steps[0].input = nil
        XCTAssertTrue(note(run).contains("original commit was not recorded"))
        run.steps[0].input = .object(["original_commit": .string(current)])
        XCTAssertTrue(note(run).contains("Passed · 1"))
        run.steps[0].id = "different:start"
        XCTAssertTrue(note(run).contains("original commit was not recorded"))
        run.steps[0].id = "\(run.id):start"
        run.steps[0].kind = "tool_result"
        XCTAssertTrue(note(run).contains("original commit was not recorded"))
    }

    func testNewUnpublishedCommitCannotInheritRemoteChecks() {
        let local = String(repeating: "c", count: 40)
        let note = sample(local: local).note(expected: "private-build", decisions: "", redacted: false)
        XCTAssertTrue(note.contains("Current copy commit · " + local))
        XCTAssertTrue(note.contains("The commits differ"))
        XCTAssertFalse(note.contains("Passed"))
        XCTAssertTrue(note.contains("Missing expected results · private-build"))
        let unpublished = sample(linked: false, local: local).note(expected: "", decisions: "", redacted: false)
        XCTAssertTrue(unpublished.contains(local))
        XCTAssertFalse(unpublished.contains("Current commit unavailable"))
    }

    func testIncompleteCheckPagesKeepSkippedEvidenceAndWithholdPassClaims() {
        let partial = sample(complete: false)
        let local = partial.note(expected: "private-build\nprivate-lint", decisions: "", redacted: false)
        XCTAssertFalse(local.contains("Passed"))
        XCTAssertTrue(local.contains("Skipped · private-lint"))
        XCTAssertTrue(local.contains("Suite evidence missing or incomplete"))
        XCTAssertTrue(local.contains("Missing expected results · private-build"))
        let shared = partial.note(expected: "private-build\nprivate-lint", decisions: "", redacted: true)
        XCTAssertFalse(shared.contains("Passed") || shared.contains("private"))
        XCTAssertTrue(shared.contains("Skipped · 1"))
        XCTAssertTrue(shared.contains("Missing expected results · 1"))
    }

    func testCancelledRecordingReportsInterruptedCallsAndPreservesLastResponse() {
        var run = sample().run
        run.status = "cancelled"
        let first = run.steps[0]
        let kinds = ["run_started", "llm_response", "tool_call", "llm_request", "tool_call", "llm_request", "run_finished"]
        run.steps = kinds.enumerated().map { index, kind in
            var step = first
            step.id = "private-\(index)"
            step.seq = UInt64(index)
            step.kind = kind
            switch index {
            case 0, 1: step.status = "ok"
            case 2, 3: step.status = "error"
            default: step.status = "cancelled"
            }
            if index >= 2 { step.output = nil }
            return step
        }
        run.stepCount = run.steps.count
        let handoff = RunHandoff(run: run, repository: nil, parked: [], limited: false, live: [])
        for redacted in [false, true] {
            let note = handoff.note(expected: "", decisions: "", redacted: redacted)
            XCTAssertTrue(note.contains("Run status · cancelled"))
            XCTAssertTrue(note.contains("Interrupted model requests · 2"))
            XCTAssertTrue(note.contains("Interrupted tool calls · 2"))
            XCTAssertTrue(note.contains("Last completed step · #1 model response · ok"))
            XCTAssertFalse(note.contains("raw text") || note.contains("secret"))
            if redacted { XCTAssertFalse(note.contains("private")) }
        }
    }

    func testHandoffWithholdsUnknownStatusesAndIgnoresOpenCalls() {
        var run = sample().run
        run.status = "cancelled\nprivate-status"
        run.steps[0].kind = "tool_call"
        run.steps[0].status = run.status
        run.steps[1].kind = "llm_request"
        run.steps[1].status = "running"
        run.steps[1].endedMs = nil
        let handoff = RunHandoff(run: run, repository: nil, parked: [], limited: false, live: [])
        for redacted in [false, true] {
            let note = handoff.note(expected: "", decisions: "", redacted: redacted)
            XCTAssertTrue(note.contains("Run status · unknown"))
            XCTAssertFalse(note.contains("private-status") || note.contains("Interrupted"))
            XCTAssertTrue(note.contains("Last completed step unavailable."))
        }
    }

    func testLastCompletedFailureRemainsVisibleAfterAnEarlierSuccess() {
        let handoff = sample()
        let local = handoff.note(expected: "", decisions: "", redacted: false)
        XCTAssertTrue(local.contains("Last completed step · #1 model response · error · private-tool"))
        XCTAssertTrue(local.contains("Last successful step · #0 tool result"))
        let shared = handoff.note(expected: "", decisions: "", redacted: true)
        XCTAssertTrue(shared.contains("Last completed step · #1 model response · error"))
        XCTAssertFalse(shared.contains("private") || shared.contains("secret") || shared.contains("raw text"))
    }

    func testTrailingPolicyDecisionPreservesTheLastSuccessfulAction() {
        var run = sample().run
        run.steps[1].kind = "policy"
        run.steps[1].status = "ok"
        run.steps[1].decision = "deny"
        let handoff = RunHandoff(run: run, repository: nil, parked: [], limited: false, live: [])
        let note = handoff.note(expected: "", decisions: "", redacted: true)
        XCTAssertTrue(note.contains("Last completed step · #1 policy check · recorded"))
        XCTAssertTrue(note.contains("Last successful step · #0 tool result · ok"))
        XCTAssertFalse(note.contains("private") || note.contains("deny"))
    }

    func testPolicyDenialDoesNotBecomeASuccessfulAction() {
        var trace = sample().run
        trace.steps[0].kind = "policy"
        trace.steps[0].decision = "deny"
        let note = RunHandoff(run: trace, repository: nil, parked: nil, limited: false, live: nil)
        let shared = note.note(expected: "", decisions: "", redacted: true)
        XCTAssertTrue(shared.contains("Last completed step · #1 model response · error"))
        XCTAssertFalse(shared.contains("Last successful step"))
    }

    func testShareCopyOmitsFreeTextAndMissingEvidenceStaysExplicit() {
        let note = sample().note(expected: "private-test", decisions: "private-decision", redacted: true)
        XCTAssertFalse(note.contains("private"))
        XCTAssertFalse(note.contains("secret"))
        XCTAssertFalse(note.contains("raw text"))
        XCTAssertTrue(note.contains("Missing expected results · 1"))
        XCTAssertTrue(note.contains("Owner decisions still open · 1"))
        let offline = sample(linked: false).note(expected: "", decisions: "", redacted: false)
        XCTAssertTrue(offline.contains("Current commit unavailable"))
        XCTAssertTrue(offline.contains("Expected suite list missing"))
        XCTAssertFalse(offline.contains("Passed"))
    }
}
