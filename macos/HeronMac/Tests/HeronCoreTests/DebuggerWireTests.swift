import XCTest
@testable import HeronCore

final class DebuggerWireTests: XCTestCase {
    func testRunSummaryDecodesLiveRustShape() throws {
        let json = """
        {"runs":[{
          "id":"turn:dbg",
          "session_id":"sess",
          "title":"Read the note",
          "status":"done",
          "started_ms":1000,
          "ended_ms":1120,
          "input_tokens":9,
          "output_tokens":3,
          "span_count":4,
          "step_count":5,
          "otel_trace_id":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
        }]}
        """
        let runs = try DebuggerWire.runs(Data(json.utf8))
        XCTAssertEqual(runs.count, 1)
        XCTAssertEqual(runs[0].id, "turn:dbg")
        XCTAssertEqual(runs[0].sessionId, "sess")
        XCTAssertEqual(runs[0].title, "Read the note")
        XCTAssertEqual(runs[0].status, "done")
        XCTAssertEqual(runs[0].startedMs, 1000)
        XCTAssertEqual(runs[0].endedMs, 1120)
        XCTAssertEqual(runs[0].inputTokens, 9)
        XCTAssertEqual(runs[0].outputTokens, 3)
        XCTAssertEqual(runs[0].spanCount, 4)
        XCTAssertEqual(runs[0].stepCount, 5)
        XCTAssertEqual(runs[0].otelTraceId, "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")
        XCTAssertEqual(runs[0].latencyMs, 120)
    }

    func testRunSummaryKeepsNullEndedMs() throws {
        let json = """
        {"runs":[{
          "id":"turn:live","session_id":"","title":"","status":"running",
          "started_ms":5,"ended_ms":null,"input_tokens":0,"output_tokens":0,
          "span_count":1,"step_count":1,"otel_trace_id":"bb"
        }]}
        """
        let run = try DebuggerWire.runs(Data(json.utf8))[0]
        XCTAssertNil(run.endedMs)
        XCTAssertNil(run.latencyMs)
    }

    func testRunTraceSpanAndStepDecodeLiveRustShape() throws {
        let json = """
        {
          "id":"turn:dbg",
          "otel_trace_id":"tracehex",
          "session_id":"sess",
          "title":"Read",
          "status":"done",
          "started_ms":10,
          "ended_ms":40,
          "input_tokens":9,
          "output_tokens":3,
          "span_count":2,
          "step_count":2,
          "spans":[{
            "id":"turn:dbg:root",
            "otel_span_id":"spanroot",
            "parent_id":null,
            "parent_otel_span_id":null,
            "name":"invoke_agent",
            "kind":"agent",
            "operation":"invoke_agent",
            "status":"ok",
            "started_ms":10,
            "ended_ms":40,
            "model":null,
            "provider":null,
            "tool":null,
            "usage":{"prompt_tokens":9,"completion_tokens":3,"cache_read_tokens":0,"cache_creation_tokens":0},
            "decision":null,
            "tainted":false,
            "preview":null,
            "error":null,
            "latency_ms":30
          },{
            "id":"turn:dbg:policy:1",
            "otel_span_id":"spanguard",
            "parent_id":"turn:dbg:root",
            "parent_otel_span_id":"spanroot",
            "name":"policy read_file",
            "kind":"guardrail",
            "operation":"guardrail",
            "status":"ok",
            "started_ms":20,
            "ended_ms":20,
            "model":null,
            "provider":null,
            "tool":"read_file",
            "usage":null,
            "decision":"allowed",
            "tainted":true,
            "preview":"path notes.md",
            "error":null,
            "latency_ms":0
          }],
          "steps":[{
            "id":"turn:dbg:start",
            "seq":0,
            "kind":"run_started",
            "name":"run",
            "started_ms":10,
            "ended_ms":10,
            "latency_ms":0,
            "status":"ok",
            "tainted":false,
            "decision":null,
            "model":null,
            "provider":null,
            "usage":null,
            "input":null,
            "output":null,
            "span_id":"turn:dbg:root",
            "error":null
          },{
            "id":"turn:dbg:step:1",
            "seq":1,
            "kind":"policy",
            "name":"read_file",
            "started_ms":20,
            "ended_ms":20,
            "latency_ms":0,
            "status":"ok",
            "tainted":true,
            "decision":"allowed",
            "model":null,
            "provider":null,
            "usage":null,
            "input":{"preview":"path notes.md"},
            "output":{"decision":"allowed","tainted":true},
            "span_id":"turn:dbg:policy:1",
            "error":null
          }]
        }
        """
        let run = try DebuggerWire.run(Data(json.utf8))
        XCTAssertEqual(run.otelTraceId, "tracehex")
        XCTAssertEqual(run.spans[1].kind, "guardrail")
        XCTAssertEqual(run.spans[1].parentId, "turn:dbg:root")
        XCTAssertEqual(run.spans[1].decision, "allowed")
        XCTAssertTrue(run.spans[1].tainted)
        XCTAssertEqual(run.steps[1].kind, "policy")
        XCTAssertEqual(run.steps[1].seq, 1)
        XCTAssertEqual(run.steps[1].input, .object(["preview": .string("path notes.md")]))
        XCTAssertEqual(run.spans[0].usage?.promptTokens, 9)
    }

    func testSpanTreeStepsSnapshotAndReplayPayloads() throws {
        let spans = try DebuggerWire.spans(Data("""
        {"id":"turn:dbg","otel_trace_id":"t","status":"done","spans":[]}
        """.utf8))
        XCTAssertEqual(spans.id, "turn:dbg")
        XCTAssertEqual(spans.otelTraceId, "t")

        let steps = try DebuggerWire.steps(Data(#"{"id":"turn:dbg","steps":[]}"#.utf8))
        XCTAssertEqual(steps.steps, [])

        let snapshot = try DebuggerWire.snapshot(Data("""
        {"schema":1,"id":"turn:dbg","session_id":"sess","status":"done",
         "started_ms":1,"ended_ms":2,"input_tokens":1,"output_tokens":1,"steps":[],"spans":[]}
        """.utf8))
        XCTAssertEqual(snapshot.schema, 1)
        XCTAssertEqual(snapshot.sessionId, "sess")

        let replay = try DebuggerWire.replay(Data("""
        {"id":"turn:dbg","replayed":true,"steps":[
          {"seq":0,"kind":"run_started","name":"run","status":"ok","latency_ms":0,"tainted":false,"decision":null},
          {"seq":1,"kind":"llm_request","name":"chat","status":"running","latency_ms":null,"tainted":false,"decision":null}
        ]}
        """.utf8))
        XCTAssertTrue(replay.replayed)
        XCTAssertEqual(replay.steps.map(\.kind), ["run_started", "llm_request"])
        XCTAssertNil(replay.steps[1].latencyMs)
    }

    func testEvalSummaryRunAndDiffDecodeLiveRustShape() throws {
        let listed = try DebuggerWire.evals(Data("""
        {"evals":[{"id":"eval-1","name":"base","started":10,"ended":11,"passed":1,"failed":0,"errors":0,"items":1}]}
        """.utf8))
        XCTAssertEqual(listed[0].name, "base")
        XCTAssertEqual(listed[0].items, 1)

        let run = try DebuggerWire.eval(Data("""
        {"id":"eval-1","name":"base","started":10,"ended":11,"passed":1,"failed":0,"errors":0,
         "results":[{"item_id":"a","passed":true,"scores":[{"name":"exact_match","value":1.0,"passed":true,"reason":"matched"}],
                     "latency_ms":4,"error":null}]}
        """.utf8))
        XCTAssertEqual(run.results[0].itemId, "a")
        XCTAssertEqual(run.results[0].scores[0].name, "exact_match")
        XCTAssertNil(run.results[0].error)

        let diff = try DebuggerWire.evalDiff(Data("""
        {"baseline_id":"eval-1","candidate_id":"eval-2",
         "regressions":[{"item_id":"a","baseline_passed":true,"candidate_passed":false}],
         "improvements":[],"unchanged":0}
        """.utf8))
        XCTAssertEqual(diff.baselineId, "eval-1")
        XCTAssertEqual(diff.candidateId, "eval-2")
        XCTAssertEqual(diff.regressions[0].itemId, "a")
        XCTAssertTrue(diff.regressions[0].baselinePassed)
        XCTAssertFalse(diff.regressions[0].candidatePassed)
    }

    func testDecodeFailureIsThrownRatherThanEmpty() {
        XCTAssertThrowsError(try DebuggerWire.runs(Data(#"{"nope":[]}"#.utf8)))
        XCTAssertThrowsError(try DebuggerWire.run(Data(#"{"id":"x"}"#.utf8)))
        XCTAssertThrowsError(try DebuggerWire.evals(Data(#"{}"#.utf8)))
    }

    func testTaintAndDecisionBadgeStates() {
        XCTAssertEqual(DebuggerBadge.taintLabel(tainted: true), "Tainted")
        XCTAssertNil(DebuggerBadge.taintLabel(tainted: false))
        XCTAssertEqual(DebuggerBadge.decisionLabel("allowed"), "allowed")
        XCTAssertEqual(DebuggerBadge.decisionLabel("denied"), "denied")
        XCTAssertNil(DebuggerBadge.decisionLabel(nil))
        XCTAssertNil(DebuggerBadge.decisionLabel("  "))
    }

    func testSpanParentChildTreeOrdering() {
        let root = span(id: "root", parent: nil, started: 1)
        let later = span(id: "tool", parent: "root", started: 30)
        let earlier = span(id: "llm", parent: "root", started: 10)
        let nested = span(id: "child", parent: "llm", started: 12)
        let orphan = span(id: "orphan", parent: "missing", started: 5)
        let nodes = DebuggerSpanTree.flatten([later, nested, root, earlier, orphan])
        XCTAssertEqual(nodes.map(\.span.id), ["root", "llm", "child", "tool", "orphan"])
        XCTAssertEqual(nodes.map(\.depth), [0, 1, 2, 1, 0])
    }

    func testDebuggerRequestPathsKeepColonsAndEvalBaselineQuery() {
        XCTAssertEqual(DebuggerRequest.listRuns.wire.path, "/debug/runs")
        XCTAssertEqual(DebuggerRequest.run("turn:dbg").wire.path, "/debug/runs/turn:dbg")
        XCTAssertEqual(DebuggerRequest.step(runId: "turn:dbg", stepId: "turn:dbg:step:1").wire.path,
                       "/debug/runs/turn:dbg/steps/turn:dbg:step:1")
        XCTAssertEqual(DebuggerRequest.otlp("turn:dbg").wire.path, "/traces/turn:dbg/otlp")
        let diff = DebuggerRequest.evalDiff(id: "eval-2", baseline: "eval-1").wire
        XCTAssertEqual(diff.path, "/evals/eval-2/diff")
        XCTAssertEqual(diff.query, [URLQueryItem(name: "baseline", value: "eval-1")])
    }

    private func span(id: String, parent: String?, started: Int64) -> DebuggerSpan {
        DebuggerSpan(id: id, otelSpanId: id, parentId: parent, parentOtelSpanId: parent, name: id,
                     kind: "tool", operation: "execute_tool", status: "ok", startedMs: started, endedMs: started,
                     model: nil, provider: nil, tool: nil, usage: nil, decision: nil, tainted: false,
                     preview: nil, error: nil, latencyMs: 1)
    }
}
