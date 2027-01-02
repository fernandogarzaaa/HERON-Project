import Foundation
import Observation
import HeronCore

extension Memory {
    func canApplyEdit(from original: Memory) -> Bool {
        guard !hasExpired else { return false }
        var snapshot = original
        snapshot.uses = uses
        return self == snapshot
    }
}

/// Memory review: one memory at a time, the ones still waiting for the owner first, then (on request) every
/// confirmed one. For each the owner confirms, rewords, forgets or skips it, and sees its earlier wordings.
/// Nothing is confirmed without a press: "Confirm all" asks first (the view shows a confirmation).
@MainActor
@Observable
public final class MemoryReviewStore {
    public enum Scope: String, CaseIterable, Sendable { case waiting = "Waiting", everything = "Everything", expired = "Expired" }

    public let client: any CoreClientProtocol
    public private(set) var queue: [Memory] = []
    public private(set) var index = 0
    public private(set) var history: [String] = []
    public private(set) var error: String?
    public private(set) var isWorking = false
    public private(set) var reviewed = 0
    public var scope: Scope = .waiting
    @ObservationIgnored private var generation = 0
    public var draft = ""
    private var editing: Memory?
    public var isEditing: Bool { editing != nil }
    private var editTarget: Memory? {
        guard let editing, let current, current.canApplyEdit(from: editing) else { return nil }
        return current
    }
    var draftDetached: Bool { isEditing && editTarget == nil }
    @ObservationIgnored private var isOpen = false
    @ObservationIgnored private var refreshPending = false

    public init(client: any CoreClientProtocol) { self.client = client }

    public var current: Memory? { queue.indices.contains(index) ? queue[index] : nil }
    public var isFinished: Bool { current == nil }
    public var remaining: Int { max(0, queue.count - index) }
    public var nextExpiry: Date? { scope == .expired ? nil : queue.dropFirst(index).compactMap(\.validUntil).min() }
    public var waitingCount: Int { queue.dropFirst(index).filter { !$0.confirmed }.count }
    /// How many of those waiting the core marks as outside content.
    public var waitingOutsideCount: Int {
        queue.dropFirst(index).filter { !$0.confirmed && $0.outside }.count
    }

    /// Loads the memories in this scope, the waiting ones first, and opens the first.
    public func start() async {
        isOpen = true
        await reload(resuming: false)
    }

    func close() {
        isOpen = false
        refreshPending = false
    }

    func refreshIfOpen() async {
        guard isOpen else { return }
        guard !isWorking else {
            refreshPending = true
            return
        }
        await reload(resuming: true)
    }

    private func finishWork() {
        isWorking = false
        if refreshPending {
            refreshPending = false
            Task { await refreshIfOpen() }
        }
    }

    private func reload(resuming: Bool) async {
        generation += 1
        let request = generation
        let selection = scope
        isWorking = true
        defer { if generation == request { finishWork() } }
        if !resuming {
            queue = []
            index = 0
            reviewed = 0
            editing = nil
            history = []
        }
        error = nil
        do {
            let all: [Memory]
            if selection == .expired {
                all = try await client.expiredMemories()
            } else {
                all = try await client.memories(query: nil).filter { !$0.hasExpired }
            }
            guard generation == request, selection == scope else { return }
            let rows: [Memory]
            switch selection {
            case .waiting: rows = all.filter { !$0.confirmed }
            case .everything: rows = all.filter { !$0.confirmed } + all.filter(\.confirmed)
            case .expired: rows = all.filter { $0.confirmed && $0.hasExpired }
            }
            let existing = Set(queue.map(\.id))
            let latest = Dictionary(rows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let pending = queue.dropFirst(index).compactMap { latest[$0.id] }
            queue = Array(queue.prefix(index)) + pending + rows.filter { !existing.contains($0.id) }
            await openCurrent(preservingDraft: resuming)
        } catch {
            guard generation == request, selection == scope else { return }
            queue = Array(queue.prefix(index))
            history = []
            if !calledOff(error) { self.error = describe(error) }
        }
    }

    private func openCurrent(preservingDraft: Bool = false) async {
        if !preservingDraft { editing = nil }
        history = []
        let request = generation
        while let m = current, scope != .expired {
            if !isEditing { draft = m.content }
            do {
                let words = try await client.memoryHistory(id: m.id)
                guard request == generation, current?.id == m.id else { return }
                history = words
            } catch CoreError.notFound {
                guard request == generation, current?.id == m.id else { return }
                queue.remove(at: index)
                continue
            } catch {
                guard request == generation, current?.id == m.id else { return }
                self.error = describe(error)
            }
            return
        }
        if !isEditing { draft = current?.content ?? "" }
    }

    private func advance() async {
        reviewed += 1
        index += 1
        await openCurrent()
    }

    private func act(_ body: () async throws -> Void) async -> Bool {
        guard !isWorking else { return false }
        let request = generation
        let entry = current?.id
        isWorking = true
        defer { if request == generation { finishWork() } }
        do {
            try await body()
            guard request == generation, current?.id == entry else { return false }
            error = nil
            return true
        } catch CoreError.notFound {
            guard request == generation, current?.id == entry else { return false }
            // Gone already (forgotten elsewhere): nothing to do for this one.
            error = nil
            if isEditing, current != nil {
                queue.remove(at: index)
                await openCurrent(preservingDraft: true)
                return false
            }
            return true
        } catch {
            guard request == generation, current?.id == entry else { return false }
            self.error = describe(error)
            return false
        }
    }

    public func confirm() async {
        guard !isEditing, !isWorking, let m = current, scope != .expired, !m.hasExpired else { return }
        if m.confirmed { await advance(); return }
        if await act({ try await client.confirmMemory(id: m.id, content: m.content) }) { await advance() }
    }

    public func forget() async {
        guard !isEditing, let m = current else { return }
        if await act({ try await client.deleteMemory(id: m.id) }) { await advance() }
    }

    public func skip() async {
        guard !isWorking, !isEditing else { return }
        await advance()
    }

    public func beginEdit() {
        guard !isWorking, !isEditing, scope != .expired, let current, !current.hasExpired else { return }
        draft = current.content
        editing = current
    }

    public func cancelEdit() {
        editing = nil
        draft = current?.content ?? ""
    }

    /// Saves the new wording with its standing kept: a waiting memory stays waiting until Confirm.
    public func saveEdit() async {
        guard !isWorking, scope != .expired, let m = editTarget else { return }
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.count >= 3 else { error = "Write at least 3 characters."; return }
        guard text != m.content else { cancelEdit(); return }
        var newID = m.id
        guard await act({ newID = try await client.reviseMemory(id: m.id, content: text) }) else { return }
        guard current?.id == m.id else { return }
        queue[index] = Memory(id: newID, kind: m.kind, content: text, source: m.confirmed ? "user" : m.source,
                              confirmed: m.confirmed, uses: m.uses, createdAt: m.createdAt, outside: m.confirmed ? false : m.outside,
                              corrects: m.corrects, validUntil: m.validUntil)
        await openCurrent()
    }

    /// Confirms every waiting memory left in the queue. The view asks the owner first.
    public func confirmAllWaiting() async {
        guard !isWorking, !isEditing else { return }
        let waiting = queue.dropFirst(index).filter { !$0.confirmed }
        for m in waiting {
            guard !m.hasExpired else {
                error = "A memory expired. Refresh before confirming the remaining memories."
                return
            }
            guard await act({ try await client.confirmMemory(id: m.id, content: m.content) }) else { return }
            if let i = queue.firstIndex(where: { $0.id == m.id }) { queue[i].confirmed = true }
        }
        reviewed += waiting.count
        index = queue.count
        await openCurrent()
    }
}
