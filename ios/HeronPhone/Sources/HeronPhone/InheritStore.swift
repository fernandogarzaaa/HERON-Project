import Foundation
import Observation

/// Sessions other AI tools left on the paired computer, and a way to continue them here.
@MainActor
@Observable
final class PhoneInheritStore {
    private let model: PhoneModel
    private(set) var found: InheritedSessions?
    private(set) var discovered: InheritedSessions?
    private(set) var loading = false
    private(set) var error: String?
    private(set) var importing: String?
    private(set) var continuing: String?
    private(set) var summary: String?
    var isAsking = false
    private(set) var showsFinished = false

    init(model: PhoneModel) { self.model = model }

    var isOn: Bool { found?.enabled ?? false }
    var sessions: [InheritedSession] { found?.sessions ?? [] }
    var sources: [SourcePreview] {
        let tools = discovered?.tools ?? found?.tools ?? []
        let sessions = discovered?.sessions ?? found?.sessions ?? []
        return tools.filter(\.present).map { tool in
            let mine = sessions.filter { $0.tool == tool.name }
            return SourcePreview(id: tool.id, name: tool.name, readable: tool.readable, count: mine.count, preview: mine.first)
        }
    }

    struct SourcePreview: Equatable, Identifiable {
        var id: String
        var name: String
        var readable: Bool
        var count: Int
        var preview: InheritedSession?
    }

    func importable(from source: String?) -> [InheritedSession] {
        (discovered?.sessions ?? found?.sessions ?? []).filter { $0.canContinue && (source == nil || $0.tool == source) }
    }

    func load(clearError: Bool = true) async {
        guard let link = model.line else {
            error = "This phone is not paired with a computer."
            return
        }
        loading = found == nil
        do {
            found = try await link.inheritedSessions(all: showsFinished)
            if clearError { error = nil }
        } catch {
            self.error = PhoneModel.describe(error)
        }
        loading = false
    }

    func discover() async {
        guard let link = model.line else {
            error = "This phone is not paired with a computer."
            return
        }
        do {
            discovered = try await link.inheritedSessions(all: true)
            if found == nil { found = discovered }
        } catch {
            self.error = PhoneModel.describe(error)
        }
    }

    func setShowsFinished(_ shows: Bool) async {
        showsFinished = shows
        await load()
    }

    func setOn(_ on: Bool) async {
        if on { isAsking = true } else { await save(enabled: false) }
    }

    func confirm() async {
        isAsking = false
        await save(enabled: true)
    }

    func resume(_ session: InheritedSession) async -> String? {
        guard continuing == nil, let link = model.line else { return nil }
        continuing = session.key
        defer { continuing = nil }
        error = nil
        do { return try await link.continueInherited(key: session.key, account: nil, copy: false).sessionId } catch {
            self.error = PhoneModel.describe(error)
            return nil
        }
    }

    func importSessions(from source: String? = nil) async {
        guard importing == nil, let link = model.line else { return }
        importing = source ?? "*"
        defer { importing = nil }
        error = nil
        summary = nil
        if discovered == nil { await discover() }
        if discovered == nil {
            await load(clearError: false)
            return
        }
        let wanted = importable(from: source)
        var imported = 0
        var skipped = (discovered?.sessions ?? []).filter { (source == nil || $0.tool == source) && !$0.canContinue }.count
        for session in wanted {
            continuing = session.key
            do {
                _ = try await link.continueInherited(key: session.key, account: nil, copy: false)
                imported += 1
            } catch {
                skipped += 1
                self.error = PhoneModel.describe(error)
            }
        }
        continuing = nil
        summary = "Imported \(imported) from \(source ?? "every source"). Skipped \(skipped)."
        await load(clearError: error == nil)
        await discover()
    }

    private func save(enabled: Bool) async {
        guard let link = model.line else {
            error = "This phone is not paired with a computer."
            return
        }
        error = nil
        do {
            _ = try await link.setInherit(enabled: enabled, onLimit: nil)
        } catch {
            self.error = PhoneModel.describe(error)
            return
        }
        await load()
        await discover()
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
        "Heron reads the sessions that other AI tools keep on your computer. It looks only in those tools' own folders.",
        "When you continue a session, its text goes to the AI that takes over.",
        "Heron treats text from these sessions as outside content, so it asks before it changes or sends anything.",
    ]
}
