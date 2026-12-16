import Foundation
import Observation
import HeronCore

@MainActor @Observable
public final class IntelligenceStore {
    public private(set) var projects: [IntelligenceProject] = []
    public private(set) var context: [ProjectContextEntry] = []
    public private(set) var executions: [IntelligenceExecution] = []
    public private(set) var detail: IntelligenceExecutionDetail?
    public private(set) var error: String?
    public private(set) var notice: String?
    public private(set) var busy = false
    public var selectedProject: Int?
    private let client: any CoreClientProtocol
    public init(client: any CoreClientProtocol) { self.client = client }

    private struct Projects: Decodable { let projects: [IntelligenceProject] }
    private struct Entries: Decodable { let entries: [ProjectContextEntry] }
    private struct Executions: Decodable { let executions: [IntelligenceExecution] }
    private struct NewSession: Decodable { let id: String }
    private struct Binding: Decodable { let project_id: Int? }

    private func fetch<T: Decodable>(_ request: IntelligenceRequest, as: T.Type = T.self) async throws -> T {
        try JSONDecoder().decode(T.self, from: await client.intelligence(request))
    }
    private func perform(_ action: () async throws -> Void) async {
        guard !busy else { return }
        busy = true; error = nil
        defer { busy = false }
        do { try await action() } catch { self.error = error.localizedDescription }
    }
    public func load() async {
        await perform {
            projects = try await fetch(.projects, as: Projects.self).projects
            executions = try await fetch(.executions(selectedProject), as: Executions.self).executions
        }
    }
    public func saveProject(id: Int? = nil, name: String, summary: String, archived: Bool = false) async {
        await perform {
            let project = try await fetch(.saveProject(id, name: name, summary: summary, archived: archived), as: IntelligenceProject.self)
            selectedProject = project.id
            projects = try await fetch(.projects, as: Projects.self).projects
        }
    }
    public func loadContext(project: Int) async {
        await perform { context = try await fetch(.context(project), as: Entries.self).entries }
    }
    public func addContext(project: Int, kind: ProjectContextEntry.Kind, content: String, source: String?) async {
        await perform {
            _ = try await client.intelligence(.addContext(project, kind: kind, content: content, source: source))
            context = try await fetch(.context(project), as: Entries.self).entries
        }
    }
    public func deleteContext(project: Int, entry: Int) async {
        await perform {
            _ = try await client.intelligence(.deleteContext(project, entry))
            context = try await fetch(.context(project), as: Entries.self).entries
        }
    }
    public func newConversation(project: Int?) async throws -> String {
        let session = try await fetch(.newSession, as: NewSession.self)
        _ = try await client.intelligence(.bindProject(session.id, project))
        return session.id
    }
    public func conversationProject(session: String) async throws -> Int? {
        try await fetch(.sessionProject(session), as: Binding.self).project_id
    }
    public func openExecution(id: String) async {
        await perform { detail = try await fetch(.execution(id)) }
    }
    public func executionAction(_ request: IntelligenceRequest) async {
        await perform { detail = try await fetch(request) }
    }
    public func propose(task: Int, instruction: String) async {
        await createExecution(.proposePlan(task, project: selectedProject, instruction: instruction))
    }
    public func createDraft(task: Int, body: IntelligenceJSON) async {
        await createExecution(.createPlan(task, body))
    }
    private func createExecution(_ request: IntelligenceRequest) async {
        await perform {
            let execution = try await fetch(request, as: IntelligenceExecution.self)
            detail = try await fetch(.execution(execution.id))
            executions = try await fetch(.executions(selectedProject), as: Executions.self).executions
        }
    }
    public func editDraft(id: String, body: IntelligenceJSON) async {
        await executionAction(.editPlan(id, body))
    }
    public func editDraftJSON(id: String, text: String) async {
        do { await editDraft(id: id, body: try JSONDecoder().decode(IntelligenceJSON.self, from: Data(text.utf8))) }
        catch { self.error = "Invalid draft JSON: \(error.localizedDescription)" }
    }
    /// The recipe document the core exported. It is not saved anywhere: the owner takes it to
    /// Recipes, where preview, dry run and import (off, with no grants) are the only way in.
    public private(set) var exportedRecipe: String?
    public func saveRecipe(id: String, name: String, description: String, when: String) async {
        await perform {
            let data = try await client.intelligence(.saveRecipe(id, name: name, description: description, when: when))
            let document = try JSONDecoder().decode(IntelligenceJSON.self, from: data)["recipe"]
            exportedRecipe = document.formatted
            notice = "Recipe document created, not saved. Paste it into Recipes to preview, dry run and import it."
        }
    }
}
