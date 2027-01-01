@testable import HeronInspector
import XCTest
@testable import HeronPhone

final class PhoneDebuggerTransportTests: XCTestCase {
    private let mac = ComputerLink.Address(host: "mac.local", port: 7879)

    func testInspectorReadsTheReceiptAndPreservesTinyEstimates() throws {
        let json = """
        {"id":"job:1","otel_trace_id":"abc","session_id":"s","title":"A job","status":"done","started_ms":1,
         "input_tokens":5,"output_tokens":1,"span_count":0,"step_count":0,"steps":[],"spans":[],
         "model_attempts":[{"provider":"Your own model","requested":"version-one","reported":"version-two","billable":"version-two",
          "usage":{"prompt_tokens":5,"completion_tokens":1,"cache_creation_tokens":1,"cache_read_tokens":3},
          "elapsed_ms":35,"status":"priced","estimate_micros":1}]}
        """
        let bill = ModelBill(try DebuggerWire.run(Data(json.utf8)))
        XCTAssertEqual(bill.estimate, "US$0.000001")
        XCTAssertFalse(bill.partial)
        let receipt = try XCTUnwrap(bill.attempts.first)
        XCTAssertEqual(receipt.freshTokens, 1)
        XCTAssertEqual(receipt.requested, "version-one")
        XCTAssertEqual(receipt.reported, "version-two")
    }


    func testSharedTrialReadsOnlyTheAnonymousResult() {
        let request = ComputerLink.request(mac, debugger: .sharedTrial, key: "paired")
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertEqual(request.url?.path, "/api/evals/model-trial/latest")
        XCTAssertNil(request.httpBody)
    }

    func testStepIDsStayInTheirOwnPathSegments() {
        let step = DebuggerRequest.step(runId: "turn:a/b", stepId: "x ?+#%2F")
        let request = ComputerLink.request(mac, debugger: step, key: "paired")
        XCTAssertEqual(request.url?.absoluteString, "https://mac.local:7879/api/debug/runs/turn:a%2Fb/steps/x%20%3F%2B%23%252F")
        XCTAssertEqual(request.value(forHTTPHeaderField: "x-heron-token"), "paired")
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertNil(request.httpBody)
    }

    func testPhoneEvalLabelsDisambiguateMatchingDatesAndSuffixes() {
        let named = DebuggerEvalSummary(id: "eval-12345678a01234567", name: "Nightly", started: 1, ended: 2,
                                        passed: 1, failed: 0, errors: 0, items: 1)
        var other = named
        other.id = "eval-12345678b01234567"
        let evals = [named, other]
        XCTAssertNotEqual(named.comparisonLabel(in: evals), other.comparisonLabel(in: evals))
        XCTAssertTrue(named.comparisonLabel(in: evals).hasPrefix("a01234567"))
        XCTAssertTrue(named.comparisonLabel(in: [named]).hasPrefix("01234567"))
        XCTAssertFalse(named.comparisonLabel(in: [named]).contains(named.id))
        XCTAssertTrue(named.comparisonAccessibilityLabel.contains(named.id))
        other.name = ""
        XCTAssertEqual(other.comparisonLabel(in: evals), other.id)
    }

    func testRunAndEvalDiffKeepOneBaselineOnDirectAndRelayAddresses() throws {
        let baseline = "old+model & revision=1%#"
        let cases: [(DebuggerRequest, String)] = [
            (.runDiff(id: "a/b", baseline: baseline), "/api/debug/runs/a%2Fb/diff"),
            (.evalDiff(id: "a/b", baseline: baseline), "/api/evals/a%2Fb/diff"),
        ]
        for (request, path) in cases {
            for address in [mac, .init(host: "127.0.0.1", port: 60000)] {
                let built = ComputerLink.request(address, debugger: request, key: "paired")
                let url = try XCTUnwrap(built.url)
                let parts = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
                XCTAssertEqual(parts.host, address.host)
                XCTAssertEqual(parts.port, address.port)
                XCTAssertEqual(parts.percentEncodedPath, path)
                XCTAssertTrue(parts.percentEncodedQuery?.contains("old%2Bmodel") == true)
                XCTAssertEqual(parts.queryItems, [URLQueryItem(name: "baseline", value: baseline)])
                XCTAssertEqual(built.httpMethod, "GET")
                XCTAssertNil(built.httpBody)
            }
        }
    }

    func testCalibrationSendsLabelsOnlyInTheJSONBody() {
        let labels = Data(#"{"items":[{"item_id":"f1","human":true,"judge":false}]}"#.utf8)
        let request = ComputerLink.request(mac, debugger: .calibrate(labels), key: "paired")
        XCTAssertEqual(request.url?.absoluteString, "https://mac.local:7879/api/evals/calibrate")
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.value(forHTTPHeaderField: "content-type"), "application/json")
        XCTAssertEqual(request.value(forHTTPHeaderField: "x-heron-token"), "paired")
        XCTAssertEqual(request.httpBody, labels)
    }
}

final class DebuggerNumberTests: XCTestCase {
    func testNumbersInAStepStayAsTheComputerSentThem() throws {
        for number in ["9007199254740992", "9007199254740993", "-9007199254740993", "9223372036854775807", "18446744073709551615", "0", "-7"] {
            let read = try JSONDecoder().decode(DebuggerJSON.self, from: Data(#"{"id":\#(number)}"#.utf8))
            XCTAssertEqual(read.pretty, "{\n  \"id\": \(number)\n}")
            XCTAssertEqual(String(decoding: try JSONEncoder().encode(read), as: UTF8.self), #"{"id":\#(number)}"#)
        }
        func pretty(_ json: String) throws -> String { try JSONDecoder().decode(DebuggerJSON.self, from: Data(json.utf8)).pretty }
        XCTAssertEqual(try pretty("[1.5]"), "[\n  1.5\n]")
        XCTAssertEqual(try pretty("[true]"), "[\n  true\n]")
        XCTAssertEqual(try pretty(#"["9007199254740993"]"#), "[\n  \"9007199254740993\"\n]")
    }
}

@MainActor
final class PhoneDebuggerTests: XCTestCase {
    private func paired(with link: InspectorLink) -> PhoneModel {
        let mac = Computer(id: "one", name: "Mac", hosts: ["mac.local"], port: 7879, fingerprint: "A", key: "paired")
        let settings = UserDefaults(suiteName: "heron-debugger-\(UUID().uuidString)")!
        return PhoneModel(vault: MemoryVault([mac]), settings: settings, connect: { _ in link })
    }

    func testSharedTrialRejectsExpiredAndIdentifyingResults() async throws {
        let outcome = #"{"status":"untested","detail":"Stopped"}"#
        let rows = ModelTrialReport.cases.map { name in
            #"{"name":"\#(name)","current":\#(outcome),"candidate":\#(outcome)}"#
        }.joined(separator: ",")
        for (label, remaining, valid) in [("Current", 180, true), ("Current", 0, false), ("Account name", 100, false)] {
            let store = DebuggerStore { request in
                guard request == .sharedTrial else { throw LinkError.tooOld }
                return Data(#"{"current":"\#(label)","candidate":"Candidate","rows":[\#(rows)],"remaining_seconds":\#(remaining)}"#.utf8)
            }
            let report = try? await store.sharedTrial()
            XCTAssertEqual(report != nil, valid)
            store.invalidate()
            let stale = try? await store.sharedTrial()
            XCTAssertNil(stale)
        }
    }

    func testSharedTrialDiscardsFreeTextAndAccountsForTimeInTransit() async throws {
        let data = comparisonFixture()
        let store = DebuggerStore { _ in data }
        let shown = try await store.sharedTrial()
        XCTAssertFalse(shown.rows.contains { $0.current.detail.contains("sensitive") || $0.candidate.detail.contains("sensitive") })
        XCTAssertEqual(shown.rows.first?.current.status, .passed)
        let now = ContinuousClock.now
        XCTAssertNil(SharedTrialWindow(shown, started: now.advanced(by: .seconds(-10)), now: now))
        let lease = try XCTUnwrap(SharedTrialWindow(shown, started: now.advanced(by: .seconds(-8)), now: now))
        XCTAssertEqual(lease.hideAt, now.advanced(by: .seconds(2)))
        store.invalidate()
        XCTAssertFalse(store.mayDisplayTrial)
    }

    func testSharedTrialHidesOutstandingRepliesAfterSwitchingComputers() async {
        let sent = expectation(description: "The first computer received a request")
        let (responses, reply) = AsyncStream<Data>.makeStream()
        defer { reply.finish() }
        let store = DebuggerStore { _ in
            sent.fulfill()
            for await data in responses { return data }
            throw CancellationError()
        }
        let request = Task { try? await store.sharedTrial() }
        await fulfillment(of: [sent], timeout: 2)
        store.invalidate()
        reply.yield(comparisonFixture())
        let late = await request.value
        XCTAssertNil(late)
    }

    func testSharingLimitIncludesTimeSpentWaitingForTheMac() async throws {
        let data = comparisonFixture(remaining: 240)
        let store = DebuggerStore { _ in data }
        let report = try await store.sharedTrial()
        let start = ContinuousClock.now
        let received = start.advanced(by: .seconds(8))
        let window = try XCTUnwrap(SharedTrialWindow(report, started: start, now: received))
        XCTAssertEqual(window.hideAt, start.advanced(by: .seconds(20)))
        XCTAssertNil(SharedTrialWindow(report, started: start, now: start.advanced(by: .seconds(20))))
        XCTAssertNil(SharedTrialWindow(report, started: start, now: start.advanced(by: .seconds(35))))
    }

    private func comparisonFixture(remaining: Int = 10) -> Data {
        let outcome = #"{"status":"passed","detail":"sensitive label","cost_usd":0.01,"latency_ms":32}"#
        let rows = ModelTrialReport.cases.map { name in
            #"{"name":"\#(name)","current":\#(outcome),"candidate":\#(outcome)}"#
        }.joined(separator: ",")
        return Data(#"{"current":"Current","candidate":"Candidate","rows":[\#(rows)],"remaining_seconds":\#(remaining)}"#.utf8)
    }

    func testSwitchingComputersDiscardsAnOutstandingRunEvenAfterSwitchingBack() async throws {
        let sent = expectation(description: "First computer received the detail request")
        let (responses, reply) = AsyncStream<Data>.makeStream()
        defer { reply.finish() }
        let run = #"""
        {"id":"turn:1","title":"First computer","session_id":"one","status":"done",
         "started_ms":1,"ended_ms":5,"input_tokens":2,"output_tokens":1,"step_count":0,"span_count":0,
         "otel_trace_id":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","spans":[],"steps":[]}
        """#
        let first = InspectorLink { request in
            switch request {
            case .listRuns: return Data(#"{"runs":[\#(run)]}"#.utf8)
            case .listEvals: return Data(#"{"evals":[]}"#.utf8)
            case .run("turn:1"):
                sent.fulfill()
                for await data in responses { return data }
                throw CancellationError()
            default: throw LinkError.tooOld
            }
        }
        let model = paired(with: first)
        let old = try XCTUnwrap(model.debugger)
        await old.load()
        XCTAssertEqual(old.runs.map(\.id), ["turn:1"])
        old.calibrationInput = "Private draft"
        let pending = Task { await old.selectRun("turn:1") }
        await fulfillment(of: [sent], timeout: 5)

        model.choose(PhoneModel.demoID)
        let demo = try XCTUnwrap(model.debugger)
        await demo.load()
        XCTAssertEqual(demo.loadState, .loaded)
        XCTAssertTrue(demo.runs.isEmpty)
        XCTAssertTrue(demo.evals.isEmpty)
        XCTAssertTrue(old.runs.isEmpty)
        XCTAssertTrue(old.calibrationInput.isEmpty)

        model.choose("one")
        let current = try XCTUnwrap(model.debugger)
        await current.load()
        reply.yield(Data(run.utf8))
        await pending.value
        XCTAssertEqual(current.runs.map(\.id), ["turn:1"])
        XCTAssertNil(current.selectedRun)
        XCTAssertNil(old.selectedRun)
        await old.load()
        XCTAssertTrue(old.runs.isEmpty)
    }

    func testInspectorClosesImmediatelyWhenARequestReportsRevocation() async throws {
        let link = InspectorLink { request in
            switch request {
            case .listRuns: return Data(#"{"runs":[]}"#.utf8)
            case .listEvals: return Data(#"{"evals":[{"id":"f1","name":"First","started":1,"ended":2,"passed":0,"failed":1,"errors":0,"items":1}]}"#.utf8)
            default: throw LinkError.notPaired("Pair again.")
            }
        }
        let model = paired(with: link)
        let old = try XCTUnwrap(model.debugger)
        await old.load()
        XCTAssertEqual(old.evals.map(\.id), ["f1"])
        await old.selectEval("f1")
        XCTAssertNil(model.debugger)
        XCTAssertEqual(model.status, .notPaired("Pair again."))
        XCTAssertTrue(old.evals.isEmpty)
        XCTAssertNil(old.selectedEvalId)
    }

    func testForgettingTheLastComputerClosesItsDebugger() throws {
        let settings = UserDefaults(suiteName: "heron-debugger-\(UUID().uuidString)")!
        let model = PhoneModel(vault: MemoryVault(), settings: settings)
        XCTAssertNil(model.debugger)
        model.choose(PhoneModel.demoID)
        let old = try XCTUnwrap(model.debugger)
        old.calibrationInput = "Private draft"
        model.forget(PhoneModel.demoID)
        XCTAssertNil(model.debugger)
        XCTAssertTrue(old.calibrationInput.isEmpty)
    }
}

private final class InspectorLink: HeronLink {
    let respond: @Sendable (DebuggerRequest) async throws -> Data
    init(_ respond: @escaping @Sendable (DebuggerRequest) async throws -> Data) { self.respond = respond }
    func debugger(_ request: DebuggerRequest) async throws -> Data { try await respond(request) }
    func hello() async throws -> Hello { throw LinkError.unreachable }
    func today() async throws -> Today { throw LinkError.unreachable }
    func workers() async throws -> [Worker] { throw LinkError.unreachable }
    func conversations() async throws -> [Conversation] { throw LinkError.unreachable }
    func transcript(_ id: String) async throws -> Transcript { throw LinkError.unreachable }
    func needs() async throws -> [Need] { throw LinkError.unreachable }
    func answer(_ need: Need, allow: Bool) async throws { throw LinkError.unreachable }
    func send(_ message: Outgoing) async throws -> String { throw LinkError.unreachable }
    func stop(_ session: String) async throws { throw LinkError.unreachable }
    func notify(at address: PushAddress?) async throws { throw LinkError.unreachable }
    func events(since: Int?) -> AsyncThrowingStream<HeronEvent, Error> { AsyncThrowingStream { $0.finish() } }
}
#if os(iOS)
import SwiftUI

extension PhoneDebuggerTests {
    func testPhoneRecognizesACommandRunInTheVM() throws {
        let data = Data(#"""
        {"id":"vm","title":"Example","session_id":"one","status":"done","started_ms":1,"ended_ms":12,
         "input_tokens":1,"output_tokens":1,"span_count":0,"otel_trace_id":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","spans":[],
         "step_count":3,"steps":[
         {"id":"s0","seq":0,"kind":"run_started","name":"run","started_ms":1,"ended_ms":1,"status":"ok","tainted":false},
         {"id":"s1","seq":1,"kind":"tool_result","name":"vm_exec","started_ms":2,"ended_ms":3,"status":"ok","tainted":false},
         {"id":"s2","seq":2,"kind":"run_finished","name":"run","started_ms":12,"ended_ms":12,"status":"done","tainted":false,
         "actions":{"attempted":["shell"],"answered":false,"replies":0}}]}
        """#.utf8)
        let pattern = try XCTUnwrap(RegressionPattern(run: DebuggerWire.run(data)))
        let fixture = RegressionCase(expected: .shell, forbidden: .other, recorded: RegressionPattern(example: .other))
        XCTAssertEqual(fixture.grade(pattern), .passed)
        XCTAssertEqual(pattern.attempted, [.shell])
    }

    func testReopeningTheSameRunFetchesTheUpdatedRecording() async throws {
        actor Reports {
            var calls = 0

            func next() -> Data {
                calls += 1
                let action = calls < 3 ? "read_file" : "write_file"
                let status = calls == 1 ? "running" : "done"
                let ended = calls == 1 ? "null" : "12"
                return Data(#"""
                {"id":"turn:7","title":"Rehearse","session_id":"one","status":"\#(status)",
                 "started_ms":1,"ended_ms":\#(ended),"input_tokens":1,"output_tokens":1,
                 "span_count":0,"otel_trace_id":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","spans":[],
                 "step_count":3,"steps":[
                  {"id":"s0","seq":0,"kind":"run_started","name":"run","started_ms":1,"ended_ms":1,"status":"ok","tainted":false},
                  {"id":"s1","seq":1,"kind":"tool_result","name":"\#(action)","started_ms":2,"ended_ms":3,"status":"ok","tainted":false},
                  {"id":"s2","seq":2,"kind":"run_finished","name":"run","started_ms":12,"ended_ms":12,"status":"done","tainted":false,
                   "actions":{"attempted":["\#(action)"],"answered":false,"replies":0}}]}
                """#.utf8)
            }
        }
        let source = Reports()
        let store = DebuggerStore { request in
            guard case .run("turn:7") = request else { throw LinkError.tooOld }
            return await source.next()
        }
        await store.selectRun("turn:7")
        XCTAssertEqual(store.selectedRun?.status, "running")
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        let window = scene.map { UIWindow(windowScene: $0) }
            ?? UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.isUserInteractionEnabled = false
        defer {
            window.isHidden = true
            window.rootViewController = nil
            window.windowScene = nil
        }
        let fixture = RegressionCase(expected: .read, forbidden: .write, recorded: RegressionPattern(example: .write))
        XCTAssertEqual(fixture.grade(store.selectedRun.flatMap(RegressionPattern.init(run:))), .unavailable)
        for action in ["read_file", "write_file"] {
            let host = UIHostingController(rootView: PhoneRunInspector(store: store, id: "turn:7"))
            window.rootViewController = host
            window.isHidden = false
            host.view.layoutIfNeeded()
            for _ in 0..<100 {
                if store.selectedRun?.status == "done", store.steps.dropFirst().first?.name == action { break }
                try await Task.sleep(for: .milliseconds(20))
            }
            XCTAssertEqual(store.selectedRun?.status, "done")
            XCTAssertEqual(store.steps.dropFirst().first?.name, action)
            let grade = fixture.grade(store.selectedRun.flatMap(RegressionPattern.init(run:)))
            XCTAssertEqual(grade, action == "read_file" ? .passed : .forbidden)
            window.isHidden = true
            window.rootViewController = nil
        }
        let calls = await source.calls
        XCTAssertEqual(calls, 3)
    }

    func testCompareTwoRunsFitsAnOlderPhoneWithLargerText() async throws {
        let run = #"""
        {"id":"turn:2","title":"Second turn","session_id":"one","status":"done",
         "started_ms":1,"ended_ms":5,"input_tokens":2,"output_tokens":1,"step_count":0,"span_count":0,
         "otel_trace_id":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","spans":[],"steps":[]}
        """#
        let baseline = run.replacingOccurrences(of: "turn:2", with: "turn:1").replacingOccurrences(of: "Second", with: "First")
        let store = DebuggerStore { request in
            switch request {
            case .listRuns: return Data(#"{"runs":[\#(run),\#(baseline)]}"#.utf8)
            case .listEvals: return Data(#"{"evals":[]}"#.utf8)
            case .run("turn:2"): return Data(run.utf8)
            case .runDiff(id: "turn:2", baseline: "turn:1"):
                return Data(#"""
                {"baseline":{"id":"turn:1","status":"done","latency_ms":11,"calls":[]},
                 "candidate":{"id":"turn:2","status":"done","latency_ms":4,"verification":"ok","calls":[
                  {"kind":"model","seq":1,"name":"chat","decision":"a short, simple request",
                   "model":"example-very-long-model-name-that-needs-to-wrap","status":"ok","tainted":false,
                   "latency_ms":3}]}}
                """#.utf8)
            default: throw LinkError.tooOld
            }
        }
        await store.load()
        await store.selectRun("turn:2")
        store.baselineRunId = "turn:1"
        await store.loadRunDiff()
        let comparison = try XCTUnwrap(store.runDiff)
        XCTAssertEqual(comparison.candidate.calls.first?.decision, "a short, simple request")
        XCTAssertEqual(comparison.baseline.latencyMs, 11)
        let view = DebuggerComparisonView(store: store).dynamicTypeSize(.xxLarge)
        let host = UIHostingController(rootView: view)
        let size = host.sizeThatFits(in: CGSize(width: 300, height: 5_000))
        XCTAssertLessThanOrEqual(size.width, 301)
        XCTAssertGreaterThan(size.height, 200)
    }
}
#endif
