import Foundation
import Observation
import HeronCore

/// Memory review: one memory at a time, the ones still waiting for the owner first, then (on request) every
/// confirmed one. For each the owner confirms, rewords, forgets or skips it, and sees its earlier wordings.
/// Nothing is confirmed without a press: "Confirm all" asks first (the view shows a confirmation).
@MainActor
@Observable
public final class MemoryReviewStore {
    public enum Scope: String, CaseIterable, Sendable { case waiting = "Waiting", everything = "Everything" }

    public let client: any CoreClientProtocol
    public private(set) var queue: [Memory] = []
    public private(set) var index = 0
    public private(set) var history: [String] = []
    public private(set) var error: String?
    public private(set) var isWorking = false
    public private(set) var reviewed = 0
    public var scope: Scope = .waiting
    public var draft = ""
    public var isEditing = false

    public init(client: any CoreClientProtocol) { self.client = client }

    public var current: Memory? { queue.indices.contains(index) ? queue[index] : nil }
    public var isFinished: Bool { current == nil }
    public var remaining: Int { max(0, queue.count - index) }
    public var waitingCount: Int { queue.dropFirst(index).filter { !$0.confirmed }.count }
    /// How many of those waiting the core marks as outside content.
    public var waitingOutsideCount: Int {
        queue.dropFirst(index).filter { !$0.confirmed && $0.outside }.count
    }

    /// Loads the memories in this scope, the waiting ones first, and opens the first.
    public func start() async {
        do {
            let all = try await client.memories(query: nil)
            queue = scope == .waiting ? all.filter { !$0.confirmed } : all.filter { !$0.confirmed } + all.filter(\.confirmed)
            index = 0
            reviewed = 0
            error = nil
            await openCurrent()
        } catch {
            queue = []
            self.error = describe(error)
        }
    }

    private func openCurrent() async {
        isEditing = false
        draft = current?.content ?? ""
        history = []
        guard let m = current else { return }
        history = (try? await client.memoryHistory(id: m.id)) ?? []
    }

    private func advance() async {
        reviewed += 1
        index += 1
        await openCurrent()
    }

    private func act(_ body: () async throws -> Void) async -> Bool {
        isWorking = true
        defer { isWorking = false }
        do {
            try await body()
            error = nil
            return true
        } catch CoreError.notFound {
            // Gone already (forgotten elsewhere): nothing to do for this one.
            error = nil
            return true
        } catch {
            self.error = describe(error)
            return false
        }
    }

    public func confirm() async {
        guard let m = current else { return }
        if m.confirmed { await advance(); return }
        if await act({ try await client.confirmMemory(id: m.id) }) { await advance() }
    }

    public func forget() async {
        guard let m = current else { return }
        if await act({ try await client.deleteMemory(id: m.id) }) { await advance() }
    }

    public func skip() async { await advance() }

    public func beginEdit() {
        draft = current?.content ?? ""
        isEditing = true
    }

    public func cancelEdit() {
        isEditing = false
        draft = current?.content ?? ""
    }

    /// Saves the new wording with its standing kept: a waiting memory stays waiting until Confirm.
    public func saveEdit() async {
        guard let m = current else { return }
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.count >= 3 else { error = "Write what Heron should remember."; return }
        guard text != m.content else { isEditing = false; return }
        var newID = m.id
        guard await act({ newID = try await client.reviseMemory(id: m.id, content: text) }) else { return }
        queue[index] = Memory(id: newID, kind: m.kind, content: text, source: m.confirmed ? "user" : m.source,
                              confirmed: m.confirmed, uses: m.uses, createdAt: m.createdAt, outside: m.confirmed ? false : m.outside,
                              corrects: m.corrects)
        await openCurrent()
    }

    /// Confirms every waiting memory left in the queue. The view asks the owner first.
    public func confirmAllWaiting() async {
        let waiting = queue.dropFirst(index).filter { !$0.confirmed }
        for m in waiting {
            guard await act({ try await client.confirmMemory(id: m.id) }) else { return }
            if let i = queue.firstIndex(where: { $0.id == m.id }) { queue[i].confirmed = true }
        }
        reviewed += waiting.count
        index = queue.count
        await openCurrent()
    }
}
