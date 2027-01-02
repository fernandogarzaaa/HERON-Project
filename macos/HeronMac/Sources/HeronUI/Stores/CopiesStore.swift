import Foundation
import Observation
import HeronCore

/// Conversations with their own copy of a project: which ones there are, what the open one changed, and
/// what the owner does with it.
@MainActor
@Observable
public final class CopiesStore {
    public enum Work: Equatable, Sendable { case looking, saving, updating, bringingIn, publishing, discarding, caring }

    public let client: any CoreClientProtocol
    public private(set) var copies: [ProjectCopy] = []
    public private(set) var listError: String?

    /// The next new conversation gets a copy of its own.
    public var startsInCopy = false
    /// The project it copies. Nil is Heron's working folder.
    public var folder: URL? { didSet { if folder != oldValue { branch = nil } } }
    /// The branch it starts from. Nil is the one the project is on.
    public var branch: String?

    /// The copy being looked at, and its changes. Every action below is about exactly these changes.
    public private(set) var openID: String?
    public private(set) var changes: CopyChanges?
    public private(set) var work: Work?
    public private(set) var error: String?
    /// What the last action did.
    public private(set) var done: String?
    /// The pull request the last publish opened.
    public private(set) var pullRequest: URL?
    /// The words saved with the changes.
    public var message = ""

    public init(client: any CoreClientProtocol) { self.client = client }

    public func copy(of session: String?) -> ProjectCopy? { copies.first { $0.sessionId == session } }
    public var current: ProjectCopy? { copy(of: openID) }

    public func load() async {
        do {
            copies = try await client.projectCopies()
            listError = nil
        } catch { if !calledOff(error) { listError = describe(error) } }
    }

    // MARK: A new one

    /// The conversation a first message goes to, when the owner asked for a copy. Nil when they did not.
    public func startIfAsked(for words: String) async throws -> String? {
        guard startsInCopy else { return nil }
        let copy = try await client.startCopy(folder: folder?.path, name: words, branch: branch)
        startsInCopy = false
        branch = nil
        await load()
        await look(at: copy.sessionId)
        if let left = copy.uncommitted, left > 0 {
            done = "\(left == 1 ? "1 file in the project was" : "\(left) files in the project were") not committed, so \(left == 1 ? "it is" : "they are") not in this copy."
        }
        return copy.sessionId
    }

    // MARK: The changes

    /// Reads what the copy of `session` changed. A conversation without a copy shows nothing.
    public func look(at session: String?) async {
        if openID != session {
            openID = session
            changes = nil
            message = ""
            forget()
        }
        guard let shown = copy(of: session) else { return }
        if message.isEmpty { message = shown.title }
        // An action reads the changes itself when it is done.
        guard work == nil else { return }
        work = .looking
        defer { work = nil }
        do { try await read(shown.sessionId) } catch { if !calledOff(error) { self.error = describe(error) } }
    }

    /// After a reply: the list says who works and who waits, and the open copy has new changes.
    public func refresh() async {
        await load()
        await look(at: openID)
    }

    private func read(_ id: String) async throws {
        let seen = try await client.copyChanges(id: id)
        if openID == id { changes = seen }
    }

    private func forget() {
        error = nil
        done = nil
        pullRequest = nil
    }

    // MARK: What the owner does with them

    public var hasChanges: Bool { !(changes?.files.isEmpty ?? true) }
    /// An update left conflict marks to settle.
    public var conflicts: [String] { current?.conflicts ?? [] }
    /// Nothing is changed while a reply still works in the copy.
    public var isBusy: Bool { work != nil || current == nil || current?.doing == .working }
    private var hasWords: Bool { !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    public var canSave: Bool { !isBusy && hasWords && (changes?.unsaved ?? false) }
    public var canBringIn: Bool { !isBusy && hasWords && hasChanges && conflicts.isEmpty }
    public var canPublish: Bool { canBringIn }

    public func save() async {
        await act(.saving) { id, tree in
            let new = try await self.client.saveCopy(id: id, tree: tree, message: self.message)
            self.done = new ? "Saved on the copy's branch." : "Everything was saved already."
        }
    }

    public func bringIn() async {
        await act(.bringingIn) { id, tree in
            let branch = try await self.client.bringInCopy(id: id, tree: tree, message: self.message)
            self.done = "The project has these changes now, on \(branch)."
        }
    }

    /// What is not saved yet is saved first: only the branch can be published.
    public func publish() async {
        await act(.publishing) { id, tree in
            if self.changes?.unsaved == true { _ = try await self.client.saveCopy(id: id, tree: tree, message: self.message) }
            let published = try await self.client.publishCopy(id: id, tree: tree, title: self.message)
            self.pullRequest = published.url.flatMap(URL.init(string:)).flatMap { $0.scheme == "https" ? $0 : nil }
            self.done = published.note ?? (self.pullRequest == nil ? "Published \(published.branch)." : "Published, with a pull request.")
        }
    }

    /// What Heron may do with the open copy's pull request.
    public func lookAfter(_ care: PullRequestCare) async {
        guard work == nil, let id = openID else { return }
        work = .caring
        defer { work = nil }
        forget()
        do { try await client.lookAfterCopy(id: id, care) } catch { self.error = describe(error) }
        await load()
    }

    /// Brings the project's newer commits into the copy. What is not saved yet is saved first.
    public func update() async {
        await act(.updating) { id, tree in
            if self.changes?.unsaved == true { _ = try await self.client.saveCopy(id: id, tree: tree, message: self.message) }
            let conflicts = try await self.client.updateCopy(id: id)
            self.done = conflicts.isEmpty ? "The copy has the project's newest commits." : nil
        }
    }

    /// True when it is gone. The owner has confirmed that its work goes with it.
    public func discard(_ id: String) async -> Bool {
        guard work == nil else { return false }
        work = .discarding
        defer { work = nil }
        forget()
        do {
            try await client.discardCopy(id: id, sure: true)
            if openID == id { changes = nil }
            await load()
            return true
        } catch {
            self.error = describe(error)
            return false
        }
    }

    private func act(_ kind: Work, _ body: @MainActor (_ id: String, _ tree: String) async throws -> Void) async {
        guard work == nil, let id = openID, let tree = changes?.tree else { return }
        work = kind
        defer { work = nil }
        forget()
        do { try await body(id, tree) } catch { self.error = describe(error) }
        // Also after a refusal: it may be that the copy changed, and the owner decides on what is there now.
        await load()
        do { try await read(id) } catch { if self.error == nil { self.error = describe(error) } }
    }

    // MARK: Words

    public nonisolated static func count(_ changes: CopyChanges) -> String {
        guard !changes.files.isEmpty else { return "No changes yet" }
        let files = changes.files.count == 1 ? "1 file changed" : "\(changes.files.count) files changed"
        return "\(files), +\(changes.added) −\(changes.removed)"
    }

    /// What the owner asks of the conversation after an update met changes to the same lines.
    public nonisolated static func settleRequest(_ files: [String]) -> String {
        "The project changed the same lines as you in: \(files.joined(separator: ", ")). Those files have conflict marks now. "
            + "Settle them so that both changes keep working, take the marks out, and tell me what you chose."
    }
}
