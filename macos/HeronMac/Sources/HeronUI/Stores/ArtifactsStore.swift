import Foundation
import Observation
import HeronCore

/// What the bots made and keep: the list behind every card, the one that is open, and the owner's changes to it.
@MainActor
@Observable
public final class ArtifactsStore {
    public let client: any CoreClientProtocol
    public private(set) var artifacts: [Artifact] = []
    public private(set) var loadState: LoadState = .idle

    // The list screen
    public var search = ""
    /// Nil shows every kind.
    public var kind: Artifact.Kind?
    /// What went wrong with a pin or a delete, where no artifact is open.
    public private(set) var listError: String?

    // The reader
    public private(set) var opened: ArtifactReading?
    public private(set) var isOpening = false
    public private(set) var problem: String?
    /// It moved on elsewhere while the owner has unsaved changes here.
    public private(set) var hasConflict = false
    /// The table on screen, with the owner's changes. Nil for the other kinds.
    public private(set) var table: ArtifactTable?
    /// The document's text while the owner edits it.
    public var draft: String?
    public private(set) var isSaving = false

    @ObservationIgnored private var savedTable: ArtifactTable?
    @ObservationIgnored private var saveLater: Task<Void, Never>?
    /// How long after the last change to a table it is saved.
    @ObservationIgnored private let settle: Duration
    /// Counts what was asked to open, so a slow answer never replaces a later one.
    @ObservationIgnored private var asked = 0

    public init(client: any CoreClientProtocol, settle: Duration = .milliseconds(800)) {
        self.client = client
        self.settle = settle
    }

    // MARK: The list

    public var pinned: [Artifact] { artifacts.filter(\.pinned) }
    /// Made in a conversation, oldest first, as the conversation reads.
    public func made(in session: String?) -> [Artifact] {
        guard let session, !session.isEmpty else { return [] }
        return artifacts.filter { $0.sessionID == session }.sorted { $0.id < $1.id }
    }
    public func made(for task: Int) -> [Artifact] { artifacts.filter { $0.taskID == task }.sorted { $0.id < $1.id } }

    /// The list as the search and the kind leave it.
    public var shown: [Artifact] {
        let words = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return artifacts.filter { a in
            (kind == nil || a.kind == kind)
                && (words.isEmpty || a.title.localizedCaseInsensitiveContains(words) || a.preview.localizedCaseInsensitiveContains(words))
        }
    }

    public func load() async {
        if loadState == .idle { loadState = .loading }
        do {
            let now = try await client.artifactList()
            if now != artifacts { artifacts = now }
            loadState = .loaded
        } catch {
            // What is on screen stays: a missed refresh is not an empty list.
            if artifacts.isEmpty { loadState = .after(error) }
        }
    }

    /// A bot made or changed something.
    public func refresh() async {
        await load()
        guard let open = opened, let now = artifacts.first(where: { $0.id == open.artifact.id }), now.version != open.artifact.version, !isSaving else { return }
        if hasUnsaved {
            hasConflict = true
        } else if open.isLatest {
            await read(now.id, version: nil)
        } else {
            // The owner is reading an old version: leave it on screen, and know there are newer ones.
            await read(now.id, version: open.shownVersion)
        }
    }

    public func setPinned(_ id: Int, _ pinned: Bool) async {
        await fromList { try await $0.pinArtifact(id: id, pinned) }
        if opened?.artifact.id == id, let now = artifacts.first(where: { $0.id == id }) { opened?.artifact.pinned = now.pinned }
    }

    public func delete(_ id: Int) async {
        let done = await fromList { try await $0.deleteArtifact(id: id) }
        if done, opened?.artifact.id == id { forget() }
    }

    @discardableResult
    private func fromList(_ action: @MainActor (any CoreClientProtocol) async throws -> Void) async -> Bool {
        listError = nil
        problem = nil
        var done = true
        do { try await action(client) } catch {
            listError = describe(error)
            if opened != nil { problem = listError }
            done = false
        }
        await load()
        return done
    }

    // MARK: The reader

    public var hasUnsaved: Bool {
        if let draft { return draft != opened?.content }
        return table != savedTable
    }

    /// The table can be changed only in its current version.
    public var canEdit: Bool { opened?.isLatest == true && !hasConflict }

    /// Changes to the open artifact are saved first. If they can't be, it stays open with them.
    public func open(_ id: Int) async {
        guard await settled() else { return }
        await read(id, version: nil)
    }

    public func show(version: Int) async {
        guard let id = opened?.artifact.id, await settled() else { return }
        await read(id, version: version == opened?.artifact.version ? nil : version)
    }

    public func close() async {
        guard await settled() else { return }
        forget()
    }

    /// Drops the owner's unsaved changes and shows what is there now.
    public func reload() async {
        guard let id = opened?.artifact.id else { return }
        dropChanges()
        await read(id, version: nil)
    }

    private func settled() async -> Bool {
        saveLater?.cancel()
        // An unfinished edit of a document is the owner's to save or cancel.
        if draft != nil, hasUnsaved {
            problem = "Save or cancel your changes first."
            return false
        }
        await saveTable()
        return !hasUnsaved
    }

    private func dropChanges() {
        saveLater?.cancel()
        draft = nil
        table = savedTable
        hasConflict = false
    }

    private func forget() {
        asked += 1
        dropChanges()
        opened = nil
        table = nil
        savedTable = nil
        problem = nil
        isOpening = false
    }

    private func read(_ id: Int, version: Int?) async {
        asked += 1
        let mine = asked
        isOpening = true
        problem = nil
        do {
            let reading = try await client.artifact(id: id, version: version)
            guard mine == asked else { return }
            opened = reading
            draft = nil
            hasConflict = false
            savedTable = reading.artifact.kind == .tracker ? ArtifactTable(json: reading.content) : nil
            table = savedTable
        } catch {
            guard mine == asked else { return }
            if !calledOff(error) { problem = describe(error) }
            if case CoreError.notFound = error { forget(); listError = "That artifact no longer exists."; await load() }
        }
        if mine == asked { isOpening = false }
    }

    // MARK: Changes

    public func rename(to title: String) async {
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let open = opened, canEdit, !name.isEmpty, name != open.shownTitle, await settled() else { return }
        await change { try await $0.changeArtifact(id: open.artifact.id, base: $1, title: name) }
    }

    public func beginEditing() {
        guard canEdit, let open = opened, open.artifact.kind == .document else { return }
        draft = open.content
    }

    public func cancelEditing() {
        guard !isSaving else { return }
        draft = nil
        problem = nil
    }

    /// Saves the text as it is now. What is typed while it saves stays in the editor, not saved yet.
    public func saveDocument() async {
        guard !isSaving, let text = draft, let open = opened else { return }
        guard text != open.content else { draft = nil; return }
        isSaving = true
        problem = nil
        do {
            let version = try await client.changeArtifact(id: open.artifact.id, base: open.shownVersion, content: text)
            isSaving = false
            guard opened?.artifact.id == open.artifact.id else { return }
            opened?.content = text
            saved(as: version)
            if draft == text { draft = nil }
            await loadVersions(of: open.artifact.id)
        } catch {
            isSaving = false
            failed(error)
        }
    }

    private func saved(as version: Int) {
        opened?.shownVersion = version
        opened?.artifact.version = version
        opened?.artifact.ownerEdited = true
    }

    public func restoreShown() async {
        guard let open = opened, !open.isLatest else { return }
        let old = open.shownVersion
        await change { core, _ in try await core.restoreArtifact(id: open.artifact.id, base: open.artifact.version, version: old) }
    }

    /// One change, over the version on screen, and then what the core kept.
    private func change(_ action: @MainActor (any CoreClientProtocol, Int) async throws -> Int) async {
        guard let open = opened, !isSaving else { return }
        isSaving = true
        problem = nil
        do {
            _ = try await action(client, open.shownVersion)
            isSaving = false
            await read(open.artifact.id, version: nil)
            await load()
        } catch {
            isSaving = false
            failed(error)
        }
    }

    private func failed(_ error: Error) {
        problem = describe(error)
        if case CoreError.artifactChanged = error { hasConflict = true }
    }

    // MARK: The table

    public func setCell(row: Int, column: Int, to text: String) {
        guard canEdit, let now = table, now.rows.indices.contains(row), now.rows[row].indices.contains(column), now.rows[row][column] != text else { return }
        table?.rows[row][column] = text
        saveSoon()
    }

    public func addRow() {
        guard canEdit, let now = table else { return }
        table?.rows.append(now.columns.map { $0.type == "check" ? "false" : "" })
        saveSoon()
    }

    public func removeRow(_ row: Int) {
        guard canEdit, let now = table, now.rows.indices.contains(row) else { return }
        table?.rows.remove(at: row)
        saveSoon()
    }

    private func saveSoon() {
        saveLater?.cancel()
        let wait = settle
        saveLater = Task { [weak self] in
            do { try await Task.sleep(for: wait) } catch { return }
            // Not the task that a later change cancels: a save that began is finished.
            Task { await self?.saveTable() }
        }
    }

    /// Saves until nothing changed while saving. Each save is over the version the last one made.
    private func saveTable() async {
        while isSaving { try? await Task.sleep(for: .milliseconds(20)) }
        while !hasConflict, let open = opened, let now = table, now != savedTable {
            isSaving = true
            problem = nil
            do {
                let version = try await client.changeArtifact(id: open.artifact.id, base: open.shownVersion, content: now.json)
                isSaving = false
                guard opened?.artifact.id == open.artifact.id else { return }
                savedTable = now
                opened?.content = now.json
                saved(as: version)
                if table == savedTable { await loadVersions(of: open.artifact.id) }
            } catch {
                isSaving = false
                failed(error)
                return
            }
        }
    }

    /// The versions and the list after a save, without touching what is being typed.
    private func loadVersions(of id: Int) async {
        await load()
        guard let now = try? await client.artifact(id: id), let open = opened, open.artifact.id == id, now.artifact.version == open.artifact.version else { return }
        if now.artifact.kind == .document { opened = now }
        opened?.versions = now.versions
        opened?.artifact = now.artifact
    }

    // MARK: Files

    /// The formats each kind can be saved in, the usual one first.
    public static func formats(for kind: Artifact.Kind) -> [String] {
        switch kind {
        case .document: ["docx", "pdf", "md"]
        case .tracker: ["csv"]
        case .page: ["html"]
        case .other: []
        }
    }

    /// The version on screen as a file.
    public func file(_ format: String) async -> Data? {
        guard let open = opened, await settled() else { return nil }
        problem = nil
        do {
            return try await client.exportArtifact(id: open.artifact.id, format: format, version: opened?.shownVersion ?? open.shownVersion)
        } catch {
            problem = describe(error)
            return nil
        }
    }

    public func report(_ error: Error) { problem = describe(error) }
}
