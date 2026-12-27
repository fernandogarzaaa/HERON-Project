import XCTest
@testable import HeronCore
@testable import HeronUI

@MainActor
final class DebuggerStoreTests: XCTestCase {
    func testEmptyListsKeepToolbarVisible() async {
        let store = DebuggerStore(fetch: { @Sendable request in
            switch request {
            case .listRuns: return Data(#"{"runs":[]}"#.utf8)
            case .listEvals: return Data(#"{"evals":[]}"#.utf8)
            default: throw CoreError.failed("unexpected \(request)")
            }
        })
        await store.load()
        XCTAssertEqual(store.loadState, .loaded)
        XCTAssertNil(store.loadError)
        XCTAssertTrue(store.toolbarVisible)
        XCTAssertTrue(store.showsEmptyRuns)
        store.tab = .evals
        XCTAssertTrue(store.toolbarVisible)
        XCTAssertTrue(store.showsEmptyEvals)
        XCTAssertTrue(store.filteredRuns.isEmpty)
        XCTAssertTrue(store.filteredEvals.isEmpty)
    }

    func testLoadErrorSurfacesInsteadOfSilentEmpty() async {
        let store = DebuggerStore(fetch: { @Sendable _ in
            throw CoreError.failed("debug runs unavailable")
        })
        await store.load()
        XCTAssertEqual(store.loadError, "debug runs unavailable")
        XCTAssertEqual(store.loadState, .failed("debug runs unavailable"))
        XCTAssertTrue(store.runs.isEmpty)
        XCTAssertFalse(store.showsEmptyRuns)
        XCTAssertTrue(store.toolbarVisible)
    }

    func testDecodeFailureSurfacesLoadError() async {
        let store = DebuggerStore(fetch: { @Sendable request in
            switch request {
            case .listRuns: return Data(#"{"runs":[{"id":"broken"}]}"#.utf8)
            case .listEvals: return Data(#"{"evals":[]}"#.utf8)
            default: throw CoreError.failed("unexpected")
            }
        })
        await store.load()
        XCTAssertNotNil(store.loadError)
        XCTAssertTrue(store.runs.isEmpty)
        XCTAssertFalse(store.showsEmptyRuns)
        XCTAssertTrue(store.toolbarVisible)
    }

    func testSelectingARunLoadsStepsSpansAndStepDetail() async throws {
        let store = DebuggerStore(fetch: { @Sendable request in try FakeDebugger.handle(request) })
        await store.load()
        XCTAssertEqual(store.runs.map(\.id), ["turn:dbg"])
        await store.selectRun("turn:dbg")
        XCTAssertEqual(store.selectedRun?.title, "Read the note")
        XCTAssertEqual(store.orderedSteps.map(\.kind), ["run_started", "policy", "run_finished"])
        XCTAssertEqual(store.spanNodes.map(\.span.id), ["turn:dbg:root", "turn:dbg:policy:1"])
        XCTAssertEqual(store.spanNodes.map(\.depth), [0, 1])
        await store.selectStep("turn:dbg:step:1")
        XCTAssertEqual(store.selectedStep?.decision, "allowed")
        XCTAssertEqual(DebuggerBadge.taintLabel(tainted: store.selectedStep?.tainted ?? false), "Tainted")
        await store.loadReplay()
        XCTAssertEqual(store.replay?.replayed, true)
        XCTAssertEqual(store.inspectorPane, .replay)
        let snapshot = try await store.loadSnapshot()
        XCTAssertTrue(snapshot.contains("\"schema\""))
        let otlp = try await store.loadOTLP()
        XCTAssertTrue(otlp.contains("resourceSpans"))
    }

    func testDetailErrorSurfacesWhenARunCannotBeOpened() async {
        let store = DebuggerStore(fetch: { @Sendable request in
            switch request {
            case .listRuns:
                return Data(#"{"runs":[{"id":"turn:dbg","session_id":"sess","title":"Read","status":"done","started_ms":1,"ended_ms":2,"input_tokens":0,"output_tokens":0,"span_count":1,"step_count":1,"otel_trace_id":"t"}]}"#.utf8)
            case .listEvals: return Data(#"{"evals":[]}"#.utf8)
            case .run: throw CoreError.failed("no trace for that run")
            default: throw CoreError.failed("unexpected")
            }
        })
        await store.load()
        await store.selectRun("turn:dbg")
        XCTAssertEqual(store.detailError, "no trace for that run")
        XCTAssertNil(store.selectedRun)
        XCTAssertTrue(store.toolbarVisible)
    }

    func testEvalInspectAndDiff() async {
        let store = DebuggerStore(fetch: { @Sendable request in try FakeDebugger.handle(request) })
        await store.load()
        store.tab = .evals
        XCTAssertEqual(store.evals.map(\.id), ["eval-base", "eval-cand"])
        await store.selectEval("eval-cand")
        XCTAssertEqual(store.selectedEval?.failed, 1)
        store.baselineEvalId = "eval-base"
        await store.loadEvalDiff()
        XCTAssertEqual(store.evalDiff?.regressions.map(\.itemId), ["a"])
        XCTAssertEqual(store.evalDiff?.improvements.map(\.itemId), ["b"])
    }

    func testSearchAndStatusFilterKeepUnmatchedRunsOut() async {
        let store = DebuggerStore(fetch: { @Sendable request in try FakeDebugger.handle(request) })
        await store.load()
        store.search = "note"
        XCTAssertEqual(store.filteredRuns.map(\.id), ["turn:dbg"])
        store.search = "missing"
        XCTAssertTrue(store.filteredRuns.isEmpty)
        store.search = ""
        store.statusFilter = "error"
        XCTAssertTrue(store.filteredRuns.isEmpty)
        store.statusFilter = "done"
        XCTAssertEqual(store.filteredRuns.map(\.status), ["done"])
    }

    func testDebuggerDestinationSitsInTheSidebarWithoutAShortcut() {
        XCTAssertTrue(Destination.behindTheScenes.contains(.debugger))
        XCTAssertEqual(Destination.debugger.title, "Debugger")
        XCTAssertEqual(Destination.debugger.symbol, "ladybug")
        XCTAssertNil(Destination.debugger.shortcutDigit)
        XCTAssertEqual(Destination.runs.shortcutDigit, 9)
    }
}

private enum FakeDebugger {
    static func handle(_ request: DebuggerRequest) throws -> Data {
        switch request {
        case .listRuns:
            return Data(#"""
            {"runs":[{"id":"turn:dbg","session_id":"sess","title":"Read the note","status":"done",
              "started_ms":1000,"ended_ms":1120,"input_tokens":9,"output_tokens":3,
              "span_count":2,"step_count":3,"otel_trace_id":"tracehex"}]}
            """#.utf8)
        case .listEvals:
            return Data(#"""
            {"evals":[
              {"id":"eval-base","name":"base","started":10,"ended":11,"passed":2,"failed":0,"errors":0,"items":2},
              {"id":"eval-cand","name":"cand","started":12,"ended":13,"passed":1,"failed":1,"errors":0,"items":2}
            ]}
            """#.utf8)
        case .run:
            return Data(runJSON.utf8)
        case .spans:
            return Data(#"{"id":"turn:dbg","otel_trace_id":"tracehex","status":"done","spans":\#(spansJSON)}"#.utf8)
        case .steps:
            return Data(#"{"id":"turn:dbg","steps":\#(stepsJSON)}"#.utf8)
        case .step:
            return Data(policyStep.utf8)
        case .snapshot:
            return Data(#"{"schema":1,"id":"turn:dbg","session_id":"sess","status":"done","started_ms":1000,"ended_ms":1120,"input_tokens":9,"output_tokens":3,"steps":\#(stepsJSON),"spans":\#(spansJSON)}"#.utf8)
        case .replay:
            return Data(#"{"id":"turn:dbg","replayed":true,"steps":[{"seq":0,"kind":"run_started","name":"run","status":"ok","latency_ms":0,"tainted":false,"decision":null}]}"#.utf8)
        case .otlp:
            return Data(#"{"resourceSpans":[{"scopeSpans":[{"spans":[{"name":"invoke_agent"}]}]}]}"#.utf8)
        case .eval(let id):
            if id == "eval-cand" {
                return Data(#"{"id":"eval-cand","name":"cand","started":12,"ended":13,"passed":1,"failed":1,"errors":0,"results":[{"item_id":"a","passed":false,"scores":[{"name":"exact_match","value":0.0,"passed":false,"reason":"output differs from expected"}],"latency_ms":4,"error":null}]}"#.utf8)
            }
            return Data(#"{"id":"eval-base","name":"base","started":10,"ended":11,"passed":2,"failed":0,"errors":0,"results":[]}"#.utf8)
        case .evalDiff:
            return Data(#"{"baseline_id":"eval-base","candidate_id":"eval-cand","regressions":[{"item_id":"a","baseline_passed":true,"candidate_passed":false}],"improvements":[{"item_id":"b","baseline_passed":false,"candidate_passed":true}],"unchanged":0}"#.utf8)
        }
    }

    static let policyStep = #"""
    {"id":"turn:dbg:step:1","seq":1,"kind":"policy","name":"read_file","started_ms":1010,"ended_ms":1010,
     "latency_ms":0,"status":"ok","tainted":true,"decision":"allowed","model":null,"provider":null,"usage":null,
     "input":{"preview":"notes.md"},"output":{"decision":"allowed","tainted":true},"span_id":"turn:dbg:policy:1","error":null}
    """#

    static let stepsJSON = #"""
    [
      {"id":"turn:dbg:start","seq":0,"kind":"run_started","name":"run","started_ms":1000,"ended_ms":1000,"latency_ms":0,"status":"ok","tainted":false,"decision":null,"model":null,"provider":null,"usage":null,"input":null,"output":null,"span_id":"turn:dbg:root","error":null},
      \#(policyStep),
      {"id":"turn:dbg:end","seq":2,"kind":"run_finished","name":"run","started_ms":1120,"ended_ms":1120,"latency_ms":0,"status":"done","tainted":true,"decision":null,"model":null,"provider":null,"usage":{"prompt_tokens":9,"completion_tokens":3,"cache_read_tokens":0,"cache_creation_tokens":0},"input":null,"output":null,"span_id":"turn:dbg:root","error":null}
    ]
    """#

    static let spansJSON = #"""
    [
      {"id":"turn:dbg:root","otel_span_id":"aa","parent_id":null,"parent_otel_span_id":null,"name":"invoke_agent","kind":"agent","operation":"invoke_agent","status":"ok","started_ms":1000,"ended_ms":1120,"model":null,"provider":null,"tool":null,"usage":{"prompt_tokens":9,"completion_tokens":3,"cache_read_tokens":0,"cache_creation_tokens":0},"decision":null,"tainted":false,"preview":null,"error":null,"latency_ms":120},
      {"id":"turn:dbg:policy:1","otel_span_id":"bb","parent_id":"turn:dbg:root","parent_otel_span_id":"aa","name":"policy read_file","kind":"guardrail","operation":"guardrail","status":"ok","started_ms":1010,"ended_ms":1010,"model":null,"provider":null,"tool":"read_file","usage":null,"decision":"allowed","tainted":true,"preview":"notes.md","error":null,"latency_ms":0}
    ]
    """#

    static let runJSON = #"""
    {"id":"turn:dbg","otel_trace_id":"tracehex","session_id":"sess","title":"Read the note","status":"done",
     "started_ms":1000,"ended_ms":1120,"input_tokens":9,"output_tokens":3,"span_count":2,"step_count":3,
     "spans":\#(spansJSON),"steps":\#(stepsJSON)}
    """#
}
