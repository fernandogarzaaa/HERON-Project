import Foundation

public enum IntelligenceRequest: Sendable {
    case projects, saveProject(Int?, name: String, summary: String, archived: Bool)
    case context(Int), addContext(Int, kind: ProjectContextEntry.Kind, content: String, source: String?)
    case deleteContext(Int, Int)
    case newSession(Int?), sessionProject(String), bindProject(String, Int?)
    case explanation(Int), executions(Int?), taskExecutions(Int), execution(String)
    case proposePlan(Int, project: Int?, instruction: String)
    case createPlan(Int, IntelligenceJSON), editPlan(String, IntelligenceJSON)
    case start(String), resume(String), cancel(String), confirm(String, String), reconcile(String, String)
    case saveRecipe(String, name: String, description: String, when: String)
    case triggers, createTrigger(name: String, kind: String, pattern: String, prompt: String)

    var wire: (method: String, path: String, body: IntelligenceJSON?) {
        func segment(_ s: String) -> String { s.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "" }
        func object(_ fields: [String: IntelligenceJSON]) -> IntelligenceJSON { .object(fields) }
        func optional(_ id: Int?) -> IntelligenceJSON { id.map { .number(Double($0)) } ?? .null }
        switch self {
        case .projects: return ("GET", "/projects", nil)
        case let .saveProject(id, name, summary, archived): return ("POST", id.map { "/projects/\($0)" } ?? "/projects", object(["name": .string(name), "summary": .string(summary), "archived": .bool(archived)]))
        case .context(let id): return ("GET", "/projects/\(id)/context", nil)
        case let .addContext(id, kind, content, source): return ("POST", "/projects/\(id)/context", object(["kind": .string(kind.rawValue), "content": .string(content), "source_ref": source.map(IntelligenceJSON.string) ?? .null, "provenance": .string("owner")]))
        case let .deleteContext(project, entry): return ("DELETE", "/projects/\(project)/context/\(entry)", nil)
        case .newSession(let project): return ("POST", "/sessions", object(["project_id": optional(project)]))
        case .sessionProject(let id): return ("GET", "/sessions/\(segment(id))/project", nil)
        case let .bindProject(session, project): return ("POST", "/sessions/\(segment(session))/project", object(["project_id": optional(project)]))
        case .explanation(let id): return ("GET", "/memories/\(id)/explanation", nil)
        case .executions, .taskExecutions: return ("GET", "/executions", nil)
        case .execution(let id): return ("GET", "/executions/\(segment(id))", nil)
        case let .proposePlan(task, project, instruction): return ("POST", "/tasks/\(task)/plan", object(["project_id": optional(project), "instruction": .string(instruction)]))
        case let .createPlan(task, body): return ("POST", "/tasks/\(task)/plan", body)
        case let .editPlan(id, body): return ("POST", "/executions/\(segment(id))/plan", body)
        case .start(let id): return ("POST", "/executions/\(segment(id))/start", object([:]))
        case .resume(let id): return ("POST", "/executions/\(segment(id))/resume", object([:]))
        case .cancel(let id): return ("POST", "/executions/\(segment(id))/cancel", object([:]))
        case let .confirm(id, criterion): return ("POST", "/executions/\(segment(id))/confirm-criterion", object(["criterion_id": .string(criterion)]))
        case let .reconcile(id, address): return ("POST", "/executions/\(segment(id))/reconcile", object(["address": .string(address), "action": .string("retry"), "acknowledge_duplicate_risk": .bool(true)]))
        case let .saveRecipe(id, name, description, when): return ("POST", "/executions/\(segment(id))/save-recipe", object(["name": .string(name), "description": .string(description), "when": .string(when)]))
        case .triggers: return ("GET", "/triggers", nil)
        case let .createTrigger(name, kind, pattern, prompt): return ("POST", "/triggers", object(["name": .string(name), "kind": .string(kind), "pattern": .string(pattern), "prompt": .string(prompt), "workflow": .null]))
        }
    }
}

extension CoreClientProtocol {
    public func intelligence(_ request: IntelligenceRequest) async throws -> Data {
        throw CoreError.failed("This client does not support project and execution controls.")
    }
}
