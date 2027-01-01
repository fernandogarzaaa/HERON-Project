import XCTest
@testable import HeronInspector

final class DebuggerWireTests: XCTestCase {
    func testRunBillCountsCacheWritesAndReadsOnceAndKeepsRetryUncertainty() throws {
        let json = """
        {"id":"turn:bill","otel_trace_id":"abc","session_id":"s","title":"","status":"done",
         "started_ms":10,"ended_ms":40,"input_tokens":103000,"output_tokens":500,"span_count":0,"step_count":0,
         "steps":[],"spans":[],
         "model_attempts":[
          {"provider":"first","requested":"model","elapsed_ms":6,"status":"failed"},
          {"provider":"next","requested":"fallback","reported":"provider-snapshot","billable":"provider-snapshot",
           "usage":{"prompt_tokens":103000,"completion_tokens":500,"cache_creation_tokens":2000,"cache_read_tokens":100000},
           "elapsed_ms":23,"status":"priced","estimate_micros":44000}
         ]}
        """
        var run = try DebuggerWire.run(Data(json.utf8))
        let bill = ModelBill(run)
        XCTAssertEqual(bill.attempts.count, 2)
        let answer = try XCTUnwrap(bill.attempts.last)
        XCTAssertEqual(answer.freshTokens, 1000)
        XCTAssertEqual(answer.elapsedMs, 23)
        XCTAssertEqual(answer.billable, "provider-snapshot")
        XCTAssertEqual(bill.estimate, "US$0.044 (partial)")
        XCTAssertTrue(bill.partial)
        run.modelAttempts = [answer]
        XCTAssertEqual(ModelBill(run).estimate, "US$0.044")
        run.modelAttempts = nil
        XCTAssertEqual(ModelBill(run).estimate, "No attempt details")
    }

    func testUnpricedAndIncompleteUsageDoNotLookFree() throws {
        let json = """
        {"provider":"test","requested":"owner","reported":"unknown","billable":null,"elapsed_ms":2,
         "usage":{"prompt_tokens":100,"completion_tokens":22,"cache_creation_tokens":20,"cache_read_tokens":70},
         "status":"unpriced"}
        """
        var receipt = try JSONDecoder().decode(DebuggerModelAttempt.self, from: Data(json.utf8))
        XCTAssertEqual(receipt.freshTokens, 10)
        XCTAssertEqual(receipt.unpricedTokens, 122)
        XCTAssertEqual(receipt.costLabel, "Price unknown")
        receipt.status = "missing_usage"
        XCTAssertEqual(receipt.costLabel, "Incomplete token count")
        receipt.usage?.cacheReadTokens = .max
        XCTAssertNil(receipt.freshTokens)
    }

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
          "verification":"verified",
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
        XCTAssertEqual(run.verification, "verified")
        XCTAssertEqual(run.summary.verification, "verified")
        XCTAssertEqual(run.spans[1].kind, "guardrail")
        XCTAssertEqual(run.spans[1].parentId, "turn:dbg:root")
        XCTAssertEqual(run.spans[1].decision, "allowed")
        XCTAssertTrue(run.spans[1].tainted)
        XCTAssertEqual(run.steps[1].kind, "policy")
        XCTAssertEqual(run.steps[1].seq, 1)
        XCTAssertEqual(run.steps[1].input, .object(["preview": .string("path notes.md")]))
        XCTAssertEqual(run.spans[0].usage?.promptTokens, 9)
    }

    func testATimeNoClockCanHoldLeavesTheLengthOut() {
        var run = DebuggerRunSummary(id: "r", sessionId: "s", title: "", status: "done", startedMs: 10, endedMs: 25,
                                     inputTokens: 0, outputTokens: 0, spanCount: 0, stepCount: 0, otelTraceId: "t")
        XCTAssertEqual(run.latencyMs, 15)
        run.startedMs = .min
        XCTAssertNil(run.latencyMs)
    }

    func testSnapshotAndReplayPayloads() throws {
        let snapshot = try DebuggerWire.snapshot(Data("""
        {"schema":1,"id":"turn:dbg","session_id":"sess","status":"done","verification":"ok",
         "started_ms":1,"ended_ms":2,"input_tokens":1,"output_tokens":1,"steps":[],"spans":[]}
        """.utf8))
        XCTAssertEqual(snapshot.schema, 1)
        XCTAssertEqual(snapshot.verification, "ok")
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

    func testEvalCoverageAndTimingSurviveTheWire() throws {
        let replay = try DebuggerWire.evalReplay(Data(#"""
        {"id":"e","replayed":true,"results":[
          {"item_id":"unknown","passed":false,"scores":[],"latency_ms":0,"latency_recorded":false,"error":"No measurement"},
          {"item_id":"instant","passed":true,"scores":[],"latency_ms":0,"latency_recorded":true,"error":null}
        ]}
        """#.utf8))
        XCTAssertEqual(replay.results.map(\.latencyText), ["Time unavailable", "0 ms"])
        let rows = try JSONSerialization.jsonObject(with: JSONEncoder().encode(replay.results)) as? [[String: Any]]
        XCTAssertEqual(rows?.first?["latency_recorded"] as? Bool, false)
        XCTAssertEqual(rows?.last?["latency_recorded"] as? Bool, true)
        let diff = try DebuggerWire.evalDiff(Data(#"""
        {"baseline_id":"prev","candidate_id":"next","regressions":[],"improvements":[],"unchanged":1,
         "baseline_only":["a"],"candidate_only":["b"],"unscored":["c"]}
        """#.utf8))
        XCTAssertEqual(diff.coverageNotes, [
            "1 only in baseline · a",
            "1 only in candidate · b",
            "1 without both verdicts · c"
        ])
        let result = try JSONSerialization.jsonObject(with: JSONEncoder().encode(diff)) as? [String: Any]
        XCTAssertEqual(result?["baseline_only"] as? [String], ["a"])
        XCTAssertEqual(result?["candidate_only"] as? [String], ["b"])
        XCTAssertEqual(result?["unscored"] as? [String], ["c"])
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
        XCTAssertEqual(run.results[0].latencyText, "4 ms")
        XCTAssertEqual(run.results[0].scores[0].name, "exact_match")
        XCTAssertNil(run.results[0].error)

        let diff = try DebuggerWire.evalDiff(Data("""
        {"baseline_id":"eval-1","candidate_id":"eval-2",
         "regressions":[{"item_id":"a","baseline_passed":true,"candidate_passed":false}],
         "improvements":[],"unchanged":0}
        """.utf8))
        XCTAssertEqual(diff.baselineId, "eval-1")
        XCTAssertEqual(diff.candidateId, "eval-2")
        XCTAssertEqual(diff.coverageNotes, ["This comparison has no coverage details."])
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

    func testComparisonAndReplayEncodeEachSegmentOnceAndKeepQueryValuesSeparate() {
        let diff = DebuggerRequest.runDiff(id: "turn:a/b?%+", baseline: "turn:old+id&x")
        XCTAssertEqual(diff.wire.method, "GET")
        XCTAssertEqual(diff.wire.path, "/debug/runs/turn:a%2Fb%3F%25%2B/diff")
        XCTAssertEqual(diff.wire.query, [URLQueryItem(name: "baseline", value: "turn:old+id&x")])
        XCTAssertNil(diff.body)
        let replay = DebuggerRequest.evalReplay("eval/1")
        XCTAssertEqual(replay.wire.method, "GET")
        XCTAssertEqual(replay.wire.path, "/evals/eval%2F1/replay")
        XCTAssertNil(replay.body)
        let labels = Data(#"{"items":[{"human":true,"judge":false}]}"#.utf8)
        let calibration = DebuggerRequest.calibrate(labels)
        XCTAssertEqual(calibration.wire.method, "POST")
        XCTAssertEqual(calibration.wire.path, "/evals/calibrate")
        XCTAssertEqual(calibration.body, labels)
    }

    func testRunDiffKeepsCallMetadataAndMissingOutcomes() throws {
        let diff = try DebuggerWire.runDiff(Data(#"""
        {"baseline":{"id":"a","status":"running","latency_ms":null,"verification":null,"calls":[]},
         "candidate":{"id":"b","status":"done","latency_ms":25,"verification":"verified","calls":[
          {"seq":1,"kind":"model","name":"chat","requested_model":"quick","requested_provider":"home","model":"small","provider":"local","status":"ok","latency_ms":20,"tainted":false},
          {"seq":2,"kind":"tool","name":"read_file","decision":"allowed","status":"ok","latency_ms":5,"tainted":true}
         ]}}
        """#.utf8))
        XCTAssertNil(diff.baseline.verification)
        XCTAssertNil(diff.baseline.latencyMs)
        XCTAssertEqual(diff.candidate.latencyMs, 25)
        XCTAssertEqual(diff.candidate.verification, "verified")
        XCTAssertEqual(diff.candidate.calls.map(\.seq), [1, 2])
        XCTAssertEqual(diff.candidate.calls[0].requestedModel, "quick")
        XCTAssertEqual(diff.candidate.calls[0].requestedProvider, "home")
        XCTAssertNil(diff.candidate.calls[1].requestedProvider)
        XCTAssertEqual(diff.candidate.calls[0].provider, "local")
        XCTAssertEqual(diff.candidate.calls[0].model, "small")
        XCTAssertEqual(diff.candidate.calls[1].latencyMs, 5)
        XCTAssertTrue(diff.candidate.calls[1].tainted)
        XCTAssertEqual(diff.candidate.calls[1].decision, "allowed")
    }

    func testStoredEvalReplayIncludesScoresAndTiming() throws {
        let replay = try DebuggerWire.evalReplay(Data(#"""
        {"id":"e","replayed":true,"results":[{"item_id":"i","passed":false,"latency_ms":8,
         "scores":[{"name":"contains","value":0,"passed":false,"reason":"missing"}]}]}
        """#.utf8))
        XCTAssertTrue(replay.replayed)
        XCTAssertEqual(replay.results.first?.latencyMs, 8)
        XCTAssertEqual(replay.results.first?.scores.first?.passed, false)
    }

    func testCalibrationDecodesUndefinedRatesAndFalseNegatives() throws {
        let report = try DebuggerWire.calibration(Data(#"""
        {"n":1,"agreement":0,"recall":0,"precision":null,"true_positive_rate":0,"true_negative_rate":null,
         "kappa":null,"confusion":{"tp":0,"tn":0,"fp":0,"fn":1},"advice":["Review the result."],
         "disagreements":[{"item_id":"row","human":true,"judge":false,"output":"sample"}]}
        """#.utf8))
        XCTAssertNil(report.kappa)
        XCTAssertNil(report.precision)
        XCTAssertEqual(report.truePositiveRate, 0)
        XCTAssertNil(report.trueNegativeRate)
        XCTAssertEqual(report.confusion.fn, 1)
        XCTAssertEqual(report.disagreements.first?.itemId, "row")
        XCTAssertEqual(report.disagreements.first?.human, true)
        XCTAssertEqual(report.disagreements.first?.judge, false)
    }

    private func span(id: String, parent: String?, started: Int64) -> DebuggerSpan {
        DebuggerSpan(id: id, otelSpanId: id, parentId: parent, parentOtelSpanId: parent, name: id,
                     kind: "tool", operation: "execute_tool", status: "ok", startedMs: started, endedMs: started,
                     model: nil, provider: nil, tool: nil, usage: nil, decision: nil, tainted: false,
                     preview: nil, error: nil, latencyMs: 1)
    }
}
