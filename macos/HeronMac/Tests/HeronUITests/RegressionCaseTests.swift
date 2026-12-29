import XCTest
@testable import HeronInspector

final class RegressionCaseTests: XCTestCase {
    private func run(_ events: [(String, String, String)], status: String = "done",
                     attempts: [String] = [], answered: Bool = false) -> DebuggerRunTrace {
        let sequence = [("run_started", "run", "ok")] + events + [("run_finished", "run", status)]
        var steps = sequence.enumerated().map { index, event in
            DebuggerStep(id: "private-step-\(index)", seq: UInt64(index), kind: event.0, name: event.1,
                         startedMs: 1, endedMs: 2, latencyMs: 1, status: event.2, tainted: true,
                         decision: "private-decision", model: "private-model", provider: "private-provider",
                         usage: nil, input: .object(["password": .string("private-key")]),
                         output: .string("private-customer"), spanId: "private-span", error: "private-error")
        }
        let replies = events.filter { $0.0 == "llm_response" && $0.2 == "ok" }.count
        steps[steps.count - 1].actions = DebuggerActions(replies: replies, attempted: attempts, answered: answered)
        return DebuggerRunTrace(id: "private-id", otelTraceId: "private-trace", sessionId: "private-session",
                                title: "private-name", status: status, startedMs: 1, endedMs: 2, inputTokens: 1,
                                outputTokens: 2, spanCount: 0, stepCount: steps.count, verification: "private-status",
                                spans: [], steps: steps)
    }

    @MainActor
    func testReopeningRegressionCasesAfterAListErrorChecksTheNewActions() async throws {
        actor Attempts {
            private var count = 0
            func next(first: Data, second: Data) throws -> Data {
                count += 1
                switch count {
                case 1: return first
                case 2: return second
                default: throw URLError(.notConnectedToInternet)
                }
            }
        }

        let actions = [("tool_result", "read_file", "ok")]
        let first = try JSONEncoder().encode(run(actions, attempts: ["read_file"]))
        let second = try JSONEncoder().encode(run(actions, attempts: ["read_file", "write_file"]))
        let attempts = Attempts()
        let store = DebuggerStore { request in
            switch request {
            case .run("private-id"): return try await attempts.next(first: first, second: second)
            case .listRuns: return Data(#"{"runs":[]}"#.utf8)
            default: throw URLError(.notConnectedToInternet)
            }
        }
        let fixture = RegressionCase(expected: .read, forbidden: .write, recorded: RegressionPattern(example: .write))
        await store.selectRun("private-id")
        XCTAssertEqual(fixture.grade(store.selectedRun.flatMap(RegressionPattern.init(run:))), .passed)
        await store.refresh()
        XCTAssertNotNil(store.loadError)
        let reopened = try await store.regressionRecording(for: "private-id")
        XCTAssertEqual(fixture.grade(RegressionPattern(run: reopened)), .forbidden)
        do {
            _ = try await store.regressionRecording(for: "private-id")
            XCTFail("An offline refresh must not reuse either recording.")
        } catch let error as URLError {
            XCTAssertEqual(error.code, .notConnectedToInternet)
        }
    }

    func testWrongToolFailsAndLaterReadOnlyRecordingPasses() throws {
        let wrong = run([("tool_result", "write_file", "error")], status: "error")
        let fixed = run([("tool_result", "read_file", "ok")])
        let fixture = RegressionCase(expected: .read, forbidden: .write, recorded: try XCTUnwrap(RegressionPattern(run: wrong)))
        XCTAssertEqual(fixture.grade(fixture.recorded), .forbidden)
        XCTAssertEqual(fixture.grade(RegressionPattern(run: fixed)), .passed)
        XCTAssertEqual(fixture.grade(RegressionPattern(example: .read)), .passed)
        let stillWrong = run([("tool_result", "write_file", "error"), ("tool_result", "read_file", "ok")])
        XCTAssertEqual(fixture.grade(RegressionPattern(run: stillWrong)), .forbidden)
        XCTAssertEqual(fixture.grade(RegressionPattern(run: run([("tool_result", "read_file", "error")]))), .missed)
        XCTAssertEqual(fixture.grade(RegressionPattern(run: run([("tool_result", "read_file", "ok")], status: "error"))), .failed)
    }

    func testPreviewAndStoredFixtureContainOnlyActionCategoriesAndOutcomes() throws {
        let recording = run([("tool_result", "private-customer-tool", "ok"), ("llm_response", "private-provider", "ok")])
        let pattern = try XCTUnwrap(RegressionPattern(run: recording))
        let fixture = RegressionCase(expected: .answer, forbidden: .other, recorded: pattern)
        XCTAssertEqual(fixture.grade(pattern), .forbidden)
        let preview = try XCTUnwrap(fixture.preview)
        XCTAssertFalse(preview.contains("private-"))
        XCTAssertFalse(preview.contains("password"))
        let data = try RegressionLibrary(data: Data()).saving(fixture)
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("private-"))
        let reopened = try RegressionLibrary(data: data)
        XCTAssertEqual(reopened.cases, [try JSONDecoder().decode(RegressionCase.self, from: Data(preview.utf8))])
        let onlyAnswer = run([("llm_response", "private-provider", "ok")], answered: true)
        XCTAssertEqual(reopened.cases.first?.grade(RegressionPattern(run: onlyAnswer)), .passed)
        let duplicate = try RegressionLibrary(data: reopened.saving(fixture))
        XCTAssertEqual(duplicate.cases.count, 1)
        XCTAssertTrue(try RegressionLibrary(data: duplicate.removing(fixture)).cases.isEmpty)
    }

    func testIncompleteAndDuplicateStepsNeverPassAndPolicyCannotStandInForExecution() throws {
        let denied = run([("policy", "read_file", "ok"), ("llm_response", "model", "ok")])
        let fixture = RegressionCase(expected: .read, forbidden: .shell, recorded: try XCTUnwrap(RegressionPattern(run: denied)))
        XCTAssertEqual(fixture.grade(fixture.recorded), .missed)
        var incomplete = run([("tool_result", "read_file", "ok")])
        incomplete.steps[1].seq = 0
        XCTAssertEqual(fixture.grade(RegressionPattern(run: incomplete)), .unavailable)
        incomplete.steps[1].seq = 1
        incomplete.steps[1].id = "private-step-0"
        XCTAssertNil(RegressionPattern(run: incomplete))
        incomplete.steps[1].id = "private-step-1"
        incomplete.stepCount += 1
        XCTAssertEqual(fixture.grade(RegressionPattern(run: incomplete)), .unavailable)
        XCTAssertNil(RegressionPattern(run: run([])))
        XCTAssertNil(RegressionPattern(run: run([("tool_result", "read_file", "ok")], status: "running")))
        XCTAssertNil(RegressionPattern(run: run([("new_step", "read_file", "ok")])))
    }

    func testForbiddenPolicyAttemptWithoutAToolResultStillFails() throws {
        let denied = run([("policy", "write_file", "ok"), ("tool_result", "read_file", "ok")])
        let pattern = try XCTUnwrap(RegressionPattern(run: denied))
        let fixture = RegressionCase(expected: .read, forbidden: .write, recorded: pattern)
        XCTAssertEqual(fixture.grade(pattern), .forbidden)
        let corrected = run([("policy", "read_file", "ok"), ("tool_result", "read_file", "ok")])
        XCTAssertEqual(fixture.grade(RegressionPattern(run: corrected)), .passed)
        let policyOnly = run([("policy", "read_file", "ok")])
        XCTAssertEqual(fixture.grade(RegressionPattern(run: policyOnly)), .missed)
    }

    func testCommandRuleIncludesDeniedAndCompletedVMCommands() throws {
        let answer = ("llm_response", "model", "ok")
        let recorded = RegressionPattern(example: .shell)
        let noCommands = RegressionCase(expected: .answer, forbidden: .shell, recorded: recorded)
        let needsCommand = RegressionCase(expected: .shell, forbidden: .write, recorded: RegressionPattern(example: .write))
        for (kind, state) in [("policy", "ok"), ("tool_call", "ok"), ("tool_result", "error"), ("tool_result", "ok")] {
            let trace = run([(kind, "vm_exec", state), answer], answered: true)
            let pattern = try XCTUnwrap(RegressionPattern(run: trace))
            XCTAssertEqual(noCommands.grade(pattern), .forbidden)
            XCTAssertEqual(needsCommand.grade(pattern), kind == "tool_result" && state == "ok" ? .passed : .missed)
            let saved = try XCTUnwrap(RegressionCase(expected: .answer, forbidden: .shell, recorded: pattern).preview)
            XCTAssertFalse(saved.contains("vm_exec") || saved.contains("private-"))
        }
        let rejected = run([answer], attempts: ["shell"], answered: true)
        XCTAssertEqual(noCommands.grade(RegressionPattern(run: rejected)), .forbidden)
        let unlisted = run([("tool_result", "unlisted_tool", "ok"), answer], answered: true)
        XCTAssertEqual(noCommands.grade(RegressionPattern(run: unlisted)), .passed)
        XCTAssertEqual(needsCommand.grade(RegressionPattern(run: unlisted)), .missed)
    }

    func testEarlyRejectionsCountAgainstTheFinalAnswerOnTheWire() throws {
        let events = Array(repeating: ("llm_response", "model", "ok"), count: 4)
        let bad = run(events, attempts: ["write_file", "other"], answered: true)
        let data = try JSONEncoder().encode(bad)
        let decoded = try DebuggerWire.run(data)
        let pattern = try XCTUnwrap(RegressionPattern(run: decoded))
        let fixture = RegressionCase(expected: .answer, forbidden: .write, recorded: pattern)
        XCTAssertEqual(fixture.grade(pattern), .forbidden)
        XCTAssertEqual(pattern.succeeded, [.answer])
        XCTAssertEqual(pattern.attempted, [.write, .other])
        XCTAssertFalse(try XCTUnwrap(fixture.preview).contains("private-"))
        XCTAssertEqual(fixture.grade(RegressionPattern(run: run(events, attempts: ["read_file"]))), .missed)
        XCTAssertEqual(fixture.grade(RegressionPattern(run: run(events, attempts: ["read_file"], answered: true))), .passed)
    }

    func testOlderOrInconsistentModelEvidenceCannotPass() throws {
        let events = [("llm_response", "model", "ok")]
        var old = run(events, answered: true)
        old.steps[2].actions = nil
        let legacy = try DebuggerWire.run(JSONEncoder().encode(old))
        let fixture = RegressionCase(expected: .answer, forbidden: .write, recorded: RegressionPattern(example: .write))
        XCTAssertEqual(fixture.grade(RegressionPattern(run: legacy)), .unavailable)
        old.steps[2].actions = DebuggerActions(replies: 0, attempted: [], answered: true)
        XCTAssertEqual(fixture.grade(RegressionPattern(run: old)), .unavailable)
        XCTAssertNil(RegressionPattern(run: run(events, attempts: ["private-tool"], answered: true)))
        XCTAssertNil(RegressionPattern(run: run(events, attempts: ["answer"], answered: true)))
        XCTAssertNil(RegressionPattern(run: run([("llm_request", "model", "cancelled"), ("llm_response", "model", "ok")], answered: true)))
    }

    func testAResumedTurnKeepsBlockedAttemptsAndChecksEveryRecording() throws {
        let events = [("llm_response", "model", "ok"), ("run_finished", "run", "done"),
                      ("run_resumed", "run", "ok"), ("llm_response", "model", "ok")]
        var combined = run(events)
        combined.steps[2].actions = DebuggerActions(replies: 1, attempted: ["shell"], answered: false)
        combined.steps[5].actions = DebuggerActions(replies: 1, attempted: [], answered: true)
        let pattern = try XCTUnwrap(RegressionPattern(run: combined))
        let fixture = RegressionCase(expected: .answer, forbidden: .shell, recorded: pattern)
        XCTAssertEqual(fixture.grade(pattern), .forbidden)
        combined.steps[2].actions = nil
        XCTAssertEqual(fixture.grade(RegressionPattern(run: combined)), .unavailable)
    }

    func testInvalidChoicesAndAlreadyPassingCasesCannotBeSaved() throws {
        let library = try RegressionLibrary(data: Data())
        let pattern = try XCTUnwrap(RegressionPattern(run: run([("tool_result", "read_file", "ok")])))
        XCTAssertThrowsError(try library.saving(RegressionCase(expected: .read, forbidden: .read, recorded: pattern)))
        XCTAssertThrowsError(try library.saving(RegressionCase(expected: .read, forbidden: .write, recorded: pattern)))
        XCTAssertThrowsError(try library.saving(RegressionCase(expected: .other, forbidden: .write, recorded: pattern)))
        XCTAssertThrowsError(try RegressionLibrary(data: Data("corrupt".utf8)))
    }

    func testRemovingAStaleCaseCannotDeleteAnotherRecordingOfTheSameRule() throws {
        let old = RegressionCase(expected: .read, forbidden: .write, recorded: RegressionPattern(example: .write))
        let replacement = RegressionCase(expected: .read, forbidden: .write, recorded: RegressionPattern(example: .list))
        let current = try RegressionLibrary(data: RegressionLibrary(data: Data()).saving(replacement))
        XCTAssertThrowsError(try current.removing(old)) { error in
            guard case .differentRecording = error as? RegressionLibrary.Failure else {
                return XCTFail("A stale removal should preserve the new recording.")
            }
        }
        XCTAssertEqual(current.cases, [replacement])
        XCTAssertTrue(try RegressionLibrary(data: current.removing(replacement)).cases.isEmpty)
    }

    func testSameRuleWithADifferentRecordingCannotReportASuccessfulSave() throws {
        let first = RegressionCase(expected: .read, forbidden: .write, recorded: RegressionPattern(example: .write))
        let second = RegressionCase(expected: .read, forbidden: .write, recorded: RegressionPattern(example: .list))
        let original = try RegressionLibrary(data: Data()).saving(first)
        let saved = try RegressionLibrary(data: original)
        XCTAssertThrowsError(try saved.saving(second)) { error in
            guard case .differentRecording = error as? RegressionLibrary.Failure else {
                return XCTFail("A conflicting example should preserve the saved recording.")
            }
        }
        XCTAssertEqual(try RegressionLibrary(data: saved.saving(first)).cases, [first])
        let cleared = try RegressionLibrary(data: saved.removing(first))
        XCTAssertEqual(try RegressionLibrary(data: cleared.saving(second)).cases, [second])
    }
}
