import Foundation
import Observation
import HeronCore

@MainActor @Observable
public final class IntelligenceStore {
    public private(set) var projects: [IntelligenceProject] = []
    public private(set) var context: [ProjectContextEntry] = []
    public private(set) var executions: [IntelligenceExecution] = []
    public private(set) var detail: IntelligenceExecutionDetail? { didSet { generation += 1 } }
    public private(set) var error: String?
    public private(set) var notice: String?
    public private(set) var busy = false
    /// Set after `pollFailureLimit` polls in a row fail, and cleared by the next poll that works.
    public private(set) var pollWarning: String?
    public static let pollFailureLimit = 3
    private var generation = 0
    private var pollFailures = 0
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
    /// False when the action failed, or did not start because another one is still going.
    @discardableResult
    private func perform(_ action: () async throws -> Void) async -> Bool {
        guard !busy else { return false }
        busy = true; error = nil; generation += 1
        defer { busy = false }
        do { try await action(); return true } catch { self.error = error.localizedDescription; return false }
    }
    public func load() async {
        await perform {
            projects = try await fetch(.projects, as: Projects.self).projects
            executions = try await fetch(.executions(selectedProject), as: Executions.self).executions
        }
    }
    @discardableResult
    public func saveProject(id: Int? = nil, name: String, summary: String, archived: Bool = false) async -> Int? {
        var saved: Int?
        await perform {
            saved = try await fetch(.saveProject(id, name: name, summary: summary, archived: archived), as: IntelligenceProject.self).id
            projects = try await fetch(.projects, as: Projects.self).projects
        }
        return saved
    }
    public func loadContext(project: Int) async {
        await perform { context = try await fetch(.context(project), as: Entries.self).entries }
    }
    /// True once the entry is saved, so the caller knows it may clear its field.
    @discardableResult
    public func addContext(project: Int, kind: ProjectContextEntry.Kind, content: String, source: String?) async -> Bool {
        var saved = false
        await perform {
            _ = try await client.intelligence(.addContext(project, kind: kind, content: content, source: source))
            saved = true
            context = try await fetch(.context(project), as: Entries.self).entries
        }
        return saved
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
    /// The poll: it neither takes the busy flag nor clears the error, so it cannot drop an owner's click
    /// or wipe a message they are reading. A result that lands after an action started is dropped,
    /// because it was read before the action and would put old data back.
    public func refreshExecution(id: String) async {
        let started = generation
        do {
            let fresh = try await fetch(.execution(id), as: IntelligenceExecutionDetail.self)
            guard generation == started, detail?.execution.id == id else { return }
            pollFailures = 0; pollWarning = nil
            detail = fresh
        } catch {
            guard generation == started else { return }
            pollFailures += 1
            if pollFailures >= Self.pollFailureLimit {
                pollWarning = "Heron can't refresh this plan right now. What you see may be out of date."
            }
        }
    }
    /// The execution the sheet should keep refreshing, or nil once nothing more can change by itself.
    public var liveExecutionID: String? {
        guard let execution = detail?.execution, execution.phase.isLive else { return nil }
        return execution.id
    }
    public func executionAction(_ request: IntelligenceRequest) async {
        await perform { detail = try await fetch(request) }
    }
    public struct Drafting: Equatable, Sendable {
        public let task: Int
        public let message: String
        fileprivate let known: Set<String>
    }
    /// Set while a slow model proposal is still being written by the core. The draft is stored on the core's
    /// side, so it appears in the task's executions whether or not this sheet stays open.
    public private(set) var drafting: Drafting?
    private var draftingToken = 0

    public func propose(task: Int, instruction: String) async {
        await perform {
            stopDrafting()
            let before = try await fetch(.taskExecutions(task), as: Executions.self).executions.map(\.id)
            let answer = try await client.intelligence(.proposePlan(task, project: selectedProject, instruction: instruction))
            switch try PlanProposalOutcome.decode(answer) {
            case .draft(let execution):
                try await show(execution.id)
            case let .drafting(task, message):
                let text = message.isEmpty || message.hasPrefix("The plan is still") ? "Still drafting the plan…" : message
                drafting = Drafting(task: task, message: text, known: Set(before))
            }
        }
    }
    private func show(_ id: String) async throws {
        detail = try await fetch(.execution(id))
        executions = try await fetch(.executions(selectedProject), as: Executions.self).executions
    }
    /// Polls the core for the draft of a slow proposal until it appears, `attempts` runs out, or the sheet
    /// calls `stopDrafting`. A poll that was in flight when that happened is dropped.
    public func pollDrafting(every interval: Duration = .seconds(3), attempts: Int = 100) async {
        guard let started = drafting else { return }
        let token = draftingToken
        for _ in 0..<attempts {
            try? await Task.sleep(for: interval)
            guard !Task.isCancelled, token == draftingToken else { return }
            let found = try? await fetch(.taskExecutions(started.task), as: Executions.self).executions
                .first { !started.known.contains($0.id) }
            guard token == draftingToken else { return }
            if let found {
                do { try await show(found.id); error = nil } catch { self.error = error.localizedDescription }
                drafting = nil
                return
            }
        }
        guard token == draftingToken else { return }
        drafting = nil
        error = "The plan is taking longer than expected. It will appear in this task's plans when it is ready."
    }
    public func stopDrafting() {
        draftingToken += 1
        drafting = nil
    }
    public func createDraft(task: Int, body: IntelligenceJSON) async {
        await perform {
            let execution = try await fetch(.createPlan(task, body), as: IntelligenceExecution.self)
            try await show(execution.id)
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
