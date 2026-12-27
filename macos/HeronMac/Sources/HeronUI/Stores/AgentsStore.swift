import Foundation
import Observation
import HeronCore

/// The Agents screen: list, add, edit instructions and the permission ceiling, archive.
/// Heron is always listed and cannot be archived. A ceiling is saved no higher than the desktop mode.
@MainActor
@Observable
public final class AgentsStore {
    public let client: any CoreClientProtocol
    public private(set) var agents: [NamedAgent] = []
    public private(set) var loadState: LoadState = .idle
    /// The agents that are talking or listening now.
    public private(set) var voices: [String: AgentVoiceState] = [:]
    public var newName = ""
    /// True once the owner typed a name of their own, so picking another starter leaves it.
    public private(set) var nameEdited = false
    /// The starter chosen for the agent about to be added. Nil is a blank agent.
    public private(set) var selectedStarter: AgentStarter?
    /// The starter last applied in the editor, for the compact preview.
    public private(set) var editorStarter: AgentStarter?
    public var saveError: String?
    public var editingID: String?
    public var draftInstructions = ""
    public var draftCeiling: PermissionMode = .ask
    public var draftVoice: AgentVoice = .kokoroDefault
    /// False is "Same as Heron". True runs the agent on `draftModel`.
    public var draftOwnModel = false
    public var draftModel = ""
    /// The model account it runs on. Empty is the provider Heron is set to.
    public var draftAccount = ""
    public var draftTitle = ""
    public var draftPersonality = ""
    /// What it is good at, with commas between.
    public var draftExpertise = ""
    public private(set) var starters: [AgentStarter] = []

    /// Who leads the work of the agent in the editor, and its check.
    public let work: WorkStore

    public init(client: any CoreClientProtocol) {
        self.client = client
        work = WorkStore(client: client)
    }

    public func load() async {
        loadState = .loading
        do {
            agents = try await client.agents()
            loadState = .loaded
            if starters.isEmpty { starters = (try? await client.agentStarters()) ?? [] }
        } catch {
            loadState = .failed(describe(error))
        }
    }

    /// Records a name the owner typed. Prefill from a starter does not call this.
    public func noteNameTyped(_ name: String) {
        newName = name
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            nameEdited = false
        } else if trimmed != selectedStarter?.defaultName {
            nameEdited = true
        }
    }

    /// Picks a starter for the new agent. The default name fills in only when the owner has not typed one.
    public func choose(_ starter: AgentStarter) {
        selectedStarter = starter
        newName = AgentStarter.prefilledName(current: newName, userEdited: nameEdited, defaultName: starter.defaultName)
    }

    public func clearStarter() {
        selectedStarter = nil
        if !nameEdited { newName = "" }
    }

    public func add(desktop: PermissionMode = .ask) async {
        let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else {
            saveError = "Give the agent a name."
            return
        }
        do {
            let created = try await client.addAgent(name: name)
            do {
                if let starter = selectedStarter {
                    try await apply(starter, to: created, desktop: desktop)
                }
                newName = ""
                nameEdited = false
                selectedStarter = nil
                saveError = nil
            } catch {
                // The agent already exists. Keep the list in step even if the template could not be applied.
                newName = ""
                nameEdited = false
                selectedStarter = nil
                saveError = describe(error)
            }
            await load()
        } catch {
            saveError = describe(error)
        }
    }

    /// Writes the starter's identity, instructions, look and a safe ceiling. Suggested apps stay unconnected.
    private func apply(_ starter: AgentStarter, to agent: NamedAgent, desktop: PermissionMode) async throws {
        let ceiling = (starter.safeSuggestedCeiling ?? .ask).clamped(to: desktop)
        let identity = AgentIdentity(title: starter.title, personality: starter.personality, expertise: starter.expertise)
        _ = try await client.editAgent(id: agent.id, instructions: starter.instructions, ceiling: ceiling, voice: nil, model: nil, account: nil, identity: identity)
        if let look = starter.look {
            _ = try await client.office(.wear(agent: agent.id, look))
        }
    }

    /// Opens the editor. Heron is edited in Settings, so this does nothing for the default agent.
    public func beginEdit(_ agent: NamedAgent, desktop: PermissionMode) {
        guard !agent.isDefault else { return }
        editingID = agent.id
        draftInstructions = agent.instructions
        draftCeiling = agent.modeCeiling.clamped(to: desktop)
        draftVoice = VoiceCatalog.normalized(agent.voice)
        draftOwnModel = agent.model != nil
        draftModel = agent.model ?? ""
        draftAccount = agent.account ?? ""
        draftTitle = agent.identity.title
        draftPersonality = agent.identity.personality
        draftExpertise = agent.identity.expertise.joined(separator: ", ")
        editorStarter = nil
        saveError = nil
    }

    /// Fills the open editor from a ready-made identity. Nothing is saved until the owner saves.
    public func start(from starter: AgentStarter) {
        editorStarter = starter
        draftTitle = starter.title
        draftPersonality = starter.personality
        draftExpertise = starter.expertise.joined(separator: ", ")
        draftInstructions = starter.instructions
        if let ceiling = starter.safeSuggestedCeiling {
            // Only narrow or keep the ceiling the agent already has. A read-only agent stays read-only.
            let current = agents.first { $0.id == editingID }?.modeCeiling ?? draftCeiling
            draftCeiling = ceiling.clamped(to: current)
        }
    }

    private var draftIdentity: AgentIdentity {
        let skills = draftExpertise.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        return AgentIdentity(title: draftTitle.trimmingCharacters(in: .whitespacesAndNewlines),
                             personality: draftPersonality.trimmingCharacters(in: .whitespacesAndNewlines), expertise: skills)
    }

    /// `agent_voice`: who is talking or being talked to.
    public func heard(_ agent: String, _ state: AgentVoiceState) {
        voices[agent] = state == .idle ? nil : state
    }

    /// What the agent's model takes, in words. nil when the core doesn't say.
    public static func sensesLine(for agent: NamedAgent) -> String? {
        guard let senses = agent.senses else { return nil }
        let sees = switch senses.see {
        case .yes: "Sees pictures"
        case .no: "Can't see pictures"
        case .maybe: "May see pictures"
        }
        return senses.hear == .yes ? "\(sees) and hears recordings" : "\(sees), reads what recordings say"
    }

    /// The model line the list shows for one agent.
    public static func modelLine(for agent: NamedAgent) -> String {
        "Model: \(agent.model ?? "same as Heron")"
    }

    public func cancelEdit() {
        editingID = nil
        editorStarter = nil
        saveError = nil
    }

    /// Saves the open editor. `draftCeiling` is clamped to `desktop` before it is sent.
    public func saveEdit(desktop: PermissionMode) async {
        guard let id = editingID, id != NamedAgent.defaultID else { return }
        let ceiling = draftCeiling.clamped(to: desktop)
        draftCeiling = ceiling
        guard VoiceCatalog.isAllowed(draftVoice) else {
            saveError = draftVoice.voiceID == "owner"
                ? "Record your own voice before an agent can use it."
                : "That voice isn't available. Kokoro's af_heart is the default. Pocket is optional."
            return
        }
        let model = draftOwnModel ? draftModel.trimmingCharacters(in: .whitespacesAndNewlines) : ""
        if draftOwnModel, model.isEmpty {
            saveError = "Name a model, or choose Same as Heron."
            return
        }
        do {
            _ = try await client.editAgent(id: id, instructions: draftInstructions, ceiling: ceiling, voice: draftVoice, model: model, account: draftAccount, identity: draftIdentity)
            // After the account: which harness fits depends on it. The editor stays open and shows why it could not.
            guard await work.save() else { return await load() }
            editingID = nil
            editorStarter = nil
            saveError = nil
            await load()
        } catch {
            saveError = describe(error)
        }
    }

    /// Changes only an agent's voice. Returns why it could not.
    func setVoice(_ voice: AgentVoice, of id: String) async -> String? {
        guard let agent = agents.first(where: { $0.id == id }) else { return "That agent is not on this Mac." }
        do {
            _ = try await client.editAgent(id: id, instructions: agent.instructions, ceiling: agent.modeCeiling, voice: voice, model: nil)
            await load()
            return nil
        } catch {
            return describe(error)
        }
    }

    /// Archives one agent. Heron stays, and the list is not changed.
    public func archive(_ agent: NamedAgent) async {
        guard !agent.isDefault else {
            saveError = "Heron is the default agent and stays."
            return
        }
        do {
            try await client.archiveAgent(id: agent.id)
            if editingID == agent.id { editingID = nil }
            saveError = nil
            await load()
        } catch {
            saveError = describe(error)
        }
    }
}
