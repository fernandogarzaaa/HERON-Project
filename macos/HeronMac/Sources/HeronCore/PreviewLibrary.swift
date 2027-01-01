import Foundation

struct PreviewLibrary {
    private var state = LibraryStatus.State.off
    private var generation = 0
    private var selectedPaths: [String] = []
    private var revision: String { "preview-\(generation)" }
    private let sampleTime = 1_795_324_800
    private let entries: [(LibrarySource, LibraryMatch)] = [
        (.mac, LibraryMatch(kind: .file, title: "Budget notes.txt", location: "~/Documents/Planning/Budget notes.txt",
                            excerpt: "Review the travel budget before the team meeting.", updatedAt: 1_795_236_400)),
        (.mac, LibraryMatch(kind: .folder, title: "Planning", location: "~/Documents/Planning", excerpt: "", updatedAt: nil)),
        (.chats, LibraryMatch(kind: .chat, title: "Travel budget", location: "Heron chats",
                              excerpt: "Which travel budget did we agree on?", updatedAt: 1_795_321_800))
    ]

    mutating func answer(_ request: LibraryRequest, folders: FileFolders) throws -> Data {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        let paths = folders.folders.map(\.path)
        if selectedPaths != paths {
            selectedPaths = paths
            generation += 1
        }
        switch request {
        case .status:
            if state == .scanning { state = .partial }
        case .change(.enable), .change(.refresh):
            guard state != .off || request == .change(.enable) else { throw CoreError.failed("Search is off.") }
            generation += 1
            state = .scanning
        case .change(.stop):
            if state == .scanning { state = .stopped }
        case .change(.disable):
            state = .off
        case let .search(query, source):
            guard state != .off else { throw CoreError.failed("Search is off.") }
            if let expected = query.scopeRevision, expected != revision { throw CoreError.failed("Search access changed.") }
            let matches = entries.filter { scope, match in
                (source == .all || source == scope) &&
                    [match.title, match.location, match.excerpt].contains { $0.localizedCaseInsensitiveContains(query.text) }
            }.map { $0.1 }
            let issues = source == .all || source == .email ? ["Email needs sign-in."] : []
            return try encoder.encode(LibraryResults(scopeRevision: revision, matches: matches, issues: issues, limited: false,
                                                    macScanInProgress: false))
        }
        let enabled = state != .off
        let unfinished = state == .scanning || state == .stopped
        let sources = [
            LibrarySourceStatus(id: "email", name: "Email", status: "needs_sign_in", count: nil,
                                updatedAt: nil, detail: "Sign in again to refresh mail."),
            LibrarySourceStatus(id: "calendar", name: "Calendar", status: "off", count: nil,
                                updatedAt: nil, detail: "No calendar is connected."),
            LibrarySourceStatus(id: "documents", name: "Selected folders", status: folders.folders.isEmpty ? "off" : "indexed",
                                count: folders.files, updatedAt: nil, detail: "Folders you added in Your files."),
            LibrarySourceStatus(id: "history", name: "AI sessions", status: "off", count: nil,
                                updatedAt: nil, detail: "Access to past sessions is off."),
            LibrarySourceStatus(id: "chats", name: "Heron chats", status: "indexed", count: 1,
                                updatedAt: sampleTime, detail: "Saved conversations on this Mac."),
            LibrarySourceStatus(id: "app:gitlab", name: "GitLab", status: "on_request", count: nil,
                                updatedAt: nil, detail: "Ask the connected app in a chat.")
        ]
        return try encoder.encode(LibraryStatus(
            enabled: enabled, scopeRevision: enabled ? revision : nil, state: state, startedAt: enabled ? sampleTime : nil,
            finishedAt: enabled && state != .scanning ? sampleTime + 12 : nil,
            files: enabled ? (unfinished ? 24 : 126) : 0, folders: enabled ? (unfinished ? 5 : 14) : 0,
            content: enabled ? (unfinished ? 11 : 42) : 0,
            unreadable: enabled ? 2 : 0, omitted: enabled ? 20 : 0, cloudOnly: enabled ? 4 : 0,
            roots: enabled ? 1 : 0, sources: sources, message: state == .partial ? "Some paths were unavailable." : nil
        ))
    }
}
