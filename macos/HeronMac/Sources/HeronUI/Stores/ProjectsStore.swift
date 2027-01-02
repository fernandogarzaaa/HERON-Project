import Foundation
import Observation
import HeronCore

/// The Projects page: every project as a card, the one that is open, and what Heron found in other AI tools.
@MainActor
@Observable
public final class ProjectsStore {
    private let client: any CoreClientProtocol
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let now: () -> Date
    static let seenKey = "projects.seen", offerKey = "projects.offerHidden"

    public private(set) var rows: [ProjectRow] = []
    public private(set) var finding: ProjectFinding?
    public private(set) var loadState: LoadState = .idle
    public private(set) var error: String?
    public private(set) var busy = false
    /// A model is naming and matching what was found.
    public private(set) var isSorting = false

    /// The sheet for a new project is open.
    public var isCreating = false
    /// The project that is open, or being opened.
    public private(set) var openID: Int?
    public private(set) var page: ProjectPage?
    /// When the owner last looked at the open project before now: what changed since is new to them.
    public private(set) var lastSeen: Int?
    /// The project an artifact was opened from, so the reader can lead back.
    public internal(set) var leadsBack: ProjectInfo?

    /// The owner turned down the offer to let Heron's AI name and match projects.
    public private(set) var offerHidden: Bool
    /// When each project was last looked at, by its number.
    private var seen: [String: Int]

    public init(client: any CoreClientProtocol, defaults: UserDefaults = .standard, now: @escaping () -> Date = Date.init) {
        self.client = client
        self.defaults = defaults
        self.now = now
        seen = defaults.dictionary(forKey: Self.seenKey) as? [String: Int] ?? [:]
        offerHidden = defaults.bool(forKey: Self.offerKey)
    }

    // MARK: The cards

    public var active: [ProjectRow] { rows.filter { !$0.project.archived } }
    public var archived: [ProjectRow] { rows.filter(\.project.archived) }
    /// Asked once there is something to name, until the owner answers.
    public var offersAI: Bool {
        guard let finding, finding.allowed, finding.on, !finding.ai, !offerHidden else { return false }
        return finding.loose > 0 || active.contains { $0.found?.made == true }
    }

    public func hasNews(_ row: ProjectRow) -> Bool {
        guard let result = row.lastResultAt, let last = seen[String(row.id)] else { return false }
        return result > last
    }

    /// The line under a card's name.
    public func state(of row: ProjectRow) -> String {
        switch row.standing {
        case .waiting: return "Waiting for your yes"
        case .working: return row.stateChat.map { $0.isEmpty ? "Working now" : "Working on “\($0)”" } ?? "Working now"
        case .stopped where !hasNews(row): return "Stopped before it was done"
        case .stopped, .finished, nil:
            return hasNews(row) ? "New result" : "Nothing running"
        }
    }

    public static func counts(_ row: ProjectRow) -> String {
        func some(_ n: Int, _ one: String) -> String { "\(n) \(one)\(n == 1 ? "" : "s")" }
        var parts: [String] = []
        if row.chats > 0 || row.found == nil { parts.append(some(row.chats, "chat")) }
        if let found = row.found, found.sessions > 0 { parts.append(some(found.sessions, "AI session")) }
        if row.results > 0 { parts.append(some(row.results, "result")) }
        return parts.joined(separator: " · ")
    }

    public func load() async {
        if loadState == .idle { loadState = .loading }
        error = nil
        await refresh()
        await sortWithAI()
    }

    /// What is on screen, read again. Nothing is asked of a model.
    public func refresh() async {
        do {
            let list = try await client.projectList()
            rows = list.projects
            finding = list.finding
            loadState = .loaded
            noticeNewOnes()
        } catch {
            // What is on screen stays: a missed refresh is not an empty page.
            if rows.isEmpty { loadState = .failed(describe(error)) }
        }
        if let id = openID { await read(id) }
    }

    /// A project seen for the first time has nothing new in it. What is made from now on is.
    private func noticeNewOnes() {
        let fresh = rows.filter { seen[String($0.id)] == nil }
        guard !fresh.isEmpty else { return }
        for row in fresh { seen[String(row.id)] = stamp }
        defaults.set(seen, forKey: Self.seenKey)
    }

    private var stamp: Int { Int(now().timeIntervalSince1970) }

    // MARK: One project

    public func open(_ id: Int) async {
        if openID != id {
            openID = id
            page = nil
            lastSeen = seen[String(id)]
        }
        error = nil
        await read(id)
        if openID == id, page != nil {
            seen[String(id)] = stamp
            defaults.set(seen, forKey: Self.seenKey)
        }
    }

    public func close() {
        openID = nil
        page = nil
        error = nil
    }

    private func read(_ id: Int) async {
        do {
            let now = try await client.projectPage(id)
            guard openID == id else { return }
            page = now
        } catch {
            guard openID == id else { return }
            self.error = describe(error)
        }
    }

    public func isNew(_ artifact: Artifact) -> Bool {
        guard let lastSeen else { return false }
        return artifact.updated.timeIntervalSince1970 > Double(lastSeen)
    }

    // MARK: Changes

    /// One change, and then what the core kept. False when it failed or another is still going.
    @discardableResult
    private func change(_ action: () async throws -> Void) async -> Bool {
        guard !busy else { return false }
        busy = true
        error = nil
        var problem: String?
        do { try await action() } catch { problem = describe(error) }
        busy = false
        await refresh()
        if let problem { error = problem }
        return problem == nil
    }

    func report(_ problem: String) { error = problem }

    private struct Saved: Decodable { let id: Int }

    /// Makes a project and puts conversations in it. Answers its number, also when one of them could not be moved.
    public func create(name: String, purpose: String, chats: [String]) async -> Int? {
        var made: Int?
        await change {
            let saved = try await client.intelligence(.saveProject(nil, name: name, summary: purpose, archived: false))
            let id = try JSONDecoder().decode(Saved.self, from: saved).id
            made = id
            for chat in chats { _ = try await client.intelligence(.moveSession(chat, id)) }
        }
        return made
    }

    @discardableResult
    public func save(_ project: ProjectInfo, name: String? = nil, purpose: String? = nil, archived: Bool? = nil) async -> Bool {
        await change {
            _ = try await client.intelligence(.saveProject(project.id, name: name ?? project.name, summary: purpose ?? project.summary, archived: archived ?? project.archived))
        }
    }

    /// Puts conversations in the project, or takes them out of any with nil.
    @discardableResult
    public func move(_ chats: [String], to project: Int?) async -> Bool {
        await change { for chat in chats { _ = try await client.intelligence(.moveSession(chat, project)) } }
    }

    @discardableResult
    public func addNote(_ words: String, to project: Int) async -> Bool {
        await change { _ = try await client.intelligence(.addContext(project, kind: .decision, content: words, source: nil)) }
    }

    public func deleteNote(_ note: Int, of project: Int) async {
        await change { _ = try await client.intelligence(.deleteContext(project, note)) }
    }

    func together(_ project: Int) async -> TogetherStart? {
        var start: TogetherStart?
        await change { start = try await client.putProjectTogether(project) }
        return start
    }

    // MARK: What Heron found

    public func setFinding(on: Bool) async {
        await change { _ = try await client.intelligence(.findProjects(on: on, ai: nil)) }
    }

    /// Let a model name and match what was found. Yes starts at once.
    public func setAI(_ on: Bool) async {
        if await change({ _ = try await client.intelligence(.findProjects(on: nil, ai: on)) }), on { await sortWithAI() }
    }

    public func hideOffer() {
        offerHidden = true
        defaults.set(true, forKey: Self.offerKey)
    }

    public func answer(_ question: ProjectQuestion, yes: Bool) async {
        await change { _ = try await client.intelligence(.answerProject(question.id, yes: yes)) }
    }

    public func separate(_ place: Int, of project: Int) async {
        await change { _ = try await client.separateFolder(place, of: project) }
    }

    private func sortWithAI() async {
        guard let finding, finding.allowed, finding.on, finding.ai, !isSorting else { return }
        isSorting = true
        var problem: String?
        var changed = false
        do { changed = try await client.judgeProjects() } catch { problem = "Heron's AI couldn't sort your projects. \(describe(error))" }
        isSorting = false
        if changed { await refresh() }
        if let problem { error = problem }
    }
}
