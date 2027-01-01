import HeronCore
import HeronInspector
import Foundation

struct RunHandoff: Equatable {
    let run: DebuggerRunTrace
    let repository: RepositoryEvidence?
    let parked: [String]?
    let limited: Bool
    let live: [String]?
    var openApprovalIDs: [String] = []

    enum ExportResult: Equatable {
        case saved, cancelled, changed
    }

    func saveRedacted(matching preview: RunHandoff, expected: String, decisions: String, to url: URL?) throws -> ExportResult {
        guard let url, !Task.isCancelled else { return .cancelled }
        guard self == preview else { return .changed }
        guard url.isFileURL else { throw CocoaError(.fileWriteUnsupportedScheme) }
        let contents = note(expected: expected, decisions: decisions, redacted: true)
        try contents.write(to: url, atomically: true, encoding: .utf8)
        return .saved
    }

    static func approvalIdentity(_ item: ParkedApproval) -> String {
        "parked:\(item.id):\(item.card)"
    }

    static func load(_ selected: DebuggerRunTrace, client: any CoreClientProtocol) async throws -> RunHandoff {
        let run = try DebuggerWire.run(await client.debugger(.run(selected.id)))
        guard run.id == selected.id, run.sessionId == selected.sessionId, run.startedMs == selected.startedMs,
              run.approvalSessionId == selected.approvalSessionId,
              originalCommit(in: run) == originalCommit(in: selected) else {
            throw CoreError.failed("The selected run changed.")
        }
        guard !run.sessionId.isEmpty else {
            return RunHandoff(run: run, repository: nil, parked: nil, limited: false, live: nil)
        }
        let repository = try? await client.repositoryEvidence(session: run.sessionId)
        try Task.checkCancellation()
        let parked = try? await client.approvals()
        try Task.checkCancellation()
        let live = try? await client.liveApprovals()
        try Task.checkCancellation()
        let preview = snapshot(run, repository, parked, live)

        func verifyRunAndApprovals() async throws {
            let checkedLive = try? await client.liveApprovals()
            try Task.checkCancellation()
            let checkedParked = try? await client.approvals()
            try Task.checkCancellation()
            guard preview == snapshot(run, repository, checkedParked, checkedLive) else {
                throw CoreError.failed("The pending approvals changed. Refresh before saving.")
            }
            let refreshed = try DebuggerWire.run(await client.debugger(.run(run.id)))
            try Task.checkCancellation()
            guard refreshed == run else {
                throw CoreError.failed("The run changed while gathering evidence. Refresh before saving.")
            }
        }

        try await verifyRunAndApprovals()
        let checkedRepository = try? await client.repositoryEvidence(session: run.sessionId)
        try Task.checkCancellation()
        guard repository == checkedRepository else {
            throw CoreError.failed("The repository evidence changed. Refresh before saving.")
        }
        try await verifyRunAndApprovals()
        return preview
    }

    private static func snapshot(_ run: DebuggerRunTrace, _ repository: RepositoryEvidence?,
                                 _ parked: [ParkedApproval]?, _ live: [ApprovalRequest]?) -> RunHandoff {
        guard let owner = run.approvalSessionId, !owner.isEmpty, owner == owner.trimmingCharacters(in: .whitespacesAndNewlines) else {
            return RunHandoff(run: run, repository: repository, parked: nil, limited: false, live: nil)
        }
        let parkedHere = parked?.filter { $0.sessionID == owner && $0.status == "new" }.sorted { $0.id < $1.id }
        let liveHere = live?.filter { $0.sessionID == owner }.sorted { $0.id < $1.id }
        let parkedIDs = parkedHere?.map(approvalIdentity) ?? []
        let liveIDs = liveHere?.map { "live:\($0.id)" } ?? []
        return RunHandoff(run: run, repository: repository,
                          parked: parkedHere?.map(\.tool),
                          limited: (parked?.count ?? 0) >= 50,
                          live: liveHere?.map(\.tool),
                          openApprovalIDs: parkedIDs + liveIDs)
    }

    private var stepSummary: (completed: [DebuggerStep], interruptedModels: Int, interruptedTools: Int) {
        guard run.steps.count == run.stepCount,
              Set(run.steps.map(\.id)).count == run.stepCount,
              run.steps.enumerated().allSatisfy({ $0.element.seq == UInt64($0.offset) }) else { return ([], 0, 0) }
        let completed = run.steps.filter {
            ["tool_result", "llm_response", "policy"].contains($0.kind) &&
                ["ok", "error", "cancelled"].contains($0.status) && $0.endedMs != nil
        }.sorted { ($0.endedMs ?? 0, $0.seq) < ($1.endedMs ?? 0, $1.seq) }
        func interrupted(_ kind: String) -> Int {
            run.steps.lazy.filter {
                $0.kind == kind && $0.endedMs != nil && ["cancelled", "error"].contains($0.status)
            }.count
        }
        return (completed, interrupted("llm_request"), interrupted("tool_call"))
    }

    private static func originalCommit(in run: DebuggerRunTrace) -> String? {
        guard let start = run.steps.first, start.seq == 0, start.kind == "run_started",
              start.id == "\(run.id):start", start.startedMs == run.startedMs,
              case .object(let input)? = start.input, case .string(let commit)? = input["original_commit"],
              PullEvidence.validObject(commit) else { return nil }
        return commit
    }

    func note(expected: String, decisions: String, redacted: Bool) -> String {
        let required = Set(expected.split(whereSeparator: \.isNewline).map {
            $0.trimmingCharacters(in: .whitespaces)
        }.filter { !$0.isEmpty })
        var lines = ["Run handoff"]
        if !redacted { lines.append("Selected run · \(run.id)") }
        let status = ["running", "done", "error", "cancelled"].first { $0 == run.status } ?? "unknown"
        lines.append("Run status · \(status)")
        let original = Self.originalCommit(in: run)
        let local = repository?.localHead
        let pull = repository?.pull
        let diverged = local != nil && pull != nil && local != pull?.head
        let differentRun = original != nil && pull != nil && original != pull?.head
        func display(_ sha: String) -> String { redacted ? String(sha.prefix(12)) : sha }
        if let original {
            lines.append("Original copy commit · " + display(original))
        } else {
            lines.append("The run's original commit was not recorded.")
        }
        if let local { lines.append("Current copy commit · " + display(local)) }
        if let pull {
            if !redacted { lines.append("Pull request · \(pull.url)") }
            lines.append("Current pull request head · " + display(pull.head))
            if local == nil { lines.append("Local commit unavailable. Checks refer only to the pull request head.") }
            if diverged { lines.append("The commits differ. Pull request checks do not verify the copy.") }
            if differentRun { lines.append("The pull request checks do not cover the run's original commit.") }
        } else {
            if local == nil { lines.append("Current commit unavailable.") }
            lines.append("No verified pull request evidence.")
        }
        if pull != nil { lines.append("Checks cover committed changes only. Local edits are unverified.") }
        let checks = diverged || differentRun ? [] : (pull?.currentChecks ?? [])
        for state in PullEvidence.Check.State.allCases {
            let names = checks.filter { $0.state == state }.map(\.name)
            if !names.isEmpty {
                lines.append("\(state.rawValue.capitalized) · " + (redacted ? String(names.count) : names.joined(separator: ", ")))
            }
        }
        if diverged || differentRun || pull?.hasFullChecks != true {
            lines.append("Suite evidence missing or incomplete. Passes are withheld.")
        }
        if required.isEmpty {
            lines.append("Expected suite list missing. Coverage is unknown.")
        } else {
            let missing = required.subtracting(checks.map(\.name)).sorted()
            lines.append("Missing expected results · " + (redacted || missing.isEmpty ? String(missing.count) : missing.joined(separator: ", ")))
        }
        func describe(_ step: DebuggerStep) -> String {
            let kind = step.kind == "policy" ? "policy check" : step.kind == "tool_result" ? "tool result" : "model response"
            let outcome = step.kind == "policy" ? "recorded" : step.status
            return "#\(step.seq) \(kind) · \(outcome)" + (redacted ? "" : " · \(step.name)")
        }
        let summary = stepSummary
        if summary.interruptedModels > 0 { lines.append("Interrupted model requests · \(summary.interruptedModels)") }
        if summary.interruptedTools > 0 { lines.append("Interrupted tool calls · \(summary.interruptedTools)") }
        let completed = summary.completed
        if let last = completed.last {
            lines.append("Last completed step · " + describe(last))
            if let success = completed.last(where: { $0.status == "ok" && $0.kind != "policy" }), success.id != last.id {
                lines.append("Last successful step · " + describe(success))
            }
        } else {
            lines.append("Last completed step unavailable.")
        }
        lines.append("Open decisions in this session")
        for (label, tools) in [("Waiting now", live), ("Parked", parked)] {
            if let tools {
                lines.append("\(label) · " + (redacted || tools.isEmpty ? String(tools.count) : tools.joined(separator: ", ")))
            } else {
                lines.append("\(label) · unknown")
            }
        }
        if limited { lines.append("The parked approval list reached its limit. More may be waiting.") }
        let notes = decisions.split(whereSeparator: \.isNewline).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        if !notes.isEmpty {
            lines.append("Owner decisions still open · " + (redacted ? String(notes.count) : notes.joined(separator: "\n")))
        }
        return lines.joined(separator: "\n")
    }
}
