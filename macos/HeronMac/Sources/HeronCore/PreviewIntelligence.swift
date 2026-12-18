import Foundation

actor PreviewIntelligence {
    private var projects: [IntelligenceProject] = []
    private var entries: [ProjectContextEntry] = []
    private var bindings: [String: Int] = [:]
    private var nextID = 1
    private func encoded<T: Encodable>(_ value: T) throws -> Data { try JSONEncoder().encode(value) }
    func request(_ request: IntelligenceRequest) throws -> Data {
        let now = Int64(Date().timeIntervalSince1970)
        switch request {
        case .projects: return try encoded(["projects": projects])
        case let .saveProject(id, name, summary, archived):
            guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, name.count <= 120, summary.count <= 4000 else { throw CoreError.failed("Write a project name of at most 120 characters.") }
            if let id {
                guard let index = projects.firstIndex(where: { $0.id == id }) else { throw CoreError.failed("Project not found.") }
                projects[index].name = name; projects[index].summary = summary; projects[index].archived = archived
                projects[index].revision += 1; projects[index].updated_at = now
                return try encoded(projects[index])
            }
            let project = IntelligenceProject(id: nextID, name: name, summary: summary, archived: false, revision: 1, created_at: now, updated_at: now)
            nextID += 1; projects.append(project)
            return try encoded(project)
        case .context(let id): return try encoded(["entries": entries.filter { $0.project_id == id }])
        case let .addContext(id, kind, content, source):
            guard projects.contains(where: { $0.id == id && !$0.archived }) else { throw CoreError.failed("This project is unavailable or archived.") }
            guard !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, content.count <= 8000 else { throw CoreError.failed("Write a context entry of at most 8000 characters.") }
            let entry = ProjectContextEntry(id: nextID, project_id: id, kind: kind, content: content, source_ref: source, provenance: .owner, created_at: now)
            nextID += 1; entries.append(entry); return try encoded(entry)
        case let .deleteContext(project, id):
            entries.removeAll { $0.id == id && $0.project_id == project }
            return try encoded(["ok": true])
        case let .bindProject(session, project):
            if let project, !projects.contains(where: { $0.id == project && !$0.archived }) { throw CoreError.failed("This project is unavailable or archived.") }
            bindings[session] = project
            return try encoded(["project_id": project])
        case .sessionProject(let session): return try encoded(["project_id": bindings[session]])
        case .executions, .taskExecutions: return try encoded(["executions": [IntelligenceExecution]()])
        case .triggers: return try encoded(["triggers": [IntelligenceJSON]()])
        default: throw CoreError.failed("This preview operation has not been implemented. No work was started.")
        }
    }
}
