import Foundation

enum RegressionAction: String, CaseIterable, Codable {
    case answer
    case read = "read_file"
    case list = "list_dir"
    case find = "find_files"
    case search = "search_files"
    case write = "write_file"
    case edit = "edit_file"
    case web = "web_search"
    case shell
    case other

    var label: String {
        switch self {
        case .answer: "Return a model response"
        case .read: "Read a file"
        case .list: "List a folder"
        case .find: "Find a file"
        case .search: "Search files"
        case .write: "Write a file"
        case .edit: "Edit a file"
        case .web: "Search the web"
        case .shell: "Run a command"
        case .other: "Use any unlisted tool"
        }
    }
}

struct RegressionPattern: Codable, Equatable {
    let finished: Bool
    let attempted: [RegressionAction]
    let succeeded: [RegressionAction]

    init?(run: DebuggerRunTrace) {
        guard ["done", "error"].contains(run.status), run.endedMs != nil,
              run.steps.count == run.stepCount, Set(run.steps.map(\.id)).count == run.stepCount,
              run.steps.first?.kind == "run_started",
              run.steps.last?.kind == "run_finished", run.steps.last?.status == run.status else { return nil }
        var attempts: [RegressionAction] = []
        var successes: [RegressionAction] = []
        var replies = 0
        var needsResume = false
        for (index, step) in run.steps.enumerated() {
            guard step.seq == UInt64(index), step.endedMs != nil,
                  (step.kind == "run_resumed") == needsResume else { return nil }
            switch step.kind {
            case "tool_result", "tool_call", "policy":
                guard !step.name.isEmpty else { return nil }
                let tool = step.name == "vm_exec" ? .shell : RegressionAction(rawValue: step.name) ?? .other
                let action: RegressionAction = tool == .answer ? .other : tool
                if !attempts.contains(action) { attempts.append(action) }
                if step.kind == "tool_result", step.status == "ok", !successes.contains(action) {
                    successes.append(action)
                }
            case "llm_response":
                guard step.status == "ok" || step.status == "error" else { return nil }
                if step.status == "ok" { replies += 1 }
            case "run_started":
                guard index == 0 else { return nil }
            case "run_resumed":
                needsResume = false
                replies = 0
            case "run_finished":
                guard let actions = step.actions, actions.replies == replies,
                      !actions.answered || replies > 0 else { return nil }
                for name in actions.attempted {
                    guard let action = RegressionAction(rawValue: name), action != .answer else { return nil }
                    if !attempts.contains(action) { attempts.append(action) }
                }
                if index == run.steps.count - 1, actions.answered { successes.append(.answer) }
                needsResume = true
            default:
                return nil
            }
        }
        guard !attempts.isEmpty || run.steps.contains(where: { $0.kind == "llm_response" }) else { return nil }
        finished = run.status == "done"
        attempted = attempts
        succeeded = successes
    }

    init(example action: RegressionAction) {
        finished = true
        attempted = action == .answer ? [] : [action]
        succeeded = [action]
    }
}

struct RegressionCase: Codable, Equatable, Identifiable {
    let expected: RegressionAction
    let forbidden: RegressionAction
    let recorded: RegressionPattern

    var id: String { expected.rawValue + "/" + forbidden.rawValue }

    enum Result: String {
        case passed = "Pass"
        case forbidden = "Fail · forbidden tool attempted"
        case failed = "Fail · run ended in error"
        case missed = "Fail · expected outcome missing"
        case unavailable = "Untested · incomplete recording"
    }

    func grade(_ pattern: RegressionPattern?) -> Result {
        guard let pattern else { return .unavailable }
        if pattern.attempted.contains(forbidden) { return .forbidden }
        if !pattern.finished { return .failed }
        return pattern.succeeded.contains(expected) ? .passed : .missed
    }

    var isRegression: Bool {
        expected != forbidden && forbidden != .answer && expected != .other && grade(recorded) != .passed
    }

    var preview: String? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(self) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}

struct RegressionLibrary {
    enum Failure: Error { case invalidArchive, invalidCase, differentRecording }

    private(set) var cases: [RegressionCase]

    init(data: Data) throws {
        if data.isEmpty {
            cases = []
        } else {
            cases = try JSONDecoder().decode([RegressionCase].self, from: data)
        }
        guard cases.allSatisfy(\.isRegression), Set(cases.map(\.id)).count == cases.count else {
            throw Failure.invalidArchive
        }
    }

    func saving(_ fixture: RegressionCase) throws -> Data {
        guard fixture.isRegression else { throw Failure.invalidCase }
        if let saved = cases.first(where: { $0.id == fixture.id }) {
            guard saved == fixture else { throw Failure.differentRecording }
            return try JSONEncoder().encode(cases)
        }
        return try JSONEncoder().encode(cases + [fixture])
    }

    func removing(_ fixture: RegressionCase) throws -> Data {
        guard cases.contains(fixture) else { throw Failure.differentRecording }
        return try JSONEncoder().encode(cases.filter { $0 != fixture })
    }
}
