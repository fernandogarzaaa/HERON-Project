import Foundation
import Observation

/// Sessions other AI tools left on the paired computer, and a way to continue them here.
@MainActor
@Observable
final class PhoneInheritStore {
    private let model: PhoneModel
    private let link: (any HeronLink)?
    private var snapshot: InheritedSessions?
    private var complete = false
    @ObservationIgnored private var revision = 0
    private var saving = false
    private(set) var loading = false
    private(set) var error: String?
    private(set) var importing: String?
    private(set) var continuing: String?
    private(set) var summary: String?
    var isAsking = false
    /// An import of several sessions that waits for the owner's yes.
    struct ImportAsk: Equatable { let source: String?; let count: Int }
    var importAsk: ImportAsk?
    private(set) var showsFinished = false

    init(model: PhoneModel) {
        self.model = model
        link = model.line
    }

    var isCurrent: Bool { link.map { model.isCurrent($0) } ?? false }
    var found: InheritedSessions? { isCurrent ? snapshot : nil }
    var discovered: InheritedSessions? { complete ? found : nil }

    var isOn: Bool { found?.enabled == true }
    var busy: Bool { saving || importing != nil || continuing != nil }

    var sessions: [InheritedSession] {
        guard let found, found.enabled else { return [] }
        if showsFinished { return found.sessions }
        return found.sessions.filter { ["limited", "interrupted", "failed"].contains($0.stop.why) }
    }

    var emptySessionsLine: String {
        if found?.tools.contains(where: { $0.partial == true }) == true {
            return "The scan was incomplete. Some sessions may be missing."
        }
        guard let found, found.tools.contains(where: { $0.present && $0.readable }) else {
            return "Session counts are unavailable."
        }
        let kind = showsFinished ? "sessions" : "unfinished sessions"
        return "No \(kind) found in readable sources in the last \(found.days) days."
    }

    struct SourcePreview: Sendable, Equatable, Identifiable {
        var id: String
        var name: String
        var readable: Bool
        var partial: Bool
        var sessions: [InheritedSession]
        var count: Int { sessions.count }
        var preview: InheritedSession? { sessions.first }

        var countLine: String {
            if partial && sessions.isEmpty { return "Scan incomplete. Count unavailable." }
            let number = "\(count) \(count == 1 ? "session" : "sessions")"
            return partial ? "Scan incomplete. \(number) found." : number
        }
    }

    var sources: [SourcePreview] {
        guard let found else { return [] }
        let tools = found.tools.filter { $0.present || $0.partial == true }
        let byName = Dictionary(grouping: tools, by: \.name)
        // Session keys begin with the source ID. Two installations can have the same display name.
        let byID = Dictionary(grouping: found.sessions) { String($0.key.prefix { $0 != ":" }) }
        return tools.map { tool in
            let name = byName[tool.name]?.count == 1 ? tool.name : "\(tool.name) (\(tool.id))"
            return SourcePreview(id: tool.id, name: name, readable: tool.readable, partial: tool.partial == true, sessions: byID[tool.id] ?? [])
        }
    }

    private func selection(_ source: String?) -> (name: String?, sessions: [InheritedSession])? {
        guard let discovered, discovered.enabled else { return nil }
        guard let source else { return (nil, discovered.sessions) }
        let choices = sources
        guard let tool = choices.first(where: { $0.id == source }) ?? choices.first(where: { $0.name == source }),
              tool.readable else { return nil }
        return (tool.name, tool.sessions)
    }

    func importable(from source: String?) -> [InheritedSession] {
        selection(source)?.sessions.filter(\.canContinue) ?? []
    }

    func load(clearError: Bool = true) async {
        guard !busy else { return }
        await refresh(keeping: clearError ? nil : error)
    }

    func discover() async { await load() }

    private func refresh(keeping problem: String? = nil) async {
        guard let link else {
            error = "This phone is not paired with a computer."
            return
        }
        guard isCurrent else { return }
        revision += 1
        let request = revision
        loading = found == nil
        defer { if request == revision { loading = false } }
        do {
            var list = try await link.inheritedSessions(all: true)
            guard request == revision, isCurrent else { return }
            if !list.enabled {
                list.sessions = []
                summary = nil
            }
            snapshot = list
            complete = true
            error = problem
        } catch {
            // Called off when the page closed: what was read stays, and there is nothing to tell.
            guard request == revision, isCurrent, !Task.isCancelled, !(error is CancellationError) else { return }
            complete = false
            snapshot?.sessions = []
            self.error = problem ?? PhoneModel.describe(error)
        }
    }

    func setShowsFinished(_ shows: Bool) async { showsFinished = shows }

    func setOn(_ on: Bool) async {
        guard !busy, found != nil else { return }
        if on { isAsking = true } else { await save(enabled: false) }
    }

    func confirm() async {
        isAsking = false
        guard found != nil, model.mayTalk() else { return }
        await save(enabled: true)
    }

    func setAsksFirst(_ asks: Bool) async {
        guard found != nil, asks || !isOn || model.mayTalk() else { return }
        await save(onLimit: asks ? .ask : .auto)
    }

    private func save(enabled: Bool? = nil, onLimit: InheritedSessions.OnLimit? = nil) async {
        guard !busy, let link, isCurrent else { return }
        saving = true
        defer { saving = false }
        revision += 1
        error = nil
        do {
            let result = try await link.setInherit(enabled: enabled, onLimit: onLimit)
            guard isCurrent else { return }
            if snapshot?.enabled != result.enabled {
                snapshot?.sessions = []
                complete = false
                summary = nil
            }
            snapshot?.enabled = result.enabled
            snapshot?.onLimit = result.onLimit
        } catch {
            if isCurrent { self.error = PhoneModel.describe(error) }
            return
        }
        await refresh()
    }

    func resume(_ session: InheritedSession) async -> String? {
        guard !busy, let link, session.canContinue, sessions.contains(session), model.mayTalk() else { return nil }
        revision += 1
        continuing = session.key
        defer { continuing = nil }
        error = nil
        do {
            let result = try await link.continueInherited(key: session.key, account: nil, copy: false, sessionRef: session.sessionRef)
            return isCurrent ? result.sessionId : nil
        } catch {
            if isCurrent { self.error = PhoneModel.describe(error) }
            return nil
        }
    }

    /// Each session goes on in a run of its own, so several are started only after the owner saw how many.
    func startImport(from source: String? = nil) async {
        let count = importable(from: source).count
        if count > 1 { importAsk = ImportAsk(source: source, count: count) } else { await importSessions(from: source) }
    }

    func importSessions(from source: String? = nil) async {
        guard !busy, let link, isCurrent else { return }
        revision += 1
        importing = source ?? "*"
        defer {
            importing = nil
            continuing = nil
        }
        error = nil
        summary = nil
        guard discovered != nil else {
            await refresh()
            return
        }
        guard let selected = selection(source) else { return }
        var imported = 0
        for session in selected.sessions where session.canContinue {
            guard isCurrent, model.mayTalk() else { return }
            continuing = session.key
            do {
                _ = try await link.continueInherited(key: session.key, account: nil, copy: false, sessionRef: session.sessionRef)
                imported += 1
            } catch {
                guard isCurrent else { return }
                self.error = self.error ?? PhoneModel.describe(error)
            }
        }
        guard isCurrent else { return }
        continuing = nil
        summary = "Imported \(imported) from \(selected.name ?? "every source"). Skipped \(selected.sessions.count - imported)."
        await refresh(keeping: error)
    }

    static func reason(_ session: InheritedSession) -> String {
        switch session.stop.why {
        case "limited": "Reached its usage limit"
        case "failed":
            (session.stop.detail ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Stopped on an error" : "Stopped on an error: \(session.stop.detail ?? "")"
        case "finished": "Finished its last request"
        case "running": "Still working"
        case "refused": "The provider declined its last request"
        default: "Stopped in the middle"
        }
    }

    static let consent = [
        "Heron reads sessions in other AI tools' folders on your computer. It can save excerpts there as unconfirmed memories.",
        "Import and Continue send session text to the AI provider that takes over. That can be a different company.",
        "At a usage limit, Heron can switch to another of your accounts automatically. Turn on \"Ask before work moves to another account\" to review each move.",
        "Heron treats text from these sessions as outside content, so it asks before it changes or sends anything.",
    ]
}
