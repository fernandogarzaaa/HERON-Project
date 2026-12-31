import os
import XCTest
@testable import HeronInspector
@testable import HeronCore
@testable import HeronUI

@MainActor
final class DebuggerStoreTests: XCTestCase {
    func testEmptyListsAreSaid() async {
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
        XCTAssertTrue(store.showsEmptyRuns)
        store.tab = .evals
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

    func testSameNameEvalBaselinesStayDistinctAndCompareTheChosenID() async throws {
        let ids = ["eval-aaa01234567", "eval-bbb01234567", "eval-ccc01234567"]
        let store = DebuggerStore { request in
            switch request {
            case .listRuns: return Data(#"{"runs":[]}"#.utf8)
            case .listEvals:
                let rows = ids.map { id in
                    #"{"id":"\#(id)","name":"Nightly","started":1,"ended":2,"passed":1,"failed":0,"errors":0,"items":1}"#
                }
                return Data(#"{"evals":[\#(rows.joined(separator: ","))]}"#.utf8)
            case .eval(let id) where id == ids[2]:
                return Data(#"{"id":"\#(ids[2])","name":"Nightly","started":1,"ended":2,"passed":1,"failed":0,"errors":0,"results":[]}"#.utf8)
            case .evalDiff(let id, let baseline) where id == ids[2] && baseline == ids[1]:
                return Data(#"{"baseline_id":"\#(ids[1])","candidate_id":"\#(ids[2])","regressions":[],"improvements":[],"unchanged":1}"#.utf8)
            default: throw CoreError.notFound
            }
        }
        await store.load()
        await store.selectEval(ids[2])
        let labels = store.evals.map { $0.comparisonLabel(in: store.evals) }
        XCTAssertEqual(Set(labels).count, ids.count)
        XCTAssertTrue(labels.allSatisfy { $0.contains("Nightly") })
        let chosen = try XCTUnwrap(store.evals.first { $0.comparisonLabel(in: store.evals).contains("b01234567") })
        XCTAssertTrue(chosen.comparisonAccessibilityLabel.contains(ids[1]))
        store.baselineEvalId = chosen.id
        await store.loadEvalDiff()
        XCTAssertEqual(store.evalDiff?.baselineId, ids[1])
        XCTAssertEqual(store.evalDiff?.candidateId, ids[2])
    }

    func testRefreshKeepsTheSameLabelEditorMountedUntilItsReply() async throws {
        let held = PendingDebugger()
        let store = DebuggerStore { request in
            if case .eval = request { return try await held.fetch(request) }
            return try FakeDebugger.handle(request)
        }
        let open = Task { await store.selectEval("eval-cand") }
        let first = await held.next()
        first.succeed()
        await open.value
        let before = try XCTUnwrap(store.selectedEval)
        XCTAssertEqual(before.results.first?.itemId, "a")

        let refresh = Task { await store.refresh() }
        let reply = await held.next()
        XCTAssertEqual(store.evalState, .loading)
        XCTAssertEqual(store.selectedEval, before, "Removing the selected eval discards the unsaved label editor.")
        reply.succeed()
        await refresh.value
        XCTAssertEqual(store.selectedEval, before)

        let retry = Task { await store.refresh() }
        let error = await held.next()
        error.reply.resume(throwing: CoreError.notFound)
        await retry.value
        XCTAssertNil(store.selectedEval)
        XCTAssertNotNil(store.evalState.error)
    }

    func testRefreshKeepsWhatIsOpenInTheRun() async throws {
        let recorded = OSAllocatedUnfairLock<String?>(initialState: FakeDebugger.runJSON)
        let store = DebuggerStore { request in
            switch request {
            case .listRuns:
                let rows = String(decoding: try FakeDebugger.handle(request), as: UTF8.self)
                let old = #"{"id":"turn:old","session_id":"sess","title":"Before","status":"done","started_ms":1,"ended_ms":2,"input_tokens":0,"output_tokens":0,"span_count":0,"step_count":0,"otel_trace_id":"o"},"#
                return Data(rows.replacingOccurrences(of: #"{"runs":["#, with: #"{"runs":["# + old).utf8)
            case .run:
                guard let json = recorded.withLock({ $0 }) else { throw CoreError.failed("Offline") }
                return Data(json.utf8)
            default: return try FakeDebugger.handle(request)
            }
        }
        await store.load()
        await store.selectRun("turn:dbg")
        await store.selectStep("turn:dbg:step:1")
        store.baselineRunId = "turn:old"
        await store.loadRunDiff()
        await store.loadReplay()
        _ = try await store.loadSnapshot()
        let revision = store.recordingRevision

        await store.refresh()
        XCTAssertEqual(store.selectedStepId, "turn:dbg:step:1")
        XCTAssertEqual(store.selectedStep?.decision, "allowed")
        XCTAssertEqual(store.runDiff?.baseline.id, "turn:old")
        XCTAssertEqual(store.replay?.replayed, true)
        XCTAssertEqual(store.inspectorPane, .replay)
        XCTAssertNotNil(store.snapshotJSON)
        XCTAssertEqual(store.recordingRevision, revision, "an open sheet starts over only when the recording changed")

        recorded.withLock { $0 = nil }
        await store.refresh()
        XCTAssertEqual(store.detailError, "Offline")
        XCTAssertEqual(store.selectedRun?.title, "Read the note")
        XCTAssertEqual(store.selectedStepId, "turn:dbg:step:1")
        XCTAssertEqual(store.runDiff?.baseline.id, "turn:old")

        recorded.withLock { $0 = FakeDebugger.runJSON.replacingOccurrences(of: "Read the note", with: "Read it again") }
        await store.refresh()
        XCTAssertNil(store.detailError)
        XCTAssertEqual(store.selectedRun?.title, "Read it again")
        XCTAssertEqual(store.selectedStep?.decision, "allowed")
        XCTAssertEqual(store.inspectorPane, .replay)
        XCTAssertEqual(store.baselineRunId, "turn:old")
        XCTAssertNil(store.runDiff, "it compared the earlier recording")
        XCTAssertNil(store.replay)
        XCTAssertNil(store.snapshotJSON)
        XCTAssertNotEqual(store.recordingRevision, revision)

        recorded.withLock { $0 = FakeDebugger.runJSON.replacingOccurrences(of: "turn:dbg:step:1", with: "turn:dbg:step:9") }
        await store.refresh()
        XCTAssertNil(store.selectedStepId)
        XCTAssertNil(store.selectedStep)
    }

    func testAnIDOfDotsNeverLeavesItsPath() {
        for id in [".", ".."] {
            XCTAssertFalse(DebuggerRequest.run(id).wire.path.hasSuffix("/" + id))
            XCTAssertFalse(DebuggerRequest.step(runId: id, stepId: "s").wire.path.contains("/" + id + "/"))
        }
    }

    func testSuccessfulRefreshDropsOnlyAMissingStatusAndPreservesSearch() async throws {
        let held = PendingDebugger()
        let store = DebuggerStore { request in
            if case .listRuns = request { return try await held.fetch(request) }
            return try FakeDebugger.handle(request)
        }
        let initial = Task { await store.load() }
        let first = await held.next()
        first.succeed()
        await initial.value
        store.statusFilter = "done"
        store.search = "absent"

        let same = Task { await store.refresh() }
        let unchanged = await held.next()
        unchanged.succeed()
        await same.value
        XCTAssertTrue(store.filteredRuns.isEmpty)
        XCTAssertEqual(store.statusFilter, "done")

        let failure = Task { await store.refresh() }
        let failed = await held.next()
        failed.reply.resume(throwing: CoreError.notFound)
        await failure.value
        XCTAssertEqual(store.statusFilter, "done")
        XCTAssertEqual(store.search, "absent")

        let old = Task { await store.refresh() }
        let stale = await held.next()
        let latest = Task { await store.refresh() }
        let current = await held.next()
        current.succeed()
        await latest.value
        stale.reply.resume(returning: Data(#"{"runs":[]}"#.utf8))
        await old.value
        XCTAssertEqual(store.statusFilter, "done")

        store.search = "note"
        let original = try FakeDebugger.handle(.listRuns)
        let changed = String(decoding: original, as: UTF8.self).replacingOccurrences(of: "done", with: "error")
        let reload = Task { await store.refresh() }
        let changedReply = await held.next()
        changedReply.reply.resume(returning: Data(changed.utf8))
        await reload.value
        XCTAssertEqual(store.runStatuses, ["error"])
        XCTAssertEqual(store.statusFilter, "")
        XCTAssertEqual(store.search, "note")
        XCTAssertEqual(store.filteredRuns.map(\.id), ["turn:dbg"])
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

    func testCompareRunsAndReplayEvalWithoutExecutingANewEval() async {
        let store = DebuggerStore(fetch: { try FakeDebugger.handle($0) })
        await store.selectRun("turn:dbg")
        store.baselineRunId = "turn:old"
        await store.loadRunDiff()
        XCTAssertEqual(store.runDiff?.baseline.id, "turn:old")
        XCTAssertEqual(store.runDiff?.candidate.id, "turn:dbg")
        XCTAssertEqual(store.runDiff?.candidate.latencyMs, 120)
        await store.selectEval("eval-cand")
        await store.loadEvalReplay()
        XCTAssertEqual(store.evalReplay?.results.first?.itemId, "a")
        XCTAssertEqual(store.evalReplay?.results.first?.passed, false)
        XCTAssertEqual(store.runDiff?.candidate.id, "turn:dbg")
        await store.selectEval("eval-base")
        XCTAssertNil(store.evalReplay)
        XCTAssertNil(store.evalDiff)
    }

    func testPendingLabelsFollowOnlyUnchangedItemsInTheSameEval() async throws {
        let held = PendingDebugger()
        let store = DebuggerStore { request in
            if case .eval = request { return try await held.fetch(request) }
            return try FakeDebugger.handle(request)
        }
        func reload(_ run: DebuggerEvalRun) async throws {
            let bytes = try JSONEncoder().encode(run)
            let task = Task { await store.selectEval(run.id) }
            let reply = await held.next()
            reply.reply.resume(returning: bytes)
            await task.value
            XCTAssertEqual(store.selectedEval, run)
        }
        var run = try DebuggerWire.eval(FakeDebugger.handle(.eval("eval-cand")))
        let a = try XCTUnwrap(run.results.first)
        var b = a
        b.itemId = "b"
        var skipped = a
        skipped.itemId = "unscored"
        skipped.error = "No score"
        run.results = [a, b, skipped]
        try await reload(run)
        store.setSavedLabel(true, at: 0, in: run)
        store.setSavedLabel(false, at: 1, in: run)
        store.setSavedLabel(true, at: 2, in: run)
        XCTAssertEqual(store.savedLabels(for: run), [0: true, 1: false])
        XCTAssertTrue(store.calibrationInput.isEmpty)

        let same = Task { await store.refresh() }
        let pending = await held.next()
        XCTAssertEqual(store.savedLabels(for: run), [0: true, 1: false])
        pending.reply.resume(returning: try JSONEncoder().encode(run))
        await same.value
        XCTAssertEqual(store.savedLabels(for: run), [0: true, 1: false])

        let stale = run
        run.results = [b, a, skipped]
        try await reload(run)
        store.setSavedLabel(false, at: 1, in: stale)
        XCTAssertEqual(store.savedLabels(for: run), [0: false, 1: true])
        run.results[0].passed.toggle()
        try await reload(run)
        XCTAssertEqual(store.savedLabels(for: run), [1: true])
        run.results[1].scores[0].reason = "Another result"
        try await reload(run)
        XCTAssertTrue(store.savedLabels(for: run).isEmpty)

        store.setSavedLabel(false, at: 0, in: run)
        store.setSavedLabel(nil, at: 0, in: run)
        XCTAssertTrue(store.savedLabels(for: run).isEmpty)
        store.setSavedLabel(true, at: 0, in: run)
        run.results.append(run.results[0])
        try await reload(run)
        XCTAssertTrue(store.savedLabels(for: run).isEmpty)
        store.setSavedLabel(true, at: 1, in: run)
        run.started += 10
        run.ended += 10
        try await reload(run)
        XCTAssertTrue(store.savedLabels(for: run).isEmpty)
    }

    func testPendingLabelsCannotReturnAfterChangingEvalOrComputer() async throws {
        let held = PendingDebugger()
        let old = DebuggerStore { request in
            if case .eval("eval-cand") = request { return try await held.fetch(request) }
            return try FakeDebugger.handle(request)
        }
        func open() async {
            let task = Task { await old.selectEval("eval-cand") }
            let reply = await held.next()
            reply.succeed()
            await task.value
        }
        await open()
        let run = try XCTUnwrap(old.selectedEval)
        old.setSavedLabel(false, at: 0, in: run)
        let refresh = Task { await old.refresh() }
        let beforeSwitch = await held.next()
        await old.selectEval("eval-base")
        old.setSavedLabel(true, at: 0, in: run)
        beforeSwitch.succeed()
        await refresh.value
        await open()
        XCTAssertTrue(old.savedLabels(for: run).isEmpty)

        old.setSavedLabel(true, at: 0, in: run)
        let failed = Task { await old.refresh() }
        let failure = await held.next()
        failure.reply.resume(throwing: CoreError.notFound)
        await failed.value
        XCTAssertNil(old.selectedEval)
        XCTAssertTrue(old.savedLabels(for: run).isEmpty)
        await open()
        XCTAssertEqual(old.savedLabels(for: run), [0: true])

        let pending = Task { await old.refresh() }
        let late = await held.next()
        old.invalidate()
        let current = DebuggerStore { try FakeDebugger.handle($0) }
        await current.selectEval("eval-cand")
        XCTAssertEqual(current.selectedEval, run)
        late.succeed()
        await pending.value
        old.setSavedLabel(true, at: 0, in: run)
        XCTAssertTrue(old.savedLabels(for: run).isEmpty)
        XCTAssertTrue(current.savedLabels(for: run).isEmpty)
    }

    func testCalibrationAcceptsAnArrayOrEnvelopeAndExportsOnlyReportFields() async throws {
        let store = DebuggerStore(fetch: { request in
            guard case .calibrate(let body) = request else { throw CoreError.notFound }
            let rows = try JSONSerialization.jsonObject(with: body) as? [String: [[String: Any]]]
            XCTAssertEqual(rows?["items"]?.first?["human"] as? Bool, true)
            XCTAssertEqual(rows?["items"]?.first?["judge"] as? Bool, false)
            XCTAssertNil(rows?["items"]?.first?["output"])
            return try FakeDebugger.handle(request)
        })
        let rows = #"[{"item_id":"a","human":true,"judge":false,"output":"private-input"}]"#
        for text in ["  \n\(rows)", "{\"items\":\(rows)}"] {
            store.calibrationInput = text
            await store.calibrate()
            XCTAssertNil(store.calibrationError)
            XCTAssertEqual(store.calibration?.confusion.fn, 1)
            let export = try await store.export(.calibration)
            XCTAssertTrue(store.isCurrent(export))
            XCTAssertEqual(try DebuggerWire.calibration(Data(export.text.utf8)), store.calibration)
            XCTAssertFalse(export.text.contains("private-"))
            XCTAssertFalse(export.text.contains("\"items\""))
            store.calibrationInput = "[]"
            XCTAssertNil(store.calibrationJSON)
            XCTAssertFalse(store.isCurrent(export))
            await store.calibrate()
            XCTAssertNotNil(store.calibrationError)
            XCTAssertNil(store.calibration)
        }
    }

    func testCalibrationSendsOnlyCanonicalLabelsEvenForNestedGoldenExamples() async {
        let store = DebuggerStore { request in
            guard case .calibrate(let body) = request else { throw CoreError.notFound }
            let sent = try JSONSerialization.jsonObject(with: body) as? NSDictionary
            XCTAssertEqual(sent, ["items":[["item_id":"a", "human":true, "judge":false]]] as NSDictionary)
            return try FakeDebugger.handle(request)
        }
        for input in [
            #"[{"id":"a","expected":{"pass":true,"output":"unused"},"judge_pass":false}]"#,
            #"[{"item_id":"a","human":true,"expected":"unused","judge":false}]"#
        ] {
            store.calibrationInput = input
            await store.calibrate()
            XCTAssertNil(store.calibrationError)
        }
    }

    func testChangingTabsRetiresThePendingClipboardWrite() async throws {
        let held = PendingDebugger()
        let store = DebuggerStore { request in
            if case .snapshot = request { return try await held.fetch(request) }
            return try FakeDebugger.handle(request)
        }
        await store.selectRun("turn:dbg")
        let export = Task { try await store.export(.snapshot) }
        let pending = await held.next()
        store.tab = .evals
        pending.succeed()
        do {
            _ = try await export.value
            XCTFail("Leaving the run must cancel its pending export.")
        } catch is CancellationError {}
        XCTAssertNil(store.snapshotJSON)
        XCTAssertTrue(store.exportNote.isEmpty)
    }

    func testReselectingTheFirstRunIgnoresBothLateSuccessAndLateError() async {
        let held = PendingDebugger()
        let store = DebuggerStore(fetch: { try await held.fetch($0) })
        let firstA = Task { await store.selectRun("turn:dbg") }
        let old = await held.next()
        let second = Task { await store.selectRun("turn:other") }
        let middle = await held.next()
        let lastA = Task { await store.selectRun("turn:dbg") }
        let latest = await held.next()
        latest.reply.resume(returning: Data(FakeDebugger.runJSON.replacingOccurrences(of: "Read the note", with: "Latest").utf8))
        await lastA.value
        middle.reply.resume(throwing: CoreError.failed("old failure"))
        old.succeed()
        await second.value
        await firstA.value
        XCTAssertEqual(store.selectedRun?.title, "Latest")
        XCTAssertEqual(store.runState, .loaded)
        XCTAssertNil(store.detailError)
    }

    func testChangingRunImmediatelyClearsStepReplayComparisonAndPendingExport() async throws {
        let held = PendingDebugger()
        let store = DebuggerStore(fetch: { request in
            switch request {
            case .run("turn:other"), .step, .replay, .runDiff: return try await held.fetch(request)
            default: return try FakeDebugger.handle(request)
            }
        })
        await store.selectRun("turn:dbg")
        let saved = try await store.export(.snapshot)
        let step = Task { await store.selectStep("turn:dbg:step:1") }
        let stepReply = await held.next()
        let replay = Task { await store.loadReplay() }
        let replayReply = await held.next()
        store.baselineRunId = "older"
        let diff = Task { await store.loadRunDiff() }
        let diffReply = await held.next()
        let selection = Task { await store.selectRun("turn:other") }
        let runReply = await held.next()
        XCTAssertNil(store.selectedRun)
        XCTAssertTrue(store.steps.isEmpty)
        XCTAssertTrue(store.spans.isEmpty)
        XCTAssertNil(store.selectedStepId)
        XCTAssertNil(store.snapshotJSON)
        XCTAssertFalse(store.isCurrent(saved))
        stepReply.reply.resume(throwing: CoreError.notFound)
        replayReply.succeed()
        diffReply.succeed()
        await step.value
        await replay.value
        await diff.value
        XCTAssertNil(store.selectedStep)
        XCTAssertNil(store.replay)
        XCTAssertNil(store.runDiff)
        XCTAssertNil(store.detailError)
        runReply.reply.resume(returning: Data(FakeDebugger.runJSON.replacingOccurrences(of: "turn:dbg", with: "turn:other").utf8))
        await selection.value
        XCTAssertEqual(store.selectedRun?.id, "turn:other")
    }

    func testChangingEitherBaselineRevokesOnlyItsOwnRequest() async {
        let held = PendingDebugger()
        let store = DebuggerStore(fetch: { request in
            switch request {
            case .runDiff, .evalDiff: return try await held.fetch(request)
            default: return try FakeDebugger.handle(request)
            }
        })
        await store.selectRun("turn:dbg")
        await store.selectEval("eval-cand")
        store.baselineRunId = "original"
        store.baselineEvalId = "eval-base"
        let run = Task { await store.loadRunDiff() }
        let runReply = await held.next()
        let eval = Task { await store.loadEvalDiff() }
        let evalReply = await held.next()
        store.baselineRunId = "different"
        store.baselineRunId = "original"
        runReply.succeed()
        await run.value
        XCTAssertNil(store.runDiff)
        XCTAssertEqual(store.runDiffState, .idle)
        XCTAssertEqual(store.evalDiffState, .loading)
        store.baselineEvalId = "another"
        evalReply.reply.resume(throwing: CoreError.notFound)
        await eval.value
        XCTAssertNil(store.evalDiff)
        XCTAssertEqual(store.evalDiffState, .idle)
    }

    func testRefreshingAnEvalPreservesItsDraftButSelectingAnotherRevokesTheReplayAndLabels() async {
        let held = PendingDebugger()
        let store = DebuggerStore(fetch: { request in
            if case .evalReplay = request { return try await held.fetch(request) }
            return try FakeDebugger.handle(request)
        })
        await store.selectEval("eval-cand")
        store.calibrationInput = "draft"
        await store.refresh()
        XCTAssertEqual(store.calibrationInput, "draft")
        let replay = Task { await store.loadEvalReplay() }
        let pending = await held.next()
        await store.selectEval("eval-base")
        pending.succeed()
        await replay.value
        XCTAssertEqual(store.selectedEvalId, "eval-base")
        XCTAssertNil(store.evalReplay)
        XCTAssertEqual(store.calibrationInput, "")
    }

    func testStepFailureKeepsOnlyTheMatchingEmbeddedStep() async {
        let store = DebuggerStore(fetch: { request in
            if case .step = request { throw CoreError.notFound }
            return try FakeDebugger.handle(request)
        })
        await store.selectRun("turn:dbg")
        await store.selectStep("turn:dbg:step:1")
        XCTAssertEqual(store.selectedStep?.decision, "allowed")
        XCTAssertNotNil(store.stepState.error)
        await store.selectStep("missing")
        XCTAssertNil(store.selectedStep)
        XCTAssertNotNil(store.stepState.error)
    }

    func testEditingLabelsAndFailedRetryBothRetireThePreviousReport() async throws {
        let held = PendingDebugger()
        let store = DebuggerStore(fetch: { try await held.fetch($0) })
        let labels = #"[{"item_id":"a","human":true,"judge":false}]"#
        store.calibrationInput = labels
        let old = Task { await store.calibrate() }
        let oldReply = await held.next()
        store.calibrationInput = ""
        store.calibrationInput = labels
        oldReply.succeed()
        await old.value
        XCTAssertNil(store.calibration)
        let current = Task { await store.calibrate() }
        let currentReply = await held.next()
        currentReply.succeed()
        await current.value
        let export = try await store.export(.calibration)
        let retry = Task { await store.calibrate() }
        let failure = await held.next()
        XCTAssertFalse(store.isCurrent(export))
        failure.reply.resume(throwing: CoreError.failed("Calibration unavailable"))
        await retry.value
        XCTAssertEqual(store.calibrationError, "Calibration unavailable")
        XCTAssertNil(store.calibrationJSON)
        do {
            _ = try await store.export(.calibration)
            XCTFail("A failed retry must not export a previous report.")
        } catch {
            XCTAssertFalse(error is CancellationError)
        }
    }

    func testRefreshPublishesBothListsTogetherAndPreservesNewSelection() async {
        let held = PendingDebugger()
        let store = DebuggerStore(fetch: { request in
            switch request {
            case .listEvals: return try await held.fetch(request)
            case .run("new"): return Data(FakeDebugger.runJSON.replacingOccurrences(of: "turn:dbg", with: "new").utf8)
            default: return try FakeDebugger.handle(request)
            }
        })
        let failed = Task { await store.load() }
        let missing = await held.next()
        missing.reply.resume(throwing: CoreError.failed("Evals unavailable"))
        await failed.value
        XCTAssertEqual(store.loadError, "Evals unavailable")
        XCTAssertTrue(store.runs.isEmpty)
        XCTAssertTrue(store.evals.isEmpty)

        let earlier = Task { await store.refresh() }
        let old = await held.next()
        let refreshing = Task { await store.refresh() }
        let latest = await held.next()
        await store.selectRun("new")
        latest.succeed()
        await refreshing.value
        old.reply.resume(throwing: CoreError.notFound)
        await earlier.value
        XCTAssertEqual(store.selectedRun?.id, "new")
        XCTAssertEqual(store.runs.map(\.id), ["turn:dbg"])
        XCTAssertEqual(store.evals.count, 2)
        XCTAssertEqual(store.loadState, .loaded)
        XCTAssertNil(store.loadError)
    }

    func testInvalidatedComputerCannotFinishOrPresentAnExportForTheSameRun() async throws {
        let held = PendingDebugger()
        let previous = DebuggerStore(fetch: { request in
            if case .otlp = request { return try await held.fetch(request) }
            return try FakeDebugger.handle(request)
        })
        await previous.load()
        await previous.selectRun("turn:dbg")
        let awaitingSave = try await previous.export(.snapshot)
        let active = DebuggerStore(fetch: { try FakeDebugger.handle($0) })
        await active.selectRun("turn:dbg")
        var writes: [String] = []
        func save(_ export: DebuggerExport, to store: DebuggerStore) {
            if store.isCurrent(export) { writes.append(export.filename) }
        }
        save(awaitingSave, to: active)
        let exportTask = Task { try await previous.export(.otlp) }
        let reply = await held.next()
        previous.invalidate()
        reply.succeed()
        do {
            _ = try await exportTask.value
            XCTFail("The earlier computer must not provide bytes after invalidation.")
        } catch is CancellationError {
            previous.failExport(CancellationError())
        }
        save(awaitingSave, to: previous)
        XCTAssertTrue(writes.isEmpty)
        save(try await active.export(.snapshot), to: active)
        XCTAssertEqual(writes, ["heron-snapshot-turn_dbg.json"])
        await previous.load()
        await previous.selectRun("turn:dbg")
        XCTAssertNil(previous.selectedRun)
        XCTAssertTrue(previous.runs.isEmpty)
        XCTAssertTrue(previous.evals.isEmpty)
        XCTAssertNil(previous.otlpJSON)
        XCTAssertNil(previous.exportError)
    }

    func testRegressionRecordingRejectsLateSameRunChangedComputerAndMismatchedReplies() async throws {
        let pending = PendingDebugger()
        let store = DebuggerStore { request in try await pending.fetch(request) }
        func next() async throws -> PendingDebugger.Pending {
            for _ in 0..<100 {
                if let request = await pending.nextIfAvailable() { return request }
                try await Task.sleep(for: .milliseconds(20))
            }
            throw URLError(.timedOut)
        }
        func select() async throws {
            let selection = Task { await store.selectRun("turn:dbg") }
            defer { selection.cancel() }
            let response = try await next()
            response.succeed()
            await selection.value
        }
        try await select()
        for change in ["refresh", "different reply", "disconnect"] {
            let check = Task { try await store.regressionRecording(for: "turn:dbg") }
            defer { check.cancel() }
            let request = try await next()
            XCTAssertEqual(request.request, .run("turn:dbg"))
            switch change {
            case "refresh":
                try await select()
                request.succeed()
            case "different reply":
                request.reply.resume(returning: Data(FakeDebugger.runJSON.replacingOccurrences(of: "turn:dbg", with: "other").utf8))
            default:
                store.invalidate()
                request.succeed()
            }
            do {
                _ = try await check.value
                XCTFail("Accepted obsolete recording after \(change)")
            } catch {
                XCTAssertEqual(store.selectedRun?.id, change == "disconnect" ? nil : "turn:dbg")
            }
        }
    }

    func testUnexpectedResponseIDsNeverReplaceSelectedDataOrReachExports() async {
        let store = DebuggerStore(fetch: { request in
            switch request {
            case .runDiff: return try FakeDebugger.handle(.runDiff(id: "other", baseline: "baseline"))
            case .evalDiff: return try FakeDebugger.handle(.evalDiff(id: "eval-cand", baseline: "eval-base"))
            case .snapshot, .otlp:
                let data = try FakeDebugger.handle(request)
                return Data(String(decoding: data, as: UTF8.self)
                    .replacingOccurrences(of: "turn:dbg", with: "other")
                    .replacingOccurrences(of: "tracehex", with: "other").utf8)
            default: return try FakeDebugger.handle(request)
            }
        })
        await store.selectRun("wrong")
        XCTAssertNil(store.selectedRun)
        XCTAssertNotNil(store.runState.error)
        await store.selectRun("turn:dbg")
        store.baselineRunId = "baseline"
        await store.loadRunDiff()
        XCTAssertNil(store.runDiff)
        XCTAssertNotNil(store.runDiffState.error)
        await store.selectEval("eval-cand")
        store.baselineEvalId = "wrong"
        await store.loadEvalDiff()
        XCTAssertNil(store.evalDiff)
        XCTAssertNotNil(store.evalDiffState.error)
        for kind in [DebuggerExportKind.snapshot, .otlp] {
            do {
                _ = try await store.export(kind)
                XCTFail("Reject an export from a different run.")
            } catch {
                XCTAssertFalse(error is CancellationError)
            }
        }
        XCTAssertNil(store.snapshotJSON)
        XCTAssertNil(store.otlpJSON)
    }

    func testDebuggerDestinationSitsInTheSidebarWithoutAShortcut() {
        XCTAssertTrue(Destination.behindTheScenes.contains(.debugger))
        XCTAssertEqual(Destination.debugger.title, "Debugger")
        XCTAssertEqual(Destination.debugger.symbol, "ladybug")
        XCTAssertNil(Destination.debugger.shortcutDigit)
        XCTAssertEqual(Destination.runs.shortcutDigit, 9)
    }
}

private actor PendingDebugger {
    struct Pending: Sendable {
        let request: DebuggerRequest
        let reply: CheckedContinuation<Data, Error>

        func succeed() {
            reply.resume(with: Result { try FakeDebugger.handle(request) })
        }
    }

    private var pending: [Pending] = []
    private var waiting: CheckedContinuation<Pending, Never>?

    func fetch(_ request: DebuggerRequest) async throws -> Data {
        try await withCheckedThrowingContinuation { reply in
            let call = Pending(request: request, reply: reply)
            if let waiting {
                self.waiting = nil
                waiting.resume(returning: call)
            } else {
                pending.append(call)
            }
        }
    }

    func nextIfAvailable() -> Pending? {
        pending.isEmpty ? nil : pending.removeFirst()
    }

    func next() async -> Pending {
        if !pending.isEmpty { return pending.removeFirst() }
        return await withCheckedContinuation { waiting = $0 }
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
        case .step:
            return Data(policyStep.utf8)
        case .snapshot:
            return Data(#"{"schema":1,"id":"turn:dbg","session_id":"sess","status":"done","started_ms":1000,"ended_ms":1120,"input_tokens":9,"output_tokens":3,"steps":\#(stepsJSON),"spans":\#(spansJSON)}"#.utf8)
        case .replay:
            return Data(#"{"id":"turn:dbg","replayed":true,"steps":[{"seq":0,"kind":"run_started","name":"run","status":"ok","latency_ms":0,"tainted":false,"decision":null}]}"#.utf8)
        case .otlp:
            return Data(#"{"resourceSpans":[{"scopeSpans":[{"spans":[{"traceId":"tracehex","name":"invoke_agent"}]}]}]}"#.utf8)
        case .eval(let id):
            if id == "eval-cand" {
                return Data(#"{"id":"eval-cand","name":"cand","started":12,"ended":13,"passed":1,"failed":1,"errors":0,"results":[{"item_id":"a","passed":false,"scores":[{"name":"exact_match","value":0.0,"passed":false,"reason":"output differs from expected"}],"latency_ms":4,"error":null}]}"#.utf8)
            }
            return Data(#"{"id":"eval-base","name":"base","started":10,"ended":11,"passed":2,"failed":0,"errors":0,"results":[]}"#.utf8)
        case .runDiff(let id, let baseline):
            return Data(#"""
            {"baseline":{"id":"\#(baseline)","status":"done","latency_ms":32,"calls":[]},
             "candidate":{"id":"\#(id)","status":"done","latency_ms":120,"verification":"verified","calls":[]}}
            """#.utf8)
        case .evalReplay(let id):
            return Data(#"{"id":"\#(id)","replayed":true,"results":[{"item_id":"a","passed":false,"scores":[],"latency_ms":4}]}"#.utf8)
        case .sharedTrial: throw CoreError.notFound
        case .calibrate:
            return Data(#"""
            {"n":1,"agreement":0,"recall":0,"precision":null,"true_positive_rate":0,"true_negative_rate":null,
             "kappa":0,"confusion":{"tp":0,"tn":0,"fp":0,"fn":1},"advice":["Review."],
             "items":[{"id":"private-input"}],
             "disagreements":[{"item_id":"a","human":true,"judge":false,"reason":"private-reason","output":"private-output"}]}
            """#.utf8)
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
