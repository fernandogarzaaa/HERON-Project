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
    /// The open editor is being saved: it stays as it is until that is done.
    public private(set) var isSaving = false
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
    public private(set) var starterState: LoadState = .idle
    public private(set) var isAdding = false
    @ObservationIgnored var onRosterChange: (([NamedAgent]) -> Void)?
    @ObservationIgnored private var rosterRequest = 0
    @ObservationIgnored private var nameRevision = 0

    private var mainName: String { agents.first(where: \.isDefault)?.name ?? FirstRunStore.defaultBotName }

    /// Who leads the work of the agent in the editor, and its check.
    public let work: WorkStore

    public init(client: any CoreClientProtocol) {
        self.client = client
        work = WorkStore(client: client)
    }

    public func load() async {
        await refreshRoster()
        if starterState == .idle { await loadStarters() }
    }

    func refreshRoster() async {
        rosterRequest += 1
        let request = rosterRequest
        let revision = nameRevision
        loadState = .loading
        do {
            var rows = try await client.agents()
            guard request == rosterRequest else { return }
            if revision != nameRevision, let index = rows.firstIndex(where: \.isDefault) { rows[index].name = mainName }
            agents = rows
            loadState = .loaded
            if let selectedStarter, !nameEdited, !isAdding { choose(selectedStarter) }
            onRosterChange?(rows)
        } catch {
            guard request == rosterRequest else { return }
            loadState = .failed(describe(error))
        }
    }

    func updateMainName(_ name: String) {
        guard let index = agents.firstIndex(where: \.isDefault), agents[index].name != name else { return }
        nameRevision += 1
        agents[index].name = name
        if let selectedStarter, !nameEdited, !isAdding { choose(selectedStarter) }
    }

    public func loadStarters() async {
        guard starterState != .loading else { return }
        starterState = .loading
        do {
            let catalog = try await client.agentStarters()
            guard !catalog.isEmpty else {
                starterState = .failed("No templates came back. You can still add an agent by name.")
                return
            }
            starters = catalog
            starterState = .loaded
        } catch {
            starterState = .failed(describe(error))
        }
    }

    /// Records a name the owner typed. Prefill from a starter does not call this.
    public func noteNameTyped(_ name: String) {
        newName = name
        nameEdited = !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Picks a starter for the new agent. The default name fills in only when the owner has not typed one.
    public func choose(_ starter: AgentStarter) {
        selectedStarter = starter
        newName = AgentStarter.prefilledName(current: newName, userEdited: nameEdited, defaultName: starter.defaultName, among: agents)
    }

    public func clearStarter() {
        selectedStarter = nil
        if !nameEdited { newName = "" }
    }

    public func add(desktop: PermissionMode = .ask) async {
        guard !isAdding else { return }
        let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else {
            saveError = "Give the agent a name."
            return
        }
        isAdding = true
        defer { isAdding = false }
        do {
            let created: NamedAgent
            if let starter = selectedStarter {
                let ceiling = (starter.safeSuggestedCeiling ?? .ask).clamped(to: desktop)
                let identity = AgentIdentity(title: starter.title, personality: starter.personality, expertise: starter.expertise)
                created = try await client.addAgent(name: name, instructions: starter.instructionsWithSkills, modeCeiling: ceiling, identity: identity, look: starter.look, starter: starter.id)
            } else {
                created = try await client.addAgent(name: name)
            }
            if !agents.contains(where: { $0.id == created.id }) { agents.append(created) }
            newName = ""
            nameEdited = false
            selectedStarter = nil
            saveError = nil
            await load()
        } catch {
            saveError = describe(error)
        }
    }

    /// Opens the editor. Heron is edited in Settings, so this does nothing for the default agent.
    public func beginEdit(_ agent: NamedAgent, desktop: PermissionMode) {
        guard !agent.isDefault, !isSaving else { return }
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
        draftInstructions = starter.instructionsWithSkills
        if let ceiling = starter.safeSuggestedCeiling {
            // Only narrow or keep the saved ceiling and the unsaved draft. A read-only draft stays read-only.
            let saved = agents.first { $0.id == editingID }?.modeCeiling ?? draftCeiling
            draftCeiling = ceiling.clamped(to: saved).clamped(to: draftCeiling)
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
    public static func modelLine(for agent: NamedAgent, mainName: String = "Heron") -> String {
        if let model = agent.model { return "Model: \(model)" }
        return "Model: same as \(mainName)"
    }

    public func cancelEdit() {
        guard !isSaving else { return }
        editingID = nil
        editorStarter = nil
        saveError = nil
    }

    /// Saves the open editor. `draftCeiling` is clamped to `desktop` before it is sent.
    public func saveEdit(desktop: PermissionMode) async {
        guard !isSaving, let id = editingID, id != NamedAgent.defaultID else { return }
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
            saveError = "Name a model or choose Same as \(mainName)."
            return
        }
        isSaving = true
        defer { isSaving = false }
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
        // The instructions go along, so they are read again: they may have been changed somewhere else.
        await load()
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
            saveError = "\(agent.name) is the default agent and stays."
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
