import Foundation
import Observation
import HeronCore

/// The AI sessions page: sessions other tools left unfinished on this Mac, and what Heron may do with them.
@MainActor
@Observable
public final class InheritStore {
    public let client: any CoreClientProtocol
    /// Nil until the core has answered, so nothing says "off" before that is known.
    public private(set) var found: InheritedSessions?
    public private(set) var loadState: LoadState = .idle
    /// The last failure, including a failed refresh.
    public private(set) var error: String?
    /// The consent sheet is open. Nothing is turned on until it is answered.
    public var isAsking = false
    /// Sessions that ended normally are listed too.
    public private(set) var showsFinished = false

    private struct LibrarySelection {
        let title: String
        let location: String
        let lastActivity: Int
        let sessionRef: String?

        func matches(_ session: InheritedSession) -> Bool {
            let journal = title == "Journal" && session.key.hasPrefix("axiom:") && session.title.hasPrefix("Journal ")
            guard session.title == title || journal else { return false }
            if let sessionRef { return !sessionRef.isEmpty && session.sessionRef == sessionRef }
            guard session.lastActivity == lastActivity else { return false }
            let folder = session.folder.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) ?? ""
            let place = [session.tool, folder].map { field in
                let line = field.split(whereSeparator: \.isWhitespace).joined(separator: " ")
                return line.unicodeScalars.count > 100 ? String(line.unicodeScalars.prefix(100)) + "…" : line
            }
            return place.filter { !$0.isEmpty }.joined(separator: " · ") == location
        }
    }

    private var librarySelection: LibrarySelection?
    var showingLibraryResult: Bool { librarySelection != nil }

    func focusLibraryResult(_ match: LibraryMatch?) {
        guard let match, match.kind == .history, let date = match.updatedAt else {
            librarySelection = nil
            return
        }
        revision += 1
        complete = false
        librarySelection = LibrarySelection(title: match.title, location: match.location, lastActivity: date, sessionRef: match.sessionRef)
    }
    /// The session being continued. One at a time.
    public private(set) var continuing: String?
    /// Every recent session, used for per-source counts and import. Nil until discover has answered.
    public var discovered: InheritedSessions? { complete ? found : nil }
    private var complete = false
    @ObservationIgnored private var revision = 0
    private var saving = false
    /// A source whose sessions are being imported, or `"*"` for every source.
    public private(set) var importing: String?
    /// What the last import did.
    public private(set) var summary: ImportSummary?

    /// An import of several sessions that waits for the owner's yes.
    public struct ImportAsk: Equatable { public let source: String?, count: Int }
    public var importAsk: ImportAsk?
    public private(set) var stopsImport = false

    public init(client: any CoreClientProtocol) { self.client = client }

    /// The tools on this Mac whose sessions Heron can read.
    public var readableTools: [String] { (found?.tools ?? []).filter { $0.present && $0.readable && $0.partial != true }.map(\.name) }
    /// The tools on this Mac that Heron can only see.
    public var unreadableTools: [String] { (found?.tools ?? []).filter { $0.present && !$0.readable }.map(\.name) }

    func toolsLine(agentName: String) -> String {
        let read = readableTools, seen = unreadableTools
        let partial = (found?.tools ?? []).filter { $0.partial == true }.map(\.name)
        guard !read.isEmpty || !seen.isEmpty || !partial.isEmpty else { return "No other AI tools detected on this Mac." }
        var lines: [String] = []
        if !read.isEmpty { lines.append("\(agentName) can read sessions from \(read.formatted(.list(type: .and))).") }
        if !seen.isEmpty {
            let possessive = seen.count == 1 ? "its" : "their"
            lines.append("\(agentName) found \(seen.formatted(.list(type: .and))) but can’t read \(possessive) sessions yet.")
        }
        if !partial.isEmpty { lines.append("Scan incomplete for \(partial.formatted(.list(type: .and))).") }
        return lines.joined(separator: " ")
    }

    var emptySessionsLine: String {
        if showingLibraryResult { return "This session changed or is no longer available. Search again to see current matches." }
        if found?.tools.contains(where: { $0.partial == true }) == true {
            return "The scan was incomplete. Some sessions may be missing."
        }
        guard !readableTools.isEmpty, let days = found?.days else { return "Session counts are unavailable." }
        let kind = showsFinished ? "sessions" : "unfinished sessions"
        return "No \(kind) found in readable sources in the last \(days) days."
    }

    public var isOn: Bool { found?.enabled == true }
    public var busy: Bool { saving || importing != nil || continuing != nil }

    public var sessions: [InheritedSession] {
        guard let found, found.enabled else { return [] }
        if let librarySelection { return complete ? found.sessions.filter(librarySelection.matches) : [] }
        if showsFinished { return found.sessions }
        return found.sessions.filter { ["limited", "interrupted", "failed"].contains($0.stop.why) }
    }

    public struct SourcePreview: Sendable, Equatable, Identifiable {
        public var id: String
        public var name: String
        public var readable: Bool
        public var partial: Bool
        public var partialReason: String? = nil
        public var sessions: [InheritedSession]
        public var count: Int { sessions.count }
        public var preview: InheritedSession? { sessions.first }

        var countLine: String {
            let why = partialReason ?? "Some session files were skipped or hit the scan limit."
            if partial && sessions.isEmpty { return "Scan incomplete. Count unavailable. \(why)" }
            let number = "\(count) \(count == 1 ? "session" : "sessions")"
            return partial ? "Scan incomplete. \(number) found. \(why)" : number
        }
    }

    public var sources: [SourcePreview] {
        guard let found else { return [] }
        let tools = found.tools.filter { $0.present || $0.partial == true }
        let byName = Dictionary(grouping: tools, by: \.name)
        // Session keys begin with the source ID. Two installations can have the same display name.
        let byID = Dictionary(grouping: found.sessions) { String($0.key.prefix { $0 != ":" }) }
        return tools.map { tool in
            let name = byName[tool.name]?.count == 1 ? tool.name : "\(tool.name) (\(Self.friendlySourceSuffix(id: tool.id, name: tool.name)))"
            return SourcePreview(id: tool.id, name: name, readable: tool.readable, partial: tool.partial == true, partialReason: tool.partialReason, sessions: byID[tool.id] ?? [])
        }
    }

    private static func friendlySourceSuffix(id: String, name: String) -> String {
        let prefix = name.lowercased().replacingOccurrences(of: " ", with: "-") + "-"
        let raw = id.lowercased().hasPrefix(prefix) ? String(id.dropFirst(prefix.count)) : id
        switch raw.lowercased() {
        case "db": return "Database"
        case "ide": return "IDE"
        case "cli": return "CLI"
        case "app": return "App"
        case "desktop": return "Desktop"
        case "web": return "Web"
        default: return raw.replacingOccurrences(of: "-", with: " ").capitalized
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

    public func importable(from source: String?) -> [InheritedSession] {
        selection(source)?.sessions.filter(\.canContinue) ?? []
    }

    public func load() async {
        guard !busy else { return }
        // Settings also calls load. Once the sessions page starts discovery, keep its full list.
        await refresh(all: showingLibraryResult || loadState != .idle)
    }

    public func discover() async {
        guard !busy else { return }
        await refresh()
    }

    private func refresh(all: Bool = true, keeping problem: String? = nil) async {
        revision += 1
        let request = revision
        if found == nil { loadState = .loading }
        do {
            var list = try await client.inheritedSessions(all: all)
            guard request == revision else { return }
            if !list.enabled {
                list.sessions = []
                summary = nil
                librarySelection = nil
            }
            found = list
            complete = all
            loadState = .loaded
            error = problem
        } catch {
            guard request == revision else { return }
            if calledOff(error) {
                if found == nil { loadState = .idle }
                return
            }
            complete = false
            found?.sessions = []
            let reason = problem ?? describe(error)
            self.error = reason
            if found == nil { loadState = .failed(reason) }
        }
    }

    public func setShowsFinished(_ shows: Bool) async {
        showsFinished = shows
        if !complete { await discover() }
    }

    public func setOn(_ on: Bool) async {
        guard !busy, found != nil else { return }
        if on { isAsking = true } else { await save(enabled: false) }
    }

    public func confirm() async {
        isAsking = false
        await save(enabled: true)
    }

    public func setAsksFirst(_ asks: Bool) async { await save(onLimit: asks ? .ask : .auto) }

    private func save(enabled: Bool? = nil, onLimit: InheritedSessions.OnLimit? = nil) async {
        guard !busy else { return }
        saving = true
        defer { saving = false }
        revision += 1
        error = nil
        do { try await client.setInherit(enabled: enabled, onLimit: onLimit) } catch { self.error = describe(error); return }
        if let enabled {
            found?.enabled = enabled
            found?.sessions = []
            complete = false
            summary = nil
            librarySelection = nil
        }
        if let onLimit { found?.onLimit = onLimit }
        await refresh()
    }

    public func resume(_ session: InheritedSession, account: String? = nil, copy: Bool = false, isListed: Bool = false) async -> String? {
        guard !busy, session.canContinue, isListed || sessions.contains(session) else { return nil }
        revision += 1
        continuing = session.key
        defer { continuing = nil }
        error = nil
        do {
            return try await client.continueInherited(key: session.key, account: account, copy: copy, sessionRef: session.sessionRef).sessionId
        } catch {
            self.error = describe(error)
            return nil
        }
    }

    /// Each session goes on in a run of its own, so several are started only after the owner saw how many.
    public func startImport(from source: String? = nil) async {
        let count = importable(from: source).count
        if count > 1 { importAsk = ImportAsk(source: source, count: count) } else { await importSessions(from: source) }
    }

    /// Sessions that already started go on.
    public func stopImport() { stopsImport = importing != nil }

    public func importSessions(from source: String? = nil) async {
        guard !busy else { return }
        revision += 1
        importing = source ?? "*"
        defer {
            importing = nil
            continuing = nil
            stopsImport = false
        }
        error = nil
        summary = nil
        guard discovered != nil else {
            await refresh()
            return
        }
        guard let selected = selection(source) else { return }
        var imported = 0
        for session in selected.sessions where session.canContinue && !stopsImport {
            continuing = session.key
            do {
                _ = try await client.continueInherited(key: session.key, account: nil, sessionRef: session.sessionRef)
                imported += 1
            } catch {
                self.error = self.error ?? describe(error)
            }
        }
        continuing = nil
        summary = ImportSummary(imported: imported, skipped: selected.sessions.count - imported, source: selected.name)
        await refresh(keeping: error)
    }

    // MARK: Words

    /// Why a session stopped, in one line.
    public static func reason(_ session: InheritedSession, now: Date = Date()) -> String {
        switch session.stop.why {
        case "limited":
            guard let resets = session.resets else { return "Reached its usage limit" }
            return resets > now ? "Reached its usage limit, which resets \(Fmt.format("EEE d MMM, HH:mm", resets))" : "Reached its usage limit, which has reset since"
        case "failed":
            let detail = (session.stop.detail ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return detail.isEmpty ? "Stopped on an error" : "Stopped on an error: \(detail)"
        case "finished": return "Finished its last request"
        case "running": return "Still working"
        case "refused": return "The provider declined its last request"
        default: return "Stopped in the middle"
        }
    }

    /// Where the work is: the project folder's name, and the branch.
    public static func place(_ session: InheritedSession) -> String {
        let folder = (session.folder as NSString).lastPathComponent
        return [folder, session.branch].filter { !$0.isEmpty }.joined(separator: ", ")
    }

    /// The official way to a session that runs in the cloud. It works from a folder of the same project.
    public static let cloudCommand = "claude --teleport"
    public static let cloudSteps = [
        "In Terminal, go to the project's folder. Save or commit what you changed there first.",
        "Run the command below and pick the session. Claude Code copies it to this Mac, with its branch.",
        "Send it one short message, then close it. Come back here, show finished sessions, and continue it in its own copy."
    ]
    public static let cloudNote = "You need Claude Code, signed in to the same Claude account. Of a long session you get a summary and the newest messages. The cloud session stays as it is."

    /// What an import finished with.
    public struct ImportSummary: Sendable, Equatable {
        public var imported: Int
        public var skipped: Int
        public var source: String?
        public var line: String {
            let who = source ?? "every source"
            return "Imported \(imported) from \(who). Skipped \(skipped)."
        }
    }

    public static let consent = [
        "Heron reads sessions in other AI tools' folders on this Mac. It can save excerpts there as unconfirmed memories.",
        "Import and Continue send session text to the AI provider that takes over. That can be a different company.",
        "At a usage limit, Heron can switch to another of your accounts automatically. Turn on \"Ask before work moves to another account\" to review each move.",
        "Heron treats text from these sessions as outside content, so it asks before it changes or sends anything."
    ]
}
