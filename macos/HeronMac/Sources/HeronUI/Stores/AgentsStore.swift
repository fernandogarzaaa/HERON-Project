import Foundation
import Observation
import HeronCore

/// The Agents screen: list, add, edit instructions and the permission ceiling, archive.
/// Heron is always listed and cannot be archived. A ceiling is saved no higher than the desktop mode.
@MainActor
@Observable
public final class AgentsStore {
    /// A new agent as the add sheet shows it, before it is added. The name is `newName`.
    public struct NewAgentForm: Equatable, Sendable {
        public var title = ""
        public var personality = ""
        public var expertise: [String] = []
        public var instructions = ""
        public var ceiling: PermissionMode = .ask
        public var look: AgentLook?
        /// The ready-made helper it comes from.
        public var starter: String?
        public var note = ""
    }

    /// The parts of a profile that are saved one at a time.
    public enum ProfilePart: Hashable, Sendable { case character, instructions, ceiling, voice }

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
    /// The name in the open profile.
    public var draftName = ""
    /// Nil until a draft, a starter or "Start empty" opens the form.
    public var form: NewAgentForm?
    public private(set) var isFilling = false
    public private(set) var fillError: String?
    /// What saving a part of the open profile said: "Saved", or why not.
    public private(set) var partNotes: [ProfilePart: String] = [:]
    @ObservationIgnored private var filling = 0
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
            if let selectedStarter, !nameEdited, !isAdding { prefillName(selectedStarter) }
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
        if let selectedStarter, !nameEdited, !isAdding { prefillName(selectedStarter) }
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

    /// Picks a starter for the new agent and fills the form with it. The default name fills in only when the owner has not typed one.
    public func choose(_ starter: AgentStarter) {
        filling += 1
        isFilling = false
        fillError = nil
        selectedStarter = starter
        form = NewAgentForm(title: starter.title, personality: starter.personality, expertise: starter.expertise,
                            instructions: starter.instructionsWithSkills, ceiling: starter.safeSuggestedCeiling ?? .ask,
                            look: starter.look, starter: starter.id)
        prefillName(starter)
    }

    private func prefillName(_ starter: AgentStarter) {
        newName = AgentStarter.prefilledName(current: newName, userEdited: nameEdited, defaultName: starter.defaultName, among: agents)
    }

    public func clearStarter() {
        selectedStarter = nil
        form = nil
        if !nameEdited { newName = "" }
    }

    /// An empty form, for an agent written by hand.
    public func startEmpty() {
        filling += 1
        isFilling = false
        fillError = nil
        clearStarter()
        form = NewAgentForm()
    }

    /// Asks the model to fill the form from the owner's words. Nothing is added.
    public func fill(_ words: String) async {
        let words = words.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty else { return }
        filling += 1
        let mine = filling
        isFilling = true
        fillError = nil
        do {
            let draft = try await client.draftAgent(words: words)
            guard mine == filling else { return }
            selectedStarter = nil
            form = NewAgentForm(title: draft.identity.title, personality: draft.identity.personality, expertise: draft.identity.expertise,
                                instructions: draft.instructions, ceiling: PermissionMode(rawValue: draft.modeCeiling) ?? .ask,
                                look: draft.look, starter: draft.starter, note: draft.note ?? "")
            if !nameEdited { newName = draft.name }
        } catch {
            guard mine == filling else { return }
            fillError = describe(error)
        }
        isFilling = false
    }

    /// Adds the agent in the form, or a blank one with only a name. True once it is added.
    @discardableResult
    public func add(desktop: PermissionMode = .ask) async -> Bool {
        guard !isAdding else { return false }
        let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else {
            saveError = "Give the agent a name."
            return false
        }
        isAdding = true
        defer { isAdding = false }
        do {
            let created: NamedAgent
            if let form {
                let identity = AgentIdentity(title: form.title.trimmingCharacters(in: .whitespacesAndNewlines),
                                             personality: form.personality.trimmingCharacters(in: .whitespacesAndNewlines),
                                             expertise: form.expertise)
                created = try await client.addAgent(name: name, instructions: form.instructions, modeCeiling: form.ceiling.clamped(to: desktop),
                                                    identity: identity, look: form.look, starter: form.starter)
            } else {
                created = try await client.addAgent(name: name)
            }
            if !agents.contains(where: { $0.id == created.id }) { agents.append(created) }
            newName = ""
            nameEdited = false
            selectedStarter = nil
            form = nil
            saveError = nil
            await load()
            return true
        } catch {
            saveError = describe(error)
            return false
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
        draftName = agent.name
        partNotes = [:]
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

    /// One agent as the core just answered it.
    func put(_ agent: NamedAgent) {
        guard let index = agents.firstIndex(where: { $0.id == agent.id }) else { return }
        agents[index] = agent
        onRosterChange?(agents)
    }

    /// Saves one part of the open profile, and nothing else about the agent.
    public func savePart(_ part: ProfilePart, desktop: PermissionMode) async {
        guard !isSaving, let id = editingID, let agent = agents.first(where: { $0.id == id }) else { return }
        partNotes[part] = nil
        var change = AgentChange()
        switch part {
        case .character:
            let name = draftName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { partNotes[part] = "Not saved. Give the agent a name."; return }
            if name != agent.name { change.name = name }
            change.identity = draftIdentity
            // A profile copied from a starter brings its instructions, and can only narrow what the agent may do.
            if editorStarter != nil {
                change.instructions = draftInstructions
                if !agent.borrowed, draftCeiling != agent.modeCeiling.clamped(to: desktop) { change.modeCeiling = draftCeiling.clamped(to: desktop) }
            }
        case .instructions:
            change.instructions = draftInstructions
        case .ceiling:
            // Someone else's agent keeps the limits it has.
            guard !agent.borrowed else { return }
            draftCeiling = draftCeiling.clamped(to: desktop)
            change.modeCeiling = draftCeiling
        case .voice:
            guard VoiceCatalog.isAllowed(draftVoice) else {
                partNotes[part] = draftVoice.voiceID == "owner"
                    ? "Not saved. Record your own voice before an agent can use it."
                    : "Not saved. That voice isn't available."
                return
            }
            change.voice = draftVoice
        }
        isSaving = true
        defer { isSaving = false }
        do {
            let saved = try await client.changeAgent(id: id, change)
            put(saved)
            if part == .character {
                draftName = saved.name
                editorStarter = nil
            }
            partNotes[part] = "Saved"
        } catch {
            partNotes[part] = "Not saved. \(describe(error))"
        }
    }

    /// Saves a change the owner was shown and accepted. Returns why it could not.
    func accept(_ change: AgentChange, for id: String, desktop: PermissionMode) async -> String? {
        guard !isSaving else { return "Wait for the last save to finish." }
        do {
            let saved = try await client.changeAgent(id: id, change)
            put(saved)
            if editingID == id { beginEdit(saved, desktop: desktop) }
            return nil
        } catch {
            return describe(error)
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
