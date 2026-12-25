import Foundation
import HeronCore
import Observation

/// The undo timeline. It stands on its own, so any screen can show it, whole or for one job.
@MainActor
@Observable
public final class ChangesStore {
    /// One job's changes that sit together in a day.
    public struct Job: Identifiable, Equatable {
        public var id: Int
        public var title: String
        public var changes: [HeronChange]

        /// What "Undo all" asks for. An older change to a file waits for the newer one, so the ones
        /// something is in the way of are asked for too; the core leaves alone what it must.
        public var toUndo: [HeronChange] { changes.filter { $0.undo == .available || $0.undo == .blocked } }
        public var offersUndoAll: Bool { toUndo.count > 1 && toUndo.contains { $0.undo == .available } }
    }

    public struct Day: Identifiable, Equatable {
        public var id: Date
        public var jobs: [Job]
    }

    /// The question in front of the owner.
    public struct Asking: Identifiable, Equatable {
        public var changes: [HeronChange]
        /// Set for a whole job.
        public var job: String?
        public var id: [Int] { changes.map(\.id) }
    }

    public let client: any CoreClientProtocol
    public private(set) var changes: [HeronChange] = []
    public private(set) var next: Int?
    public private(set) var loadState: LoadState = .idle
    public var onlyUndoable = false
    /// Only this job's changes. Another screen sets it to open the timeline at one job.
    public var run: String?
    public private(set) var asking: Asking?
    public private(set) var preview: ChangePreview?
    public private(set) var working = false
    /// What the last undo did, shown in the sheet until it closes.
    public private(set) var outcome: String?
    public private(set) var failure: String?
    private var turn = 0

    public init(client: any CoreClientProtocol, run: String? = nil) {
        self.client = client
        self.run = run
    }

    public func load() async {
        turn += 1
        let mine = turn
        loadState = .loading
        do {
            let page = try await client.heronChanges(run: run, undoable: onlyUndoable)
            guard mine == turn else { return }
            changes = page.changes
            next = page.next
            loadState = .loaded
        } catch {
            guard mine == turn else { return }
            loadState = .failed(describe(error))
        }
    }

    public func loadOlder() async {
        guard let from = next else { return }
        turn += 1
        let mine = turn
        do {
            let page = try await client.heronChanges(before: from, run: run, undoable: onlyUndoable)
            guard mine == turn else { return }
            changes += page.changes
            next = page.next
            loadState = .loaded
        } catch {
            guard mine == turn else { return }
            loadState = .failed(describe(error))
        }
    }

    public func days(calendar: Calendar = .current) -> [Day] {
        var out: [Day] = []
        var last: HeronChange?
        for change in changes {
            let day = calendar.startOfDay(for: change.date)
            if out.last?.id != day {
                out.append(Day(id: day, jobs: []))
                last = nil
            }
            if let last, last.runId == change.runId, last.sessionId == change.sessionId {
                out[out.count - 1].jobs[out[out.count - 1].jobs.count - 1].changes.append(change)
            } else {
                out[out.count - 1].jobs.append(Job(id: change.id, title: Self.jobTitle(change), changes: [change]))
            }
            last = change
        }
        return out
    }

    /// The name without the mark the core puts in front of a scheduled one.
    static func jobTitle(_ change: HeronChange) -> String {
        // By scalar: a mark and the variation selector after it are one Character.
        let marks: Set<Unicode.Scalar> = ["⏰", "⚙", "✦", "\u{FE0F}", " "]
        let name = String(change.job.unicodeScalars.drop { marks.contains($0) })
        return name.isEmpty ? "Untitled" : name
    }

    // MARK: Undo

    /// Ask first, showing what would happen. Nothing changes until ``confirm()``.
    public func ask(_ change: HeronChange) async {
        begin(Asking(changes: [change], job: nil))
        do {
            let found = try await client.previewUndo(id: change.id)
            if asking?.id == [change.id] { preview = found }
        } catch {
            if asking?.id == [change.id] { failure = describe(error) }
        }
    }

    public func askAll(_ job: Job) { begin(Asking(changes: job.toUndo, job: job.title)) }

    private func begin(_ new: Asking) {
        asking = new
        preview = nil
        outcome = nil
        failure = nil
    }

    public var canConfirm: Bool {
        guard let asking, !working, outcome == nil else { return false }
        return asking.job != nil || preview != nil
    }

    public func confirm() async {
        guard canConfirm, let asked = asking else { return }
        working = true
        failure = nil
        do {
            let results = try await client.undoChanges(ids: asked.id)
            if asking == asked { outcome = Self.sentence(results, asked.changes) }
        } catch {
            if asking == asked { failure = describe(error) }
        }
        working = false
        await load()
    }

    public func close() {
        guard !working else { return }
        asking = nil
        preview = nil
        outcome = nil
        failure = nil
    }

    static func sentence(_ results: [ChangeUndoResult], _ asked: [HeronChange]) -> String {
        let done = results.filter(\.undone).count
        var lines = [done == 0 ? "Nothing was taken back." : "Took back \(done) change\(done == 1 ? "" : "s")."]
        for left in results where !left.undone {
            let title = asked.first { $0.id == left.id }?.title ?? "A change"
            lines.append("Not undone: \(title). \(left.why ?? "")")
        }
        return lines.joined(separator: "\n")
    }

    /// The SF Symbol of a change's kind.
    static func symbol(_ kind: String) -> String {
        switch kind {
        case "file": "doc.text"
        case "memory": "brain"
        case "task": "checkmark.circle"
        case "reminder": "clock"
        case "skill": "book"
        case "character": "person.crop.circle"
        case "notes": "note.text"
        case "message": "envelope"
        case "command": "terminal"
        case "web": "globe"
        case "app": "macwindow"
        case "connected": "app.connected.to.app.below.fill"
        default: "circle"
        }
    }
}
