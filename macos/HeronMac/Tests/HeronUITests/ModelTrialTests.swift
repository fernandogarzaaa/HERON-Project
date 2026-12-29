import XCTest
@testable import HeronCore
@testable import HeronInspector
@testable import HeronUI

private actor TrialTransport {
    private(set) var requests: [ModelTrialRequest] = []
    let mismatched: Bool

    init(mismatched: Bool = false) {
        self.mismatched = mismatched
    }

    func respond(_ request: ModelTrialRequest) throws -> Data {
        requests.append(request)
        switch request {
        case .options:
            return Data(#"{"current":"standard","candidates":[{"id":"next","label":"new"}]}"#.utf8)
        case .estimate(let candidate):
            guard candidate == "next" else { throw CoreError.notFound }
            let name = mismatched ? "changed" : "new"
            return Data(#"{"quote":"one","current":"standard","candidate":"\#(name)","calls":8,"estimated_usd":0.012,"cases":["Tool arguments","Citation accuracy","Quiet hours","Rehearsal tone"]}"#.utf8)
        case .revoke:
            return Data(#"{"sharing":false}"#.utf8)
        case .confirm:
            let passed: [String: Any] = ["status": "passed", "detail": "OK", "cost_usd": 0.001, "latency_ms": 123]
            let failed: [String: Any] = ["status": "failed", "detail": "Unexpected action", "cost_usd": 0.002, "latency_ms": 12]
            let missing: [String: Any] = ["status": "untested", "detail": "Stopped"]
            let rows: [[String: Any]] = [
                ["name": "Tool arguments", "current": passed, "candidate": failed],
                ["name": "Citation accuracy", "current": failed, "candidate": passed],
                ["name": "Quiet hours", "current": passed, "candidate": passed],
                ["name": "Rehearsal tone", "current": passed, "candidate": missing]
            ]
            return try JSONSerialization.data(withJSONObject: ["current": "standard", "candidate": "new", "rows": rows])
        }
    }
}

@MainActor
final class ModelTrialTests: XCTestCase {
    func testNoExecutionUntilConsentAndOnlyOneRunPerQuote() async throws {
        let transport = TrialTransport()
        let store = ModelTrialStore { try await transport.respond($0) }
        await store.confirm(quote: "one", share: false)
        await store.load()
        await store.estimate("arbitrary")
        await store.estimate("next")
        guard case .preview(let estimate) = store.phase else { return XCTFail("Expected a preview") }
        XCTAssertEqual(estimate.estimatedUsd, 0.012)
        await store.confirm(quote: "stale", share: true)
        let before = await transport.requests
        XCTAssertEqual(before, [.options, .estimate(candidate: "next")])
        await store.confirm(quote: estimate.quote, share: false)
        await store.confirm(quote: estimate.quote, share: false)
        let after = await transport.requests
        XCTAssertEqual(after, before + [.confirm(quote: "one", shareResults: false)])
        guard case .report(let report) = store.phase else { return XCTFail("Expected a report") }
        XCTAssertEqual(report.rows.map(\.change), ["Regressed", "Improved", "Same result", "Incomplete"])
        XCTAssertEqual(report.rows.first?.current.latencyMs, 123)
        XCTAssertEqual(report.rows.first?.candidate.costUsd, 0.002)
        XCTAssertNil(report.rows.last?.candidate.latencyMs)
        XCTAssertNil(report.estimatedTotal)
    }

    func testMismatchedEstimateAndIncompleteReportCannotPass() async {
        let transport = TrialTransport(mismatched: true)
        let store = ModelTrialStore { try await transport.respond($0) }
        await store.load()
        await store.estimate("next")
        await store.confirm(quote: "one", share: false)
        guard case .failed = store.phase else { return XCTFail("Rejected estimate must stay blocked") }
        let requests = await transport.requests
        XCTAssertEqual(requests, [.options, .estimate(candidate: "next")])
        XCTAssertThrowsError(try ModelTrialReport.decode(Data(#"{"current":"a","candidate":"b","rows":[]}"#.utf8)))
    }

    func testTrialValidatesBothColumnsAndKeepsMissingValuesUnknown() throws {
        let scored = #"{"status":"passed","detail":"OK","latency_ms":0,"cost_usd":0}"#
        let unknown = #"{"status":"untested","detail":"No reply"}"#
        func report(_ current: String, _ candidate: String) throws -> ModelTrialReport {
            let rows = ModelTrialReport.cases.map { name in
                #"{"name":"\#(name)","current":\#(current),"candidate":\#(candidate)}"#
            }.joined(separator: ",")
            return try ModelTrialReport.decode(Data(#"{"current":"a","candidate":"b","rows":[\#(rows)]}"#.utf8))
        }

        XCTAssertEqual(try report(scored, scored).estimatedTotal, 0)
        XCTAssertNil(try report(unknown, scored).estimatedTotal)
        XCTAssertNil(try report(scored, unknown).estimatedTotal)
        for invalid in [
            #"{"status":"untested","detail":"No reply","cost_usd":-0.01}"#,
            #"{"status":"untested","detail":"No reply","latency_ms":-1}"#,
            #"{"status":"failed","detail":"No match","latency_ms":0}"#,
            #"{"status":"passed","detail":"","latency_ms":3,"cost_usd":0}"#
        ] {
            XCTAssertThrowsError(try report(scored, invalid))
            XCTAssertThrowsError(try report(invalid, scored))
        }
    }

    func testAScoredComparisonRequiresBothCostAndElapsedTime() {
        for incomplete in [
            #"{"status":"passed","detail":"OK","cost_usd":0.01}"#,
            #"{"status":"failed","detail":"Wrong citation","latency_ms":100}"#
        ] {
            let rows = ModelTrialReport.cases.map { name in
                #"{"name":"\#(name)","current":\#(incomplete),"candidate":{"status":"untested","detail":"No reply"}}"#
            }.joined(separator: ",")
            let data = Data(#"{"current":"a","candidate":"b","rows":[\#(rows)]}"#.utf8)
            XCTAssertThrowsError(try ModelTrialReport.decode(data))
        }
    }

    func testLateReportDoesNotRestorePhoneSharingAfterTheOwnerStopsIt() async {
        let transport = TrialTransport()
        let (started, signal) = AsyncStream<Void>.makeStream()
        let (allowed, release) = AsyncStream<Void>.makeStream()
        let store = ModelTrialStore { request in
            if case .confirm = request {
                signal.yield()
                for await _ in allowed { break }
            }
            return try await transport.respond(request)
        }
        await store.load()
        await store.estimate("next")
        let running = Task { await store.confirm(quote: "one", share: true); signal.finish() }
        for await _ in started { break }
        XCTAssertTrue(store.busy)
        XCTAssertTrue(store.mayBeShared)
        await store.stopSharing()
        XCTAssertFalse(store.mayBeShared)
        release.finish()
        await running.value
        guard case .report = store.phase else { return XCTFail("The local report should still finish") }
        XCTAssertFalse(store.mayBeShared)
    }

    func testStoppingAnEstimateReturnsToChoicesWhenTheNetworkReportsCancellation() async {
        let transport = TrialTransport()
        let (entered, signal) = AsyncStream<Void>.makeStream()
        let (wait, finish) = AsyncStream<Void>.makeStream()
        let store = ModelTrialStore { request in
            let data = try await transport.respond(request)
            if case .estimate = request {
                signal.yield()
                for await _ in wait { break }
                if Task.isCancelled { throw URLError(.cancelled) }
            }
            return data
        }
        await store.load()
        let pending = Task { await store.estimate("next"); signal.finish() }
        for await _ in entered { break }
        store.stopWaiting()
        finish.finish()
        await pending.value
        guard case .choose = store.phase else { return XCTFail("Stopped estimate lost available choices") }
        await store.confirm(quote: "one", share: true)
        let requests = await transport.requests
        XCTAssertEqual(requests.count, 2)
    }

    func testStoppingWaitCancelsTransportAndNeverReplaysConsentOrPromisesARefund() async {
        let transport = TrialTransport()
        let (started, signal) = AsyncStream<Void>.makeStream()
        let (reply, release) = AsyncStream<Void>.makeStream()
        let store = ModelTrialStore { request in
            let result = try await transport.respond(request)
            if case .confirm = request {
                signal.yield()
                for await _ in reply { break }
                XCTAssertTrue(Task.isCancelled)
            }
            return result
        }
        await store.load()
        await store.estimate("next")
        let running = Task { await store.confirm(quote: "one", share: true); signal.finish() }
        for await _ in started { break }
        XCTAssertTrue(store.busy)
        store.stopWaiting()
        store.stopWaiting()
        release.finish()
        await running.value
        XCTAssertFalse(store.busy)
        guard case .failed(let note) = store.phase else { return XCTFail("A late reply replaced the cancellation warning") }
        XCTAssertTrue(note.contains("Usage"))
        XCTAssertTrue(note.contains("billed"))
        XCTAssertTrue(store.mayBeShared)
        await store.confirm(quote: "one", share: false)
        await store.stopSharing()
        let requests = await transport.requests
        XCTAssertEqual(requests, [.options, .estimate(candidate: "next"), .confirm(quote: "one", shareResults: true), .revoke])
        XCTAssertFalse(store.mayBeShared)
    }

    func testStoppingSharingLeavesOnlyPrivateConsentOnAnExistingEstimate() async {
        let transport = TrialTransport()
        let store = ModelTrialStore { try await transport.respond($0) }
        await store.load()
        await store.estimate("next")
        await store.stopSharing()
        await store.confirm(quote: "one", share: true)
        let requests = await transport.requests
        XCTAssertEqual(requests, [.options, .estimate(candidate: "next"), .revoke])
        XCTAssertFalse(store.mayBeShared)
        guard case .preview = store.phase else { return XCTFail("The local estimate should still be valid") }

        await store.confirm(quote: "one", share: false)
        let sent = await transport.requests
        XCTAssertEqual(sent, requests + [.confirm(quote: "one", shareResults: false)])
        guard case .report = store.phase else { return XCTFail("Missing private results") }
        XCTAssertFalse(store.mayBeShared)
    }

    func testAnEstimateInFlightCannotRestoreSharingAfterRevocation() async {
        let transport = TrialTransport()
        let (started, signal) = AsyncStream<Void>.makeStream()
        let (allowed, release) = AsyncStream<Void>.makeStream()
        let store = ModelTrialStore { request in
            if case .estimate = request {
                signal.yield()
                for await _ in allowed { break }
            }
            return try await transport.respond(request)
        }
        await store.load()
        let pending = Task { await store.estimate("next"); signal.finish() }
        for await _ in started { break }
        await store.stopSharing()
        release.finish()
        await pending.value
        await store.confirm(quote: "one", share: true)
        let sent = await transport.requests
        XCTAssertEqual(sent, [.options, .revoke, .estimate(candidate: "next")])
        XCTAssertFalse(store.mayBeShared)

        await store.load()
        await store.estimate("next")
        await store.confirm(quote: "one", share: true)
        let fresh = await transport.requests
        XCTAssertEqual(fresh, sent + [.options, .estimate(candidate: "next"), .confirm(quote: "one", shareResults: true)])
        XCTAssertTrue(store.mayBeShared)
    }

    func testOwnerCanStopSharingWithoutStartingAnotherComparison() async {
        let transport = TrialTransport()
        let store = ModelTrialStore { try await transport.respond($0) }
        await store.load()
        await store.estimate("next")
        await store.confirm(quote: "one", share: true)
        XCTAssertTrue(store.mayBeShared)
        await store.stopSharing()
        XCTAssertFalse(store.mayBeShared)
        guard case .report = store.phase else { return XCTFail("Local report was lost") }
        let calls = await transport.requests
        XCTAssertEqual(calls, [.options, .estimate(candidate: "next"), .confirm(quote: "one", shareResults: true), .revoke])
        XCTAssertEqual(ModelTrialRequest.revoke.wire.path, "/evals/model-trial/revoke")
        XCTAssertEqual(ModelTrialRequest.revoke.wire.method, "POST")
    }

    func testTrialUsesOnlyConfiguredChoiceAndOpaqueQuote() async {
        let options = ModelTrialRequest.options.wire
        XCTAssertEqual(options.path, "/evals/model-trial/options")
        XCTAssertEqual(options.method, "GET")
        let estimate = ModelTrialRequest.estimate(candidate: "m").wire
        XCTAssertEqual(estimate.path, "/evals/model-trial/quote")
        XCTAssertEqual(estimate.body as? [String: String], ["candidate": "m"])
        let run = ModelTrialRequest.confirm(quote: "q", shareResults: false).wire
        XCTAssertEqual(run.method, "POST")
        XCTAssertEqual(run.path, "/evals/model-trial/run")
        XCTAssertEqual(run.body?["quote"] as? String, "q")
        XCTAssertEqual(run.body?["consent"] as? Bool, true)
        XCTAssertEqual(run.body?["share_results"] as? Bool, false)
        XCTAssertNil(run.body?["model"])
    }
}
