import HeronInspector
import XCTest
@testable import HeronPhone

final class PhoneDebuggerTransportTests: XCTestCase {
    private let mac = ComputerLink.Address(host: "mac.local", port: 7879)

    func testStepIDsStayInTheirOwnPathSegments() {
        let step = DebuggerRequest.step(runId: "turn:a/b", stepId: "x ?+#%2F")
        let request = ComputerLink.request(mac, debugger: step, key: "paired")
        XCTAssertEqual(request.url?.absoluteString, "https://mac.local:7879/api/debug/runs/turn:a%2Fb/steps/x%20%3F%2B%23%252F")
        XCTAssertEqual(request.value(forHTTPHeaderField: "x-heron-token"), "paired")
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertNil(request.httpBody)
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

@MainActor
final class PhoneDebuggerTests: XCTestCase {
    private func paired(with link: InspectorLink) -> PhoneModel {
        let mac = Computer(id: "one", name: "Mac", hosts: ["mac.local"], port: 7879, fingerprint: "A", key: "paired")
        let settings = UserDefaults(suiteName: "heron-debugger-\(UUID().uuidString)")!
        return PhoneModel(vault: MemoryVault([mac]), settings: settings, connect: { _ in link })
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
